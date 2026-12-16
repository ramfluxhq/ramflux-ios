// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore
private struct ProxyCancellation: CancellationHandle { func cancel() {} }
final class ProxyTransport: CoreTransport {
    let calls = Mutex<[CoreRequest]>([])
    let networkChanges = Mutex<[(NetworkChangeKind, String?)]>([])
    let onReset: @Sendable () throws -> Void
    let onSubscribe: (@Sendable (SubscriptionFilter) throws -> any EventQueue)?
    let onStart: (@Sendable () throws -> Void)?
    let onSuspend: (@Sendable () throws -> JSONValue)?
    let onResume: (@Sendable () throws -> Void)?
    let onAttendedSecret: (@Sendable (SecretRequest, @escaping CredentialAsk) throws -> JSONValue)?
    private let handler: @Sendable (CoreRequest) throws -> JSONValue
    init(onReset: @escaping @Sendable () throws -> Void = {}, onSubscribe: (@Sendable (SubscriptionFilter) throws -> any EventQueue)? = nil,
         onStart: (@Sendable () throws -> Void)? = nil,
         onSuspend: (@Sendable () throws -> JSONValue)? = nil,
         onResume: (@Sendable () throws -> Void)? = nil,
         onAttendedSecret: (@Sendable (SecretRequest, @escaping CredentialAsk) throws -> JSONValue)? = nil,
         _ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) {
        self.handler = handler; self.onReset = onReset; self.onSubscribe = onSubscribe; self.onStart = onStart; self.onSuspend = onSuspend; self.onResume = onResume; self.onAttendedSecret = onAttendedSecret
    }
    func newCancellation() throws -> any CancellationHandle { ProxyCancellation() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue { calls.withLock { $0.append(request) }; return .object(["ok": .bool(true), "body": try handler(request)]) }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { try execute(request.request, cancellation: cancellation) }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        let frame = try execute(request, cancellation: cancellation)
        let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": frame]))
        return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
    }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes { try executeSecretResponse(request.request, cancellation: cancellation) }
    func executeAttendedSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> SecretBytes {
        calls.withLock { $0.append(request.request) }
        let body = try onAttendedSecret?(request, credentials) ?? handler(request.request)
        let frame: JSONValue = .object(["ok": .bool(true), "body": body])
        let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": frame]))
        return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
    }
    func start() throws { try onStart?() }; func close() throws {}; func resume() throws { try onResume?() }; func resetEvents() throws { try onReset() }
    func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) { networkChanges.withLock { $0.append((kind, label)) } }
    func suspend() throws -> JSONValue { if let onSuspend { return try onSuspend() }; return .object(["data_root_lock_released": .bool(true)]) }
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { guard let onSubscribe else { throw BridgeError.invalidInput }; return try onSubscribe(filter) }
}
