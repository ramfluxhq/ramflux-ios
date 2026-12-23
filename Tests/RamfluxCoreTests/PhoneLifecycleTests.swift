// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
@testable import RamfluxCore

/// A transport whose suspend answers `AccountBusy` a set number of times before it succeeds.
private final class BusySuspendTransport: CoreTransport {
    private struct Handle: CancellationHandle { func cancel() {} }
    let busy: Mutex<Int>
    let suspends = Mutex(0)
    init(busy: Int) { self.busy = Mutex(busy) }
    func newCancellation() throws -> any CancellationHandle { Handle() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func resetEvents() throws {}
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
    func start() throws {}
    func resume() throws {}
    func close() throws {}
    func suspend() throws -> JSONValue {
        suspends.withLock { $0 += 1 }
        let refuse = busy.withLock { left -> Bool in guard left > 0 else { return false }; left -= 1; return true }
        if refuse { throw CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none) }
        return .object(["data_root_lock_released": .bool(true)])
    }
}

private final class BusyForegroundTransport: CoreTransport {
    private struct Handle: CancellationHandle { func cancel() {} }
    let startBusy: Mutex<Int>
    let resumeBusy: Mutex<Int>
    let starts = Mutex(0)
    let resumes = Mutex(0)
    init(startBusy: Int, resumeBusy: Int = 0) {
        self.startBusy = Mutex(startBusy)
        self.resumeBusy = Mutex(resumeBusy)
    }
    func newCancellation() throws -> any CancellationHandle { Handle() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func resetEvents() throws {}
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
    func start() throws {
        starts.withLock { $0 += 1 }
        let refuse = startBusy.withLock { left -> Bool in guard left > 0 else { return false }; left -= 1; return true }
        if refuse { throw CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none) }
    }
    func resume() throws {
        resumes.withLock { $0 += 1 }
        let refuse = resumeBusy.withLock { left -> Bool in guard left > 0 else { return false }; left -= 1; return true }
        if refuse { throw CoreFailure(code: CoreErrorCode.storageFailed.rawValue, effect: .none) }
    }
    func close() throws {}
    func suspend() throws -> JSONValue { .object(["data_root_lock_released": .bool(true)]) }
}

struct PhoneLifecycleTests {
    @Test func suspendBusyIsRetriedWithBackoff() async throws {
        let transport = BusySuspendTransport(busy: 2)
        let waits = Mutex<[Int]>([])
        let lifecycle = PhoneLifecycle(client: RamfluxClient(transport: transport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { wait in waits.withLock { $0.append(wait) } }
        try await lifecycle.foreground()
        // `AccountBusy` twice: no error; the suspend is tried again after growing waits and then succeeds.
        try await lifecycle.background()
        #expect(transport.suspends.withLock { $0 } == 3)
        #expect(waits.withLock { $0 } == [250, 500])
        #expect(await lifecycle.state == .suspended)
    }

    @Test func suspendStillBusyAfterTheLastTryStaysRunningWithoutAnError() async throws {
        let transport = BusySuspendTransport(busy: 10)
        let waits = Mutex<[Int]>([])
        let lifecycle = PhoneLifecycle(client: RamfluxClient(transport: transport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { wait in waits.withLock { $0.append(wait) } }
        try await lifecycle.foreground()
        try await lifecycle.background()
        #expect(transport.suspends.withLock { $0 } == 5)
        #expect(waits.withLock { $0 } == [250, 500, 1_000, 2_000])
        #expect(await lifecycle.state == .running)
    }

    @Test func foregroundBusyIsRetriedForStartAndResume() async throws {
        let transport = BusyForegroundTransport(startBusy: 2, resumeBusy: 3)
        let waits = Mutex<[Int]>([])
        let lifecycle = PhoneLifecycle(client: RamfluxClient(transport: transport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { wait in waits.withLock { $0.append(wait) } }
        try await lifecycle.foreground()
        #expect(transport.starts.withLock { $0 } == 3)
        #expect(waits.withLock { $0 } == [100, 200])
        #expect(await lifecycle.state == .running)

        waits.withLock { $0.removeAll() }
        try await lifecycle.background()
        #expect(await lifecycle.state == .suspended)

        try await lifecycle.foreground()
        #expect(transport.resumes.withLock { $0 } == 4)
        #expect(waits.withLock { $0 } == [100, 200, 400])
        #expect(await lifecycle.state == .running)
    }

    @Test func pushCentreDefaultsRespectExplicitOverride() {
        let previousID = ProcessInfo.processInfo.environment[PushCentreDefaults.centreIDEnv]
        let previousKeys = ProcessInfo.processInfo.environment[PushCentreDefaults.verifyKeysEnv]
        defer {
            if let previousID { setenv(PushCentreDefaults.centreIDEnv, previousID, 1) } else { unsetenv(PushCentreDefaults.centreIDEnv) }
            if let previousKeys { setenv(PushCentreDefaults.verifyKeysEnv, previousKeys, 1) } else { unsetenv(PushCentreDefaults.verifyKeysEnv) }
        }
        unsetenv(PushCentreDefaults.centreIDEnv)
        unsetenv(PushCentreDefaults.verifyKeysEnv)
        PushCentreDefaults.installIfUnset()
        #expect(ProcessInfo.processInfo.environment[PushCentreDefaults.centreIDEnv] == "rfc-prod")
        #expect(ProcessInfo.processInfo.environment[PushCentreDefaults.verifyKeysEnv] == PushCentreDefaults.defaultVerifyKeys)

        setenv(PushCentreDefaults.centreIDEnv, "custom-centre", 1)
        PushCentreDefaults.installIfUnset()
        #expect(ProcessInfo.processInfo.environment[PushCentreDefaults.centreIDEnv] == "custom-centre")
    }

    @Test func suspendTimeoutAndStorageFailureMoveToSuspendedSoForegroundCallsResume() async throws {
        final class ScriptedLifecycleTransport: CoreTransport {
            private struct Handle: CancellationHandle { func cancel() {} }
            let suspendError: Mutex<(any Error)?>
            let resumes = Mutex(0)
            init(suspendError: (any Error)?) { self.suspendError = Mutex(suspendError) }
            func newCancellation() throws -> any CancellationHandle { Handle() }
            func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
            func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { .object([:]) }
            func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
            func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
            func resetEvents() throws {}
            func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
            func start() throws {}
            func resume() throws { resumes.withLock { $0 += 1 } }
            func close() throws {}
            func suspend() throws -> JSONValue {
                if let error = suspendError.withLock({ $0 }) { throw error }
                return .object(["data_root_lock_released": .bool(true)])
            }
        }

        // Positive control 1: Timeout (10) on suspend transitions to .suspended so foreground() invokes resume().
        let timeoutTransport = ScriptedLifecycleTransport(suspendError: CoreFailure(code: CoreErrorCode.timeout.rawValue, effect: .unknown))
        let timeoutLifecycle = PhoneLifecycle(client: RamfluxClient(transport: timeoutTransport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { _ in }
        try await timeoutLifecycle.foreground()
        await #expect(throws: CoreFailure.self) { try await timeoutLifecycle.background() }
        #expect(await timeoutLifecycle.state == .suspended)
        try await timeoutLifecycle.foreground()
        #expect(timeoutTransport.resumes.withLock { $0 } == 1)
        #expect(await timeoutLifecycle.state == .running)

        // Positive control 2: StorageFailed (8) on suspend also transitions to .suspended so foreground() invokes resume().
        let storageTransport = ScriptedLifecycleTransport(suspendError: CoreFailure(code: CoreErrorCode.storageFailed.rawValue, effect: .unknown))
        let storageLifecycle = PhoneLifecycle(client: RamfluxClient(transport: storageTransport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { _ in }
        try await storageLifecycle.foreground()
        await #expect(throws: CoreFailure.self) { try await storageLifecycle.background() }
        #expect(await storageLifecycle.state == .suspended)
        try await storageLifecycle.foreground()
        #expect(storageTransport.resumes.withLock { $0 } == 1)
        #expect(await storageLifecycle.state == .running)

        // Negative control 1: Closed (26) on suspend must NOT transition to .suspended.
        let closedTransport = ScriptedLifecycleTransport(suspendError: CoreFailure(code: CoreErrorCode.closed.rawValue, effect: .unknown))
        let closedLifecycle = PhoneLifecycle(client: RamfluxClient(transport: closedTransport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { _ in }
        try await closedLifecycle.foreground()
        await #expect(throws: CoreFailure.self) { try await closedLifecycle.background() }
        #expect(await closedLifecycle.state != .suspended)

        // Negative control 2: BridgeError.closed on suspend must NOT transition to .suspended.
        let bridgeClosedTransport = ScriptedLifecycleTransport(suspendError: BridgeError.closed)
        let bridgeClosedLifecycle = PhoneLifecycle(client: RamfluxClient(transport: bridgeClosedTransport), dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) { _ in }
        try await bridgeClosedLifecycle.foreground()
        await #expect(throws: BridgeError.closed) { try await bridgeClosedLifecycle.background() }
        #expect(await bridgeClosedLifecycle.state != .suspended)
    }
}
