// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization

public protocol CancellationHandle: Sendable { func cancel() }
public protocol EventQueue: Sendable {
    var initialSnapshot: JSONValue { get }
    func poll() throws -> [JSONValue]
    func finish() throws
    func cancel()
}
public extension EventQueue { func finish() throws {} }
/// A submitted request whose completion is read without blocking. A call that may stay pending
/// for hours (a media upload, also while the user has paused it) is held this way, so no worker
/// thread waits for it.
public protocol PendingCall: Sendable {
    /// The sealed completion once the call is terminal, nil while it is pending. Never blocks;
    /// throws the call's failure, a cancellation or an expired deadline.
    func poll() throws -> SecretBytes?
    /// Gives the native operation back (cancelling it when it is still pending). Idempotent.
    func release()
}
public protocol CoreTransport: Sendable {
    func newCancellation() throws -> any CancellationHandle
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes
    /// Submits a secret request whose sealed completion may take hours; returns once the request is admitted.
    func submitSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> any PendingCall
    /// Runs `account.app_lock.configure` with the attended account-code provider registered for that call only.
    func executeAttended(_ request: CoreRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> JSONValue
    /// Runs `device.pair.join` with both a secret request/response and the attended account-code provider registered for that call only.
    func executeAttendedSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> SecretBytes
    /// Admits `username.mutate` prepare and keeps its operation unreleased until the draft is released.
    func prepareUsername(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> (response: JSONValue, operation: UsernameDraftOperation)
    /// Authorizes the draft with the recovery phrase (borrowed; erased by the caller) and returns the signed change.
    func authorizeUsername(_ draft: UsernameDraftOperation, publicRequest: JSONValue, phrase: SecretBytes) throws -> JSONValue
    func resetEvents() throws
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue
    func mediaPCMHandle() -> MediaPCMHandle?
    func videoBridgeHandle() -> VideoBridgeHandle?
    func notifyNetworkChanged(kind: NetworkChangeKind, label: String?)
    func start() throws
    func suspend() throws -> JSONValue
    func resume() throws
    func close() throws
}

/// A call that was already terminal when it was submitted.
private struct SettledCall: PendingCall {
    let result: Result<SecretBytes, any Error>
    func poll() throws -> SecretBytes? { try result.get() }
    func release() {}
}

public extension CoreTransport {
    /// Transports without a native submit run the call to its end here.
    func submitSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> any PendingCall {
        SettledCall(result: Result { try executeSecretRequestResponse(request, cancellation: cancellation) })
    }
    func executeAttended(_ request: CoreRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> JSONValue { throw BridgeError.invalidInput }
    func executeAttendedSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> SecretBytes { throw BridgeError.invalidInput }
    func prepareUsername(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> (response: JSONValue, operation: UsernameDraftOperation) { throw BridgeError.invalidInput }
    func authorizeUsername(_ draft: UsernameDraftOperation, publicRequest: JSONValue, phrase: SecretBytes) throws -> JSONValue { throw BridgeError.invalidInput }
    func mediaPCMHandle() -> MediaPCMHandle? { nil }
    func videoBridgeHandle() -> VideoBridgeHandle? { nil }
    func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) {}
}

/// Blocking C calls run on bounded worker queues, never the main actor or Swift executor.
public final class RamfluxClient: Sendable {
    private let transport: any CoreTransport
    private let eventRegistry = EventRegistry()
    private let workers: OperationQueue
    private let lifecycleWorkers: OperationQueue
    private let subscriptionWorkers: OperationQueue
    private let admitted = Mutex((count: 0, bytes: 0))
    public init(transport: any CoreTransport) {
        self.transport = transport
        workers = OperationQueue(); workers.name = "org.ramflux.core.calls"
        workers.maxConcurrentOperationCount = 16
        lifecycleWorkers = OperationQueue(); lifecycleWorkers.name = "org.ramflux.core.lifecycle"
        lifecycleWorkers.maxConcurrentOperationCount = 1
        subscriptionWorkers = OperationQueue(); subscriptionWorkers.name = "org.ramflux.core.subscriptions"
        subscriptionWorkers.maxConcurrentOperationCount = 1
    }
    func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            workers.addOperation { continuation.resume(with: Result { try work() }) }
        }
    }
    private func admit(bytes: Int) throws {
        try admitted.withLock {
            guard $0.count < 64, bytes <= 4_194_304 - $0.bytes else { throw CoreFailure(code: 15, effect: .none) }
            $0.count += 1; $0.bytes += bytes
        }
    }
    private func release(bytes: Int) { admitted.withLock { $0.count -= 1; $0.bytes -= bytes } }
    private func lifecycle<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            lifecycleWorkers.addOperation { continuation.resume(with: Result { try work() }) }
        }
    }
    public func execute(_ request: CoreRequest) async throws -> JSONValue {
        let bytes = try request.body.encoded().count
        try admit(bytes: bytes)
        defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.execute(request, cancellation: cancellation) }
        } onCancel: { cancellation.cancel() }
    }
    public func executeSecret(_ request: SecretRequest) async throws -> JSONValue {
        defer { request.json.erase() }
        let bytes = request.json.byteCount
        try admit(bytes: bytes)
        defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.executeSecret(request, cancellation: cancellation) }
        } onCancel: { cancellation.cancel() }
    }
    public func executeSecretResponse(_ request: CoreRequest) async throws -> SecretBytes {
        let bytes = try request.body.encoded().count
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.executeSecretResponse(request, cancellation: cancellation) }
        } onCancel: { cancellation.cancel() }
    }
    public func executeSecretRequestResponse(_ request: SecretRequest) async throws -> SecretBytes {
        defer { request.json.erase() }
        let bytes = request.json.byteCount
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.executeSecretRequestResponse(request, cancellation: cancellation) }
        } onCancel: { cancellation.cancel() }
    }
    /// A secret request whose completion may take hours (a media `conversation.send`, which uploads
    /// inside the call and stays pending while the user has paused it). The submit and every poll
    /// are short worker operations; between polls the task sleeps, so the call holds no worker
    /// while it is pending and ordinary calls never queue behind it. It keeps its admission slot
    /// until it ends; callers bound how many such calls they keep open.
    public func executeLongSecretRequestResponse(_ request: SecretRequest) async throws -> SecretBytes {
        defer { request.json.erase() }
        let bytes = request.json.byteCount
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            let call = try await offload { [transport] in try transport.submitSecretRequestResponse(request, cancellation: cancellation) }
            defer { call.release() }
            var delay = Self.firstPollDelay
            while true {
                if let value = try await offload({ try call.poll() }) { return value }
                // A cancelled task wakes at once; the next poll reports the cancellation.
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, Self.longestPollDelay)
            }
        } onCancel: { cancellation.cancel() }
    }
    static let firstPollDelay: Duration = .milliseconds(10)
    static let longestPollDelay: Duration = .milliseconds(250)
    /// The attended `account.app_lock.configure`: core asks for the account code through `credentials` only when it needs one.
    public func executeAttended(_ request: CoreRequest, credentials: @escaping CredentialAsk) async throws -> JSONValue {
        let bytes = try request.body.encoded().count
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.executeAttended(request, cancellation: cancellation, credentials: credentials) }
        } onCancel: { cancellation.cancel() }
    }
    /// The attended `device.pair.join`: carries the invitation token in a secret request and answers the account-code setup prompt.
    public func executeAttendedSecretRequestResponse(_ request: SecretRequest, credentials: @escaping CredentialAsk) async throws -> SecretBytes {
        defer { request.json.erase() }
        let bytes = request.json.byteCount
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.executeAttendedSecretRequestResponse(request, cancellation: cancellation, credentials: credentials) }
        } onCancel: { cancellation.cancel() }
    }
    /// The username prepare step: the draft operation stays admitted until the caller releases it.
    public func prepareUsername(_ request: CoreRequest) async throws -> (response: JSONValue, operation: UsernameDraftOperation) {
        let bytes = try request.body.encoded().count
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        let cancellation = try transport.newCancellation()
        return try await withTaskCancellationHandler {
            if Task.isCancelled { cancellation.cancel() }
            return try await offload { [transport] in try transport.prepareUsername(request, cancellation: cancellation) }
        } onCancel: { cancellation.cancel() }
    }
    /// Authorizes a prepared username change. The phrase is erased on every path, including a task cancelled before it runs.
    public func authorizeUsername(_ draft: UsernameDraftOperation, publicRequest: JSONValue, phrase: SecretBytes) async throws -> JSONValue {
        defer { phrase.erase() }
        let bytes = try publicRequest.encoded().count
        try admit(bytes: bytes); defer { release(bytes: bytes) }
        return try await offload { [transport] in try transport.authorizeUsername(draft, publicRequest: publicRequest, phrase: phrase) }
    }
    public func resetEvents() async throws {
        try await lifecycle { [transport] in try transport.resetEvents() }
    }
    /// Real-time SPSC PCM bridge handle for the currently open native client, or nil if unavailable/closed.
    public func mediaPCMHandle() -> MediaPCMHandle? { transport.mediaPCMHandle() }
    /// H.264 AVCC video frame bridge handle for the currently open native client, or nil if unavailable/closed.
    public func videoBridgeHandle() -> VideoBridgeHandle? { transport.videoBridgeHandle() }
    /// Non-blocking notification to Core that the host OS default network changed.
    /// Safe to call from any thread, before start, or while suspended.
    public func notifyNetworkChanged(kind: NetworkChangeKind, label: String? = nil) {
        transport.notifyNetworkChanged(kind: kind, label: label)
    }
    public func start() async throws {
        try await lifecycle { [transport] in try transport.start() }
        await eventRegistry.activate()
    }
    public func suspend() async throws {
        await eventRegistry.pause()
        do {
            let report = try await lifecycle { [transport] in try transport.suspend() }
            guard report["data_root_lock_released"]?.bool == true else { throw BridgeError.lockStillHeld }
        } catch let failure as CoreFailure where failure.code == .accountBusy {
            // Core refused suspend (for example during an active call): the client stayed running,
            // so restore the event registry before rethrowing.
            await eventRegistry.activate()
            throw failure
        }
    }
    public func resume() async throws {
        try await lifecycle { [transport] in try transport.resume() }
        await eventRegistry.activate()
    }
    public func close() async throws {
        await eventRegistry.pause()
        try await lifecycle { [transport] in try transport.close() }
    }
    public func events(_ filter: SubscriptionFilter) async throws -> EventSubscription {
        try await eventRegistry.open {
            let queue: any EventQueue = try await withCheckedThrowingContinuation { continuation in
                self.subscriptionWorkers.addOperation { [transport = self.transport] in
                    continuation.resume(with: Result { try transport.subscribe(filter) })
                }
            }
            return EventSubscription(queue: queue, capacity: filter.capacity)
        }
    }
}
