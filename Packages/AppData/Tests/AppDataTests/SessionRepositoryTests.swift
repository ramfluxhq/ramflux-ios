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

    @Test func foregroundResumeResyncsNetworkBeforeResumeAndReconnectsFrozenRunningSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let reachability = NetworkReachability(startMonitor: false)
        // Simulate NWPathMonitor reporting Wi-Fi before NativeCore.start() runs.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )

        final class RecordingTransport: CoreTransport {
            private struct NoCancel: CancellationHandle { func cancel() {} }
            let timeline = Mutex<[String]>([])
            func newCancellation() throws -> any CancellationHandle { NoCancel() }
            func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
                if request.method.hasPrefix("account.app_lock.") {
                    return .object(["ok": .bool(true), "body": .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])])
                }
                return .object(["ok": .bool(true), "body": .object([:])])
            }
            func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object(["ok": .bool(true), "body": .object([:])]) }
            func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
                try seal(.object(["accounts": .array([.object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)])]), "active_account_id": .string("a")]))
            }
            func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
            func start() throws { timeline.withLock { $0.append("start") } }
            func suspend() throws -> JSONValue { timeline.withLock { $0.append("suspend") }; return .object(["data_root_lock_released": .bool(true)]) }
            func resume() throws { timeline.withLock { $0.append("resume") } }
            func close() throws {}
            func resetEvents() throws {}
            func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
            func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) {
                timeline.withLock { $0.append("net:\(kind.rawValue):\(label ?? "nil")") }
            }
        }

        let transport = RecordingTransport()
        let client = RamfluxClient(transport: transport)
        let liveCall = Mutex(false)
        let repository = NativeSessionRepository(
            client: client,
            dataRoot: root,
            hasActiveCall: { liveCall.withLock { $0 } },
            networkSnapshot: { preferChanged, requireObserved in
                reachability.coreNetworkSnapshot(preferChanged: preferChanged, requireObserved: requireObserved)
            }
        )

        // 1. Cold start replays observed Wi-Fi path immediately after start().
        guard case .success = await repository.activate() else { Issue.record("Cold start failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["start", "net:0:wifi"])

        // 1b. Immediate second activate() on cold start (`.appeared` + `.sceneActive`) with NO
        // intervening background transition must NOT emit `.changed`.
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Cold-start second activate failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)

        // 2. Background suspend, then offline -> online transition while asleep.
        guard case .success = await repository.suspend() else { Issue.record("Suspend failed"); return }
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            interfaceSignature: "|label=|exp=false|con=true",
            interfaceLabel: nil
        )
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            interfaceSignature: "cellular:pdp_ip0|label=cellular|exp=true|con=false",
            interfaceLabel: "cellular"
        )
        transport.timeline.withLock { $0.removeAll() }

        // Warm resume MUST notify Core of `.available("cellular")` BEFORE `resume()` and must NOT
        // emit `.changed` after.
        guard case .success = await repository.activate() else { Issue.record("Warm resume failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["net:0:cellular", "resume"])

        // 3. Transient `.inactive -> .active` (`.running` with no intervening background transition)
        // must NOT emit `.changed`.
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Transient inactive->active failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)

        // 4. Intervening OS-interrupted background transition (`noteBackgroundTransition()` while
        // Core stays `.running`) MUST emit `.changed("cellular")` on return when no live call owns
        // the transport, and a subsequent foreground activate without another background stays silent.
        repository.noteBackgroundTransition()
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Frozen running resume failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["net:1:cellular"])

        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Follow-up activate failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)

        // 5. While a live call owns the transport, returning to foreground after background while
        // `.running` must NOT fire a disruptive `.changed` notification.
        liveCall.withLock { $0 = true }
        guard case .success = await repository.suspend() else { Issue.record("Live-call suspend failed"); return }
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Live-call resume failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)
    }

    @Test func backgroundLeavingCoreRunningTriggersChangedOnReturnOnlyWhenNotInLiveCall() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let reachability = NetworkReachability(startMonitor: false)
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )

        final class BusySuspendTransport: CoreTransport {
            private struct NoCancel: CancellationHandle { func cancel() {} }
            let timeline = Mutex<[String]>([])
            let rejectSuspendAsBusy = Mutex(false)
            func newCancellation() throws -> any CancellationHandle { NoCancel() }
            func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
                if request.method.hasPrefix("account.app_lock.") {
                    return .object(["ok": .bool(true), "body": .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])])
                }
                return .object(["ok": .bool(true), "body": .object([:])])
            }
            func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object(["ok": .bool(true), "body": .object([:])]) }
            func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
                try seal(.object(["accounts": .array([.object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)])]), "active_account_id": .string("a")]))
            }
            func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
            func start() throws { timeline.withLock { $0.append("start") } }
            func suspend() throws -> JSONValue {
                if rejectSuspendAsBusy.withLock({ $0 }) {
                    timeline.withLock { $0.append("suspend:busy") }
                    throw CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none)
                }
                timeline.withLock { $0.append("suspend:ok") }
                return .object(["data_root_lock_released": .bool(true)])
            }
            func resume() throws { timeline.withLock { $0.append("resume") } }
            func close() throws {}
            func resetEvents() throws {}
            func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
            func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) {
                timeline.withLock { $0.append("net:\(kind.rawValue):\(label ?? "nil")") }
            }
        }

        let transport = BusySuspendTransport()
        let liveCall = Mutex(false)
        let repository = NativeSessionRepository(
            client: RamfluxClient(transport: transport),
            dataRoot: root,
            hasActiveCall: { liveCall.withLock { $0 } },
            networkSnapshot: { preferChanged, requireObserved in
                reachability.coreNetworkSnapshot(preferChanged: preferChanged, requireObserved: requireObserved)
            },
            lifecyclePause: { _ in }
        )

        // Cold start -> `.running`.
        guard case .success = await repository.activate() else { Issue.record("Cold start failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["start", "net:0:wifi"])

        // Case A: `suspend()` exhausts `AccountBusy` retries, leaving Core `.running`.
        // Subsequent foreground `activate()` MUST emit `.changed("wifi")`.
        transport.rejectSuspendAsBusy.withLock { $0 = true }
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.suspend() else { Issue.record("AccountBusy suspend failed"); return }
        #expect(transport.timeline.withLock { $0 }.allSatisfy { $0 == "suspend:busy" })
        #expect(transport.timeline.withLock { $0.count } == PhoneLifecycle.busySuspendRetries.count + 1)

        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Return after busy suspend failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["net:1:wifi"])

        // Immediate transient `.inactive -> .active` after recovery must NOT re-emit `.changed`.
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Post-recovery activate failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)

        // Case B: `suspend()` skipped because a live call was active at background entry, then the
        // call ends before returning to foreground -> subsequent `activate()` MUST emit `.changed("wifi")`.
        transport.rejectSuspendAsBusy.withLock { $0 = false }
        liveCall.withLock { $0 = true }
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.suspend() else { Issue.record("Skipped call suspend failed"); return }
        #expect(transport.timeline.withLock { $0 }.isEmpty)

        liveCall.withLock { $0 = false }
        guard case .success = await repository.activate() else { Issue.record("Return after ended call failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["net:1:wifi"])

        // Case C: Normal `.suspended -> activate()` emits `.available` BEFORE `resume()` and never `.changed`.
        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.suspend() else { Issue.record("Normal suspend failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["suspend:ok"])

        transport.timeline.withLock { $0.removeAll() }
        guard case .success = await repository.activate() else { Issue.record("Normal resume failed"); return }
        #expect(transport.timeline.withLock { $0 } == ["net:0:wifi", "resume"])
    }

    @Test func concurrentSuspendAndForegroundActivateNeverLeavesCoreSuspendedOrSubscriptionPaused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        final class LiveQueue: EventQueue {
            let initialSnapshot: JSONValue = .object([:])
            private let pending = Mutex<[[JSONValue]]>([])
            private let closed = Mutex(false)
            private let signal = DispatchSemaphore(value: 0)
            func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
            func poll() throws -> [JSONValue] {
                while true {
                    if closed.withLock({ $0 }) { throw BridgeError.closed }
                    if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
                    _ = signal.wait(timeout: .now() + 0.02)
                }
            }
            func cancel() { closed.withLock { $0 = true }; signal.signal() }
            func finish() throws {}
        }

        let suspendCalls = Mutex(0)
        let queues = Mutex<[LiveQueue]>([])
        let transport = ProxyTransport(
            onSubscribe: { _ in
                let q = LiveQueue()
                queues.withLock { $0.append(q) }
                return q
            },
            onSuspend: {
                suspendCalls.withLock { $0 += 1 }
                return .object(["data_root_lock_released": .bool(true)])
            }
        ) { request in
            if request.method.hasPrefix("account.app_lock.") {
                return .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])
            }
            if request.method == "account.list" {
                return .object([
                    "accounts": .array([.object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)])]),
                    "active_account_id": .string("a"),
                ])
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)

        // Pause `suspend()` on its second `hasActiveCall()` check (right before suspending updates
        // and calling `lifecycle.background()`), then run foreground `activate()` concurrently.
        let checkCount = Mutex(0)
        let secondCheckEntered = AsyncStream<Void>.makeStream()
        let releaseSecondCheck = AsyncStream<Void>.makeStream()
        let repository = NativeSessionRepository(
            client: client,
            dataRoot: root,
            updates: updates,
            hasActiveCall: {
                let n = checkCount.withLock { count -> Int in count += 1; return count }
                if n == 2 {
                    secondCheckEntered.continuation.yield(())
                    var iter = releaseSecondCheck.stream.makeAsyncIterator()
                    _ = await iter.next()
                }
                return false
            }
        )

        guard case .success = await repository.activate() else { Issue.record("Initial activate failed"); return }
        let obs = await updates.observe(account: "a")
        var obsIter = obs.stream.makeAsyncIterator()
        #expect(await obsIter.next() == .invalidated)

        let suspendTask = Task { await repository.suspend() }
        var enteredIter = secondCheckEntered.stream.makeAsyncIterator()
        _ = await enteredIter.next()

        // User taps offline notification -> foreground activate supersedes in-flight suspend.
        let activateResult = await repository.activate()
        guard case .success = activateResult else { Issue.record("Concurrent activate failed"); return }

        // Now let the stale suspend resume past `hasLiveCall()`: it MUST bail out without
        // pausing updates or suspending Core.
        releaseSecondCheck.continuation.yield(())
        let suspendResult = await suspendTask.value
        guard case .failure(.busy) = suspendResult else { Issue.record("Expected stale suspend to return .busy"); return }
        #expect(suspendCalls.withLock { $0 } == 0)

        // Event stream must still be live and deliver incoming frames.
        queues.withLock { $0.last }?.push([.object(["kind": .string("event"), "method": .string("conversation.changed"), "body": .object(["conversation_id": .string("dm:1")])])])
        #expect(await obsIter.next() == .invalidated)
        await obs.stop()
    }

    @Test func sendingImmediatelyAfterNotificationResumeCompletesCleanlyInsteadOfStickingInSending() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        final class WakeEventQueue: EventQueue {
            let initialSnapshot: JSONValue = .object([:])
            private let pending = Mutex<[[JSONValue]]>([])
            private let closed = Mutex(false)
            private let signal = DispatchSemaphore(value: 0)
            func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
            func poll() throws -> [JSONValue] {
                while true {
                    if closed.withLock({ $0 }) { throw BridgeError.closed }
                    if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
                    _ = signal.wait(timeout: .now() + 0.02)
                }
            }
            func cancel() { closed.withLock { $0 = true }; signal.signal() }
            func finish() throws {}
        }

        let queues = Mutex<[WakeEventQueue]>([])
        let reachability = NetworkReachability(startMonitor: false)
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )
        let transport = ProxyTransport(
            onSubscribe: { _ in
                let q = WakeEventQueue()
                queues.withLock { $0.append(q) }
                return q
            }
        ) { request in
            switch request.method {
            case let m where m.hasPrefix("account.app_lock."):
                return .object(["enabled": .bool(false), "timeout_ms": .number(0), "state": .string("unlocked")])
            case "account.list":
                return .object([
                    "accounts": .array([.object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)])]),
                    "active_account_id": .string("a"),
                ])
            case "conversation.send":
                return .object([
                    "conversation_id": .string("dm:peer"),
                    "delivery_state": .string("pending"),
                    "client_message_id": .string("cm-wake-1"),
                    "message_id": .null,
                    "reason": .string("submitting"),
                    "deliveries": .array([]),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let session = NativeSessionRepository(
            client: client,
            dataRoot: root,
            updates: updates,
            networkSnapshot: { preferChanged, requireObserved in
                reachability.coreNetworkSnapshot(preferChanged: preferChanged, requireObserved: requireObserved)
            }
        )
        let chat = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })

        // 1. Initial launch + open chat.
        guard case .success = await session.activate() else { Issue.record("Initial activate failed"); return }
        _ = await chat.openForUnlock(account: "a")
        let obs = await chat.observe(account: "a", conversation: "dm:peer")
        var obsIter = obs.stream.makeAsyncIterator()
        #expect(await obsIter.next() == .invalidated)
        var progress = await chat.sendProgress(account: "a", conversation: "dm:peer").makeAsyncIterator()

        // 2. App backgrounds (suspends Core + pauses subscription), network drops while locked.
        guard case .success = await session.suspend() else { Issue.record("Suspend failed"); return }
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            interfaceSignature: "|label=|exp=false|con=true",
            interfaceLabel: nil
        )
        session.notifyNetworkChanged(kind: .lost, label: nil)

        // 3. Phone wakes on Wi-Fi and user taps offline notification -> foreground activate resumes
        // Core with `.available("wifi")` and reopens the event subscription.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )
        guard case .success = await session.activate() else { Issue.record("Resume activate failed"); return }
        #expect(await obsIter.next() == .invalidated)
        #expect(queues.withLock { $0.count } == 2)
        #expect(transport.networkChanges.withLock { $0.last }?.0 == .available)
        #expect(transport.networkChanges.withLock { $0.last }?.1 == "wifi")

        // 4. User sends a message immediately after resume; async `pending` settles cleanly via
        // `conversation.send.changed` on the reopened subscription.
        let enqueueResult = await chat.enqueue(account: "a", conversation: "dm:peer", text: "Hi after wake", operationID: "op-wake-1")
        #expect(enqueueResult == .success([]))
        #expect(await chat.outbox(account: "a", conversation: "dm:peer").first?.state == .sending)

        queues.withLock { $0.last }?.push([.object([
            "kind": .string("event"),
            "method": .string("conversation.send.changed"),
            "body": .object([
                "operation_id": .string("op-wake-1"),
                "client_message_id": .string("cm-wake-1"),
                "conversation_id": .string("dm:peer"),
                "delivery_state": .string("submitted"),
                "message_id": .string("msg-wake-1"),
            ]),
        ])])
        let end = await progress.next()
        #expect(end?.isEnd == true)
        #expect(end?.operationID == "op-wake-1")
        #expect(end?.ended?.state == .submitted)
        #expect(end?.ended?.messageID == "msg-wake-1")
        #expect(await chat.outbox(account: "a", conversation: "dm:peer").isEmpty)
        await obs.stop()
    }

    @Test func suspendTimeoutParksSessionWithoutFailingAndForegroundRetriesTransientResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        final class FlakyLifecycleTransport: CoreTransport {
            private struct NoCancel: CancellationHandle { func cancel() {} }
            let suspendErrors = Mutex<[any Error]>([])
            let resumeErrors = Mutex<[any Error]>([])
            let resumeCalls = Mutex(0)
            func newCancellation() throws -> any CancellationHandle { NoCancel() }
            func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
                if request.method.hasPrefix("account.app_lock.") {
                    return .object(["ok": .bool(true), "body": .object(["enabled": .bool(true), "timeout_ms": .number(60_000), "state": .string("unlocked")])])
                }
                return .object(["ok": .bool(true), "body": .object([:])])
            }
            func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object(["ok": .bool(true), "body": .object([:])]) }
            func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
                try seal(.object(["accounts": .array([.object(["id": .string("a"), "display_name": .string("Alice"), "locked": .bool(false)])]), "active_account_id": .string("a")]))
            }
            func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
            func start() throws {}
            func suspend() throws -> JSONValue {
                if let err = suspendErrors.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw err }
                return .object(["data_root_lock_released": .bool(true)])
            }
            func resume() throws {
                resumeCalls.withLock { $0 += 1 }
                if let err = resumeErrors.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw err }
            }
            func close() throws {}
            func resetEvents() throws {}
            func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
        }

        // Positive control: suspend throws Timeout (10) -> PhoneLifecycle moves to .suspended,
        // SessionSnapshot stays cleanly parked (NOT .failed, appLockEnabled preserved), and next
        // activate() invokes resume() with transient Timeout (10) + AccountBusy (18) retry to recover to .ready.
        let transport = FlakyLifecycleTransport()
        let waits = Mutex<[Int]>([])
        let repository = NativeSessionRepository(
            client: RamfluxClient(transport: transport),
            dataRoot: root,
            lifecyclePause: { wait in waits.withLock { $0.append(wait) } }
        )
        let stream = await repository.snapshots()
        var iter = stream.makeAsyncIterator()
        #expect(await iter.next()?.phase == .stopped)

        guard case .success(let initial) = await repository.activate() else { Issue.record("Initial activate failed"); return }
        #expect(initial.phase == .ready && initial.appLockEnabled == true)
        _ = await iter.next() // .ready

        transport.suspendErrors.withLock { $0 = [CoreFailure(code: CoreErrorCode.timeout.rawValue, effect: .unknown)] }
        guard case .success = await repository.suspend() else { Issue.record("Recoverable suspend timeout must stay parked"); return }
        #expect(await repository.lifecycleState == .suspended)
        let parked = await iter.next()
        #expect(parked?.phase == .ready)
        #expect(parked?.appLockEnabled == true)

        // First resume throws Timeout (10), second throws AccountBusy (18), third succeeds.
        transport.resumeErrors.withLock {
            $0 = [
                CoreFailure(code: CoreErrorCode.timeout.rawValue, effect: .none),
                CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none),
            ]
        }
        waits.withLock { $0.removeAll() }
        guard case .success(let recovered) = await repository.activate() else { Issue.record("Foreground resume recovery failed"); return }
        #expect(recovered.phase == .ready && recovered.activeAccountID == "a")
        #expect(await repository.lifecycleState == .running)
        #expect(transport.resumeCalls.withLock { $0 } == 3)
        #expect(waits.withLock { $0 }.contains(500))

        // Negative control 1: non-transient InvalidArgument (1) on resume does NOT retry and fails closed with appLockEnabled preserved.
        guard case .success = await repository.suspend() else { Issue.record("Second suspend failed"); return }
        #expect(await repository.lifecycleState == .suspended)
        transport.resumeCalls.withLock { $0 = 0 }
        waits.withLock { $0.removeAll() }
        transport.resumeErrors.withLock { $0 = [CoreFailure(code: CoreErrorCode.invalidArgument.rawValue, effect: .none)] }
        guard case .failure(.invalidInput) = await repository.activate() else { Issue.record("Expected invalidInput failure"); return }
        #expect(transport.resumeCalls.withLock { $0 } == 1)
        #expect(waits.withLock { $0 }.isEmpty)
        let failedInvalid = await iter.next()
        #expect(failedInvalid?.phase == .failed(.invalidInput))
        #expect(failedInvalid?.appLockEnabled == true)

        // Negative control 2: non-transient Closed (26) on resume does NOT retry and fails closed with appLockEnabled preserved.
        transport.resumeCalls.withLock { $0 = 0 }
        waits.withLock { $0.removeAll() }
        transport.resumeErrors.withLock { $0 = [CoreFailure(code: CoreErrorCode.closed.rawValue, effect: .none)] }
        guard case .failure(.offline) = await repository.activate() else { Issue.record("Expected offline failure for closed handle"); return }
        #expect(transport.resumeCalls.withLock { $0 } == 1)
        #expect(waits.withLock { $0 }.isEmpty)
        let failedClosed = await iter.next()
        #expect(failedClosed?.phase == .failed(.offline))
        #expect(failedClosed?.appLockEnabled == true)

        // Negative control 3: AccountBusy (18) on suspend keeps lifecycleState == .running.
        transport.resumeErrors.withLock { $0 = [] }
        guard case .success = await repository.activate() else { Issue.record("Re-activate failed"); return }
        transport.suspendErrors.withLock {
            $0 = Array(repeating: CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none), count: PhoneLifecycle.busySuspendRetries.count + 2)
        }
        guard case .success = await repository.suspend() else { Issue.record("Busy suspend should keep running"); return }
        #expect(await repository.lifecycleState == .running)
    }
}
