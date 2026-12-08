// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

/// Multi-account lock presentation: every cell of its state table, and the presented account kept
/// through the activations of a running app and dropped by a relaunch.
@Suite(.timeLimit(.minutes(1))) struct AccountPresentationTests {
    /// One account's facts: its session (`account.list` `locked`) and what its app lock reads.
    enum Class {
        case open, openLockOn, engaged, closed, closedLockOn, closedUnreadable
        var isLocked: Bool { [.closed, .closedLockOn, .closedUnreadable].contains(self) }
        var lock: AccountPresentation.LockRead {
            switch self {
            case .open, .closed: .off
            case .openLockOn: .on(engaged: false)
            case .engaged, .closedLockOn: .on(engaged: true)
            case .closedUnreadable: .unreadable
            }
        }
    }

    @Test func theLockRuleHoldsInEveryCellOfItsTable() {
        // (A, B, presented, active, expected). Every lock is known to the rule here, also of accounts the repository never reads:
        // a closed account that is not presented never covers, whatever its lock says.
        typealias Cell = (Class, Class?, String?, String?, AccountPresentation)
        let cells: [Cell] = [
            // Open accounts; nothing closed covers.
            (.open, .open, "a", nil, .open("a")),
            (.open, .open, "b", nil, .open("b")),
            (.open, .open, nil, nil, .open("a")),
            (.openLockOn, .open, "a", nil, .open("a")),
            // A closed account with its app lock on never covers the open one when it is not presented
            // (a cold start, or the held account after a relaunch).
            (.closedLockOn, .openLockOn, "b", nil, .open("b")),
            (.closedLockOn, .openLockOn, nil, nil, .open("b")),
            (.open, .closed, "a", nil, .open("a")),
            (.open, .closedLockOn, "a", nil, .open("a")),
            (.open, .closedLockOn, nil, nil, .open("a")),
            (.open, .engaged, "a", nil, .open("a")),
            // A presented account that is merely closed (app lock off) gives way to the open one.
            (.open, .closed, "b", nil, .open("a")),
            // The presented account is held, whatever the other account is. Without the core's reason a closed P
            // with its app lock on is held (the rule's fallback clause); an unreadable lock fails closed.
            (.open, .engaged, "b", nil, .cover("b")),
            (.open, .closedLockOn, "b", nil, .cover("b")),
            (.open, .closedUnreadable, "b", nil, .cover("b")),
            (.engaged, .closed, "a", nil, .cover("a")),
            (.engaged, .closedLockOn, "a", nil, .cover("a")),
            (.engaged, .engaged, "b", nil, .cover("b")),
            (.closedLockOn, .closedLockOn, "a", nil, .cover("a")),
            // P never moves because P became held, also when the SDK names another open account active.
            (.closedLockOn, .open, "a", "b", .cover("a")),
            // The account the SDK names active moved by the user's own act (switch, unlock of a picked account, add).
            (.open, .open, "a", "b", .open("b")),
            // Nothing open: the picker or the single lock page.
            (.closed, .closed, "a", nil, .closed(2)),
            (.closed, nil, "a", nil, .closed(1)),
            (.closed, .closed, nil, nil, .closed(2)),
            (.closedLockOn, .closedLockOn, nil, nil, .closed(2)),
            (.engaged, .engaged, nil, nil, .closed(2)),
            (.closedLockOn, nil, nil, nil, .closed(1)),
            // A removed P (no longer listed) leaves no P.
            (.open, nil, "gone", nil, .open("a")),
            (.closedLockOn, nil, "gone", nil, .closed(1)),
        ]
        for (a, b, presented, active, expected) in cells {
            var accounts = [AccountRecord(id: "a", displayName: "", isLocked: a.isLocked)]
            var locks: [String: AccountPresentation.LockRead] = ["a": a.lock]
            if let b { accounts.append(AccountRecord(id: "b", displayName: "", isLocked: b.isLocked)); locks["b"] = b.lock }
            let got = AccountPresentation.decide(accounts: accounts, active: active, presented: presented, locks: locks)
            #expect(got == expected, "A \(a), B \(String(describing: b)), presented \(presented ?? "none"), active \(active ?? "none")")
        }
        // Nothing listed.
        #expect(AccountPresentation.decide(accounts: [], active: nil, presented: "a", locks: [:]) == AccountPresentation.none)
        // What one app-lock read means to the rule; an unavailable lock fails closed.
        #expect(AccountPresentation.LockRead(AppLockRecord(enabled: false, timeoutMilliseconds: 0, state: .unlocked, remainingMilliseconds: nil)) == .off)
        #expect(AccountPresentation.LockRead(AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .unlocked, remainingMilliseconds: nil)) == .on(engaged: false))
        #expect(AccountPresentation.LockRead(AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .locked, remainingMilliseconds: nil)) == .on(engaged: true))
        #expect(AccountPresentation.LockRead(AppLockRecord(enabled: false, timeoutMilliseconds: 0, state: .unavailable, remainingMilliseconds: nil)) == .unreadable)
    }

    /// The repository keeps P through the activations of one process, and a relaunch (a new repository) starts without one.
    @Test func thePresentedAccountMovesOnlyAsTheRuleSays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = ScriptedCore()
        // A (app lock on) and B (app lock off) are open; the SDK names A active.
        core.set(["a": .openLockOn, "b": .open], active: "a")
        let running = NativeSessionRepository(client: RamfluxClient(transport: core), dataRoot: root)
        var snapshot = try #require(await running.activate().value)
        #expect(snapshot.activeAccountID == "a" && !snapshot.appLocked)
        // 17a: A's app lock engages in the background and the core closes A; B is still open. The cover binds to A.
        core.set(["a": .closedLockOn, "b": .open], active: nil)
        snapshot = try #require(await running.activate().value)
        #expect(snapshot.activeAccountID == "a" && snapshot.appLocked)
        // A merely closed P (app lock off) gives way to the open account.
        core.set(["a": .closed, "b": .open], active: nil)
        snapshot = try #require(await running.activate().value)
        #expect(snapshot.activeAccountID == "b" && !snapshot.appLocked)
        // 17b: a relaunch has no P. A is closed with its app lock on, B open: B is shown, A stays a Locked row, and A's lock is
        // never read (only P's lock and the shown account's are).
        core.set(["a": .closedLockOn, "b": .open], active: nil)
        let relaunched = NativeSessionRepository(client: RamfluxClient(transport: core), dataRoot: root)
        core.clearReads()
        snapshot = try #require(await relaunched.activate().value)
        #expect(snapshot.activeAccountID == "b" && !snapshot.appLocked)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == true)
        #expect(!core.lockReads.contains("a"))
        // 17c: B (now P, app lock off) is signed out, so nothing is open: no P and no cover; the shell shows the picker (two
        // listed) or the single lock page.
        core.set(["a": .closedLockOn, "b": .closed], active: nil)
        snapshot = try #require(await relaunched.activate().value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.accounts.count == 2)
        core.set(["a": .closedLockOn], active: nil)
        snapshot = try #require(await relaunched.activate().value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.accounts.count == 1)
    }

    /// Leaving the cover for the account list: the held account becomes a locked row, nothing is presented and nothing is sent
    /// to the core but reads; later activations of the same process never show or cover it again while its lock is engaged.
    @Test func leavingTheCoverListsTheHeldAccountAsLockedAndPresentsNone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = ScriptedCore()
        core.set(["a": .openLockOn, "b": .open], active: "a")
        let repository = NativeSessionRepository(client: RamfluxClient(transport: core), dataRoot: root)
        var snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && !snapshot.appLocked)
        // Not covered: there is no cover to leave.
        #expect(await repository.leaveAppLock(account: "a") == .failure(.locked))
        // A's app lock engages while its session stays open in the core: the cover binds to A.
        core.set(["a": .engaged, "b": .open], active: "a")
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && snapshot.appLocked)
        // Only the covered account's cover can be left.
        #expect(await repository.leaveAppLock(account: "b") == .failure(.locked))
        core.clearMethods()
        snapshot = try #require(await repository.leaveAppLock(account: "a").value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.phase == .ready)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == true)
        #expect(snapshot.accounts.first { $0.id == "b" }?.isLocked == false)
        // Leaving sends nothing to the core: no unlock, switch, lock or lifecycle call.
        #expect(core.methods.isEmpty)
        // A return from the background: A is still engaged, so it stays a locked row and B (open) is shown, as after a relaunch.
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "b" && !snapshot.appLocked)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == true)
        // The lock was only read: no lifecycle went to A.
        #expect(!core.methods.contains { $0.account == "a" && $0.method != "account.app_lock.state" })
        // A is unlocked from its own lock page: it is no longer kept out of view.
        core.set(["a": .openLockOn, "b": .open], active: "a")
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && !snapshot.appLocked)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == false)
        // The shape the core lists for an engaged app lock: A's row reads locked while A is still named active. The cover
        // binds to A again, and leaving it gives the same list with nothing sent.
        core.set(["a": .closedLockOn, "b": .open], active: "a")
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && snapshot.appLocked)
        core.clearMethods()
        snapshot = try #require(await repository.leaveAppLock(account: "a").value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.phase == .ready)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == true)
        #expect(snapshot.accounts.first { $0.id == "b" }?.isLocked == false)
        #expect(core.methods.isEmpty)
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "b" && !snapshot.appLocked)
        #expect(snapshot.accounts.first { $0.id == "a" }?.isLocked == true)
    }

    /// A terminal close of A's subscription keeps it closed through activations that find A locked; the activation that finds A
    /// open again (the unlock) opens a fresh subscription. Configuring the lock while open never reopens anything.
    @Test func terminalCloseResubscribesOnlyAfterTheUnlock() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = ScriptedCore()
        core.set(["a": .openLockOn, "b": .open], active: "a")
        let client = RamfluxClient(transport: core)
        let hub = NativeUpdateSource(client: client)
        let repository = NativeSessionRepository(client: client, dataRoot: root, updates: hub)
        var closes = await repository.subscriptionTerminations().makeAsyncIterator()
        _ = try #require(await repository.activate().value)
        let observation = await hub.observe(account: "a")
        var updates = observation.stream.makeAsyncIterator()
        #expect(await updates.next() == .invalidated)
        #expect(core.subscriptions == 1)
        // A configure while open is only a flag change: no close, no reopen.
        await repository.appLockConfigured(enabled: true)
        #expect(core.subscriptions == 1)
        core.set(["a": .engaged, "b": .open], active: "a")
        core.pushTerminal(account: "a", locked: "a")
        #expect(await closes.next() == "a")
        // The shell reads the session again: A is covered and its subscription stays closed.
        var snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && snapshot.appLocked)
        #expect(core.subscriptions == 1)
        // The unlock: the next activation finds A open and the subscription opens afresh.
        core.set(["a": .openLockOn, "b": .open], active: "a")
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == "a" && !snapshot.appLocked)
        #expect(core.subscriptions == 2)
        #expect(await !hub.isTerminated)
        #expect(await updates.next() == .invalidated)
        await observation.stop()
    }

    /// With only the held account open in the core, leaving its cover lands on the picker (two listed) and stays there.
    @Test func leavingTheCoverWithNoOtherOpenAccountShowsTheAccountList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = ScriptedCore()
        core.set(["a": .openLockOn, "b": .closedLockOn], active: "a")
        let repository = NativeSessionRepository(client: RamfluxClient(transport: core), dataRoot: root)
        _ = try #require(await repository.activate().value)
        core.set(["a": .engaged, "b": .closedLockOn], active: "a")
        #expect(try #require(await repository.activate().value).appLocked)
        var snapshot = try #require(await repository.leaveAppLock(account: "a").value)
        #expect(snapshot.activeAccountID == nil && snapshot.accounts.allSatisfy(\.isLocked))
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.accounts.allSatisfy(\.isLocked))
        // The core closes A meanwhile: still the list, A a locked row.
        core.set(["a": .closedLockOn, "b": .closedLockOn], active: nil)
        snapshot = try #require(await repository.activate().value)
        #expect(snapshot.activeAccountID == nil && !snapshot.appLocked && snapshot.accounts.allSatisfy(\.isLocked))
    }
}

private extension RepositoryResult {
    var value: Value? { if case .success(let value) = self { value } else { nil } }
}

private struct NoCancellation: CancellationHandle { func cancel() {} }
/// A core that answers `account.list` and the app-lock calls from a scripted state, and records which accounts' locks were read.
private final class ScriptedCore: CoreTransport {
    private struct State { var accounts: [(String, AccountPresentationTests.Class)] = []; var active: String?; var reads: [String] = []; var methods: [(method: String, account: String?)] = []; var queues: [PushQueue] = [] }
    private let state = Mutex(State())
    /// Native subscriptions opened so far.
    var subscriptions: Int { state.withLock { $0.queues.count } }
    /// The core closes the newest subscription with its terminal notice.
    func pushTerminal(account: String, locked: String?) {
        var body: [String: JSONValue] = ["reason": .string("app_locked"), "terminal": .bool(true), "resubscribe": .bool(true), "last_delivered_seq": .null]
        if let locked { body["locked_account_id"] = .string(locked) }
        state.withLock { $0.queues.last }?.push(.object(["kind": .string("event"), "method": .string("stream.lagged"), "ok": .bool(false),
                                                          "account_id": .string(account), "body": .object(body)]))
    }
    var lockReads: [String] { state.withLock { $0.reads } }
    /// Every call other than `account.list`, by method and request account.
    var methods: [(method: String, account: String?)] { state.withLock { $0.methods } }
    func clearMethods() { state.withLock { $0.methods = [] } }
    func set(_ accounts: KeyValuePairs<String, AccountPresentationTests.Class>, active: String?) {
        state.withLock { $0.accounts = accounts.map { ($0.key, $0.value) }; $0.active = active }
    }
    func clearReads() { state.withLock { $0.reads = [] } }
    func newCancellation() throws -> any CancellationHandle { NoCancellation() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        state.withLock { $0.methods.append((request.method, request.accountID)) }
        guard request.method.hasPrefix("account.app_lock."), let account = request.accountID else { throw BridgeError.invalidInput }
        let kind = state.withLock { value in value.reads.append(account); return value.accounts.first { $0.0 == account }?.1 }
        guard let kind else { throw BridgeError.invalidInput }
        let enabled: Bool, locked: Bool
        switch kind {
        case .open, .closed: enabled = false; locked = false
        case .openLockOn: enabled = true; locked = false
        case .engaged, .closedLockOn: enabled = true; locked = true
        case .closedUnreadable: throw BridgeError.invalidInput
        }
        return .object(["ok": .bool(true), "body": .object(["enabled": .bool(enabled), "timeout_ms": .number(0), "state": .string(locked ? "locked" : "unlocked")])])
    }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        state.withLock { $0.methods.append((request.request.method, request.request.accountID)) }; throw BridgeError.invalidInput
    }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        guard request.method == "account.list" else { state.withLock { $0.methods.append((request.method, request.accountID)) }; throw BridgeError.invalidInput }
        let (accounts, active) = state.withLock { ($0.accounts, $0.active) }
        let rows: [JSONValue] = accounts.map { .object(["id": .string($0.0), "display_name": .string($0.1.isLocked ? "" : $0.0.uppercased()), "locked": .bool($0.1.isLocked)]) }
        let body = JSONValue.object(["accounts": .array(rows), "active_account_id": active.map(JSONValue.string) ?? .null])
        let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": .object(["ok": .bool(true), "body": body])]))
        return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
    }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        state.withLock { $0.methods.append((request.request.method, request.request.accountID)) }; throw BridgeError.invalidInput
    }
    func start() throws {}
    func suspend() throws -> JSONValue { .object(["data_root_lock_released": .bool(true)]) }
    func resume() throws {}
    func close() throws {}
    func resetEvents() throws {}
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue {
        let queue = PushQueue(); state.withLock { $0.queues.append(queue) }; return queue
    }
}
/// A native subscription the test feeds one frame at a time.
private final class PushQueue: EventQueue {
    let initialSnapshot: JSONValue = .object([:])
    private let pending = Mutex<[JSONValue]>([])
    private let closed = Mutex(false)
    func push(_ frame: JSONValue) { pending.withLock { $0.append(frame) } }
    func poll() throws -> [JSONValue] {
        if closed.withLock({ $0 }) { throw BridgeError.closed }
        if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return [next] }
        usleep(5_000); return []
    }
    func cancel() { closed.withLock { $0 = true } }
}
