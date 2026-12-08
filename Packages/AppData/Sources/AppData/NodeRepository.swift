// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public protocol NodeRepository: Sendable {
    func list() async -> RepositoryResult<[NodeRecord]>
    func inspect(_ origin: String) async -> RepositoryResult<NodeRecord>
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void>
    func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void>
    /// Trusts the node the user just reviewed on a first connection, pinning the key this connection showed (`pin_source`
    /// `tofu`); the SDK warns if the key ever changes. An operator key entered by the user takes `save` instead.
    func trust(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void>
    /// The node list, or `nil` when the core refused it only because an account on this device has its app lock engaged
    /// (`reason_code` `app_locked`). Any other refusal stays a failure.
    func listUnlessAppLocked() async -> RepositoryResult<[NodeRecord]?>
}
public extension NodeRepository {
    func trust(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func listUnlessAppLocked() async -> RepositoryResult<[NodeRecord]?> {
        switch await list() {
        case .success(let rows): .success(rows)
        case .failure(let failure): .failure(failure)
        }
    }
}
public struct NativeNodeRepository: NodeRepository {
    private let gateway: ProxyGateway
    public init(client: RamfluxClient) { gateway = ProxyGateway(proxy: SDKProxy(client: client)) }
    public func list() async -> RepositoryResult<[NodeRecord]> {
        do { return .success(try await listing()) } catch { return .failure(AppFailure.map(error)) }
    }
    public func listUnlessAppLocked() async -> RepositoryResult<[NodeRecord]?> {
        do { return .success(try await listing()) }
        catch where AppFailure.isAppLocked(error) { return .success(nil) }
        catch { return .failure(AppFailure.map(error)) }
    }
    private func listing() async throws -> [NodeRecord] {
        let body = try await gateway.call(.nodeList)
        let records = try ProxyGateway.rows(body, "nodes").map { row in
            let id = try ProxyGateway.text(row, "node_id")
            // The SDK's `safety_warnings` travel with every listed node: a `key_changed` node is never offered for a new account.
            return NodeRecord(id: id, origin: try ProxyGateway.text(row, "discovery_url"), publicKey: row["node_public_key"]?.string,
                              isDefault: body["default_node_id"] == .string(id), enabled: row["enabled"]?.bool ?? false, isConfirmed: row["node_public_key"]?.string?.isEmpty == false && ["operator", "invitation", "builtin", "tofu"].contains(row["pin_source"]?.string ?? ""), pinSource: row["pin_source"]?.string,
                              safetyWarnings: Self.safetyWarnings(row))
        }
        guard Set(records.map(\.id)).count == records.count else { throw AppFailure.invalidData }
        return records
    }
    private static func safetyWarnings(_ row: JSONValue) -> [String] {
        if case .array(let values)? = row["safety_warnings"] { values.compactMap(\.string) } else { [] }
    }
    public func inspect(_ origin: String) async -> RepositoryResult<NodeRecord> { await inspect(origin, refresh: false) }
    private func inspect(_ origin: String, refresh: Bool) async -> RepositoryResult<NodeRecord> {
        do {
            let body = try await gateway.call(.nodeAdd, body: .object(["url": .string(origin), "refresh": .bool(refresh)]))
            guard let row = body["node"] else { throw AppFailure.invalidData }
            return .success(NodeRecord(id: try ProxyGateway.text(row, "node_id"), origin: try ProxyGateway.text(row, "discovery_url"),
                                       fingerprint: try ProxyGateway.text(body, "key_fingerprint"), publicKey: try ProxyGateway.text(row, "node_public_key"),
                                       pinSource: row["pin_source"]?.string, safetyWarnings: Self.safetyWarnings(row)))
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void> {
        guard let key = node.publicKey, node.fingerprint != nil else { return .failure(.invalidData) }
        guard !expectedPublicKey.isEmpty, expectedPublicKey == key else { return .failure(.nodeKeyMismatch) }
        // Force a fresh signed discovery immediately before pinning the reviewed identity.
        switch await inspect(node.origin, refresh: true) {
        case .failure(let failure): return .failure(failure)
        case .success(let current):
            guard current.id == node.id, current.origin == node.origin, current.publicKey == key, current.fingerprint == node.fingerprint else { return .failure(.nodeKeyMismatch) }
        }
        // Pinned SDK bus/dispatch/node.rs node.confirm compares this key with pending.record
        // via NodeRegistry::confirm; another discovery replacing pending cannot silently repin.
        do { _ = try await gateway.call(.nodeConfirm, body: .object(["node_id": .string(node.id), "expected_public_key": .string(expectedPublicKey), "pin_source": .string("operator")]), operationID: operationID); return .success(()) }
        catch { return .failure(AppFailure.map(error)) }
    }
    public func trust(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> {
        guard let key = node.publicKey, node.fingerprint != nil, NodeAddress.isHTTPS(node.origin) else { return .failure(.nodeKeyMismatch) }
        // Fresh signed discovery right before pinning, as `save` does: the pinned key is the one just shown.
        switch await inspect(node.origin, refresh: true) {
        case .failure(let failure): return .failure(failure)
        case .success(let current):
            guard current.id == node.id, current.origin == node.origin, current.publicKey == key, current.fingerprint == node.fingerprint else { return .failure(.nodeKeyMismatch) }
        }
        do { _ = try await gateway.call(.nodeConfirm, body: .object(["node_id": .string(node.id), "expected_public_key": .string(key), "pin_source": .string("tofu")]), operationID: operationID); return .success(()) }
        catch { return .failure(AppFailure.map(error)) }
    }
    public func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> {
        do { _ = try await gateway.call(.nodeSetDefault, body: .object(["node_id": .string(node.id)]), operationID: operationID); return .success(()) }
        catch { return .failure(AppFailure.map(error)) }
    }
}
public struct UnavailableNodeRepository: NodeRepository {
    public init() {}
    public func list() async -> RepositoryResult<[NodeRecord]> { .failure(.sdkUnavailable) }
    public func inspect(_ origin: String) async -> RepositoryResult<NodeRecord> { .failure(.sdkUnavailable) }
    public func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
}
