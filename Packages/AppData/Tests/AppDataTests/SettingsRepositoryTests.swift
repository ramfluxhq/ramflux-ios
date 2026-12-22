// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct SettingsRepositoryTests {
    @Test func localDeviceAndInvalidRetentionNeverReachSDK() async {
        let transport = ProxyTransport { _ in .object([:]) }, client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: UnavailableNodeRepository(), updates: NativeUpdateSource(client: client))
        guard case .failure(.invalidInput) = await repository.revoke(account: "a", device: DeviceRecord(id: "local", isLocal: true, capabilities: []), operationID: "key") else { Issue.record("Local device revoke was not refused"); return }
        guard case .failure(.invalidInput) = await repository.revoke(account: "a", device: DeviceRecord(id: "primary", isLocal: false, capabilities: [], isPrimary: true), operationID: "key-primary") else { Issue.record("Primary device revoke was not refused"); return }
        guard case .failure(.invalidInput) = await repository.retention(account: "a", seconds: 1, operationID: "key") else { Issue.record("Invalid retention was not refused"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
        guard case .success = await repository.revoke(account: "a", device: DeviceRecord(id: "secondary-peer", isLocal: false, capabilities: [], isPrimary: false), operationID: "key-peer") else { Issue.record("Secondary peer revoke was refused"); return }
        #expect(transport.calls.withLock { $0.last?.method } == "device.revoke")
        #expect(transport.calls.withLock { $0.last?.body["device_id"] } == .string("secondary-peer"))
        _ = await repository.setRequestPolicy(account: "a", autoAccept: false, operationID: "manual")
        #expect(transport.calls.withLock { $0.last?.body["contact_requests"] } == .string("manual"))
        _ = await repository.setRequestPolicy(account: "a", autoAccept: true, operationID: "auto")
        #expect(transport.calls.withLock { $0.last?.body["contact_requests"] } == .string("auto_accept"))
    }
    @Test func changeCodeChecksBothCodesLocallyAndSendsThemAsSecrets() async {
        let transport = ProxyTransport { _ in .object(["rotated": .bool(true)]) }, client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: UnavailableNodeRepository(), updates: NativeUpdateSource(client: client))
        let badCurrent = SensitiveSubmission(values: ["oldPassphrase": "12", "passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.accountCode(.notSixDigits)) = await repository.changeCode(account: "a", credentials: badCurrent, operationID: "c1") else { Issue.record("malformed current code accepted"); return }
        let trivial = SensitiveSubmission(values: ["oldPassphrase": "274915", "passphrase": "000000", "passphraseRepeat": "000000"], accountCode: .new)
        guard case .failure(.accountCode(.trivial)) = await repository.changeCode(account: "a", credentials: trivial, operationID: "c2") else { Issue.record("trivial new code accepted"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
        let valid = SensitiveSubmission(values: ["oldPassphrase": "274915", "passphrase": "592714", "passphraseRepeat": "592714"], accountCode: .new)
        guard case .success = await repository.changeCode(account: "a", credentials: valid, operationID: "c3") else { Issue.record("valid change refused"); return }
        #expect(transport.calls.withLock { $0.last?.method } == "account.passphrase.rotate")
    }
    /// The device-wide node list is refused while another account on the device is app-locked; the open account's page still reads.
    @Test func anotherAccountsAppLockDoesNotLockThisAccountsSettings() async {
        let siblingLock = AppFailure.map(CoreFailure(code: 5, effect: .refused, reasonCode: "app_locked"))
        #expect(siblingLock == .locked)
        let transport = ProxyTransport { request in
            switch request.method {
            case "device.list": .object(["devices": .array([.object(["device_id": .string("d1"), "is_local": .bool(true), "capability_scope": .array([])])])])
            case "account.config.get": .object(["offline_retention_secs": .number(86_400)])
            default: .object([:])
            }
        }
        let client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let nodes = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in throw CoreFailure(code: 5, effect: .refused, reasonCode: "app_locked") }))
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: nodes, updates: NativeUpdateSource(client: client))
        guard case .success(let snapshot) = await repository.snapshot(account: "b") else { Issue.record("the open account's settings were refused"); return }
        #expect(snapshot.accountID == "b")
        #expect(snapshot.devices.map(\.id) == ["d1"])
        #expect(snapshot.nodes.isEmpty); #expect(snapshot.nodesWithheldByAppLock)
        #expect(transport.calls.withLock { $0.allSatisfy { $0.accountID == "b" } })
        // With no account the node list is the page: its refusal is shown.
        guard case .failure(.locked) = await repository.snapshot(account: nil) else { Issue.record("a refused node list was hidden"); return }
    }
    /// A node-list refusal that is not `app_locked` (here the same `.locked` mapping without the reason) is shown, never read as a sibling lock.
    @Test func aNodeListRefusalOtherThanAnAppLockIsShown() async {
        let transport = ProxyTransport { _ in .object([:]) }, client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: RefusedNodes(failure: .locked), updates: NativeUpdateSource(client: client))
        guard case .failure(.locked) = await repository.snapshot(account: "b") else { Issue.record("a refusal other than app_locked was swallowed"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
        let open = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in .object(["nodes": .array([])]) })), updates: NativeUpdateSource(client: client))
        guard case .success(let snapshot) = await open.snapshot(account: nil) else { Issue.record("an open node list was refused"); return }
        #expect(!snapshot.nodesWithheldByAppLock)
    }
    @Test func attendedFrontendIsAnExplicitOptIn() throws {
        #expect(try SubscriptionFilter(topics: []).body["attended_frontend"] == nil)
        #expect(try SubscriptionFilter(topics: [], attendedFrontend: true).body["attended_frontend"] == .bool(true))
    }
    @Test func callAlwaysRelayReadsAndWritesStrictPayload() async {
        let transport = ProxyTransport { request in
            switch request.method {
            case "call.settings.get": return .object(["always_relay": .bool(false)])
            case "call.settings.set":
                guard case .object(let fields) = request.body,
                      fields.count == 1,
                      case .bool(let value) = fields["always_relay"] else {
                    throw CoreFailure(code: 3, effect: .refused, reasonCode: "validation_failed")
                }
                return .object(["always_relay": .bool(value)])
            default: return .object([:])
            }
        }
        let client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: UnavailableNodeRepository(), updates: NativeUpdateSource(client: client))
        guard case .success(let initial) = await repository.callAlwaysRelay(account: "a") else { Issue.record("call.settings.get failed"); return }
        #expect(!initial)
        guard case .success(let updated) = await repository.setCallAlwaysRelay(account: "a", alwaysRelay: true, operationID: "op-relay-1") else { Issue.record("call.settings.set failed"); return }
        #expect(updated)
        let recorded = transport.calls.withLock { $0 }
        #expect(recorded.map(\.method) == ["call.settings.get", "call.settings.set"])
        #expect(recorded.last?.body == .object(["always_relay": .bool(true)]))
    }

    @Test func deviceListMapsRealDeviceLabelsAndPlatformsWithWhitespaceFallback() async {
        let transport = ProxyTransport { request in
            switch request.method {
            case "device.list":
                .object(["devices": .array([
                    .object(["device_id": .string("d-ios"), "is_local": .bool(true), "is_primary": .bool(true), "capability_scope": .array([]), "label": .string("Alice Phone"), "platform": .string("ios")]),
                    .object(["device_id": .string("d-desk"), "is_local": .bool(false), "is_primary": .bool(false), "capability_scope": .array([]), "label": .string("Workstation"), "platform": .string("macos")]),
                    .object(["device_id": .string("d-fallback"), "is_local": .bool(false), "capability_scope": .array([]), "device_name": .string("Travel Phone")]),
                    .object(["device_id": .string("d-blank"), "is_local": .bool(false), "capability_scope": .array([]), "label": .string("   \n  ")]),
                ])])
            case "account.config.get": .object(["offline_retention_secs": .number(86_400)])
            default: .object([:])
            }
        }
        let client = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let nodes = NativeNodeRepository(client: RamfluxClient(transport: ProxyTransport { _ in .object(["nodes": .array([])]) }))
        let repository = NativeSettingsRepository(client: RamfluxClient(transport: transport), nodes: nodes, updates: NativeUpdateSource(client: client))
        guard case .success(let snapshot) = await repository.snapshot(account: "acc-1") else { Issue.record("snapshot failed"); return }
        #expect(snapshot.devices.count == 4)
        #expect(snapshot.devices[0].cleanLabel == "Alice Phone")
        #expect(snapshot.devices[0].platform == "ios")
        #expect(snapshot.devices[1].cleanLabel == "Workstation")
        #expect(snapshot.devices[1].platform == "macos")
        #expect(snapshot.devices[2].cleanLabel == "Travel Phone")
        // Negative control: whitespace-only label normalizes to nil rather than rendering blank text.
        #expect(snapshot.devices[3].label == nil)
        #expect(snapshot.devices[3].cleanLabel == nil)
    }
}

private struct RefusedNodes: NodeRepository {
    let failure: AppFailure
    func list() async -> RepositoryResult<[NodeRecord]> { .failure(failure) }
    func inspect(_ origin: String) async -> RepositoryResult<NodeRecord> { .failure(failure) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void> { .failure(failure) }
    func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(failure) }
}
