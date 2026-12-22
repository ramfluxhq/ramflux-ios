// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public struct SettingsSnapshot: Equatable, Sendable {
    public let accountID: String?
    public let displayName: String?
    public let networking: AccountNetworking?
    public let devices: [DeviceRecord]
    public let nodes: [NodeRecord]
    public let retentionSeconds: Int64?
    public let requestPolicy: String?
    /// The device's node list was withheld because another account on this device has its app lock engaged.
    public let nodesWithheldByAppLock: Bool
    /// This device may act for the account (`account.status` `local_device_authorized`). A restored account starts without
    /// that authority: its content is local, and the recovery ceremony brings it back to its node.
    public let localDeviceAuthorized: Bool?
    /// True when this mobile device is the roster primary device (`account.status` `local_device_is_primary`).
    public let localDeviceIsPrimary: Bool
    /// True when self-service account deletion is available from this device (`account.status` `can_delete_account`).
    public let canDeleteAccount: Bool
    /// Account deletion authentication mode advertised by Core (`account.status` `account_delete_mode`).
    public let accountDeleteMode: AccountDeleteMode
    /// Optional machine-readable reason when primary reauth or deletion is unavailable (`account.status` `account_delete_unavailable_reason`).
    public let accountDeleteUnavailableReason: String?
    /// The account was restored here and waits for its node: the recovery ceremony is the way to reconnect it.
    public var needsNetworkingRecovery: Bool { accountID != nil && networking == .networkingPending && localDeviceAuthorized == false }
    public init(accountID: String? = nil, displayName: String? = nil, networking: AccountNetworking? = nil, devices: [DeviceRecord] = [], nodes: [NodeRecord] = [], retentionSeconds: Int64? = nil, requestPolicy: String? = nil, nodesWithheldByAppLock: Bool = false,
                localDeviceAuthorized: Bool? = nil, localDeviceIsPrimary: Bool = false, canDeleteAccount: Bool = false,
                accountDeleteMode: AccountDeleteMode = .unavailable, accountDeleteUnavailableReason: String? = nil) {
        self.accountID = accountID; self.displayName = displayName; self.networking = networking; self.devices = devices; self.nodes = nodes; self.retentionSeconds = retentionSeconds; self.requestPolicy = requestPolicy
        self.nodesWithheldByAppLock = nodesWithheldByAppLock; self.localDeviceAuthorized = localDeviceAuthorized
        self.localDeviceIsPrimary = localDeviceIsPrimary; self.canDeleteAccount = canDeleteAccount
        self.accountDeleteMode = accountDeleteMode; self.accountDeleteUnavailableReason = accountDeleteUnavailableReason
    }
}
public enum SettingsUnavailable: Sendable, Equatable { case openAccount, pairing, connectedServices, diagnosticExport }
public protocol SettingsRepository: Sendable {
    func pending(account: String?) async -> PendingSettingsMutation?
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void>
    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot>
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void>
    /// "Lock now": engages the account's app lock (`account.app_lock.lock`). Refused while the app lock is off.
    func lock(account: String) async -> RepositoryResult<Void>
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void>
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void>
    /// `account.passphrase.rotate`: the current code under `oldPassphrase`, the new one under `passphrase`
    /// (checked with its repeat by `SensitiveSubmission(values:accountCode: .new)`). Not journaled: it carries secrets.
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void>
    func observe(account: String) async -> RepositoryObservation
    func unavailable(_ capability: SettingsUnavailable) -> AppFailure
    /// This account's username status from the username directory (`username.status`), or the status of one
    /// publication when `operationID` names it (the reply of a claim that was still pending).
    func username(account: String, operationID: String?) async -> RepositoryResult<UsernameStatus>
    /// Claims or changes this account's username (`@name` with or without the `@`). The recovery phrase in `phrase`
    /// authorizes the change and is erased on every path. Returns the status once it is committed or aborted, or
    /// still pending when the poll window ends.
    func claimUsername(account: String, name: String, phrase: SensitiveSubmission, operationID: String) async -> RepositoryResult<UsernameStatus>
    /// The app lock of the account (`account.app_lock.state`). Off by default.
    func appLock(account: String) async -> RepositoryResult<AppLockRecord>
    /// Turns the app lock on or off and sets its timeout (`account.app_lock.configure`); returns the state the SDK now reports.
    /// Core asks for the account code through `credentials` only for a weakening change; a refusal is a typed `AppFailure`.
    func configureAppLock(account: String, enabled: Bool, timeoutMilliseconds: UInt64, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AppLockRecord>
    /// Reads open-account messaging reach mode and revision (`account.reach.get`).
    func accountReach(account: String) async -> RepositoryResult<AccountReachState>
    /// Updates open-account messaging reach mode (`account.reach.set`).
    func setAccountReach(account: String, mode: AccountReachMode, expectedRevision: UInt64, operationID: String) async -> RepositoryResult<AccountReachState>
    /// Reads the relay-only call transport setting (`call.settings.get`).
    func callAlwaysRelay(account: String) async -> RepositoryResult<Bool>
    /// Updates the relay-only call transport setting (`call.settings.set`).
    func setCallAlwaysRelay(account: String, alwaysRelay: Bool, operationID: String) async -> RepositoryResult<Bool>
    /// Permanently deletes `account` (`account.delete`) using either `reauth` (primary mobile unlock code via
    /// `credentials`) or `recovery_phrase` (24-word phrase via `credentials`). Local client state is purged ONLY
    /// AFTER the SDK returns `Ok` (never before).
    func deleteAccount(account: String, authMode: AccountDeleteAuthMode, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt>
    /// Unlinks this secondary mobile device from `account` (`device.unlink_self`). Local client state is purged
    /// ONLY AFTER the SDK returns `Ok` (never before).
    func unlinkSelf(account: String, allowOfflineForceLocal: Bool, operationID: String) async -> RepositoryResult<Void>
    /// Exports a sanitized diagnostic bundle (`diag.snapshot`, `diag.export`, validated `diag/*.ndjson`
    /// files, and allowlisted networking/receive telemetry from `account.status`) to a temporary JSON file.
    func exportSanitizedDiagnostics(account: String?) async -> RepositoryResult<URL>
}
public extension SettingsRepository {
    func username(account: String, operationID: String?) async -> RepositoryResult<UsernameStatus> { .failure(.unsupported) }
    func username(account: String) async -> RepositoryResult<UsernameStatus> { await username(account: account, operationID: nil) }
    func claimUsername(account: String, name: String, phrase: SensitiveSubmission, operationID: String) async -> RepositoryResult<UsernameStatus> {
        phrase.erase(); return .failure(.unsupported)
    }
    func appLock(account: String) async -> RepositoryResult<AppLockRecord> { .failure(.unsupported) }
    func configureAppLock(account: String, enabled: Bool, timeoutMilliseconds: UInt64, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AppLockRecord> { .failure(.unsupported) }
    func accountReach(account: String) async -> RepositoryResult<AccountReachState> { .failure(.unsupported) }
    func setAccountReach(account: String, mode: AccountReachMode, expectedRevision: UInt64, operationID: String) async -> RepositoryResult<AccountReachState> { .failure(.unsupported) }
    func callAlwaysRelay(account: String) async -> RepositoryResult<Bool> { .failure(.unsupported) }
    func setCallAlwaysRelay(account: String, alwaysRelay: Bool, operationID: String) async -> RepositoryResult<Bool> { .failure(.unsupported) }
    func deleteAccount(account: String, authMode: AccountDeleteAuthMode, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> { .failure(.unsupported) }
    func unlinkSelf(account: String, allowOfflineForceLocal: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func exportSanitizedDiagnostics(account: String?) async -> RepositoryResult<URL> { .failure(unavailable(.diagnosticExport)) }
}
public struct NativeSettingsRepository: SettingsRepository {
    private let gateway: ProxyGateway
    private let lifecycle: AccountLifecycleHooks
    private let nodes: any NodeRepository
    private let updates: NativeUpdateSource
    /// Whether the build carries a username directory pin. Without one, a directory refusal means "not set up", not "unreachable".
    private let usernameConfigured: Bool
    private let dataRoot: URL?
    private let diagnosticExportDirectory: URL?
    private let diagnosticMaxBundleBytes: Int
    private let journal = RetainedMutation<SettingsMutation, Void>()
    public init(client: RamfluxClient, nodes: any NodeRepository, updates: NativeUpdateSource, lifecycle: AccountLifecycleHooks = AccountLifecycleHooks(), usernameConfigured: Bool = false, dataRoot: URL? = nil) {
        self.init(client: client, nodes: nodes, updates: updates, lifecycle: lifecycle, usernameConfigured: usernameConfigured, dataRoot: dataRoot, diagnosticExportDirectory: nil, diagnosticMaxBundleBytes: SanitizedDiagnosticsExporter.maxBundleBytes)
    }
    init(client: RamfluxClient, nodes: any NodeRepository, updates: NativeUpdateSource, lifecycle: AccountLifecycleHooks = AccountLifecycleHooks(), usernameConfigured: Bool = false, dataRoot: URL?, diagnosticExportDirectory: URL?, diagnosticMaxBundleBytes: Int = SanitizedDiagnosticsExporter.maxBundleBytes) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client)); self.nodes = nodes; self.updates = updates; self.lifecycle = lifecycle; self.usernameConfigured = usernameConfigured
        self.dataRoot = dataRoot; self.diagnosticExportDirectory = diagnosticExportDirectory; self.diagnosticMaxBundleBytes = diagnosticMaxBundleBytes
    }
    private func usernameFailure(_ error: any Error, claiming: Bool) -> AppFailure {
        let failure = AppFailure.mapUsername(error, claiming: claiming)
        if !usernameConfigured, case .unavailableResource("username.unavailable.directory") = failure { return .unavailableResource("username.unavailable.notConfigured") }
        return failure
    }
    public func appLock(account: String) async -> RepositoryResult<AppLockRecord> {
        do { return .success(try await AppLockService(gateway: gateway, stream: updates).state(account: account)) }
        catch { return .failure(AppFailure.map(error)) }
    }
    public func configureAppLock(account: String, enabled: Bool, timeoutMilliseconds: UInt64, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AppLockRecord> {
        do { return .success(try await AppLockService(gateway: gateway, stream: updates).configure(account: account, enabled: enabled, timeoutMilliseconds: timeoutMilliseconds, credentials: credentials, operationID: operationID)) }
        catch { return .failure(AppFailure.map(error)) }
    }
    public func accountReach(account: String) async -> RepositoryResult<AccountReachState> {
        do {
            let body = try await gateway.call(.accountReachGet, account: account)
            return .success(try AccountReachState.parse(body))
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func setAccountReach(account: String, mode: AccountReachMode, expectedRevision: UInt64, operationID: String) async -> RepositoryResult<AccountReachState> {
        do {
            let body = try await gateway.call(
                .accountReachSet,
                account: account,
                body: .object([
                    "mode": .string(mode.rawValue),
                    "expected_revision": .number(Double(expectedRevision)),
                    "operation_id": .string(operationID),
                ]),
                operationID: operationID
            )
            return .success(try AccountReachState.parse(body))
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func callAlwaysRelay(account: String) async -> RepositoryResult<Bool> {
        do {
            let body = try await gateway.call(.callSettingsGet, account: account)
            guard case .bool(let alwaysRelay) = body["always_relay"] else { return .failure(.invalidData) }
            return .success(alwaysRelay)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func setCallAlwaysRelay(account: String, alwaysRelay: Bool, operationID: String) async -> RepositoryResult<Bool> {
        do {
            let body = try await gateway.call(
                .callSettingsSet,
                account: account,
                body: .object(["always_relay": .bool(alwaysRelay)]),
                operationID: operationID
            )
            guard case .bool(let stored) = body["always_relay"] else { return .failure(.invalidData) }
            return .success(stored)
        } catch { return .failure(AppFailure.map(error)) }
    }
    /// Permanently deletes `account` via `account.delete`. Credentials flow strictly via the C ABI credential
    /// provider (`action: "unlock"` or `"phrase"`). NEVER purges local state or push routes before the SDK returns `Ok`.
    public func deleteAccount(account: String, authMode: AccountDeleteAuthMode, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> {
        do {
            let body: JSONValue = .object([
                "confirmation": .string(account),
                "auth_mode": .string(authMode.rawValue),
                "release_username": .bool(true),
                "retire_owned_agents": .bool(true),
            ])
            let reply = try await gateway.callAttendedSecret(
                .accountDelete,
                account: account,
                body: body,
                operationID: operationID,
                secrets: [:],
                deadline: ProxyGateway.accountDeleteDeadlineMilliseconds,
                credentials: credentials
            )
            let receipt = try Self.parseDeleteReceipt(reply, fallbackOperationID: operationID)
            guard receipt.deleted else { return .failure(.outcomeUnknown) }
            // Strictly post-Ok local-only cleanup (never calls `device.push_route.set(null)`).
            await lifecycle.notify(.didDeleteOrUnlink(account: account))
            return .success(receipt)
        } catch {
            return .failure(AppFailure.mapAccountDelete(error))
        }
    }
    /// Unlinks this secondary mobile device via `device.unlink_self`. NEVER purges local state or push routes
    /// before the SDK returns `Ok`.
    public func unlinkSelf(account: String, allowOfflineForceLocal: Bool, operationID: String) async -> RepositoryResult<Void> {
        do {
            let body: JSONValue = .object([
                "confirmation": .string(account),
                "allow_offline_force_local": .bool(allowOfflineForceLocal),
            ])
            _ = try await gateway.call(
                .deviceUnlinkSelf,
                account: account,
                body: body,
                operationID: operationID,
                deadline: ProxyGateway.unlinkSelfDeadlineMilliseconds
            )
            // Strictly post-Ok local-only cleanup (never calls `device.push_route.set(null)`).
            await lifecycle.notify(.didDeleteOrUnlink(account: account))
            return .success(())
        } catch {
            return .failure(AppFailure.mapAccountDelete(error))
        }
    }
    static func parseDeleteReceipt(_ body: JSONValue, fallbackOperationID: String) throws -> AccountDeleteReceipt {
        let deleted = body["deleted"]?.bool ?? false
        guard deleted else { throw AppFailure.outcomeUnknown }
        return AccountDeleteReceipt(
            accountID: body["account_id"]?.string,
            accountAnchor: body["account_anchor"]?.string,
            operationID: body["operation_id"]?.string ?? fallbackOperationID,
            deleted: deleted,
            nodeDeleted: body["node_deleted"]?.bool ?? true,
            centralSyncState: body["central_sync_state"]?.string ?? "completed",
            usernameVacated: body["username_vacated"]?.bool ?? false,
            cooldownUntil: ProxyGateway.integer(body["cooldown_until"]),
            localErased: body["local_erased"]?.bool ?? false
        )
    }
    public func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> {
        let savedNodes: [NodeRecord], withheld: Bool
        switch await nodes.listUnlessAppLocked() {
        case .success(let rows?): savedNodes = rows; withheld = false
        // The node list belongs to the device, not to an account: the core refuses it (`app_locked`) while any account on this
        // device has its app lock engaged. For an open account that is another account's lock, so its pages read on without
        // the node list; the account-scoped reads below say whether this account itself is locked. Only that reason is read
        // this way: any other refusal (a revoked device, a fenced account) is shown.
        case .success(nil) where account != nil: savedNodes = []; withheld = true
        case .success(nil): return .failure(.locked)
        case .failure(let failure): return .failure(failure)
        }
        guard let account else { return .success(SettingsSnapshot(nodes: savedNodes)) }
        do {
            let status = try await gateway.call(.accountStatus, account: account)
            let directory = try await gateway.call(.deviceList, account: account)
            let config = try await gateway.call(.accountConfigGet, account: account)
            let policy = try await gateway.call(.contactRequestsPolicyGet, account: account)
            let devices = try ProxyGateway.rows(directory, "devices").map { row in
                guard let local = row["is_local"]?.bool else { throw AppFailure.invalidData }
                let primary = row["is_primary"]?.bool ?? false
                let capabilities = try ProxyGateway.rows(row, "capability_scope").map { value -> String in guard let value = value.string else { throw AppFailure.invalidData }; return value }
                let rawLabel = row["label"]?.string ?? row["device_label"]?.string ?? row["device_name"]?.string
                let label = rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
                let platform = row["platform"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                return DeviceRecord(
                    id: try ProxyGateway.text(row, "device_id"),
                    isLocal: local,
                    capabilities: capabilities,
                    isPrimary: primary,
                    label: label?.isEmpty == false ? label : nil,
                    platform: platform?.isEmpty == false ? platform : nil
                )
            }
            guard Set(devices.map(\.id)).count == devices.count else { throw AppFailure.invalidData }
            let localDeviceIsPrimary = status["local_device_is_primary"]?.bool ?? devices.first(where: \.isLocal)?.isPrimary ?? false
            let canDeleteAccount = status["can_delete_account"]?.bool ?? false
            let accountDeleteMode = status["account_delete_mode"]?.string.flatMap(AccountDeleteMode.init(rawValue:)) ?? .unavailable
            let accountDeleteUnavailableReason = status["account_delete_unavailable_reason"]?.string
            return .success(SettingsSnapshot(accountID: account, displayName: status["display_name"]?.string, networking: status["networking"]?.string.flatMap(AccountNetworking.init(rawValue:)), devices: devices, nodes: savedNodes,
                retentionSeconds: ProxyGateway.integer(config["offline_retention_secs"]), requestPolicy: policy["contact_requests"]?.string, nodesWithheldByAppLock: withheld,
                localDeviceAuthorized: status["local_device_authorized"]?.bool, localDeviceIsPrimary: localDeviceIsPrimary, canDeleteAccount: canDeleteAccount,
                accountDeleteMode: accountDeleteMode, accountDeleteUnavailableReason: accountDeleteUnavailableReason))
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func pending(account: String?) async -> PendingSettingsMutation? {
        guard let entry = await journal.snapshot(scope: account ?? "@device"), entry.unresolved else { return nil }
        return PendingSettingsMutation(change: entry.arguments, operationID: entry.operationID)
    }
    public func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> {
        await journal.run(scope: account ?? "@device", arguments: change, operationID: operationID) {
            do {
                if case .setDefault(let node) = change { return await nodes.setDefault(node, operationID: operationID) }
                guard let account else { return .failure(.invalidInput) }
                switch change {
                case .revoke(let device):
                    guard !device.isLocal, !device.isPrimary else { return .failure(.invalidInput) }
                    _ = try await gateway.call(.deviceRevoke, account: account, body: .object(["device_id": .string(device.id)]), operationID: operationID)
                case .retention(let seconds):
                    guard (3600...604800).contains(seconds) else { return .failure(.invalidInput) }
                    _ = try await gateway.call(.accountConfigSet, account: account, body: .object(["offline_retention_secs": .number(Double(seconds))]), operationID: operationID)
                case .requestPolicy(let autoAccept): _ = try await gateway.call(.contactRequestsPolicySet, account: account, body: .object(["contact_requests": .string(autoAccept ? "auto_accept" : "manual")]), operationID: operationID)
                case .lock:
                    // "Lock now" engages the app lock (`account.app_lock.lock`); the client offers no other lock (one lock
                    // concept). Account-scoped stores drop decoded plaintext before the SDK closes the account.
                    await lifecycle.notify(.willAppLock(account: account))
                    _ = try await AppLockService(gateway: gateway, stream: updates).lock(account: account, operationID: operationID)
                case .signOut:
                    // Sign-out purges the account's media (transfers, imports, staged and stored files) like a removal.
                    await lifecycle.notify(.willLeave(account: account))
                    await lifecycle.notify(.willPurgeMedia(account: account))
                    await lifecycle.notify(.willLock(account: account))
                    _ = try await gateway.call(.accountSignOut, account: account, operationID: operationID)
                case .removeLocal:
                    // The SDK closes an open account before erasing it; the confirmation is the account id.
                    await lifecycle.notify(.willLeave(account: account))
                    await lifecycle.notify(.willPurgeMedia(account: account))
                    await lifecycle.notify(.willLock(account: account))
                    let body = try await gateway.call(.accountRemoveLocal, account: account, body: .object(["confirmation": .string(account)]), operationID: operationID)
                    guard body["removed"]?.bool == true else { return .failure(.outcomeUnknown) }
                    // Erased in the SDK: drop what the client holds for the account (drafts, queued sends, media, decoded images).
                    await lifecycle.notify(.willRemove(account: account))
                case .setDefault: break
                }
                return .success(())
            } catch { return .failure(AppFailure.map(error)) }
        }
    }
    public func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { await mutate(account: account, change: .revoke(device), operationID: operationID) }
    public func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { await mutate(account: account, change: .retention(seconds), operationID: operationID) }
    public func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { await mutate(account: account, change: .requestPolicy(autoAccept: autoAccept), operationID: operationID) }
    public func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> {
        defer { credentials.erase() }
        if let issue = credentials.accountCodeIssue { return .failure(.accountCode(issue)) }
        guard let fields = credentials.take(), let current = fields["old_passphrase"], let next = fields["passphrase"] else { return .failure(.invalidInput) }
        do { _ = try await gateway.call(.accountPassphraseRotate, account: account, operationID: operationID, secrets: ["old_passphrase": current, "new_passphrase": next]); return .success(()) }
        catch { return .failure(AppFailure.map(error)) }
    }
    public func username(account: String, operationID: String?) async -> RepositoryResult<UsernameStatus> {
        do {
            let body = try await gateway.call(.usernameStatus, account: account, body: operationID.map { .object(["operation_id": .string($0)]) } ?? .object([:]))
            return .success(try UsernameStatus.parse(body))
        } catch { EventDiagnostics.failed("username.status", error); return .failure(usernameFailure(error, claiming: false)) }
    }
    /// The claim: `username.mutate` prepare (the draft operation stays admitted), authorization with the recovery phrase
    /// through the C ABI, release of the draft, then submit and a status poll (2 s steps, 30 s). The phrase is erased
    /// on every path, including a claim cancelled before it runs.
    public func claimUsername(account: String, name: String, phrase: SensitiveSubmission, operationID: String) async -> RepositoryResult<UsernameStatus> {
        defer { phrase.erase() }
        guard let query = UsernameInput.name(name) else { return .failure(.invalidInput) }
        let change: JSONValue = .object(["change": .string("set"), "name": .string(query)])
        do {
            let prepared = try await prepareClaim(account: account, change: change, operationID: operationID)
            let draft = prepared.operation
            // Backstop only: the draft is released as soon as authorization returns, and release is idempotent.
            defer { draft.release() }
            guard let drafted = prepared.response["draft"], drafted != .null else {
                return .success(try UsernameStatus.parse(prepared.response["status"] ?? .null))
            }
            guard let fields = phrase.take(), case .text(let words)? = fields["phrase"] else { return .failure(.invalidInput) }
            let publicRequest: JSONValue = .object(["account_id": .string(account), "request_id": .string(String(draft.requestID)),
                "draft": drafted, "expected_change": change])
            let signed = try await gateway.proxy.client.authorizeUsername(draft, publicRequest: publicRequest, phrase: words)
            draft.release()
            return try await submitClaim(account: account, signed: signed, operationID: operationID)
        } catch { EventDiagnostics.failed("username.mutate", error); return .failure(usernameFailure(error, claiming: true)) }
    }
    private func prepareClaim(account: String, change: JSONValue, operationID: String) async throws -> (response: JSONValue, operation: UsernameDraftOperation) {
        let context = try gateway.context(.usernameMutate, account: account, operationID: operationID)
        let body: JSONValue = .object(["phase": .string("prepare"), "change": change])
        let request = try CoreRequest(method: SDKOperation.usernameMutate.rawValue, sdkAPI: SDKOperation.usernameMutate.capability, accountID: account,
            operationID: context.operationID, body: body, deadlineUnixMilliseconds: context.deadlineUnixMilliseconds)
        return try await gateway.proxy.client.prepareUsername(request)
    }
    private func submitClaim(account: String, signed: JSONValue, operationID: String) async throws -> RepositoryResult<UsernameStatus> {
        let operationNode: JSONValue? = signed["operation"]
        let bodyNode: JSONValue? = operationNode?["body"]
        let signedOperation: String? = bodyNode?["operation_id"]?.string
        let submitBody: JSONValue = .object(["phase": .string("submit"), "signed": signed])
        let submitted: JSONValue
        do { submitted = try await gateway.call(.usernameMutate, account: account, body: submitBody, operationID: operationID) }
        catch {
            // A lost submit reply is reconciled with the publication's status before the failure is shown.
            if let signedOperation, case .success(let status) = await username(account: account, operationID: signedOperation), status.state != .empty {
                return .success(status)
            }
            throw error
        }
        var status = try UsernameStatus.parse(submitted)
        guard let operation = signedOperation ?? status.operationID else { return .success(status) }
        let deadline = Date().addingTimeInterval(30)
        while status.state == .pending, Date() < deadline {
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return .success(status) }
            let body = try await gateway.call(.usernameStatus, account: account, body: .object(["operation_id": .string(operation)]))
            status = try UsernameStatus.parse(body)
        }
        return .success(UsernameStatus(state: status.state, name: status.name, operationID: operation))
    }
    public func lock(account: String) async -> RepositoryResult<Void> { await mutate(account: account, change: .lock, operationID: await pending(account: account)?.operationID ?? UUID().uuidString) }
    public func observe(account: String) async -> RepositoryObservation {
        await updates.observe(account: account, filter: ObservationFilter(domains: [.account, .avatars]))
    }
    public func exportSanitizedDiagnostics(account: String?) async -> RepositoryResult<URL> {
        guard let dataRoot else { return .failure(unavailable(.diagnosticExport)) }
        do {
            let fileURL = try await SanitizedDiagnosticsExporter.export(
                gateway: gateway,
                dataRoot: dataRoot,
                account: account,
                exportDirectory: diagnosticExportDirectory ?? SanitizedDiagnosticsExporter.defaultExportDirectory(),
                maxBundleBytes: diagnosticMaxBundleBytes
            )
            return .success(fileURL)
        } catch let failure as AppFailure {
            return .failure(failure)
        } catch {
            EventDiagnostics.failed("diag.export", error)
            return .failure(AppFailure.map(error))
        }
    }
    public func unavailable(_ capability: SettingsUnavailable) -> AppFailure { Self.refusal(capability) }
    static func refusal(_ capability: SettingsUnavailable) -> AppFailure {
        switch capability {
        case .openAccount: .unavailableResource("settings.unavailable.openAccount")
        case .pairing: .unavailableResource("settings.unavailable.pairing")
        case .connectedServices: .unavailableResource("settings.unavailable.connectedServices")
        case .diagnosticExport: .unavailableResource("settings.unavailable.diagnosticExport")
        }
    }
}
public struct UnavailableSettingsRepository: SettingsRepository {
    public init() {}
    public func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { .failure(.sdkUnavailable) }
    public func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func lock(account: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { credentials.erase(); return .failure(.sdkUnavailable) }
    public func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
    public func unavailable(_ capability: SettingsUnavailable) -> AppFailure { NativeSettingsRepository.refusal(capability) }
}

public extension SettingsRepository {
    func pending(account: String?) async -> PendingSettingsMutation? { nil }
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> {
        guard let account else { return .failure(.invalidInput) }
        switch change { case .revoke(let device): return await revoke(account: account, device: device, operationID: operationID)
        case .retention(let seconds): return await retention(account: account, seconds: seconds, operationID: operationID)
        case .requestPolicy(let autoAccept): return await setRequestPolicy(account: account, autoAccept: autoAccept, operationID: operationID)
        case .lock: return await lock(account: account)
        case .setDefault, .signOut, .removeLocal: return .failure(.unsupported) }
    }
}
