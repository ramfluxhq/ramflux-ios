// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public struct NativeCallsRepository: CallsRepository {
    private let gateway: ProxyGateway
    private let updates: NativeUpdateSource
    private let engine: any CallMediaEngine
    private let signals = RetainedMutation<CallSignalArguments, CallRecord>()
    public init(client: RamfluxClient, updates: NativeUpdateSource, engine: any CallMediaEngine = RefusingCallMediaEngine()) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client)); self.updates = updates; self.engine = engine
    }
    public func mediaAvailability() -> CallMediaAvailability { engine.availability() }
    public func history(account: String, cursor: String?) async -> RepositoryResult<CallHistoryPage> {
        // `call.list` has no cursor: the whole (bounded) history is the first page.
        guard cursor == nil else { return .failure(.invalidInput) }
        switch await list(account: account) {
        case .success(let rows): return .success(CallHistoryPage(rows: rows, nextCursor: nil))
        case .failure(let failure): return .failure(failure)
        }
    }
    private func list(account: String) async -> RepositoryResult<[CallRecord]> {
        do {
            let rows = try ProxyGateway.rows(await gateway.call(.callList, account: account), "calls").map(Self.record)
            guard Set(rows.map(\.id)).count == rows.count else { throw AppFailure.invalidData }
            await signals.clearIf(scope: account) { snap in
                guard snap.unresolved else { return false }
                guard let match = rows.first(where: { $0.id == snap.arguments.expected.id }) else { return false }
                return match.phase == .ended
            }
            return .success(rows)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func pending(account: String) async -> CallSignalAttempt? {
        guard let entry = await signals.snapshot(scope: account), entry.unresolved else { return nil }
        return CallSignalAttempt(expected: entry.arguments.expected, signal: entry.arguments.signal, operationID: entry.operationID, video: entry.arguments.video)
    }
    public func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        // Answering connects this phone's media: never ring back a caller the phone cannot hear.
        if attempt.signal == .answer, case .unavailable(let failure) = engine.availability() { return .failure(failure) }
        // If a stale unresolved mutation belongs to a different call that already ended, clear it via a fresh list read.
        if let pending = await signals.snapshot(scope: account), pending.unresolved, pending.arguments.expected.id != attempt.expected.id {
            _ = await list(account: account)
        }
        return await signals.run(scope: account, arguments: CallSignalArguments(expected: attempt.expected, signal: attempt.signal, video: attempt.video), operationID: attempt.operationID) {
            let current: [CallRecord]
            switch await list(account: account) { case .success(let rows): current = rows; case .failure(let failure): return .failure(failure) }
            guard attempt.expected.canHangup, (attempt.signal == .hangup || attempt.expected.canDecline),
                  let selected = current.first(where: { $0.id == attempt.expected.id }), selected.peerID == attempt.expected.peerID,
                  selected.conversationID == attempt.expected.conversationID, selected.direction == attempt.expected.direction else { return .failure(.invalidInput) }
            // A fresh authoritative terminal row proves the local call no longer needs ending.
            // Return its actual reason; never claim our uncertain action caused that ending.
            if selected.phase == .ended, selected.sequence == 0 || selected.sequence >= attempt.expected.sequence { return .success(selected) }
            // A retried answer whose first attempt landed finds the call already answered.
            if attempt.signal == .answer, [.connecting, .active].contains(selected.phase), selected.sequence >= attempt.expected.sequence { return .success(selected) }
            // Relaxed precondition: match call identity and phase eligibility without failing on advancing sequence/mediaGeneration/video fields.
            switch attempt.signal {
            case .hangup:
                guard selected.canHangup else { return .failure(.busy) }
            case .answer, .decline:
                guard selected.phase == .incomingRinging else { return .failure(.busy) }
            }
            let operation: SDKOperation = switch attempt.signal { case .decline: .callReject; case .hangup: .callHangup; case .answer: .callAnswer }
            var bodyFields: [String: JSONValue] = ["call_id": .string(attempt.expected.id)]
            if attempt.signal == .answer, attempt.video { bodyFields["video"] = .bool(true) }
            let response: JSONValue
            do {
                response = try await gateway.call(operation, account: account, body: .object(bodyFields), operationID: attempt.operationID)
            } catch { return .failure(AppFailure.map(error)) }
            do {
                let row = try Self.record(response)
                // When the gateway call lease is still resolving (`media_held`), `call.answer` records
                // the answer intent and returns `incoming_ringing` until the resolve completes.
                let settled: Bool = attempt.signal == .answer ? [.incomingRinging, .connecting, .active, .ended].contains(row.phase) : row.phase == .ended
                guard row.id == attempt.expected.id, row.conversationID == attempt.expected.conversationID,
                      row.peerID == attempt.expected.peerID, row.direction == attempt.expected.direction,
                      settled, (row.sequence >= attempt.expected.sequence || (row.phase == .ended && row.sequence == 0)) else { throw AppFailure.outcomeUnknown }
                return .success(row)
            } catch { return .failure(.outcomeUnknown) }
        }
    }
    public func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> {
        await start(account: account, conversation: conversation, video: false)
    }
    public func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord> {
        // A real invite rings the peer: send it only when this phone can carry the call.
        if case .unavailable(let failure) = engine.availability() { return .failure(failure) }
        guard !conversation.isEmpty, conversation.utf8.count <= 512 else { return .failure(.invalidInput) }
        var bodyFields: [String: JSONValue] = ["conversation_id": .string(conversation)]
        if video { bodyFields["video"] = .bool(true) }
        let response: JSONValue
        do { response = try await gateway.call(.callInvite, account: account, body: .object(bodyFields), operationID: UUID().uuidString) }
        catch { return .failure(AppFailure.map(error)) }
        // The daemon refuses a second invite while any call is live, so an uncertain invite is
        // reconciled from the history and `call.changed`, never by inviting again.
        guard let row = try? Self.record(response), row.conversationID == conversation, row.direction == .outgoing, row.phase != .unknown else { return .failure(.outcomeUnknown) }
        return .success(row)
    }
    public func setVideo(account: String, callID: String, enabled: Bool) async -> RepositoryResult<Void> {
        guard !account.isEmpty, !callID.isEmpty else { return .failure(.invalidInput) }
        do {
            _ = try await gateway.call(
                .callMediaSetVideo,
                account: account,
                body: .object(["call_id": .string(callID), "enabled": .bool(enabled)])
            )
            return .success(())
        } catch {
            return .failure(AppFailure.map(error))
        }
    }
    public func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void> {
        if case .unavailable(let failure) = engine.availability() { return .failure(failure) }
        guard call.phase == .connecting || call.phase == .active else { return .failure(.invalidInput) }
        return await engine.open(account: account, call: call)
    }
    public func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> { await engine.control(control, callID: callID) }
    public func stopMedia(callID: String) async { await engine.stop(callID: callID) }
    public func audioSession(active: Bool) async { await engine.audioSession(active: active) }
    public func audioRouteChanged(_ route: CallAudioRoute) async { await engine.audioRouteChanged(route) }
    public func peerVideoChanged(callID: String, enabled: Bool) async { await engine.peerVideoChanged(callID: callID, enabled: enabled) }
    public func mediaEvents() -> AsyncStream<CallMediaEvent> { engine.events() }
    @MainActor public func attachVideo(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) { engine.attach(surface, slot: slot, callID: callID) }
    /// The shared fan-out: its filter names `call.changed` explicitly (never `*`).
    public func observe(account: String) async -> RepositoryObservation {
        await updates.observe(account: account, filter: ObservationFilter(domains: [.calls, .account]))
    }
    static func record(_ row: JSONValue) throws -> CallRecord {
        let phase = CallPhase(rawValue: try ProxyGateway.text(row, "state")) ?? .unknown
        let direction = CallDirection(rawValue: try ProxyGateway.text(row, "direction")) ?? .unknown
        // Ended call summary rows from `call.list` (`client/call/history.rs`) omit `seq`, `media_generation`,
        // and `peer_id` (carrying `caller_principal_id` / `callee_principal_id` instead).
        guard let sequence = unsigned(row["seq"]) ?? (phase == .ended ? 0 : nil),
              let generation = unsigned(row["media_generation"]) ?? (phase == .ended ? 0 : nil),
              let created = ProxyGateway.integer(row["created_at"]), (0...253402300799).contains(created) else { throw AppFailure.invalidData }
        func time(_ key: String) throws -> Int64? {
            guard let value = row[key], value != .null else { return nil }
            guard let time = ProxyGateway.integer(value), (0...253402300799).contains(time) else { throw AppFailure.invalidData }; return time
        }
        let peerID: String
        if let direct = row["peer_id"]?.string, !direct.isEmpty, direct.utf8.count <= 65_536 {
            peerID = direct
        } else if phase == .ended {
            let fallback = direction == .incoming
                ? (row["caller_principal_id"]?.string ?? row["callee_principal_id"]?.string)
                : (row["callee_principal_id"]?.string ?? row["caller_principal_id"]?.string)
            guard let fallback, !fallback.isEmpty, fallback.utf8.count <= 65_536 else { throw AppFailure.invalidData }
            peerID = fallback
        } else {
            throw AppFailure.invalidData
        }
        let video = row["video"]
        let videoOffered = row["video_offered"]?.bool ?? (video?["offered"]?.bool ?? false)
        let videoNegotiated = row["video_negotiated"]?.bool
            ?? (video?["negotiated"]?.bool == true)
            || (phase == .incomingRinging && videoOffered)
        let localVideoEnabled = row["local_video_enabled"]?.bool ?? (video?["local_enabled"]?.bool ?? false)
        let peerVideoEnabled = row["peer_video_enabled"]?.bool ?? (video?["peer_enabled"]?.bool ?? false)
        return CallRecord(id: try ProxyGateway.text(row, "call_id"), conversationID: try ProxyGateway.text(row, "conversation_id"), peerID: peerID, direction: direction, phase: phase,
            endReason: row["end_reason"]?.string, failureReason: row["failure_reason"]?.string.map { CallFailureReason(rawValue: $0) ?? .unknown }, peerReason: row["peer_reason"]?.string.map { CallFailureReason(rawValue: $0) ?? .unknown }, sequence: sequence, mediaGeneration: generation, createdAt: created, answeredAt: try time("answered_at"), endedAt: try time("ended_at"),
            videoOffered: videoOffered, videoNegotiated: videoNegotiated, localVideoEnabled: localVideoEnabled, peerVideoEnabled: peerVideoEnabled)
    }
    private static func unsigned(_ value: JSONValue?) -> UInt64? { switch value { case .unsigned(let value): value; case .number(let value): UInt64(exactly: value); case .string(let value): UInt64(value); default: nil } }
}
