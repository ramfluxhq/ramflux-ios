// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import Push
import RamfluxCore
@testable import AppData

@Suite struct AccountDeleteContractTests {
    @Test func accountListDecodesDeletionCapabilitiesFromAccountDetails() throws {
        let payload = """
        {
          "code": 0,
          "response": {
            "ok": true,
            "body": {
              "active_account_id": "acct-primary",
              "accounts": [
                {"id": "acct-primary", "display_name": "Ada", "locked": false},
                {"id": "acct-secondary", "display_name": "Bob", "locked": true}
              ],
              "account_details": [
                {
                  "local_account_id": "acct-primary",
                  "networking": "live",
                  "local_device_is_primary": true,
                  "can_delete_account": true,
                  "account_delete_mode": "primary_reauth",
                  "account_delete_unavailable_reason": null
                },
                {
                  "local_account_id": "acct-secondary",
                  "networking": "live",
                  "local_device_is_primary": false,
                  "can_delete_account": true,
                  "account_delete_mode": "recovery_phrase_only",
                  "account_delete_unavailable_reason": "secondary_mobile_requires_recovery_phrase"
                }
              ]
            }
          }
        }
        """
        let sealed = try Array(payload.utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        let decoded = try NativeSessionRepository.decodeAccountList(sealed)
        #expect(decoded.value.accounts.count == 2)
        let primary = try #require(decoded.value.accounts.first { $0.id == "acct-primary" })
        #expect(primary.localDeviceIsPrimary == true)
        #expect(primary.canDeleteAccount == true)
        #expect(primary.accountDeleteMode == .primaryReauth)
        #expect(primary.accountDeleteUnavailableReason == nil)

        let secondary = try #require(decoded.value.accounts.first { $0.id == "acct-secondary" })
        #expect(secondary.localDeviceIsPrimary == false)
        #expect(secondary.canDeleteAccount == true)
        #expect(secondary.accountDeleteMode == .recoveryPhraseOnly)
        #expect(secondary.accountDeleteUnavailableReason == "secondary_mobile_requires_recovery_phrase")
    }

    @Test func accountSlotsRemoveDeletesStoredMapping() {
        let suiteName = "org.ramflux.tests.accountSlots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = AccountSlots.localIdentifier(account: "acct-a", defaults: defaults)
        let second = AccountSlots.localIdentifier(account: "acct-b", defaults: defaults)
        #expect(first != second)
        AccountSlots.remove(account: "acct-a", defaults: defaults)
        // Re-adding acct-a gets a new slot index instead of reusing the deleted one while acct-b occupies slot 1.
        let recreated = AccountSlots.localIdentifier(account: "acct-a", defaults: defaults)
        #expect(recreated != first)
    }

    @Test func routeRegistrarForgetLocalClearsLocalStoresWithoutCallingNodeDeregister() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ramflux-route-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "org.ramflux.tests.routeRegistrar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        actor SpyPushRepo: PushRouteRepository {
            var calls = 0
            func register(account: String, token: String, routeTag: String, sandbox: Bool) async -> PushRouteAnswer { .registered }
            func registerVoip(account: String, token: String, routeTag: String, sandbox: Bool) async -> PushRouteAnswer { .registered }
            func deregister(account: String) async -> PushRouteAnswer {
                calls += 1
                return .deregistered
            }
        }

        let registry = RouteRegistry(container: dir)
        let store = DeliveryLocalStore(defaults: defaults)
        let tag = try #require(registry.ensureTag(for: "acct-del"))
        store.setStatus(.ready, account: "acct-del")
        #expect(registry.account(for: tag) == "acct-del")

        let spy = SpyPushRepo()
        let registrar = RouteRegistrar(repository: spy, registry: registry, store: store)
        await registrar.forgetLocal(account: "acct-del")

        #expect(await spy.calls == 0)
        #expect(registry.account(for: tag) == nil)
        #expect(store.status(account: "acct-del") == .pending)
    }

    @Test func deleteAccountAndUnlinkSelfPurgeLocalStateStrictlyAfterOkOnly() async throws {
        let events = Mutex<[AccountLifecycleEvent]>([])
        let hooks = AccountLifecycleHooks()
        hooks.register { event in
            events.withLock { $0.append(event) }
        }

        // Failure case: ZERO lifecycle events emitted.
        let failingTransport = ProxyTransport { request in
            if request.method == "account.delete" {
                throw CoreFailure(code: 28, effect: .none, operationID: request.operationID?.rawValue, reasonCode: "home_node_unreachable")
            }
            throw BridgeError.invalidInput
        }
        let failClient = RamfluxClient(transport: failingTransport)
        let failUpdates = NativeUpdateSource(client: failClient)
        let failSettings = NativeSettingsRepository(client: failClient, nodes: UnavailableNodeRepository(), updates: failUpdates, lifecycle: hooks)
        let failResult = await failSettings.deleteAccount(account: "acct-1", authMode: .reauth, credentials: { _ in nil }, operationID: "op-fail")
        #expect(failResult == .failure(.typedRefusal("home_node_unreachable")))
        #expect(events.withLock { $0 }.isEmpty)

        // Success case: ONLY `.didDeleteOrUnlink` emitted AFTER `Ok` (NEVER `.willLeave` or `.willPurgeMedia`!).
        let seenBody = Mutex<JSONValue?>(nil)
        let okTransport = ProxyTransport { request in
            seenBody.withLock { $0 = request.body }
            if request.method == "account.delete" {
                return .object([
                    "account_id": .string("acct-1"),
                    "operation_id": .string("op-ok"),
                    "deleted": .bool(true),
                    "node_deleted": .bool(true),
                    "central_sync_state": .string("completed"),
                    "username_vacated": .bool(true),
                    "local_erased": .bool(true),
                ])
            }
            if request.method == "device.unlink_self" {
                return .object(["unlinked": .bool(true)])
            }
            throw BridgeError.invalidInput
        }
        let okClient = RamfluxClient(transport: okTransport)
        let okUpdates = NativeUpdateSource(client: okClient)
        let okSettings = NativeSettingsRepository(client: okClient, nodes: UnavailableNodeRepository(), updates: okUpdates, lifecycle: hooks)
        let okResult = await okSettings.deleteAccount(account: "acct-1", authMode: .recoveryPhrase, credentials: { _ in nil }, operationID: "op-ok")
        if case .success(let receipt) = okResult {
            #expect(receipt.deleted)
            #expect(receipt.usernameVacated)
            #expect(receipt.localErased)
        } else {
            Issue.record("expected deleteAccount success, got \(okResult)")
        }
        #expect(seenBody.withLock { $0?["confirmation"] } == .string("acct-1"))
        #expect(seenBody.withLock { $0?["auth_mode"] } == .string("recovery_phrase"))
        #expect(seenBody.withLock { $0?["release_username"] } == .bool(true))
        #expect(seenBody.withLock { $0?["retire_owned_agents"] } == .bool(true))
        #expect(events.withLock { $0 } == [.didDeleteOrUnlink(account: "acct-1")])

        events.withLock { $0.removeAll() }
        let unlinkResult = await okSettings.unlinkSelf(account: "acct-2", allowOfflineForceLocal: false, operationID: "op-unlink")
        if case .failure(let err) = unlinkResult {
            Issue.record("expected unlinkSelf success, got \(err)")
        }
        #expect(seenBody.withLock { $0?["confirmation"] } == .string("acct-2"))
        #expect(seenBody.withLock { $0?["allow_offline_force_local"] } == .bool(false))
        #expect(events.withLock { $0 } == [.didDeleteOrUnlink(account: "acct-2")])
    }

    @Test func accountSessionChangedParsesDeletedRemoteDeletedAndUnlinked() {
        let deletedFrame: JSONValue = .object([
            "method": .string("account.session.changed"),
            "body": .object([
                "local_account_id": .string("acct-1"),
                "state": .string("remote_deleted"),
                "reason": .string("account_deleted"),
            ]),
        ])
        let parsed = NativeUpdateSource.AccountSessionChangedEvent.parse(deletedFrame)
        #expect(parsed == .init(accountID: "acct-1", state: .remoteDeleted, reason: .accountDeleted))
        #expect(parsed?.state.requiresPostDeleteCleanup == true)

        let unlinkedFrame: JSONValue = .object([
            "method": .string("account.session.changed"),
            "body": .object([
                "local_account_id": .string("acct-2"),
                "state": .string("unlinked"),
                "reason": .string("self_unlinked"),
            ]),
        ])
        let unlinked = NativeUpdateSource.AccountSessionChangedEvent.parse(unlinkedFrame)
        #expect(unlinked == .init(accountID: "acct-2", state: .unlinked, reason: .selfUnlinked))
        #expect(unlinked?.state.requiresPostDeleteCleanup == true)
    }
}
