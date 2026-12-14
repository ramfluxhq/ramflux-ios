// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private struct NoCancellation: CancellationHandle { func cancel() {} }
private final class SessionTransport: CoreTransport {
    private let recorded = Mutex<[CoreRequest]>([])
    var calls: [CoreRequest] { recorded.withLock { $0 } }
    func newCancellation() throws -> any CancellationHandle { NoCancellation() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        // A selection reads and sets the active account's app lock: unlocked, lock off. Not recorded above.
        guard request.method.hasPrefix("account.app_lock.") else { throw BridgeError.invalidInput }
        return .object(["ok": .bool(true), "body": .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])])
    }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { throw BridgeError.invalidInput }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        recorded.withLock { $0.append(request) }
        return try seal(.object(["accounts": .array([.object(["id": .string("account"), "display_name": .string("Account"), "locked": .bool(false)])]), "active_account_id": .null]))
    }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        recorded.withLock { $0.append(request.request) }
        return try seal(.object(["active_account_id": .string("account")]))
    }
    func start() throws {}
    func suspend() throws -> JSONValue { .object(["data_root_lock_released": .bool(true)]) }
    func resume() throws {}
    func close() throws {}
    func resetEvents() throws {}
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
}
private func seal(_ body: JSONValue) throws -> SecretBytes {
    let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": .object(["ok": .bool(true), "body": body])]))
    return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
}
@Suite(.timeLimit(.minutes(1))) struct SessionRepositoryTests {
    @Test func realProxyMapsAccountsAndPreservesSelectionContext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = SessionTransport()
        let repository = NativeSessionRepository(client: RamfluxClient(transport: transport), dataRoot: root)
        let stream = await repository.snapshots()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.phase == .stopped)
        guard case .success(let ready) = await repository.activate() else { Issue.record("Activation failed"); return }
        #expect(ready.accounts.map(\.id) == ["account"])
        // The SDK names no active account but one is open: it becomes the presented account.
        #expect(ready.activeAccountID == "account")
        #expect(await iterator.next()?.phase == .ready)
        #expect(transport.calls.first?.method == "account.list")
        #expect(transport.calls.first?.operationID == nil)
        guard case .failure(.locked) = await repository.selectAccount("unknown") else { Issue.record("Unknown account must refuse"); return }
        #expect(transport.calls.count == 1)
        guard case .success(let selected) = await repository.selectAccount("account") else { Issue.record("Selection failed"); return }
        #expect(selected.activeAccountID == "account")
        #expect(transport.calls.last?.accountID == "account")
        #expect(transport.calls.last?.operationID != nil)
        guard case .success = await repository.suspend() else { Issue.record("Suspend failed"); return }
    }
    @Test func malformedAccountFramesFailClosedAndSealedResponseIsSingleUse() throws {
        func row(_ id: String, locked: Bool = false) -> JSONValue { .object(["id": .string(id), "display_name": .string("Name"), "locked": .bool(locked)]) }
        let valid = try seal(.object(["accounts": .array([row("account"), row("held", locked: true)])]))
        #expect(try NativeSessionRepository.decodeAccounts(valid).accounts.map(\.isLocked) == [false, true])
        #expect(throws: BridgeError.secretConsumed) { try NativeSessionRepository.decodeAccounts(valid) }
        // A locked row keeps a display name when one arrives (core sends it when the request header names that account).
        let named = try seal(.object(["accounts": .array([.object(["id": .string("held"), "display_name": .string("Lena"), "locked": .bool(true)])])]))
        let heldRow = try NativeSessionRepository.decodeAccounts(named).accounts.first
        #expect(heldRow?.isLocked == true); #expect(heldRow?.displayName == "Lena")
        for body: JSONValue in [
            .object([:]), .object(["accounts": .array([row("a"), row("a")])]), .object(["accounts": .array([.string("a")])]),
            .object(["accounts": .array([row("a")]), "active_account_id": .string("other")]),
        ] {
            let invalid = try seal(body)
            #expect(throws: AppFailure.invalidData) { try NativeSessionRepository.decodeAccounts(invalid) }
        }
    }
    /// Core leaves the name on a locked row only for an `account.list` whose header names that account. The fixture answers
    /// that way: a header-carrying list names the header's locked row only, a plain list names no locked row.
    @Test func lockedRowWithoutANameIsAskedOnceWithItsOwnHeader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        // "idle" is an open account that has no name: only locked rows may be asked for one.
        let names = ["open": "Ola", "idle": "", "held": "Lena", "bare": ""]
        let transport = ProxyTransport { request in
            if request.method.hasPrefix("account.app_lock.") {
                return .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])
            }
            guard request.method == "account.list" else { throw BridgeError.invalidInput }
            // The extra read for "fails" is refused; the list itself is not.
            if request.accountID == "fails" { throw BridgeError.invalidInput }
            let rows: [JSONValue] = ["open", "idle", "held", "bare", "fails"].map { id in
                let locked = id != "open" && id != "idle"
                let named = !locked || id == request.accountID
                var row: [String: JSONValue] = ["id": .string(id), "locked": .bool(locked)]
                if named, let name = names[id], !name.isEmpty { row["display_name"] = .string(name) }
                if locked { row["engaged"] = .bool(true) } else { row["avatar"] = .string("blob"); row["node"] = .string("node") }
                return .object(row)
            }
            return .object(["accounts": .array(rows), "active_account_id": .string("open")])
        }
        let repository = NativeSessionRepository(client: RamfluxClient(transport: transport), dataRoot: root)
        func headerLists() -> [String?] { transport.calls.withLock { $0.filter { $0.method == "account.list" }.map(\.accountID) } }

        guard case .success(let first) = await repository.activate() else { Issue.record("Activation failed"); return }
        // The failing extra read leaves the list intact and its row unnamed.
        #expect(first.accounts.map(\.id) == ["open", "idle", "held", "bare", "fails"])
        #expect(first.accounts.map(\.displayName) == ["Ola", "", "Lena", "", ""])
        #expect(first.accounts.map(\.isLocked) == [false, false, true, true, true])
        #expect(first.activeAccountID == "open")
        // One plain list, then one extra read per nameless locked row; the open account is never asked this way.
        #expect(headerLists() == [nil, "held", "bare", "fails"])

        guard case .success(let second) = await repository.activate() else { Issue.record("Second activation failed"); return }
        #expect(second.accounts.map(\.displayName) == ["Ola", "", "Lena", "", ""])
        // The name of "held" is known now: it is not asked again; the still nameless rows are asked once in this read.
        #expect(headerLists() == [nil, "held", "bare", "fails", nil, "bare", "fails"])
        #expect(!headerLists().contains("open")); #expect(!headerLists().contains("idle"))
    }
    @Test func lockedNameDecoderTakesOnlyTheNamedRowsName() throws {
        let rows: JSONValue = .object(["accounts": .array([
            .object(["id": .string("other"), "display_name": .string("Other"), "locked": .bool(false)]),
            .object(["id": .string("held"), "display_name": .string("Lena"), "locked": .bool(true), "engaged": .bool(true)]),
        ])])
        #expect(NativeSessionRepository.decodeLockedName(try seal(rows), account: "held") == "Lena")
        #expect(NativeSessionRepository.decodeLockedName(try seal(rows), account: "missing") == nil)
        let unnamed: JSONValue = .object(["accounts": .array([.object(["id": .string("held"), "display_name": .string(""), "locked": .bool(true)])])])
        #expect(NativeSessionRepository.decodeLockedName(try seal(unnamed), account: "held") == nil)
        let refused = try JSONEncoder().encode(JSONValue.object(["code": .number(4), "response": .object(["ok": .bool(false)])]))
        #expect(NativeSessionRepository.decodeLockedName(try refused.withUnsafeBytes { try SecretBytes(copying: $0) }, account: "held") == nil)
    }
    @Test func suspendSkipsBackgroundBlackoutWhenLiveCallIsActive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        final class LiveCallQueue: EventQueue {
            let initialSnapshot: JSONValue = .object([:])
            let finished = Mutex(false)
            private let gate = DispatchSemaphore(value: 0)
            func poll() throws -> [JSONValue] {
                _ = gate.wait(timeout: .now() + 5)
                throw BridgeError.closed
            }
            func cancel() { gate.signal() }
            func finish() throws { finished.withLock { $0 = true } }
        }

        let suspendCount = Mutex(0)
        let queue = LiveCallQueue()
        let transport = ProxyTransport(
            onSubscribe: { _ in queue },
            onSuspend: { suspendCount.withLock { $0 += 1 }; return .object(["data_root_lock_released": .bool(true)]) }
        ) { request in
            if request.method.hasPrefix("account.app_lock.") {
                return .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])
            }
            if request.method == "account.list" {
                return .object([
                    "accounts": .array([
                        .object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)]),
                        .object(["id": .string("b"), "display_name": .string("Bob"), "locked": .bool(false)]),
                    ]),
                    "active_account_id": .string("a"),
                ])
            }
            throw BridgeError.invalidInput
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let liveCall = Mutex(true)
        let repository = NativeSessionRepository(
            client: client,
            dataRoot: root,
            updates: updates,
            hasActiveCall: { liveCall.withLock { $0 } }
        )
        guard case .success = await repository.activate() else { Issue.record("Activation failed"); return }
        let obs = await updates.observe(account: "a")

        // While a live call is active, suspend() must NOT close the event stream or suspend the SDK.
        guard case .success = await repository.suspend() else { Issue.record("Suspend failed"); return }
        #expect(suspendCount.withLock { $0 } == 0)
        #expect(queue.finished.withLock { $0 } == false)

        // Once the call ends, suspend() suspends normally.
        liveCall.withLock { $0 = false }
        guard case .success = await repository.suspend() else { Issue.record("Suspend after call failed"); return }
        #expect(suspendCount.withLock { $0 } == 1)
        #expect(queue.finished.withLock { $0 } == true)
        await obs.stop()
    }
    @Test func sourceFactoryReturnsTypedUnavailableWithoutAccounts() async {
        #if !RF_NATIVE_SDK
        let result = await AppDataFactory.sessionRepository().activate()
        guard case .success(let snapshot) = result else { Issue.record("Expected unavailable snapshot"); return }
        #expect(snapshot.phase == .unavailable(.nativeCoreMissing))
        #expect(snapshot.accounts.isEmpty)
        #endif
    }
}
