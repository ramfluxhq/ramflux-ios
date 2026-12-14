// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// One call as the system call UI knows it. `handle` is display text only (no number).
public struct CallSystemCall: Equatable, Sendable {
    public let uuid: UUID
    public let callID: String
    public let handle: String
    public let video: Bool
    public init(uuid: UUID, callID: String, handle: String, video: Bool) { self.uuid = uuid; self.callID = callID; self.handle = handle; self.video = video }
}

public enum CallSystemEndReason: Equatable, Sendable { case failed, remoteEnded, unanswered, answeredElsewhere, declinedElsewhere }

/// User actions from the system call UI (lock screen, Dynamic Island, headset buttons).
public enum CallSystemAction: Equatable, Sendable {
    case answer(UUID), end(UUID), mute(UUID, Bool), hold(UUID, Bool)
    case audioActivated, audioDeactivated, reset
}

/// What the app tells the system call UI for one observed call state change.
public enum CallSystemEffect: Equatable, Sendable {
    case reportIncoming
    case reportConnecting
    case reportConnected
    case reportEnded(CallSystemEndReason)
}

/// The system call integration (CallKit on iOS), behind a protocol so the state mapping is
/// tested with a fake. `onAction` returns whether the action is fulfilled (false fails it).
@MainActor public protocol CallSystemProvider: AnyObject {
    var onAction: ((CallSystemAction) -> Bool)? { get set }
    var onAsyncAction: ((CallSystemAction) async -> Bool)? { get set }
    /// False when the system refuses the call (for example Do Not Disturb or a blocked handle).
    func reportIncoming(_ call: CallSystemCall) async -> Bool
    /// Synchronously begins reporting an incoming call to the system call UI (required on iOS 13+
    /// inside PushKit's `didReceiveIncomingPushWith` before the delegate method returns).
    func reportIncomingSync(_ call: CallSystemCall, completion: @escaping @MainActor (Bool) -> Void)
    func updateCall(_ call: CallSystemCall)
    func startOutgoing(_ call: CallSystemCall) async -> Bool
    func reportConnecting(_ uuid: UUID)
    func reportConnected(_ uuid: UUID)
    func reportEnded(_ uuid: UUID, reason: CallSystemEndReason)
    func requestAnswer(_ uuid: UUID) async -> Bool
    func requestEnd(_ uuid: UUID) async -> Bool
    func requestMute(_ uuid: UUID, muted: Bool) async -> Bool
}

public extension CallSystemProvider {
    func reportIncomingSync(_ call: CallSystemCall, completion: @escaping @MainActor (Bool) -> Void) {
        Task { @MainActor in
            let accepted = await self.reportIncoming(call)
            completion(accepted)
        }
    }
}

public enum CallSystemMapping {
    /// The system effects of a call moving from `previous` (nil when first seen) to `row`.
    /// Calls that were already over when first seen are never reported. `endedHere` is true
    /// when this phone ended the call through the system UI, which already knows.
    public static func effects(previous: CallPhase?, row: CallRecord, endedHere: Bool) -> [CallSystemEffect] {
        switch row.phase {
        case .incomingRinging: return previous == nil && row.direction == .incoming ? [.reportIncoming] : []
        case .outgoingRinging: return row.direction == .outgoing && previous == nil ? [.reportConnecting] : []
        case .unknown: return []
        case .connecting: return row.direction == .outgoing && previous != .connecting && previous != .outgoingRinging ? [.reportConnecting] : []
        case .active: return row.direction == .outgoing && previous != .active ? [.reportConnected] : []
        case .ended:
            guard let previous, previous != .ended, !endedHere else { return [] }
            return [.reportEnded(reason(row))]
        }
    }
    public static func reason(_ row: CallRecord) -> CallSystemEndReason {
        switch row.endReason {
        case "answered_elsewhere": .answeredElsewhere
        // An incoming call declined on another of this account's devices.
        case "declined": row.direction == .incoming ? .declinedElsewhere : .remoteEnded
        case "missed", "timeout": .unanswered
        case "completed", "cancelled", "busy": .remoteEnded
        default: .failed
        }
    }
}

/// What the bridge asks the repository to do for a system action.
public enum CallSystemIntent: Equatable, Sendable {
    case answer(callID: String), end(callID: String), mute(callID: String, Bool), audio(active: Bool)
}

/// Keeps the system call UI in step with `call.*` state. It is inert while the media engine
/// refuses: the system UI always offers Answer, and this build cannot answer, so incoming
/// calls are then shown only inside the app (seen and declined there).
@MainActor public final class CallSystemBridge {
    private let provider: any CallSystemProvider
    private let availability: () -> CallMediaAvailability
    private let display: (CallRecord) -> String
    private var phases: [String: CallPhase] = [:]
    private var uuids: [String: UUID] = [:]
    private var pendingStarts: [String: Task<UUID?, Never>] = [:]
    private var connectingReported: Set<String> = []
    private var answeredViaCallKit: Set<String> = []
    private var answeredInApp: Set<String> = []
    private var inAppMuteSync: [String: Bool] = [:]
    private var endedHere: Set<String> = []
    public var onIntent: ((CallSystemIntent) -> Void)?
    public var onIntentAsync: ((CallSystemIntent) async -> Bool)?
    /// The placeholder call reported for a call wake before the call itself is known.
    private var wakeCall: UUID?
    /// Set when the user taps Answer in CallKit while `wakeCall` is still awaiting Core's real `incomingRinging` row.
    private var pendingWakeAnswer: UUID?
    private var pendingWakeAnswerWaiters: [CheckedContinuation<String?, Never>] = []
    private var wakeAnswerTimeoutTask: Task<Void, Never>?
    /// Maximum time to hold an early CallKit Answer on a wake placeholder awaiting Core's real `incomingRinging` row.
    public var wakeAnswerTimeout: Duration = .seconds(12)
    /// The user declined the placeholder in the system UI.
    public var onWakeDeclined: (() -> Void)?
    /// A real incoming call adopted the active wake placeholder UUID (cancels wake timeout).
    public var onWakeAdopted: (() -> Void)?
    public init(provider: any CallSystemProvider, availability: @escaping () -> CallMediaAvailability, display: @escaping (CallRecord) -> String) {
        self.provider = provider; self.availability = availability; self.display = display
        provider.onAction = { [weak self] action in self?.handle(action) ?? false }
        provider.onAsyncAction = { [weak self] action in await self?.handleAsync(action) ?? false }
    }
    public var enabled: Bool { availability().capabilities?.audio == true }
    public var hasActiveCall: Bool { !uuids.isEmpty || wakeCall != nil }
    public func uuid(for callID: String) -> UUID? { uuids[callID] }
    private func isVideo(_ row: CallRecord) -> Bool { row.videoOffered || row.videoNegotiated }
    private func dispatchIntent(_ intent: CallSystemIntent) {
        if let onIntent {
            onIntent(intent)
        } else if let onIntentAsync {
            Task { _ = await onIntentAsync(intent) }
        }
    }
    private func clearCall(_ id: String) {
        phases[id] = nil
        uuids[id] = nil
        pendingStarts[id]?.cancel()
        pendingStarts[id] = nil
        connectingReported.remove(id)
        answeredViaCallKit.remove(id)
        answeredInApp.remove(id)
        inAppMuteSync.removeValue(forKey: id)
        endedHere.remove(id)
    }
    private func ensureOutgoingStarted(_ row: CallRecord) async -> UUID? {
        if let task = pendingStarts[row.id] { return await task.value }
        if let existing = uuids[row.id] { return existing }
        let uuid = UUID()
        uuids[row.id] = uuid
        let call = CallSystemCall(uuid: uuid, callID: row.id, handle: display(row), video: isVideo(row))
        let task = Task<UUID?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            let accepted = await self.provider.startOutgoing(call)
            self.pendingStarts[row.id] = nil
            guard accepted, self.uuids[row.id] == uuid else {
                if self.uuids[row.id] == uuid {
                    self.clearCall(row.id)
                }
                return nil
            }
            return uuid
        }
        pendingStarts[row.id] = task
        return await task.value
    }
    /// Applies a fresh history read (newest first). Returns the effects it reported.
    @discardableResult public func update(_ rows: [CallRecord]) async -> [CallSystemEffect] {
        guard enabled else { return [] }
        var reported: [CallSystemEffect] = []
        for row in rows where row.phase != .ended || phases[row.id] != nil || uuids[row.id] != nil {
            let previous = phases[row.id]
            switch (row.direction, row.phase) {
            case (.outgoing, .outgoingRinging), (.outgoing, .connecting), (.outgoing, .active):
                guard let uuid = await ensureOutgoingStarted(row) else { continue }
                phases[row.id] = row.phase
                if row.phase == .outgoingRinging || row.phase == .connecting {
                    if connectingReported.insert(row.id).inserted {
                        provider.reportConnecting(uuid)
                        reported.append(.reportConnecting)
                    }
                } else if row.phase == .active, previous != .active {
                    if connectingReported.insert(row.id).inserted {
                        provider.reportConnecting(uuid)
                        reported.append(.reportConnecting)
                    }
                    provider.reportConnected(uuid)
                    reported.append(.reportConnected)
                }
            case (.incoming, .incomingRinging):
                if uuids[row.id] == nil && previous == nil {
                    if let wakeUUID = wakeCall {
                        wakeCall = nil
                        uuids[row.id] = wakeUUID
                        phases[row.id] = row.phase
                        provider.updateCall(CallSystemCall(uuid: wakeUUID, callID: row.id, handle: display(row), video: isVideo(row)))
                        onWakeAdopted?()
                        reported.append(.reportIncoming)
                        if pendingWakeAnswer == wakeUUID {
                            pendingWakeAnswer = nil
                            wakeAnswerTimeoutTask?.cancel()
                            wakeAnswerTimeoutTask = nil
                            if !pendingWakeAnswerWaiters.isEmpty {
                                let waiters = pendingWakeAnswerWaiters
                                pendingWakeAnswerWaiters = []
                                for waiter in waiters { waiter.resume(returning: row.id) }
                            } else if enabled {
                                answeredViaCallKit.insert(row.id)
                                dispatchIntent(.answer(callID: row.id))
                            }
                        }
                    } else {
                        let uuid = UUID()
                        uuids[row.id] = uuid
                        phases[row.id] = row.phase
                        let accepted = await provider.reportIncoming(CallSystemCall(uuid: uuid, callID: row.id, handle: display(row), video: isVideo(row)))
                        reported.append(.reportIncoming)
                        if !accepted {
                            if uuids[row.id] == uuid { clearCall(row.id) }
                            dispatchIntent(.end(callID: row.id))
                        }
                    }
                } else {
                    phases[row.id] = row.phase
                }
            case (.incoming, .connecting), (.incoming, .active):
                phases[row.id] = row.phase
                if let uuid = uuids[row.id],
                   !answeredViaCallKit.contains(row.id),
                   !answeredInApp.contains(row.id) {
                    answeredInApp.insert(row.id)
                    _ = await provider.requestAnswer(uuid)
                }
            case (_, .ended):
                if let previous, previous != .ended, !endedHere.contains(row.id), let uuid = uuids[row.id] {
                    let reason = CallSystemMapping.reason(row)
                    provider.reportEnded(uuid, reason: reason)
                    reported.append(.reportEnded(reason))
                }
                clearCall(row.id)
            default:
                break
            }
        }
        return reported
    }
    /// Registers an outgoing call the app just invited, so it appears in the system UI.
    public func outgoingStarted(_ row: CallRecord) async {
        guard enabled, row.direction == .outgoing, row.phase != .ended else { return }
        let previous = phases[row.id]
        guard let uuid = await ensureOutgoingStarted(row) else { return }
        phases[row.id] = row.phase
        if row.phase == .outgoingRinging || row.phase == .connecting {
            if connectingReported.insert(row.id).inserted {
                provider.reportConnecting(uuid)
            }
        } else if row.phase == .active, previous != .active {
            if connectingReported.insert(row.id).inserted {
                provider.reportConnecting(uuid)
            }
            provider.reportConnected(uuid)
        }
    }
    /// Syncs an in-app mute toggle to CallKit without triggering a duplicate mute intent back to Core.
    public func requestMute(callID: String, muted: Bool) async {
        guard let uuid = uuids[callID] else { return }
        inAppMuteSync[callID] = muted
        if !(await provider.requestMute(uuid, muted: muted)) {
            if inAppMuteSync[callID] == muted { inAppMuteSync.removeValue(forKey: callID) }
        }
    }
    /// Explicitly reports a call ended to CallKit (for example when a CallKit answer RPC fails).
    public func reportEnded(callID: String, reason: CallSystemEndReason) {
        guard let uuid = uuids[callID] else { return }
        clearCall(callID)
        provider.reportEnded(uuid, reason: reason)
    }
    /// Ends every active CallKit call and resets local tracking (used on account lock / switch).
    public func resetAll(reason: CallSystemEndReason = .failed) {
        let activeUUIDs = Array(uuids.values)
        pendingStarts.values.forEach { $0.cancel() }
        phases = [:]; uuids = [:]; pendingStarts = [:]
        connectingReported = []; answeredViaCallKit = []; answeredInApp = []
        inAppMuteSync = [:]; endedHere = []
        for uuid in activeUUIDs {
            provider.reportEnded(uuid, reason: reason)
        }
        endWake(reason: reason)
    }
    /// Reports the placeholder of a call wake to the system UI (it must happen before any I/O).
    public func reportWake(_ call: CallSystemCall) async -> Bool {
        guard wakeCall == nil else { return false }
        wakeCall = call.uuid
        if await provider.reportIncoming(call) { return true }
        wakeCall = nil; cancelPendingWakeAnswer(); return false
    }
    /// Synchronously reports a PushKit wake placeholder to CallKit so iOS 13+ PushKit rules are met.
    public func reportWakeSync(_ call: CallSystemCall, completion: @escaping @MainActor (Bool) -> Void) {
        guard wakeCall == nil else {
            reportInvalidWakeAndEnd { completion(false) }
            return
        }
        wakeCall = call.uuid
        provider.reportIncomingSync(call) { [weak self] accepted in
            if !accepted, let self, self.wakeCall == call.uuid {
                self.wakeCall = nil
                self.cancelPendingWakeAnswer()
            }
            completion(accepted)
        }
    }
    /// Reports an ephemeral incoming call and immediately ends it. Required by iOS 13+ PushKit
    /// whenever a VoIP push arrives with an invalid, unknown, or duplicate payload.
    public func reportInvalidWakeAndEnd(handle: String = "", completion: @escaping @MainActor () -> Void) {
        let ephemeral = CallSystemCall(uuid: UUID(), callID: "wake-invalid", handle: handle, video: false)
        provider.reportIncomingSync(ephemeral) { [weak self] _ in
            self?.provider.reportEnded(ephemeral.uuid, reason: .failed)
            completion()
        }
    }
    /// Ends the placeholder, if any.
    public func endWake(reason: CallSystemEndReason) {
        cancelPendingWakeAnswer()
        guard let uuid = wakeCall else { return }
        wakeCall = nil; provider.reportEnded(uuid, reason: reason)
    }
    private func cancelPendingWakeAnswer() {
        pendingWakeAnswer = nil
        wakeAnswerTimeoutTask?.cancel()
        wakeAnswerTimeoutTask = nil
        if !pendingWakeAnswerWaiters.isEmpty {
            let waiters = pendingWakeAnswerWaiters
            pendingWakeAnswerWaiters = []
            for waiter in waiters { waiter.resume(returning: nil) }
        }
    }
    private func awaitWakeAdoption(uuid: UUID) async -> String? {
        guard wakeCall == uuid else { return uuids.first { $0.value == uuid }?.key }
        pendingWakeAnswer = uuid
        let timeout = wakeAnswerTimeout
        wakeAnswerTimeoutTask?.cancel()
        wakeAnswerTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, self.pendingWakeAnswer == uuid else { return }
            self.cancelPendingWakeAnswer()
        }
        return await withCheckedContinuation { continuation in
            guard wakeCall == uuid else {
                continuation.resume(returning: uuids.first { $0.value == uuid }?.key)
                return
            }
            pendingWakeAnswerWaiters.append(continuation)
        }
    }
    func handle(_ action: CallSystemAction) -> Bool {
        if case .end(let uuid) = action, uuid == wakeCall {
            wakeCall = nil
            cancelPendingWakeAnswer()
            onWakeDeclined?()
            return true
        }
        if case .answer(let uuid) = action, uuid == wakeCall {
            guard enabled else { return false }
            pendingWakeAnswer = uuid
            return true
        }
        func call(_ uuid: UUID) -> String? { uuids.first { $0.value == uuid }?.key }
        switch action {
        case .answer(let uuid):
            guard enabled, let id = call(uuid) else { return false }
            if answeredInApp.contains(id) { return true }
            answeredViaCallKit.insert(id)
            dispatchIntent(.answer(callID: id)); return true
        case .end(let uuid):
            guard let id = call(uuid) else { return false }
            endedHere.insert(id)
            dispatchIntent(.end(callID: id)); return true
        case .mute(let uuid, let muted):
            guard let id = call(uuid) else { return false }
            if inAppMuteSync[id] == muted {
                inAppMuteSync.removeValue(forKey: id)
                return true
            }
            dispatchIntent(.mute(callID: id, muted)); return true
        // Hold is not supported by the relay media session.
        case .hold: return false
        case .audioActivated: dispatchIntent(.audio(active: true)); return true
        case .audioDeactivated: dispatchIntent(.audio(active: false)); return true
        case .reset:
            cancelPendingWakeAnswer()
            wakeCall = nil
            for id in uuids.keys { dispatchIntent(.end(callID: id)) }
            pendingStarts.values.forEach { $0.cancel() }
            phases = [:]; uuids = [:]; pendingStarts = [:]
            connectingReported = []; answeredViaCallKit = []; answeredInApp = []
            inAppMuteSync = [:]; endedHere = []; return true
        }
    }
    func handleAsync(_ action: CallSystemAction) async -> Bool {
        if case .end(let uuid) = action, uuid == wakeCall {
            wakeCall = nil
            cancelPendingWakeAnswer()
            onWakeDeclined?()
            return true
        }
        if case .answer(let uuid) = action, uuid == wakeCall {
            guard enabled else { return false }
            guard let adoptedID = await awaitWakeAdoption(uuid: uuid),
                  enabled, uuids[adoptedID] == uuid else {
                if wakeCall == uuid { endWake(reason: .failed) }
                return false
            }
            if answeredInApp.contains(adoptedID) { return true }
            answeredViaCallKit.insert(adoptedID)
            if let onIntentAsync { return await onIntentAsync(.answer(callID: adoptedID)) }
            onIntent?(.answer(callID: adoptedID)); return true
        }
        func call(_ uuid: UUID) -> String? { uuids.first { $0.value == uuid }?.key }
        switch action {
        case .answer(let uuid):
            guard enabled, let id = call(uuid) else { return false }
            if answeredInApp.contains(id) { return true }
            answeredViaCallKit.insert(id)
            if let onIntentAsync { return await onIntentAsync(.answer(callID: id)) }
            onIntent?(.answer(callID: id)); return true
        case .end(let uuid):
            guard let id = call(uuid) else { return false }
            endedHere.insert(id)
            if let onIntentAsync { return await onIntentAsync(.end(callID: id)) }
            onIntent?(.end(callID: id)); return true
        default:
            return handle(action)
        }
    }
}
