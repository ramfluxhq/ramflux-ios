// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

/// A test SDK for the send, lock and delete paths that keeps the state the core keeps: prepare rows
/// with their state and generation, the operation journal of each media send, parked copies of a
/// send (twins), the peer's devices, and every delivery.
///
/// - `attachment.prepare.cancel` drains a parked twin that holds the prepare first (its waiter is
///   answered `cancelled`, no continuation), then turns `committed`, `granted` and `admitted` into
///   `cleaning` and every other state, `cleaning` included, into `fenced`.
/// - `conversation.send` with prepares: a parked key is refused `OperationReconciliationRequired`; a
///   body that differs from the journal's is refused `EventIdConflict`; a completed journal answers
///   its stored body and delivers nothing; any row `accepting` is refused `stream_closed`, any row
///   `cleaning` or `fenced` `cancelled`; all rows `admitted` deliver again to every current device;
///   otherwise the rows go `committed` then `granted`, the message (one id per key) is delivered to
///   every current device, the rows go `admitted` and the journal completes. Steps scripted per call
///   park, suspend, drain, interrupt the delivery, fail after it, or refuse it with a code.
/// - A send the lock drained starts paused next time and stays paused until the client resumes each
///   of its prepares: there is no timed release (`abandonPaused` only ends it for the test's cleanup).
/// - Any call for an account the test marked closed is recorded as a violation, also per account.
/// - Rows carry their account, so two accounts keep separate rows (their sends use distinct keys).
/// - With `chunked`, a new prepare starts `accepting` and takes its bytes through `chunk` and `finish`
///   (both refused `cancelled` once the row is `cleaning` or `fenced`); otherwise begin accepts at once.
final class MediaPeer: Sendable {
    struct Row: Sendable { var state: String; var generation: UInt64; let account: String }
    struct Journal: Sendable { let body: JSONValue; var completed: JSONValue? }
    struct Delivery: Sendable, Equatable { let operation: String; let message: String; let device: String; let byClientAfterDelete: Bool }
    enum Step: Sendable {
        /// The call parks in its upload until the test releases it (`release`) or a cancel drains it.
        case park
        /// The call answers code 30 (suspended, effect unknown) while its parked copy goes on.
        case suspend
        /// A lock drains the upload: `shutdown_draining`, the pause is kept, the next same-key send starts paused.
        case drain
        /// Delivers to the first `k` devices, then fails with an unknown outcome; the journal stays pending.
        case interrupt(Int)
        /// Delivers to every device, then fails with `seal_failed`; the rows stay `granted` and the journal pending.
        case failAfterDelivery
        /// Refused with this code; rows and journal are left as they are (for example after an interrupted delivery).
        case refuse(String)
    }
    /// Scripted answers for the next media sends, consumed before `steps` (they bypass the state).
    let sends = Mutex<[@Sendable () throws -> JSONValue]>([])
    let steps = Mutex<[Step]>([])
    let rows = Mutex<[String: Row]>([:])
    let journal = Mutex<[String: Journal]>([:])
    let devices = Mutex(["d1", "d2"])
    let deliveries = Mutex<[Delivery]>([])
    /// Parked twins by operation: their prepares and how they ended (nil while parked).
    private let parked = Mutex<[String: (prepares: [String], end: String?)]>([:])
    private let parkGates = Mutex<[String: DispatchSemaphore]>([:])
    let transferPaused = Mutex<Set<String>>([])
    let startPaused = Mutex<Set<String>>([])
    /// Paused flags `attachment.transfer.list` reports in turn (the last one repeats); empty: the real flags.
    let listPaused = Mutex<[Bool]>([])
    let closed = Mutex<Set<String>>([])
    let violations = Mutex<[String]>([])
    /// Calls for a closed account, per account.
    let accountViolations = Mutex<[String: [String]]>([:])
    /// Operations whose paused start is waiting for the client's resume.
    let pausedStarts = Mutex<Set<String>>([])
    /// Ends every paused start with `shutdown_draining` (cleanup only; never a timed release).
    let abandoned = Mutex(false)
    func abandonPaused() { abandoned.withLock { $0 = true } }
    /// Set by the test when the user confirms the delete: deliveries of sends issued afterwards are the client's.
    let deleteConfirmed = Mutex(false)
    /// Refusals for the next `conversation.delete` calls, in order.
    let deleteFailures = Mutex<[CoreFailure]>([])
    /// Refusals for the next `attachment.prepare.cancel` calls, in order (`stale` moves the generation on).
    let cancelFailures = Mutex<[CoreFailure]>([])
    private let deleted = Mutex<Set<String>>([])
    let texts = Mutex<[String]>([])
    /// New prepares take their bytes through chunks (see the type comment).
    let chunked = Mutex(false)
    /// One-shot hooks run before a method is answered (for example to hold it, or to finish a twin).
    let hooks = Mutex<[String: @Sendable () -> Void]>([:])
    private let started = Mutex(0)
    var mediaSends: Int { started.withLock { $0 } }
    /// Deliveries caused by sends the client issued after the user confirmed the delete.
    var clientDeliveriesAfterDelete: Int { deliveries.withLock { $0 }.filter(\.byClientAfterDelete).count }

    func setStates(_ states: [String: String]) {
        rows.withLock { rows in for (id, state) in states { rows[id, default: Row(state: state, generation: 2, account: "a")].state = state } }
    }
    func state(_ id: String) -> String? { rows.withLock { $0[id]?.state } }
    func close(_ account: String) { _ = closed.withLock { $0.insert(account) } }
    func reopen(_ account: String) { _ = closed.withLock { $0.remove(account) } }
    static func message(_ operation: String) -> String { "m-" + operation }

    /// Marks the journal of `operation` completed with the stored body (as after a send that ended).
    func complete(_ operation: String, conversation: String = "c", deliveryState: String = "submitted", messageNull: Bool = false) {
        journal.withLock { journal in
            guard let body = journal[operation]?.body else { return }
            journal[operation] = Journal(body: body, completed: Self.answer(operation, conversation: conversation, state: deliveryState, messageNull: messageNull))
        }
    }
    /// Finishes a parked twin's continuation the way the core applies it on the actor: rows `admitted`,
    /// the message delivered to every device, the journal completed (or left pending).
    func finishTwin(_ operation: String, completeJournal: Bool = true) {
        guard let twin = parked.withLock({ $0.removeValue(forKey: operation) }) else { return }
        rows.withLock { rows in for id in twin.prepares { rows[id]?.state = "admitted" } }
        deliver(operation, to: devices.withLock { $0 }, byClient: false)
        if completeJournal { complete(operation) }
        parkGates.withLock { $0.removeValue(forKey: operation) }?.signal()
    }
    /// Lets a parked call go on: it completes as an uninterrupted send would.
    func release(_ operation: String) {
        parked.withLock { $0[operation]?.end = "released" }
        parkGates.withLock { $0.removeValue(forKey: operation) }?.signal()
    }
    func isParked(_ operation: String) -> Bool { parked.withLock { $0[operation] != nil } }

    private static func answer(_ operation: String, conversation: String, state: String, messageNull: Bool = false) -> JSONValue {
        .object(["message_id": messageNull ? .null : .string(message(operation)), "client_message_id": .string("cm-" + operation), "conversation_id": .string(conversation),
                 "delivery_state": .string(state), "deliveries": .array([])])
    }
    private func deliver(_ operation: String, to devices: [String], byClient: Bool) {
        deliveries.withLock { list in for device in devices { list.append(Delivery(operation: operation, message: Self.message(operation), device: device, byClientAfterDelete: byClient)) } }
    }
    private static func refusal(_ name: String, effect: CoreFailure.Effect = .none) -> CoreFailure { CoreFailure(code: 1, effect: effect, typedName: name) }
    /// The live-twin refusal as the C ABI reports it: the reason code names it; the other fields deliberately do not.
    static let reconciliation = CoreFailure(code: 1, effect: .none, reasonCode: "OperationReconciliationRequired", typedName: "InvalidArgument", statusName: "InvalidArgument", reason: "unrelated")
    /// Whether a cancel of a `committed` or `granted` row retired its grants; the core only tries, so by default it did not.
    let cancelRetiresGrants = Mutex(false)
    /// Refuse the automatic and manual `attachment.transfer.resume` (for example: the core resumed it already).
    let refuseResume = Mutex(false)

    @Sendable func handle(_ request: CoreRequest) throws -> JSONValue {
        if let account = request.accountID, closed.withLock({ $0.contains(account) }) {
            violations.withLock { $0.append(request.method) }
            accountViolations.withLock { $0[account, default: []].append(request.method) }
        }
        if let hook = hooks.withLock({ $0.removeValue(forKey: request.method) }) { hook() }
        let account = request.accountID ?? "a"
        switch request.method {
        case "attachment.enable", "attachment.revoke", "attachment.import.cancel", "attachment.import.finish": return .object([:])
        case "attachment.import.begin": return .object(["import_id": .string("i-" + (request.body["operation_id"]?.string ?? "")), "generation": .number(1), "state": .string("pending"), "plaintext_length": .number(4)])
        case "attachment.import.status": return .object(["state": .string("ready"), "generation": .number(1), "plaintext_length": .number(4)])
        case "attachment.import.read": return .object(["bytes": .string("AQIDBA"), "offset": request.body["offset"] ?? .number(0), "eof": .bool(true)])
        case "attachment.transfer.pause", "attachment.transfer.resume":
            let prepare = request.body["prepare_id"]?.string ?? ""
            // Refused because the core already resumed it on its own.
            if request.method.hasSuffix("resume"), refuseResume.withLock({ $0 }) { _ = transferPaused.withLock { $0.remove(prepare) }; throw Self.refusal("not_ready") }
            transferPaused.withLock { if request.method.hasSuffix("pause") { $0.insert(prepare) } else { $0.remove(prepare) } }
            return .object([:])
        case "attachment.prepare.begin":
            let id = "p-" + (request.body["operation_id"]?.string ?? "")
            let streamed = chunked.withLock { $0 }
            let row = rows.withLock { rows -> Row in
                if let row = rows[id] { return row }
                let row = Row(state: streamed ? "accepting" : "accepted", generation: 2, account: account); rows[id] = row; return row
            }
            return .object(["prepare_id": .string(id), "generation": .unsigned(row.generation), "state": .string(row.state == "accepting" && !streamed ? "accepted" : row.state)])
        case "attachment.prepare.chunk", "attachment.prepare.finish":
            let id = request.body["prepare_id"]?.string ?? ""
            guard let row = rows.withLock({ $0[id] }) else { throw Self.refusal("not_owner") }
            if row.state == "cleaning" || row.state == "fenced" { throw Self.refusal("cancelled") }
            if request.method.hasSuffix("finish") { rows.withLock { $0[id]?.state = "accepted" } }
            return .object([:])
        case "attachment.prepare.status":
            let id = request.body["prepare_id"]?.string ?? ""
            guard let row = rows.withLock({ $0[id] }) else { throw Self.refusal("not_owner") }
            return .object(["prepare_id": .string(id), "generation": .unsigned(row.generation), "state": .string(row.state)])
        case "attachment.prepare.cancel":
            let id = request.body["prepare_id"]?.string ?? ""
            if let failure = cancelFailures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                if failure.typedName == "stale_generation" { rows.withLock { $0[id]?.generation += 1 } }
                throw failure
            }
            guard let row = rows.withLock({ $0[id] }) else { throw Self.refusal("not_owner") }
            guard case .unsigned(let generation)? = request.body["generation"], generation == row.generation else { throw Self.refusal("stale_generation") }
            // A parked twin that holds the prepare is drained first, with no continuation.
            for (operation, twin) in parked.withLock({ $0 }) where twin.prepares.contains(id) {
                parked.withLock { $0[operation]?.end = "drained" }
                if let gate = parkGates.withLock({ $0.removeValue(forKey: operation) }) { gate.signal() } else { parked.withLock { _ = $0.removeValue(forKey: operation) } }
            }
            let after = ["committed", "granted", "admitted"].contains(row.state) ? "cleaning" : "fenced"
            rows.withLock { $0[id]?.state = after }
            return .object(["prepare_id": .string(id), "generation": .unsigned(row.generation), "state": .string(after)])
        case "attachment.transfer.list":
            let flag = listPaused.withLock { flags -> Bool? in flags.isEmpty ? nil : (flags.count > 1 ? flags.removeFirst() : flags[0]) }
            let paused = transferPaused.withLock { $0 }
            let live = rows.withLock { $0 }.filter { $0.value.account == account && !["cleaning", "fenced", "admitted"].contains($0.value.state) }.keys.sorted()
            return .object(["transfers": .array(live.map { .object(["prepare_id": .string($0), "paused": .bool(flag ?? paused.contains($0)), "total_bytes": .number(2_032), "unique_bytes": .number(500)]) })])
        case "conversation.send.pending":
            return .object(["sends": .array([]), "next_cursor": .null])
        case "conversation.send.status":
            throw Self.refusal("not_found")
        case "conversation.delete":
            if let failure = deleteFailures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw failure }
            let message = request.body["message_id"]?.string ?? ""
            guard deleted.withLock({ $0.insert(message).inserted }) else { throw Self.refusal("target_deleted") }
            return .object(["conversation_id": request.body["conversation_id"] ?? .null, "delivery_state": .string("submitted"), "target_message_id": request.body["message_id"] ?? .null])
        case "conversation.send":
            guard request.body["prepares"] != nil else {
                texts.withLock { $0.append(request.operationID?.rawValue ?? "") }
                return .object(["message_id": .string("m-" + (request.operationID?.rawValue ?? "")), "conversation_id": request.body["conversation_id"] ?? .string("c"), "delivery_state": .string("submitted")])
            }
            started.withLock { $0 += 1 }
            let operation = request.operationID?.rawValue ?? ""
            journal.withLock { if $0[operation] == nil { $0[operation] = Journal(body: request.body, completed: nil) } }
            if let answer = sends.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return try answer() }
            return try modelSend(request, operation: operation)
        default: Issue.record("Unexpected \(request.method)"); return .null
        }
    }

    private func modelSend(_ request: CoreRequest, operation: String) throws -> JSONValue {
        let byClient = deleteConfirmed.withLock { $0 }
        let conversation = request.body["conversation_id"]?.string ?? "c"
        if parked.withLock({ $0[operation] != nil }) { throw Self.reconciliation }
        if let record = journal.withLock({ $0[operation] }) {
            guard record.body == request.body else { throw Self.refusal("EventIdConflict") }
            if let stored = record.completed { return stored }
        }
        guard case .array(let items)? = request.body["prepares"] else { throw Self.refusal("layout_invalid") }
        let ids = items.compactMap { $0["prepare_id"]?.string }
        let states = try ids.map { id in guard let row = rows.withLock({ $0[id] }) else { throw Self.refusal("not_owner") }; return row.state }
        if states.contains("accepting") { throw Self.refusal("stream_closed") }
        if states.contains(where: { $0 == "cleaning" || $0 == "fenced" }) { throw Self.refusal("cancelled") }
        let targets = devices.withLock { $0 }
        if states.allSatisfy({ $0 == "admitted" }) {
            deliver(operation, to: targets, byClient: byClient)
            complete(operation, conversation: conversation)
            return Self.answer(operation, conversation: conversation, state: "submitted")
        }
        // A send the lock drained starts paused and waits, with no time limit, until the client resumes
        // its prepares.
        if startPaused.withLock({ $0.remove(operation) != nil }) {
            transferPaused.withLock { $0.formUnion(ids) }
            _ = pausedStarts.withLock { $0.insert(operation) }
            defer { _ = pausedStarts.withLock { $0.remove(operation) } }
            while transferPaused.withLock({ !$0.isDisjoint(with: ids) }) {
                if abandoned.withLock({ $0 }) { throw Self.refusal("shutdown_draining", effect: .unknown) }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        let step = steps.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        switch step {
        case .park?:
            let gate = DispatchSemaphore(value: 0)
            parked.withLock { $0[operation] = (ids, nil) }; parkGates.withLock { $0[operation] = gate }
            gate.wait()
            let end = parked.withLock { $0.removeValue(forKey: operation)?.end }
            if end == "drained" { throw Self.refusal("cancelled") }
            // Finished by a twin hook: the continuation already ran (completed, or interrupted).
            if end == nil {
                if let stored = journal.withLock({ $0[operation]?.completed }) { return stored }
                throw CoreFailure(code: 30, effect: .unknown, operationID: operation)
            }
        case .suspend?:
            parked.withLock { $0[operation] = (ids, nil) }
            throw CoreFailure(code: 30, effect: .unknown, operationID: operation)
        case .drain?:
            transferPaused.withLock { $0.formUnion(ids) }
            _ = startPaused.withLock { $0.insert(operation) }
            throw Self.refusal("shutdown_draining", effect: .unknown)
        case .interrupt(let count)?:
            rows.withLock { rows in for id in ids { rows[id]?.state = "granted" } }
            deliver(operation, to: Array(targets.prefix(count)), byClient: byClient)
            throw CoreFailure(code: 30, effect: .unknown, operationID: operation)
        case .failAfterDelivery?:
            rows.withLock { rows in for id in ids { rows[id]?.state = "granted" } }
            deliver(operation, to: targets, byClient: byClient)
            throw Self.refusal("seal_failed")
        case .refuse(let code)?:
            throw Self.refusal(code)
        case nil: break
        }
        rows.withLock { rows in for id in ids { rows[id]?.state = "granted" } }
        deliver(operation, to: targets, byClient: byClient)
        rows.withLock { rows in for id in ids { rows[id]?.state = "admitted" } }
        complete(operation, conversation: conversation)
        return Self.answer(operation, conversation: conversation, state: "submitted")
    }
}
