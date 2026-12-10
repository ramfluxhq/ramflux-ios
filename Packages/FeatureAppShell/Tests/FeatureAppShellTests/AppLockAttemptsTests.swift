// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAppShell

/// An onboarding repository whose unlock is refused with the given failure (the refusal parsing itself is tested in AppData).
private struct WrongCodeRepository: OnboardingRepository {
    let refusal: AppFailure
    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func showPhrase() async -> RepositoryResult<RecoveryDisplay> { .failure(.sdkUnavailable) }
    func hideAndChallenge() async -> RepositoryResult<[Int]> { .failure(.sdkUnavailable) }
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        submission.erase(); return .failure(refusal)
    }
    func cancel() async -> RepositoryResult<Void> { .success(()) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AppLockAttemptsTests {
    private let english = Locale(identifier: "en")
    private func model(_ refusal: AppFailure) -> AppLockModel {
        AppLockModel(repository: WrongCodeRepository(refusal: refusal), settings: UnavailableSettingsRepository(), account: "account-abcd1234efgh", onUnlocked: {}, onRestore: {})
    }
    private func tryCode(_ model: AppLockModel) async {
        model.submit(SensitiveSubmission(values: ["passphrase": "135790"], accountCode: .existing))
        while model.busy || model.failure == nil { await Task.yield() }
    }
    @Test func attemptsLeftFromTheRefusalAreShown() async {
        let model = model(.accountCodeWrong(attemptsLeft: 2))
        await tryCode(model)
        #expect(model.failure == .accountCodeWrong(attemptsLeft: 2))
        #expect(model.failure?.message(locale: english) == "That account code is not right. 2 attempts left.")
    }
    @Test func aWrongCodeWithoutACountShowsThePlainLine() async {
        let model = model(.accountCode(.wrong))
        await tryCode(model)
        #expect(model.failure?.message(locale: english) == "That account code is not right.")
    }
    @Test func theLineClearsWhenTheCodeIsEdited() async {
        let model = model(.accountCodeWrong(attemptsLeft: 2))
        await tryCode(model)
        model.fieldEdited()
        #expect(model.failure == nil)
    }
    @Test func theLineClearsOnTheNextLockStateRead() async {
        let model = model(.accountCodeWrong(attemptsLeft: 2))
        await tryCode(model)
        await model.refresh()
        #expect(model.failure == nil)
    }
}
