// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import Synchronization
import RamfluxCore
@testable import AppData
@testable import FeatureAppShell

private final class FakeBiometricStore: SystemCredentialStoring {
    let biometricKind: BiometricKind
    private let state: Mutex<(hasUnlock: Bool, loadError: SystemCredentialError?)>

    init(kind: BiometricKind = .faceID, hasUnlock: Bool = true, loadError: SystemCredentialError? = nil) {
        self.biometricKind = kind
        self.state = Mutex((hasUnlock, loadError))
    }

    func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError> {
        phrase.erase(); return .success(())
    }
    func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        .failure(.notFound)
    }
    func hasBiometricUnlock(accountID: String) -> Bool {
        state.withLock { $0.hasUnlock }
    }
    func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError> { .success(()) }
    func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError> {
        code.erase(); return .success(())
    }
    func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        if let err = state.withLock({ $0.loadError }) {
            return .failure(err)
        }
        guard let code = AccountCode.generateRandomCode() else { return .failure(.loadFailed) }
        return .success(code)
    }
    func deleteBiometricUnlockCode(accountID: String) {
        state.withLock { $0.hasUnlock = false }
    }
}

private actor UnlockAcceptRepository: OnboardingRepository {
    private(set) var unlockedAccounts: [String] = []
    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func showPhrase() async -> RepositoryResult<RecoveryDisplay> { .failure(.sdkUnavailable) }
    func hideAndChallenge() async -> RepositoryResult<[Int]> { .failure(.sdkUnavailable) }
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        unlockedAccounts.append(accountID)
        submission.erase()
        return .success(AccountRecord(id: accountID, displayName: "Ada", isLocked: false))
    }
    func cancel() async -> RepositoryResult<Void> { .success(()) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor
struct AppLockBiometricTests {
    @Test func biometricUnlockSucceedsAndCallsOnUnlocked() async {
        let store = FakeBiometricStore()
        let repo = UnlockAcceptRepository()
        var unlocked = false
        let model = AppLockModel(repository: repo, settings: UnavailableSettingsRepository(), credentials: store, account: "acct-bio-1", onUnlocked: { unlocked = true }, onRestore: {})
        #expect(model.biometricAvailable)
        #expect(model.biometricKind == .faceID)
        model.unlockWithBiometrics(prompt: "Unlock")
        while model.busy || !unlocked { await Task.yield() }
        #expect(unlocked)
        #expect(model.failure == nil)
        #expect(await repo.unlockedAccounts == ["acct-bio-1"])
    }

    @Test func cancelledBiometricUnlockStaysQuietWithoutError() async {
        let store = FakeBiometricStore(loadError: .cancelled)
        let repo = UnlockAcceptRepository()
        var unlocked = false
        let model = AppLockModel(repository: repo, settings: UnavailableSettingsRepository(), credentials: store, account: "acct-bio-2", onUnlocked: { unlocked = true }, onRestore: {})
        model.unlockWithBiometrics(prompt: "Unlock")
        while model.busy { await Task.yield() }
        #expect(!unlocked)
        #expect(model.failure == nil)
        #expect(model.biometricAvailable)
        #expect(await repo.unlockedAccounts.isEmpty)
    }

    @Test func missingKeychainItemDisablesBiometricButtonAndShowsFallbackError() async {
        let store = FakeBiometricStore(loadError: .notFound)
        let repo = UnlockAcceptRepository()
        let model = AppLockModel(repository: repo, settings: UnavailableSettingsRepository(), credentials: store, account: "acct-bio-3", onUnlocked: {}, onRestore: {})
        model.unlockWithBiometrics(prompt: "Unlock")
        while model.busy || model.biometricAvailable { await Task.yield() }
        #expect(!model.biometricAvailable)
        #expect(model.failure == .unavailableResource(SystemCredentialError.notFound.failureKey))
    }
}
