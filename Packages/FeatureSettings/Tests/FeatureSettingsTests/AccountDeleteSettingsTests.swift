// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import AppData
import RamfluxCore
@testable import FeatureSettings

private actor DeleteFakeSettingsRepo: SettingsRepository {
    var snapshotValue: SettingsSnapshot
    var deleteResult: RepositoryResult<AccountDeleteReceipt>
    var unlinkResult: RepositoryResult<Void>
    var lastAuthMode: AccountDeleteAuthMode?
    var lastCredentialAction: CredentialAction?
    var receivedSecretLength = 0
    var lastAllowOfflineForceLocal: Bool?

    init(snapshot: SettingsSnapshot,
         deleteResult: RepositoryResult<AccountDeleteReceipt> = .success(AccountDeleteReceipt(accountID: "acct-1", operationID: "op-1")),
         unlinkResult: RepositoryResult<Void> = .success(())) {
        self.snapshotValue = snapshot
        self.deleteResult = deleteResult
        self.unlinkResult = unlinkResult
    }
    func setDeleteResult(_ result: RepositoryResult<AccountDeleteReceipt>) { deleteResult = result }
    func setUnlinkResult(_ result: RepositoryResult<Void>) { unlinkResult = result }
    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { .success(snapshotValue) }
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .success(()) }
    func lock(account: String) async -> RepositoryResult<Void> { .success(()) }
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .success(()) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .success(()) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { credentials.erase(); return .success(()) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { _ in }) }
    nonisolated func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .unsupported }
    func deleteAccount(account: String, authMode: AccountDeleteAuthMode, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> {
        lastAuthMode = authMode
        let expected: CredentialAction = authMode == .reauth ? .unlock : .phrase
        lastCredentialAction = expected
        if let secret = await credentials(expected) {
            receivedSecretLength = (try? secret.consume { $0.count }) ?? 0
        }
        return deleteResult
    }
    func unlinkSelf(account: String, allowOfflineForceLocal: Bool, operationID: String) async -> RepositoryResult<Void> {
        lastAllowOfflineForceLocal = allowOfflineForceLocal
        return unlinkResult
    }
}

private struct BiometricStubStore: SystemCredentialStoring {
    let available: Bool
    let code: String?
    var biometricKind: BiometricKind { available ? .faceID : .none }
    func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError> { phrase.erase(); return .success(()) }
    func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError> { .failure(.notFound) }
    func hasBiometricUnlock(accountID: String) -> Bool { available && code != nil }
    func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError> { available ? .success(()) : .failure(.notAvailable) }
    func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError> { code.erase(); return .success(()) }
    func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        guard let code else { return .failure(.authenticationFailed) }
        guard let bytes = try? Array(code.utf8).withUnsafeBytes({ try SecretBytes(copying: $0) }) else { return .failure(.loadFailed) }
        return .success(bytes)
    }
    func deleteBiometricUnlockCode(accountID: String) {}
}

@MainActor @Suite struct AccountDeleteSettingsTests {
    @Test func primaryMobileUsesRouteABiometricsAndHangsUpCallsBeforeDelete() async {
        let snapshot = SettingsSnapshot(accountID: "acct-1", displayName: "Ada", localDeviceIsPrimary: true, canDeleteAccount: true, accountDeleteMode: .primaryReauth)
        let repo = DeleteFakeSettingsRepo(snapshot: snapshot)
        var events: [SettingsEvent] = []
        var preparedCount = 0
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(),
            credentials: BiometricStubStore(available: true, code: "482915"),
            beforeDestructiveAccountAction: { preparedCount += 1 },
            account: "acct-1",
            state: SettingsState(route: .account),
            emit: { events.append($0) }
        )
        vm.send(.appeared); await vm.settle()
        vm.send(.requestDeleteAccount)
        #expect(vm.state.deleteAccount?.flow == .primaryReauth)

        vm.send(.confirmDeleteAccountPrimary(biometricPrompt: "Confirm"))
        await vm.settle()

        #expect(preparedCount == 1)
        #expect(await repo.lastAuthMode == .reauth)
        #expect(await repo.lastCredentialAction == .unlock)
        #expect(await repo.receivedSecretLength == 6)
        #expect(vm.state.deleteAccount == nil)
        #expect(events.contains(.deleted("Ada")))
    }

    @Test func exhaustedUnlockOffersRecoveryPhraseFallbackAndPhraseDeletesAccount() async {
        let snapshot = SettingsSnapshot(accountID: "acct-1", displayName: "Ada", localDeviceIsPrimary: true, canDeleteAccount: true, accountDeleteMode: .primaryReauth)
        let repo = DeleteFakeSettingsRepo(snapshot: snapshot, deleteResult: .failure(.accountCode(.attemptsExhausted)))
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(),
            credentials: BiometricStubStore(available: true, code: "482915"),
            account: "acct-1",
            state: SettingsState(route: .account),
            emit: { events.append($0) }
        )
        vm.send(.appeared); await vm.settle()
        vm.send(.requestDeleteAccount)
        vm.send(.confirmDeleteAccountPrimary(biometricPrompt: "Confirm"))
        await vm.settle()

        #expect(vm.state.deleteAccount?.recommendRecoveryPhraseFallback == true)
        #expect(vm.state.failure == .accountCode(.attemptsExhausted))

        await repo.setDeleteResult(.success(AccountDeleteReceipt(accountID: "acct-1", operationID: "op-2")))
        vm.send(.switchDeleteAuthFlow(.recoveryPhrase))
        #expect(vm.state.deleteAccount?.flow == .recoveryPhrase)
        vm.send(.submitDeleteAccountPhrase(SensitiveSubmission(values: ["phrase": "alpha bravo charlie delta"])))
        await vm.settle()

        #expect(await repo.lastAuthMode == .recoveryPhrase)
        #expect(await repo.lastCredentialAction == .phrase)
        #expect(await repo.receivedSecretLength == "alpha bravo charlie delta".utf8.count)
        #expect(events.contains(.deleted("Ada")))
    }

    @Test func secondaryMobileOffersUnlinkSelfAndOfflineForceLocalFallback() async {
        let snapshot = SettingsSnapshot(accountID: "acct-sec", displayName: "Ada", localDeviceIsPrimary: false, canDeleteAccount: true, accountDeleteMode: .recoveryPhraseOnly)
        let repo = DeleteFakeSettingsRepo(snapshot: snapshot, unlinkResult: .failure(.typedRefusal("home_node_unreachable")))
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(),
            account: "acct-sec",
            state: SettingsState(route: .account),
            emit: { events.append($0) }
        )
        vm.send(.appeared); await vm.settle()
        vm.send(.requestDeleteAccount)
        #expect(vm.state.deleteAccount?.flow == .recoveryPhrase)
        vm.send(.cancelDeleteAccount)

        vm.send(.requestUnlinkSelf)
        #expect(vm.state.confirmingUnlinkSelf)
        vm.send(.confirmUnlinkSelf(allowOfflineForceLocal: false))
        await vm.settle()
        #expect(vm.state.unlinkSelfOfflineForceOffered == true)
        #expect(await repo.lastAllowOfflineForceLocal == false)

        await repo.setUnlinkResult(.success(()))
        vm.send(.confirmUnlinkSelf(allowOfflineForceLocal: true))
        await vm.settle()
        #expect(await repo.lastAllowOfflineForceLocal == true)
        #expect(events.contains(.unlinked("Ada")))
    }
}
