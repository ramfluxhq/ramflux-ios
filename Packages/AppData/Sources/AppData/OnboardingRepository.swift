// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public struct CeremonyMetadata: Equatable, Sendable {
    public let id: String
    public let expiresInMilliseconds: Int64
    public let anchor: String?
    public init(id: String, expiresInMilliseconds: Int64, anchor: String? = nil) { self.id = id; self.expiresInMilliseconds = expiresInMilliseconds; self.anchor = anchor }
}
public protocol OnboardingRepository: Sendable {
    func confirmationUnresolved() async -> Bool
    func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata>
    func showPhrase() async -> RepositoryResult<RecoveryDisplay>
    func hideAndChallenge() async -> RepositoryResult<[Int]>
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord>
    func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata>
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord>
    func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord>
    func cancel() async -> RepositoryResult<Void>
    /// The account's networking state as the SDK reports it now (`account.status`).
    func networking(accountID: String) async -> RepositoryResult<AccountNetworking>
    /// Pre-auth self-service account deletion using a 24-word recovery phrase (`account.delete_with_recovery`).
    /// Sent with `account_id: nil`; phrase flows strictly via the C ABI credential provider (`action: "phrase"`).
    func deleteAccountWithRecovery(homeNodeID: String, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt>
}
public extension OnboardingRepository {
    func networking(accountID: String) async -> RepositoryResult<AccountNetworking> { .failure(.unsupported) }
    func deleteAccountWithRecovery(homeNodeID: String, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> { .failure(.unsupported) }
}
public actor NativeOnboardingRepository: OnboardingRepository {
    private let proxy: SDKProxy
    private let gateway: ProxyGateway
    private var ceremony: AccountCeremony?
    private var recovery = false
    /// The account a recovery ceremony targets; it goes in the envelope of begin, confirm and cancel.
    private var recoveryAccountID: String?
    private var unresolvedConfirmation = false
    private var confirmation: Task<RepositoryResult<AccountRecord>, Never>?
    public func confirmationUnresolved() async -> Bool { unresolvedConfirmation }
    private var display: RecoveryDisplay?
    public init(client: RamfluxClient) {
        proxy = SDKProxy(client: client); gateway = ProxyGateway(proxy: SDKProxy(client: client))
    }
    public func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> {
        guard !unresolvedConfirmation else { return .failure(.outcomeUnknown) }
        guard ceremony == nil else { return .failure(.busy) }
        let ceremony = AccountCeremony(proxy: proxy, kind: .creation); self.ceremony = ceremony; recovery = false
        do {
            var body: [String: JSONValue] = ["display_name": .string(name), "principal_kind": .string("human")]
            if let nodeID { body["node_id"] = .string(nodeID) }
            let result = try await ceremony.begin(context: gateway.context(.accountCreateBegin), body: .object(body))
            return .success(try Self.metadata(ProxyGateway.body(result)))
        } catch { return .failure(Self.failure(error)) }
    }
    public func showPhrase() async -> RepositoryResult<RecoveryDisplay> {
        guard let ceremony, !recovery else { return .failure(.invalidInput) }
        do {
            let value = try RecoveryDisplay(await ceremony.showPhraseOnce(context: gateway.context(.accountCreateShowOnce)))
            display = value; return .success(value)
        } catch { return .failure(Self.failure(error)) }
    }
    public func hideAndChallenge() async -> RepositoryResult<[Int]> {
        guard let ceremony, !recovery else { return .failure(.invalidInput) }
        display?.erase(); display = nil
        do {
            try await ceremony.hidePhrase()
            let body = try ProxyGateway.body(await ceremony.challenge(context: gateway.context(.accountCreateHiddenChallenge)))
            let positions = try ProxyGateway.rows(body, "positions").map { value -> Int in
                guard let number = ProxyGateway.integer(value), (1...24).contains(number) else { throw AppFailure.invalidData }; return Int(number)
            }
            guard positions.count == 3, Set(positions).count == 3 else { throw AppFailure.invalidData }
            return .success(positions)
        } catch { return .failure(Self.failure(error)) }
    }
    public func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        defer { submission.erase() }
        guard let ceremony, !recovery, let fields = submission.take(), fields["words"] != nil, fields["passphrase"] != nil else { return .failure(.invalidInput) }
        return await dispatchConfirmation(ceremony: ceremony, operation: .accountCreateConfirm, account: nil, body: .object([:]), fields: fields)
    }

    public func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> {
        guard !unresolvedConfirmation else { return .failure(.outcomeUnknown) }
        // A recovery that was abandoned (background, back, close) is ended first, awaited, before another one starts.
        if ceremony != nil, recovery { _ = await cancel() }
        guard ceremony == nil else { return .failure(.busy) }
        let first = await startRecovery(accountID: accountID)
        // A begin refused as busy right after a cancel (the SDK writer is still being released) is tried once more.
        if case .failure(.busy) = first {
            try? await Task.sleep(for: .milliseconds(600))
            guard ceremony == nil else { return first }
            return await startRecovery(accountID: accountID)
        }
        return first
    }
    private func startRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> {
        let ceremony = AccountCeremony(proxy: proxy, kind: .recovery); self.ceremony = ceremony; recovery = true; recoveryAccountID = accountID
        // The envelope names the same account as the body: the SDK's app-lock fence admits recovery of a locked account only then.
        do { return .success(try Self.metadata(ProxyGateway.body(await ceremony.begin(context: gateway.context(.accountRecoverBegin, account: accountID), body: .object(["account_id": .string(accountID)]))))) }
        catch {
            // A refused begin leaves no ceremony in the SDK; the next attempt starts again.
            self.ceremony = nil; recoveryAccountID = nil
            return .failure(AppFailure.recoveryRefusal(error) ?? Self.failure(error))
        }
    }
    public func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        defer { submission.erase() }
        guard let ceremony, recovery, let fields = submission.take(), fields["phrase"] != nil, fields["passphrase"] != nil else { return .failure(.invalidInput) }
        return await dispatchConfirmation(ceremony: ceremony, operation: .accountRecoverConfirm, account: recoveryAccountID, body: .object(["confirmed_anchor": .string(anchor)]), fields: fields)
    }
    private func dispatchConfirmation(ceremony: AccountCeremony, operation: SDKOperation, account: String?, body: JSONValue, fields: [String: SecretField]) async -> RepositoryResult<AccountRecord> {
        guard !unresolvedConfirmation else { return .failure(.outcomeUnknown) }
        unresolvedConfirmation = true
        let recovering = recovery
        let task = Task { [gateway] () -> RepositoryResult<AccountRecord> in
            do {
                let result = try await ceremony.confirm(context: gateway.context(operation, account: account), body: body, fields: fields)
                guard case .sealed(let frame) = result else { return .failure(.outcomeUnknown) }
                return .success(try Self.account(ProxyGateway.body(frame)))
            } catch {
                // A recovery refusal the SDK named is definite: it consumed the ceremony, so the next attempt starts at `begin`.
                if recovering, let refusal = AppFailure.recoveryRefusal(error) { return .failure(refusal) }
                return .failure(.outcomeUnknown)
            }
        }
        confirmation = task
        let result = await task.value
        switch result {
        case .success: unresolvedConfirmation = false; self.ceremony = nil
        case .failure(let failure):
            if failure != .outcomeUnknown { unresolvedConfirmation = false; self.ceremony = nil; if recovering { recoveryAccountID = nil } }
        }
        return result
    }

    public func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        defer { submission.erase() }
        guard let fields = submission.take(), fields["passphrase"] != nil else { return .failure(.invalidInput) }
        do {
            return .success(try Self.account(await gateway.call(.accountUnlock, account: accountID, secrets: fields)))
        } catch {
            let failure = AppFailure.mapUnlock(error)
            return .failure(failure == .failed || failure == .invalidData ? .onboardingProtocol : failure)
        }
    }
    public func networking(accountID: String) async -> RepositoryResult<AccountNetworking> {
        do {
            let status = try await gateway.call(.accountStatus, account: accountID)
            guard let value = status["networking"]?.string else { throw AppFailure.invalidData }
            return .success(value == AccountNetworking.live.rawValue ? .live : .networkingPending)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func deleteAccountWithRecovery(homeNodeID: String, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> {
        let trimmed = homeNodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 253 else { return .failure(.invalidInput) }
        do {
            let body: JSONValue = .object([
                "home_node_id": .string(trimmed),
                "release_username": .bool(true),
                "retire_owned_agents": .bool(true),
            ])
            let reply = try await gateway.callAttendedSecret(
                .accountDeleteWithRecovery,
                account: nil,
                body: body,
                operationID: operationID,
                secrets: [:],
                deadline: ProxyGateway.accountDeleteDeadlineMilliseconds,
                credentials: credentials
            )
            let receipt = try NativeSettingsRepository.parseDeleteReceipt(reply, fallbackOperationID: operationID)
            return .success(receipt)
        } catch {
            return .failure(AppFailure.mapAccountDelete(error))
        }
    }
    public func cancel() async -> RepositoryResult<Void> {
        display?.erase(); display = nil
        if let confirmation { _ = await confirmation.value }
        guard let ceremony else { return .success(()) }
        let recovering = recovery, account = recoveryAccountID, gateway = gateway
        // The cancel runs in its own task: a caller that is cancelled (a form closed twice, the scene leaving) must not abort the
        // request that ends the SDK ceremony.
        let ended = await Task { () -> Result<Void, any Error> in
            do { try await ceremony.cancel(context: gateway.context(recovering ? .accountRecoverCancel : .accountCreateCancel, account: recovering ? account : nil)); return .success(()) } catch { return .failure(error) }
        }.value
        switch ended {
        // Clear only the ceremony this call ended: a begin may have replaced it while the cancel was in flight.
        case .success: if self.ceremony === ceremony { self.ceremony = nil; if recovering { recoveryAccountID = nil } }; return .success(())
        case .failure(let error):
            // The SDK drops a recovery ceremony at its next begin and with the connection, so a failed cancel must not keep
            // this side busy for good; a creation ceremony stays held for the retry.
            if recovering, self.ceremony === ceremony { self.ceremony = nil; recoveryAccountID = nil }
            return .failure(Self.failure(error))
        }
    }
    private static func failure(_ error: any Error) -> AppFailure {
        let failure = AppFailure.map(error)
        return failure == .failed || failure == .invalidData ? .onboardingProtocol : failure
    }
    private static func metadata(_ body: JSONValue) throws -> CeremonyMetadata {
        guard let expiry = ProxyGateway.integer(body["expires_in_ms"]), expiry > 0 else { throw AppFailure.invalidData }
        return CeremonyMetadata(id: try ProxyGateway.text(body, "ceremony_id"), expiresInMilliseconds: expiry, anchor: body["account_anchor"]?.string)
    }
    private static func account(_ body: JSONValue) throws -> AccountRecord {
        AccountRecord(id: try ProxyGateway.text(body, "account_id"), displayName: try ProxyGateway.text(body, "display_name"), isLocked: false, networking: body["networking"]?.string.flatMap(AccountNetworking.init(rawValue:)))
    }
    deinit { display?.erase(); confirmation?.cancel() }
}
public struct UnavailableOnboardingRepository: OnboardingRepository {
    public func confirmationUnresolved() async -> Bool { false }
    public init() {}
    public func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    public func showPhrase() async -> RepositoryResult<RecoveryDisplay> { .failure(.sdkUnavailable) }
    public func hideAndChallenge() async -> RepositoryResult<[Int]> { .failure(.sdkUnavailable) }
    public func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    public func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    public func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    public func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    public func cancel() async -> RepositoryResult<Void> { .success(()) }
}
