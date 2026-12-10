// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private struct NoCancellation: CancellationHandle { func cancel() {} }
/// A core with scripted accounts that records every app-lock lifecycle state per account, and the client suspend.
private final class LifecycleCore: CoreTransport {
    enum Kind { case open, openLockOn, engaged, closed }
    private struct State { var accounts: [(String, Kind)] = []; var active: String?; var log: [String] = [] }
    private let state = Mutex(State())
    /// `lifecycle:<account>:<state>` and `suspend`, in call order.
    var log: [String] { state.withLock { $0.log } }
    func clear() { state.withLock { $0.log = [] } }
    func set(_ accounts: KeyValuePairs<String, Kind>, active: String?) {
        state.withLock { $0.accounts = accounts.map { ($0.key, $0.value) }; $0.active = active }
    }
    func newCancellation() throws -> any CancellationHandle { NoCancellation() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        guard request.method.hasPrefix("account.app_lock."), let account = request.accountID else { throw BridgeError.invalidInput }
        let kind = state.withLock { value in
            if request.method == "account.app_lock.lifecycle" { value.log.append("lifecycle:\(account):\(request.body["state"]?.string ?? "?")") }
            return value.accounts.first { $0.0 == account }?.1
        }
        guard let kind else { throw BridgeError.invalidInput }
        let enabled = kind != .open && kind != .closed, locked = kind == .engaged
        return .object(["ok": .bool(true), "body": .object(["enabled": .bool(enabled), "timeout_ms": .number(60_000), "state": .string(locked ? "locked" : "unlocked")])])
    }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { throw BridgeError.invalidInput }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        guard request.method == "account.list" else { throw BridgeError.invalidInput }
        let (accounts, active) = state.withLock { ($0.accounts, $0.active) }
        let rows: [JSONValue] = accounts.map { .object(["id": .string($0.0), "display_name": .string($0.0.uppercased()), "locked": .bool($0.1 == .closed)]) }
        let body = JSONValue.object(["accounts": .array(rows), "active_account_id": active.map(JSONValue.string) ?? .null])
        let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": .object(["ok": .bool(true), "body": body])]))
        return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
    }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func start() throws {}
    func suspend() throws -> JSONValue { state.withLock { $0.log.append("suspend") }; return .object(["data_root_lock_released": .bool(true)]) }
    func resume() throws {}
    func close() throws {}
    func resetEvents() throws {}
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
}

/// The app-lock countdown starts only from the client's lifecycle states: `background` and `device_locked` arm it, `foreground`
/// cancels it. Each goes to every open account; a closed or covered account is left alone.
@Suite(.timeLimit(.minutes(1))) struct AppLockLifecycleTests {
    private func repository(_ core: LifecycleCore) throws -> (NativeSessionRepository, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return (NativeSessionRepository(client: RamfluxClient(transport: core), dataRoot: root), root)
    }

    @Test func foregroundGoesToEveryOpenAccountAndNoneToAClosedOne() async throws {
        let core = LifecycleCore()
        core.set(["a": .openLockOn, "b": .open, "c": .closed], active: "a")
        let (repository, root) = try repository(core); defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = await repository.activate()
        guard case .success(let value) = snapshot else { Issue.record("activation failed"); return }
        #expect(value.activeAccountID == "a" && !value.appLocked)
        #expect(core.log == ["lifecycle:a:foreground", "lifecycle:b:foreground"])
    }

    @Test func backgroundGoesToEveryOpenAccountBeforeTheSuspend() async throws {
        let core = LifecycleCore()
        core.set(["a": .openLockOn, "b": .open, "c": .closed], active: "a")
        let (repository, root) = try repository(core); defer { try? FileManager.default.removeItem(at: root) }
        _ = await repository.activate()
        core.clear()
        guard case .success = await repository.suspend() else { Issue.record("suspend failed"); return }
        #expect(core.log == ["lifecycle:a:background", "lifecycle:b:background", "suspend"])
    }

    @Test func deviceLockedArmsEveryOpenAccountOnlyWhileTheSDKRuns() async throws {
        let core = LifecycleCore()
        core.set(["a": .openLockOn, "b": .open, "c": .closed], active: "a")
        let (repository, root) = try repository(core); defer { try? FileManager.default.removeItem(at: root) }
        _ = await repository.activate()
        core.clear()
        await repository.deviceLocked()
        #expect(core.log == ["lifecycle:a:device_locked", "lifecycle:b:device_locked"])
        // Suspended: the suspend armed every enabled lock already, and the SDK refuses calls; nothing is sent.
        _ = await repository.suspend()
        core.clear()
        await repository.deviceLocked()
        #expect(core.log.isEmpty)
        // Back in the foreground the cancel goes out again.
        _ = await repository.activate()
        #expect(core.log == ["lifecycle:a:foreground", "lifecycle:b:foreground"])
    }

    @Test func theCoveredAccountGetsNoLifecycle() async throws {
        let core = LifecycleCore()
        core.set(["a": .engaged, "b": .open], active: "a")
        let (repository, root) = try repository(core); defer { try? FileManager.default.removeItem(at: root) }
        guard case .success(let value) = await repository.activate() else { Issue.record("activation failed"); return }
        #expect(value.activeAccountID == "a" && value.appLocked)
        #expect(core.log == ["lifecycle:b:foreground"])
        core.clear()
        await repository.deviceLocked()
        #expect(core.log == ["lifecycle:b:device_locked"])
    }
}
