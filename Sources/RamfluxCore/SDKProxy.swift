// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

public struct RequestContext: Sendable {
    public let accountID: String?
    public let operationID: OperationID?
    public let deadlineUnixMilliseconds: UInt64
    public init(accountID: String? = nil, operationID: OperationID? = nil, deadlineUnixMilliseconds: UInt64) {
        self.accountID = accountID; self.operationID = operationID
        self.deadlineUnixMilliseconds = deadlineUnixMilliseconds
    }
}

public protocol SDKProxyProtocol: Sendable { var client: RamfluxClient { get } }
public extension SDKProxyProtocol {
    func perform(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        guard !operation.requiresSecureInput, !operation.requiresSecureOutput else { throw BridgeError.invalidInput }
        return try await client.execute(makeRequest(operation, context: context, body: body))
    }
    func performSecret(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:]),
                       secrets: [String: SecretField]) async throws -> JSONValue {
        defer { secrets.values.forEach { $0.erase() } }
        let request = try makeRequest(operation, context: context, body: body)
        return try await client.executeSecret(SecretRequest(request: request, fields: secrets))
    }
    /// Only `account.app_lock.configure` may run attended; every other operation keeps the plain path.
    func performAttended(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:]),
                         credentials: @escaping CredentialAsk) async throws -> JSONValue {
        guard operation == .accountAppLockConfigure else { throw BridgeError.invalidInput }
        return try await client.executeAttended(makeRequest(operation, context: context, body: body), credentials: credentials)
    }
    /// Only `device.pair.join`, `account.delete`, and `account.delete_with_recovery` run attended with secret I/O.
    func performAttendedSecretRequestResponse(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:]),
                                              secrets: [String: SecretField], credentials: @escaping CredentialAsk) async throws -> SecretBytes {
        defer { secrets.values.forEach { $0.erase() } }
        guard operation == .devicePairJoin || operation == .accountDelete || operation == .accountDeleteWithRecovery else { throw BridgeError.invalidInput }
        let request = try makeRequest(operation, context: context, body: body)
        return try await client.executeAttendedSecretRequestResponse(SecretRequest(request: request, fields: secrets), credentials: credentials)
    }
    func performSecretResponse(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await client.executeSecretResponse(makeRequest(operation, context: context, body: body))
    }
    func performSecretRequestResponse(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:]),
                                     secrets: [String: SecretField]) async throws -> SecretBytes {
        defer { secrets.values.forEach { $0.erase() } }
        let request = try makeRequest(operation, context: context, body: body)
        return try await client.executeSecretRequestResponse(SecretRequest(request: request, fields: secrets))
    }
    /// A secret request that may stay pending for hours; see `RamfluxClient.executeLongSecretRequestResponse`.
    func performLongSecretRequestResponse(_ operation: SDKOperation, context: RequestContext, body: JSONValue = .object([:]),
                                          secrets: [String: SecretField]) async throws -> SecretBytes {
        defer { secrets.values.forEach { $0.erase() } }
        guard operation.requiresSecureInput, operation.requiresSecureOutput else { throw BridgeError.invalidInput }
        let request = try makeRequest(operation, context: context, body: body)
        return try await client.executeLongSecretRequestResponse(SecretRequest(request: request, fields: secrets))
    }
    private func makeRequest(_ operation: SDKOperation, context: RequestContext, body: JSONValue) throws -> CoreRequest {
        guard !operation.requiresOperationID || context.operationID != nil else { throw BridgeError.invalidInput }
        return try CoreRequest(method: operation.rawValue, sdkAPI: operation.capability,
            accountID: context.accountID, operationID: context.operationID, body: body,
            deadlineUnixMilliseconds: context.deadlineUnixMilliseconds)
    }
}

public struct SDKProxy: AccountProxy, NodeProxy, NetworkProxy, ConversationProxy, MessageProxy, ContactProxy,
    GroupProxy, CallProxy, BotProxy, DeviceProxy, ObjectProxy, SurfaceProxy, CardProxy, GrantProxy, TaskProxy,
    AgentProxy, AttachmentProxy, DiagProxy, MCPProxy, A2IProxy, SyncProxy, StreamProxy, IdentityProxy, BusProxy, DaemonProxy, SubscriptionProxy {
    public let client: RamfluxClient
    public init(client: RamfluxClient) { self.client = client }
}
