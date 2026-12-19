// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
import RamfluxCore
@testable import FeatureOnboarding

private actor RecoveryDeleteFakeRepo: OnboardingRepository, NodeRepository {
    var lastHomeNodeID: String?
    var receivedPhraseBytes = 0
    var result: RepositoryResult<AccountDeleteReceipt> = .success(AccountDeleteReceipt(accountAnchor: "anchor-1", operationID: "op-rec-1", localErased: false))

    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> { .failure(.unsupported) }
    func showPhrase() async -> RepositoryResult<RecoveryDisplay> { .failure(.unsupported) }
    func hideAndChallenge() async -> RepositoryResult<[Int]> { .failure(.unsupported) }
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.unsupported) }
    func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> { .failure(.unsupported) }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.unsupported) }
    func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.unsupported) }
    func cancel() async -> RepositoryResult<Void> { .success(()) }
    func list() async -> RepositoryResult<[NodeRecord]> {
        .success([NodeRecord(id: "vd2", origin: "https://vd2-rf.sylvode.org:8443", isDefault: true, isConfirmed: true)])
    }
    func inspect(_ origin: String) async -> RepositoryResult<NodeRecord> { .failure(.unsupported) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func trust(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func deleteAccountWithRecovery(homeNodeID: String, credentials: @escaping CredentialAsk, operationID: String) async -> RepositoryResult<AccountDeleteReceipt> {
        lastHomeNodeID = homeNodeID
        if let secret = await credentials(.phrase) {
            receivedPhraseBytes = (try? secret.consume { $0.count }) ?? 0
        }
        return result
    }
}

@MainActor @Suite struct RecoveryDeleteOnboardingTests {
    @Test func preAuthRecoveryDeleteSubmitsHomeNodeAndPhraseViaCredentialProvider() async {
        let repo = RecoveryDeleteFakeRepo()
        let vm = OnboardingViewModel(repository: repo, nodes: repo, state: OnboardingState(stage: .welcome), emit: { _ in })
        vm.send(.appeared); await vm.settle()
        vm.send(.deleteAccountWithRecovery)
        #expect(vm.state.stage == .deleteWithRecovery)
        #expect(vm.state.recoveryDeleteNodeID == "vd2")

        vm.send(.submitRecoveryDelete(SensitiveSubmission(values: ["phrase": "word1 word2 word3"])))
        await vm.settle()

        #expect(await repo.lastHomeNodeID == "vd2")
        #expect(await repo.receivedPhraseBytes == "word1 word2 word3".utf8.count)
        #expect(vm.state.recoveryDeleteDone == true)
        #expect(vm.state.failure == nil)
    }

    @Test func termsAcceptanceTogglesCleanlyOnCreateAccount() {
        let repo = RecoveryDeleteFakeRepo()
        let vm = OnboardingViewModel(repository: repo, nodes: repo, state: OnboardingState(stage: .create), emit: { _ in })
        #expect(vm.state.termsAccepted == false)
        vm.send(.setTermsAccepted(true))
        #expect(vm.state.termsAccepted == true)
        vm.send(.setTermsAccepted(false))
        #expect(vm.state.termsAccepted == false)
    }
}
