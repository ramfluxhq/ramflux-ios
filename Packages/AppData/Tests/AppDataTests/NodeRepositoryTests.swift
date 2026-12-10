// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import RamfluxCore
@testable import AppData
@Suite(.timeLimit(.minutes(1))) struct NodeRepositoryTests {
    private func discovery(key: String = "node-key", fingerprint: String = "observed") -> JSONValue {
        .object(["node": .object(["node_id": .string("node.example"), "discovery_url": .string("http://node.example"), "node_public_key": .string(key)]), "key_fingerprint": .string(fingerprint)])
    }
    @Test func operatorConfirmationUsesExternalKeyAndNeverDispatchesMismatch() async {
        let body = discovery()
        let transport = ProxyTransport { request in request.method == "node.add" ? body : .object([:]) }
        let repository = NativeNodeRepository(client: RamfluxClient(transport: transport))
        let candidate = NodeRecord(id: "node.example", origin: "http://node.example", fingerprint: "observed", publicKey: "node-key")
        guard case .failure(.nodeKeyMismatch) = await repository.save(candidate, expectedPublicKey: "different", operationID: "pin") else { Issue.record("Mismatched operator key must fail before SDK submission"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
        guard case .success = await repository.save(candidate, expectedPublicKey: "node-key", operationID: "pin") else { Issue.record("Matching independent key must reach node.confirm after fresh discovery"); return }
        let requests = transport.calls.withLock { $0 }
        #expect(requests.map(\.method) == ["node.add", "node.confirm"])
        #expect(requests.first?.body["refresh"] == .bool(true))
        #expect(requests.last?.body["expected_public_key"] == .string("node-key"))
        #expect(requests.last?.body["pin_source"] == .string("operator"))
        #expect(requests.last?.operationID?.rawValue == "pin")
    }
    @Test func keyOrFingerprintSwappedBetweenReviewAndPinNeverReachesConfirm() async {
        for body in [discovery(key: "replacement"), discovery(fingerprint: "replacement")] {
            let transport = ProxyTransport { _ in body }
            let repository = NativeNodeRepository(client: RamfluxClient(transport: transport))
            let reviewed = NodeRecord(id: "node.example", origin: "http://node.example", fingerprint: "observed", publicKey: "node-key")
            guard case .failure(.nodeKeyMismatch) = await repository.save(reviewed, expectedPublicKey: "node-key", operationID: "pin") else { Issue.record("Changed signed discovery must refuse pin"); return }
            #expect(transport.calls.withLock { $0.map(\.method) } == ["node.add"])
        }
    }
    @Test func listDoesNotInventConfirmedTrustForIncompleteProfile() async {
        let transport = ProxyTransport { _ in .object(["nodes": .array([.object(["node_id": .string("node.example"), "discovery_url": .string("HTTP://node.example"), "enabled": .bool(true)])])]) }
        let repository = NativeNodeRepository(client: RamfluxClient(transport: transport))
        guard case .success(let rows) = await repository.list() else { Issue.record("Expected profile list"); return }
        #expect(rows.first?.isConfirmed == false); #expect(rows.first?.canCreateAccount == false)
    }
    /// The core's `safety_warnings` reach every listed node: a pinned node flagged `key_changed` cannot take a new account.
    @Test func listCarriesTheKeyChangedWarningAndSuchANodeCannotTakeAnAccount() async {
        func row(_ id: String, _ url: String, pin: String, enabled: Bool = true, warnings: [String] = []) -> JSONValue {
            .object(["node_id": .string(id), "discovery_url": .string(url), "node_public_key": .string("key"), "pin_source": .string(pin), "enabled": .bool(enabled),
                     "safety_warnings": .array(warnings.map(JSONValue.string))])
        }
        let body: JSONValue = .object(["default_node_id": .string("changed"), "nodes": .array([
            row("changed", "https://changed.example", pin: "tofu", warnings: ["key_changed"]),
            row("http", "http://plain.example", pin: "tofu"),
            row("disabled", "https://disabled.example", pin: "operator", enabled: false),
            row("trusted", "https://trusted.example", pin: "tofu", warnings: ["tofu_unverified"]),
        ])])
        let repository = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in body }))
        guard case .success(let rows) = await repository.list() else { Issue.record("Expected profile list"); return }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        #expect(byID["changed"]?.keyChanged == true); #expect(byID["changed"]?.isConfirmed == true); #expect(byID["changed"]?.isDefault == true)
        #expect(byID["changed"]?.canCreateAccount == false)
        #expect(byID["http"]?.canCreateAccount == false)
        #expect(byID["disabled"]?.canCreateAccount == false)
        #expect(byID["trusted"]?.safetyWarnings == ["tofu_unverified"]); #expect(byID["trusted"]?.keyChanged == false); #expect(byID["trusted"]?.canCreateAccount == true)
    }
    /// Only `app_locked` withholds the node list; any other refusal stays a failure.
    @Test func onlyAnAppLockRefusalWithholdsTheList() async {
        let locked = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in throw CoreFailure(code: 5, effect: .refused, reasonCode: "app_locked") }))
        guard case .success(nil) = await locked.listUnlessAppLocked() else { Issue.record("an app-lock refusal was not read as withheld"); return }
        guard case .failure(.locked) = await locked.list() else { Issue.record("list() must keep reporting the refusal"); return }
        let revoked = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in throw CoreFailure(code: 5, effect: .refused, reasonCode: "device_revoked") }))
        guard case .failure = await revoked.listUnlessAppLocked() else { Issue.record("a refusal other than app_locked was hidden"); return }
        let open = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in .object(["nodes": .array([])]) }))
        guard case .success(let rows?) = await open.listUnlessAppLocked() else { Issue.record("an open list was withheld"); return }
        #expect(rows.isEmpty)
    }
}
