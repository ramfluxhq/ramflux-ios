// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import Synchronization
import RamfluxCore
@testable import AppData
@testable import FeatureOnboarding

private let sampleWords = [
    "abandon", "ability", "able", "about", "above", "absent",
    "absorb", "abstract", "absurd", "abuse", "access", "accident",
    "account", "accuse", "achieve", "acid", "acoustic", "acquire",
    "across", "act", "action", "actor", "actress", "actual",
]

private func makeSampleDisplay() throws -> RecoveryDisplay {
    let phrase = sampleWords.joined(separator: " ")
    let frame = Array("{\"code\":0,\"response\":{\"ok\":true,\"body\":{\"phrase\":\"\(phrase)\"}}}".utf8)
    let secret = try frame.withUnsafeBytes { try SecretBytes(copying: $0) }
    return try RecoveryDisplay(secret)
}

private actor PolishOnboardingRepo: OnboardingRepository, NodeRepository {
    let positions: [Int]
    private(set) var confirmCalls = 0
    private(set) var lastConfirmHadWords = false
    private(set) var recoveryConfirmCalls = 0
    private(set) var lastRecoveryHadPhrase = false
    private(set) var showCalls = 0
    private(set) var hideCalls = 0
    private(set) var cancelCalls = 0

    init(positions: [Int] = [4, 12, 19]) { self.positions = positions }

    func list() -> RepositoryResult<[NodeRecord]> {
        .success([NodeRecord(id: "node-1", origin: "https://node.example", isDefault: true, enabled: true, isConfirmed: true, pinSource: "operator")])
    }
    func inspect(_ origin: String) -> RepositoryResult<NodeRecord> { .failure(.unsupported) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func setDefault(_ node: NodeRecord, operationID: String) -> RepositoryResult<Void> { .success(()) }

    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) -> RepositoryResult<CeremonyMetadata> {
        .success(CeremonyMetadata(id: "ceremony-1", expiresInMilliseconds: 60_000))
    }
    func showPhrase() -> RepositoryResult<RecoveryDisplay> {
        showCalls += 1
        do { return .success(try makeSampleDisplay()) } catch { return .failure(.localFailure) }
    }
    func hideAndChallenge() -> RepositoryResult<[Int]> {
        hideCalls += 1
        return .success(positions)
    }
    func confirm(_ submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> {
        confirmCalls += 1
        lastConfirmHadWords = submission.hasWords
        submission.erase()
        return .success(AccountRecord(id: "acct-created-1", displayName: "Ada", isLocked: false, networking: .live))
    }
    func beginRecovery(accountID: String) -> RepositoryResult<CeremonyMetadata> {
        .success(CeremonyMetadata(id: "rec-1", expiresInMilliseconds: 60_000, anchor: "anchor-1"))
    }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> {
        recoveryConfirmCalls += 1
        lastRecoveryHadPhrase = submission.hasPhrase
        submission.erase()
        return .success(AccountRecord(id: "acct-rec-1", displayName: "Ada", isLocked: false, networking: .live))
    }
    func unlock(accountID: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> {
        submission.erase()
        return .success(AccountRecord(id: accountID, displayName: "Ada", isLocked: false, networking: .live))
    }
    func cancel() -> RepositoryResult<Void> {
        cancelCalls += 1
        return .success(())
    }
}

private final class PolishCredentialStore: SystemCredentialStoring {
    let biometricKind: BiometricKind
    struct StoreState: Sendable {
        var savedPhrases: [String: [UInt8]] = [:]
        var savedBiometricCodes: [String: [UInt8]] = [:]
        var authResult: Result<Void, SystemCredentialError> = .success(())
        var authCalls = 0
        var savePhraseResult: Result<Void, SystemCredentialError> = .success(())
    }
    let storage: Mutex<StoreState>
    let saveGate: MutationGate?
    let authGate: MutationGate?

    init(kind: BiometricKind = .faceID, saveGate: MutationGate? = nil, authGate: MutationGate? = nil) {
        self.biometricKind = kind
        self.saveGate = saveGate
        self.authGate = authGate
        self.storage = Mutex(StoreState())
    }

    func setAuthResult(_ next: Result<Void, SystemCredentialError>) {
        storage.withLock { $0.authResult = next }
    }

    func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError> {
        if let saveGate { await saveGate.wait() }
        let outcome = storage.withLock { $0.savePhraseResult }
        guard case .success = outcome else { phrase.erase(); return outcome }
        guard let bytes = try? phrase.consume({ Array($0) }) else { return .failure(.saveFailed) }
        storage.withLock { $0.savedPhrases[accountName] = bytes }
        return .success(())
    }

    func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        let bytes: [UInt8]? = storage.withLock { state in
            if let hint = accountHint, let exact = state.savedPhrases[hint] { return exact }
            return state.savedPhrases.values.first
        }
        guard let bytes, let secret = try? bytes.withUnsafeBytes({ try SecretBytes(copying: $0) }) else {
            return .failure(.notFound)
        }
        return .success(secret)
    }

    func hasBiometricUnlock(accountID: String) -> Bool {
        storage.withLock { $0.savedBiometricCodes[accountID] != nil }
    }

    var authCalls: Int {
        storage.withLock { $0.authCalls }
    }

    func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError> {
        if let authGate { await authGate.wait() }
        return storage.withLock { state in
            state.authCalls += 1
            return state.authResult
        }
    }

    func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError> {
        guard let bytes = try? code.consume({ Array($0) }) else { return .failure(.saveFailed) }
        storage.withLock { $0.savedBiometricCodes[accountID] = bytes }
        return .success(())
    }

    func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        let bytes = storage.withLock { $0.savedBiometricCodes[accountID] }
        guard let bytes, let secret = try? bytes.withUnsafeBytes({ try SecretBytes(copying: $0) }) else {
            return .failure(.notFound)
        }
        return .success(secret)
    }

    func deleteBiometricUnlockCode(accountID: String) {
        storage.withLock { _ = $0.savedBiometricCodes.removeValue(forKey: accountID) }
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor
struct OnboardingPolishTests {
    @Test func shuffledChipVerificationGuardsMismatchWithoutBurningCeremonyThenZeroizesBuffer() async throws {
        let repo = PolishOnboardingRepo(positions: [4, 12, 19])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .none)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, emit: { _ in })

        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()
        #expect(model.state.stage == .savePhrase)
        #expect(!model.state.phraseRevealed)

        // Reveal privacy veil -> fetches phrase and reveals it.
        model.send(.revealPhrase); await model.settle()
        #expect(model.state.phraseRevealed)
        #expect(model.state.displayID != nil)

        // Conceal privacy veil -> hides without destroying display.
        model.send(.concealPhrase)
        #expect(!model.state.phraseRevealed)
        #expect(model.state.displayID != nil)

        // "I've Written It Down" -> snapshots 24 words, calls hideAndChallenge, builds 12-word shuffled chip pool.
        model.send(.hidePhrase); await model.settle()
        #expect(model.state.stage == .confirmPhrase)
        #expect(model.state.positions == [4, 12, 19])
        #expect(model.state.chipPoolCount == 12)
        #expect(slot.hasVolatileSnapshot)

        // Map each chip index to its underlying word strictly inside the test to verify pool composition.
        var chipWords: [Int: String] = [:]
        for idx in 0..<12 {
            slot.withChipWordBytes(at: idx) { raw in
                chipWords[idx] = String(decoding: raw, as: UTF8.self)
            }
        }
        #expect(chipWords.count == 12)
        #expect(Set(chipWords.values).count == 12)
        let target1 = sampleWords[3]  // position 4
        let target2 = sampleWords[11] // position 12
        let target3 = sampleWords[18] // position 19
        let idx1 = try #require(chipWords.first(where: { $0.value == target1 })?.key)
        let idx2 = try #require(chipWords.first(where: { $0.value == target2 })?.key)
        let idx3 = try #require(chipWords.first(where: { $0.value == target3 })?.key)
        let decoy = try #require(chipWords.first(where: { ![idx1, idx2, idx3].contains($0.key) })?.key)

        // Deliberate mismatch on slot 1: pre-submit guard catches it without calling Core confirm!
        model.send(.selectChip(idx1))
        model.send(.selectChip(decoy))
        model.send(.selectChip(idx3))
        model.send(.verifyPhraseChips)
        #expect(model.state.stage == .confirmPhrase)
        #expect(model.state.chipMismatchError)
        #expect(model.state.mismatchedSlots == [1])
        #expect(await repo.confirmCalls == 0)

        // Clear slot 1, pick correct chip, verify -> advances to .localUnlock and zeroizes 24-word snapshot!
        model.send(.clearChallengeSlot(1))
        model.send(.selectChip(idx2))
        model.send(.verifyPhraseChips)
        #expect(model.state.stage == .localUnlock)
        #expect(model.state.verifiedWordsReady)
        #expect(!model.state.chipMismatchError)
        #expect(!slot.hasVolatileSnapshot)
        #expect(slot.hasVerifiedWords)

        // Submit manual 6-digit account code -> attaches preverified words and confirms cleanly!
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model.settle()
        #expect(model.state.stage == .complete)
        #expect(await repo.confirmCalls == 1)
        #expect(await repo.lastConfirmHadWords)
        #expect(!slot.hasVerifiedWords)
    }

    @Test func routeBSaveToICloudKeychainAndRouteABiometricProtectionCompleteEndToEnd() async throws {
        let repo = PolishOnboardingRepo(positions: [2, 9, 24])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .faceID)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, emit: { _ in })

        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()

        // Tap "Save to iCloud Keychain" directly from veiled .savePhrase!
        model.send(.savePhraseToKeychain(prompt: "Save"))
        await model.settle()
        #expect(model.state.stage == .localUnlock)
        #expect(model.state.phraseBackedUpInKeychain)
        #expect(model.state.verifiedWordsReady)
        #expect(!slot.hasVolatileSnapshot)
        #expect(slot.hasVerifiedWords)
        #expect(model.state.biometricKind == .faceID)
        #expect(!model.state.useManualAccountCode)

        // Route B already verified the owner via LAContext during iCloud Keychain save:
        // Protect with Face ID proceeds straight to confirm + Keychain sealing without a second Face ID popup!
        model.send(.protectWithBiometrics(prompt: "Protect"))
        #expect(model.state.confirmingAccountKey)
        await model.settle()
        #expect(!model.state.confirmingAccountKey)
        #expect(store.authCalls == 0)
        #expect(model.state.stage == .complete)
        #expect(await repo.confirmCalls == 1)
        #expect(await repo.lastConfirmHadWords)
        #expect(store.hasBiometricUnlock(accountID: "acct-created-1"))
        #expect(!slot.hasVerifiedWords)

        // Route B round-trip on .recover: load recovery phrase from iCloud Keychain without putting it in OnboardingState!
        let recSlot = SecureRecoverySlot()
        let recModel = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: recSlot, state: .recoverLockedAccount("acct-created-1", name: "Ada"), emit: { _ in })
        recModel.send(.beginRecovery); await recModel.settle()
        recModel.send(.loadRecoveryFromKeychain(prompt: "Load")); await recModel.settle()
        #expect(recModel.state.recoveryPhraseLoadedFromKeychain)
        #expect(recSlot.hasRecoveryPhrase)
        recModel.send(.submit(SensitiveSubmission(values: ["passphrase": "482915"], accountCode: .existing)))
        await recModel.settle()
        #expect(recModel.state.stage == .complete)
        #expect(await repo.recoveryConfirmCalls == 1)
        #expect(await repo.lastRecoveryHadPhrase)
        #expect(!recSlot.hasRecoveryPhrase)
    }

    @Test func manualBackupPathStillPromptsBiometricsBeforeConfirming() async throws {
        let repo = PolishOnboardingRepo(positions: [4, 12, 19])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .faceID)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, emit: { _ in })

        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()
        model.send(.revealPhrase); await model.settle()
        model.send(.hidePhrase); await model.settle()

        var chipWords: [Int: String] = [:]
        for idx in 0..<12 {
            slot.withChipWordBytes(at: idx) { raw in chipWords[idx] = String(decoding: raw, as: UTF8.self) }
        }
        let idx1 = try #require(chipWords.first(where: { $0.value == sampleWords[3] })?.key)
        let idx2 = try #require(chipWords.first(where: { $0.value == sampleWords[11] })?.key)
        let idx3 = try #require(chipWords.first(where: { $0.value == sampleWords[18] })?.key)
        model.send(.selectChip(idx1)); model.send(.selectChip(idx2)); model.send(.selectChip(idx3))
        model.send(.verifyPhraseChips)
        #expect(model.state.stage == .localUnlock)
        #expect(!model.state.phraseBackedUpInKeychain)

        // Cancelling biometrics on the manual path does NOT consume ceremony or verified words.
        store.setAuthResult(.failure(.cancelled))
        model.send(.protectWithBiometrics(prompt: "Protect"))
        await model.settle()
        #expect(store.authCalls == 1)
        #expect(model.state.stage == .localUnlock)
        #expect(model.state.failure == nil)
        #expect(!model.state.confirmationConsumed)
        #expect(slot.hasVerifiedWords)
        #expect(await repo.confirmCalls == 0)

        // Succeeding biometrics confirms Core and seals the hardware Keychain item.
        store.setAuthResult(.success(()))
        model.send(.protectWithBiometrics(prompt: "Protect"))
        await model.settle()
        await model.settle()
        #expect(store.authCalls == 2)
        #expect(!model.state.confirmingAccountKey)
        #expect(model.state.stage == .complete)
        #expect(await repo.confirmCalls == 1)
        #expect(store.hasBiometricUnlock(accountID: "acct-created-1"))
    }

    @Test func concealImmediatelyZeroizesVolatileCeremonyBuffers() async {
        let repo = PolishOnboardingRepo(positions: [1, 5, 20])
        let slot = SecureRecoverySlot()
        let model = OnboardingViewModel(repository: repo, nodes: repo, secureSlot: slot, emit: { _ in })
        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()
        model.send(.revealPhrase); await model.settle()
        model.send(.hidePhrase); await model.settle()
        #expect(slot.hasVolatileSnapshot)

        model.send(.conceal); await model.settle()
        #expect(!slot.hasVolatileSnapshot)
        #expect(!slot.hasVerifiedWords)
        #expect(model.state.chipPoolCount == 0)
    }

    @Test func sceneInactiveDuringFaceIDAndKeychainAuthDoesNotCancelCeremony() async throws {
        // 1. Mid-savePhraseToKeychain (Route B): LAContext makes scenePhase `.inactive` (and even transient `.conceal`).
        let saveGate = MutationGate()
        defer { saveGate.release() }
        let repo = PolishOnboardingRepo(positions: [2, 9, 24])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .faceID, saveGate: saveGate)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, emit: { _ in })

        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()
        model.send(.revealPhrase); await model.settle()
        #expect(model.state.phraseRevealed)

        model.send(.savePhraseToKeychain(prompt: "Save"))
        var enteredSave = saveGate.entered.stream.makeAsyncIterator()
        _ = await enteredSave.next()
        #expect(model.state.awaitingSystemAuth)

        // Simulate Face ID sheet making the scene `.inactive` (and even `.conceal` while awaitingSystemAuth is true).
        model.send(.sceneInactive)
        #expect(!model.state.phraseRevealed)
        #expect(model.state.stage == .savePhrase)
        model.send(.conceal)
        #expect(model.state.stage == .savePhrase)

        saveGate.release()
        await model.settle()
        #expect(!model.state.awaitingSystemAuth)
        #expect(model.state.stage == .localUnlock)
        #expect(model.state.phraseBackedUpInKeychain)
        #expect(model.state.verifiedWordsReady)
        #expect(slot.hasVerifiedWords)

        // 2. Mid-protectWithBiometrics (manual path): Face ID makes scenePhase `.inactive` and must NOT cancel ceremony.
        let authGate = MutationGate()
        defer { authGate.release() }
        let manualRepo = PolishOnboardingRepo(positions: [4, 12, 19])
        let manualSlot = SecureRecoverySlot()
        let manualStore = PolishCredentialStore(kind: .faceID, authGate: authGate)
        let manualModel = OnboardingViewModel(repository: manualRepo, nodes: manualRepo, credentials: manualStore, secureSlot: manualSlot, emit: { _ in })

        manualModel.send(.appeared); await manualModel.settle()
        manualModel.send(.create); manualModel.send(.nameChanged("Ada")); manualModel.send(.beginCreation); await manualModel.settle()
        manualModel.send(.revealPhrase); await manualModel.settle()
        manualModel.send(.hidePhrase); await manualModel.settle()

        var chipWords: [Int: String] = [:]
        for idx in 0..<12 {
            manualSlot.withChipWordBytes(at: idx) { raw in chipWords[idx] = String(decoding: raw, as: UTF8.self) }
        }
        let i1 = try #require(chipWords.first(where: { $0.value == sampleWords[3] })?.key)
        let i2 = try #require(chipWords.first(where: { $0.value == sampleWords[11] })?.key)
        let i3 = try #require(chipWords.first(where: { $0.value == sampleWords[18] })?.key)
        manualModel.send(.selectChip(i1)); manualModel.send(.selectChip(i2)); manualModel.send(.selectChip(i3))
        manualModel.send(.verifyPhraseChips)
        #expect(manualModel.state.stage == .localUnlock)

        manualModel.send(.protectWithBiometrics(prompt: "Protect"))
        var enteredAuth = authGate.entered.stream.makeAsyncIterator()
        _ = await enteredAuth.next()
        #expect(manualModel.state.awaitingSystemAuth)

        manualModel.send(.sceneInactive)
        #expect(manualModel.state.stage == .localUnlock)
        authGate.release()
        await manualModel.settle()
        await manualModel.settle()
        #expect(manualModel.state.stage == .complete)
        #expect(await manualRepo.confirmCalls == 1)
        #expect(manualStore.hasBiometricUnlock(accountID: "acct-created-1"))
    }

    @Test func backOnConfirmPhraseReturnsToPhraseWithoutDroppingCeremonyAndCompletesCleanly() async throws {
        let repo = PolishOnboardingRepo(positions: [4, 12, 19])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .none)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, emit: { _ in })

        model.send(.appeared); await model.settle()
        model.send(.create); model.send(.nameChanged("Ada")); model.send(.beginCreation); await model.settle()
        model.send(.revealPhrase); await model.settle()
        model.send(.hidePhrase); await model.settle()
        #expect(model.state.stage == .confirmPhrase)
        #expect(model.state.chipPoolCount == 12)
        #expect(await repo.showCalls == 1)
        #expect(await repo.hideCalls == 1)

        // Pressing Back on MOB-S21 returns to .savePhrase (veiled) without cancelling the Core ceremony!
        model.send(.backFromConfirmPhrase)
        #expect(model.state.stage == .savePhrase)
        #expect(!model.state.phraseRevealed)
        #expect(model.state.hasPhraseSnapshot)
        #expect(!model.state.confirmingDiscardCeremony)
        #expect(slot.hasVolatileSnapshot)
        #expect(model.state.name == "Ada")
        #expect(model.state.positions == [4, 12, 19])
        #expect(await repo.cancelCalls == 0)

        // Re-revealing phrase uses the volatile snapshot and NEVER calls Core show_once a second time.
        model.send(.revealPhrase)
        #expect(model.state.phraseRevealed)
        #expect(await repo.showCalls == 1)
        var rendered = ""
        slot.withVolatilePhraseBytes { raw in rendered = String(decoding: raw, as: UTF8.self) }
        #expect(rendered == sampleWords.joined(separator: " "))

        // Returning to .confirmPhrase reuses active Core challenge without calling hideAndChallenge again.
        model.send(.hidePhrase)
        #expect(model.state.stage == .confirmPhrase)
        #expect(model.state.chipPoolCount == 12)
        #expect(await repo.hideCalls == 1)
        #expect(await repo.cancelCalls == 0)

        // Completing verification and account code still finishes onboarding cleanly.
        var chipWords: [Int: String] = [:]
        for idx in 0..<12 {
            slot.withChipWordBytes(at: idx) { raw in chipWords[idx] = String(decoding: raw, as: UTF8.self) }
        }
        let idx1 = try #require(chipWords.first(where: { $0.value == sampleWords[3] })?.key)
        let idx2 = try #require(chipWords.first(where: { $0.value == sampleWords[11] })?.key)
        let idx3 = try #require(chipWords.first(where: { $0.value == sampleWords[18] })?.key)
        model.send(.selectChip(idx1)); model.send(.selectChip(idx2)); model.send(.selectChip(idx3))
        model.send(.verifyPhraseChips)
        #expect(model.state.stage == .localUnlock)
        #expect(!model.state.hasPhraseSnapshot)
        #expect(!slot.hasVolatileSnapshot)

        model.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model.settle()
        #expect(model.state.stage == .complete)
        #expect(await repo.confirmCalls == 1)
        #expect(await repo.lastConfirmHadWords)
    }

    @Test func backOnConfirmPhraseWithoutVolatileSnapshotConfirmsBeforeDiscarding() async {
        let repo = PolishOnboardingRepo(positions: [4, 12, 19])
        let slot = SecureRecoverySlot()
        let store = PolishCredentialStore(kind: .none)
        var dismissed = false
        var initial = OnboardingState(stage: .confirmPhrase)
        initial.positions = [4, 12, 19]
        initial.metadata = CeremonyMetadata(id: "ceremony-1", expiresInMilliseconds: 60_000)
        let model = OnboardingViewModel(repository: repo, nodes: repo, credentials: store, secureSlot: slot, state: initial) { event in
            if case .dismissed = event { dismissed = true }
        }

        // Negative control: without a volatile snapshot, Back prompts confirmation instead of dropping the ceremony.
        model.send(.backFromConfirmPhrase)
        #expect(model.state.stage == .confirmPhrase)
        #expect(model.state.confirmingDiscardCeremony)
        #expect(await repo.cancelCalls == 0)
        #expect(!dismissed)

        // Declining the confirmation preserves the ceremony intact.
        model.send(.confirmDiscardCeremony(false))
        #expect(model.state.stage == .confirmPhrase)
        #expect(!model.state.confirmingDiscardCeremony)
        #expect(await repo.cancelCalls == 0)
        #expect(!dismissed)

        // Explicitly confirming discard cancels cleanly.
        model.send(.backFromConfirmPhrase)
        model.send(.confirmDiscardCeremony(true))
        await model.settle()
        #expect(!model.state.confirmingDiscardCeremony)
        #expect(await repo.cancelCalls == 1)
        #expect(dismissed)
    }
}
