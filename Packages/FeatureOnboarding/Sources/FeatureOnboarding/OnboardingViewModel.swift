// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import Synchronization
import RamfluxCore
import AppData

@Observable @MainActor public final class OnboardingViewModel {
    public private(set) var state: OnboardingState
    private let repository: any OnboardingRepository
    private let nodes: any NodeRepository
    private let pairing: any PairingRepository
    private let credentials: any SystemCredentialStoring
    private let secureSlot: SecureRecoverySlot
    private let emit: @MainActor (OnboardingEvent) -> Void
    private let now: @Sendable () -> Date
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var network: Task<Void, Never>?
    @ObservationIgnored private var linkPoll: Task<Void, Never>?
    @ObservationIgnored private var pendingInvitation: PairingJoinInput?
    @ObservationIgnored private var linkAccountID: String?
    @ObservationIgnored private var linkConfirmedTranscript: String?
    @ObservationIgnored private var linkFallbackOperation: PairingOperation?
    @ObservationIgnored private var linkFallbackExpiresAt: Date?
    /// How long the completion step follows networking, and how often it asks.
    @ObservationIgnored var networkWatch: (attempts: Int, interval: Duration) = (45, .seconds(2))
    /// Polling cadence and busy-retry backoff during `device.pair.join`.
    @ObservationIgnored var pairingPollInterval: Duration = .seconds(2)
    @ObservationIgnored var pairingBusyRetryDelay: Duration = .milliseconds(500)
    @ObservationIgnored private var unresolvedConfirmation = false
    @ObservationIgnored private var generation: UInt64 = 0
    /// Stage to return to after picking a saved node or stepping back from the custom node screen (`MOB-S04`).
    @ObservationIgnored private var nodeReturnStage: OnboardingStage?
    /// The state a cleanup returns to: the plain start, or the unlock step of a known account.
    @ObservationIgnored private let base: OnboardingState

    public init(repository: any OnboardingRepository, nodes: any NodeRepository, pairing: any PairingRepository = UnavailablePairingRepository(),
                credentials: any SystemCredentialStoring = UnavailableSystemCredentialStore(), secureSlot: SecureRecoverySlot = SecureRecoverySlot(),
                state: OnboardingState = OnboardingState(), now: @escaping @Sendable () -> Date = Date.init,
                emit: @escaping @MainActor (OnboardingEvent) -> Void) {
        self.repository = repository; self.nodes = nodes; self.pairing = pairing; self.credentials = credentials; self.secureSlot = secureSlot
        var initial = state
        initial.biometricKind = credentials.biometricKind
        if !credentials.biometricKind.isAvailable { initial.useManualAccountCode = true }
        if initial.unlockingSavedAccount, !initial.recoveryAccount.isEmpty {
            initial.hasBiometricUnlockForSavedAccount = credentials.hasBiometricUnlock(accountID: initial.recoveryAccount)
        }
        self.state = initial; self.base = state; self.now = now; self.emit = emit
    }

    public func send(_ action: OnboardingAction) {
        switch action {
        case .sceneInactive:
            // Face ID / Touch ID sheets and Control Center transition scenePhase to `.inactive`.
            // Mask the visual phrase veil for app-switcher safety, but NEVER cancel in-flight auth or Core ceremonies.
            state.phraseRevealed = false
            return
        case .conceal:
            if state.awaitingSystemAuth {
                state.phraseRevealed = false
                return
            }
            cleanup(dismiss: false)
            return
        case .disappeared, .cancel: cleanup(dismiss: action == .cancel); return
        case .expired: cleanup(dismiss: false); state.failure = .unavailableResource("onboarding.failure.setupExpired"); return
        default: break
        }
        guard !state.busy else {
            if case .submit(let input) = action { input.erase() }
            if case .submitRecoveryDelete(let input) = action { input.erase() }
            return
        }
        state.failure = nil
        switch action {
        case .appeared:
            refreshBiometricState()
            // The recovery inside the lock cover has no node step. The node list is a device-wide read that the SDK refuses while
            // an account's app lock is engaged, so asking for it there only produced an unrelated refusal on the recovery page.
            guard !state.recoversLockedAccount else { return }
            run { [nodes] in .nodes(await nodes.list()) }
        case .nameChanged(let value): state.name = String(value.prefix(256))
        case .expectedNodeKeyChanged(let value): state.expectedNodeKey = value.trimmingCharacters(in: .whitespacesAndNewlines); state.reviewedNode = nil
        case .addressChanged(let value): state.address = String(value.prefix(2048)); state.candidate = nil; state.reviewedNode = nil; state.expectedNodeKey = ""; state.builtinPin = nil
        case .recoveryAccountChanged(let value):
            if state.knownAccountName == nil, !state.recoveryAccountFixed {
                state.recoveryAccount = String(value.prefix(256))
                if state.unlockingSavedAccount {
                    state.hasBiometricUnlockForSavedAccount = credentials.hasBiometricUnlock(accountID: state.recoveryAccount)
                }
            }
        case .forgetKnownAccount: if state.knownAccountName != nil, !state.recoveryAccount.isEmpty { state.confirmingForget = true }
        case .confirmForget(let confirmed):
            state.confirmingForget = false
            if confirmed, state.knownAccountName != nil, !state.recoveryAccount.isEmpty { emit(.forgetAccount(state.recoveryAccount)) }
        case .nodeSelected(let id): if state.nodes.contains(where: { $0.id == id && $0.canCreateAccount }) { state.selectedNodeID = id }
        case .unlockExisting:
            state.creatingAccount = false; state.unlockingSavedAccount = true; state.showingUnlockInfo = false
            state.hasBiometricUnlockForSavedAccount = credentials.hasBiometricUnlock(accountID: state.recoveryAccount)
            state.stage = .localUnlock
        case .getStarted: if state.stage == .connection { state.stage = .welcome }
        case .existingAccount: state.creatingAccount = false; state.stage = .start
        case .unlockInfo(let visible): state.showingUnlockInfo = visible
        case .create: state.creatingAccount = true; state.unlockingSavedAccount = false; state.stage = .create
        case .setTermsAccepted(let accepted): state.termsAccepted = accepted
        case .deleteAccountWithRecovery:
            state.creatingAccount = false
            state.unlockingSavedAccount = false
            state.recoveryDeleteDone = false
            state.recoveryDeleteNodeID = state.selectedNodeID
                ?? state.nodes.first(where: \.isDefault)?.id
                ?? state.nodes.first?.id
                ?? state.builtinNodes.first?.id
            state.stage = .deleteWithRecovery
        case .recoveryDeleteNodeSelected(let id):
            state.recoveryDeleteNodeID = id
        case .submitRecoveryDelete(let input):
            guard state.stage == .deleteWithRecovery else { input.erase(); return }
            let homeNodeID = state.recoveryDeleteNodeID
                ?? state.selectedNodeID
                ?? state.nodes.first(where: \.isDefault)?.id
                ?? state.nodes.first?.id
                ?? state.builtinNodes.first?.id
            guard let homeNodeID, !homeNodeID.isEmpty else {
                input.erase()
                state.failure = .nodeRequired
                return
            }
            guard let phrase = input.takeRecoveryPhrase() else {
                input.erase()
                state.failure = .typedRefusal("invalid_recovery_phrase")
                return
            }
            let holder = Mutex<SecretBytes?>(phrase)
            let opID = UUID().uuidString
            run { [repository] in
                defer { holder.withLock { secret in secret?.erase(); secret = nil } }
                let result = await repository.deleteAccountWithRecovery(
                    homeNodeID: homeNodeID,
                    credentials: { action in
                        guard action == .phrase else { return nil }
                        return holder.withLock { secret in
                            let taken = secret
                            secret = nil
                            return taken
                        }
                    },
                    operationID: opID
                )
                return .recoveryDeleted(result)
            }
        case .recover:
            secureSlot.clearRecoveryPhrase()
            state.recoveryPhraseLoadedFromKeychain = false
            state.creatingAccount = false; state.stage = .recover
        case .restoreBackup: if !state.recoveryAccountFixed { emit(.restoreBackup) }
        case .link:
            resetLinkState()
            state.creatingAccount = false; state.unlockingSavedAccount = false
            state.stage = .link
        case .linkDeviceNameChanged(let value):
            if case .enterInvitation = state.link.step { state.link.deviceName = String(value.prefix(128)) }
        case .linkInvitationChanged(let value):
            if case .enterInvitation = state.link.step { state.link.invitationCode = String(value.prefix(PairingJoinInput.maxTokenBytes)) }
        case .linkContinueInvitation:
            guard state.stage == .link, case .enterInvitation = state.link.step else { return }
            guard let name = NativePairingRepository.validName(state.link.deviceName) else { state.failure = .pairing(.deviceName); return }
            switch PairingJoinInput.parse(state.link.invitationCode, now: now()) {
            case .failure(let issue): state.failure = .pairing(issue)
            case .success(let parsed):
                pendingInvitation?.erase()
                pendingInvitation = parsed
                state.link.deviceName = name
                state.link.invitationCode = ""
                state.link.step = .setAccountCode
            }
        case .linkSymbolsMatch(let matches):
            guard state.stage == .link, case .compare(let shown) = state.link.step, let accountID = linkAccountID else { return }
            stopLinkPolling()
            let delay = pairingBusyRetryDelay
            run { [pairing] in
                var result = await pairing.confirm(account: accountID, shown: shown, matches: matches, operationID: UUID().uuidString)
                if case .failure(.pairing(.busy)) = result, !Task.isCancelled {
                    try? await Task.sleep(for: delay)
                    if !Task.isCancelled {
                        result = await pairing.confirm(account: accountID, shown: shown, matches: matches, operationID: UUID().uuidString)
                    }
                }
                return .linkUpdated(result, confirmedTranscript: matches ? shown.transcriptHash : nil)
            }
        case .linkCancel:
            guard state.stage == .link else { return }
            if case .waiting(let progress) = state.link.step, progress.isFinalizing { return }
            stopLinkPolling()
            if let accountID = linkAccountID, let operation = state.link.operation {
                run { [pairing] in .linkCancelled(await pairing.cancel(account: accountID, operation: operation, operationID: UUID().uuidString)) }
            } else {
                resetLinkState()
            }
        case .linkRestart:
            guard state.stage == .link else { return }
            resetLinkState()
        case .customNode:
            if [.connection, .start, .create].contains(state.stage) { nodeReturnStage = state.stage }
            state.reviewedNode = nil; state.candidate = nil; state.expectedNodeKey = ""; state.builtinPin = nil; state.stage = .address
        case .selectSavedNode(let id):
            guard state.nodes.contains(where: { $0.id == id && $0.canCreateAccount }) else { return }
            state.selectedNodeID = id
            state.reviewedNode = nil; state.candidate = nil; state.expectedNodeKey = ""; state.builtinPin = nil; state.normalized = nil
            let target = nodeReturnStage ?? .connection
            nodeReturnStage = nil
            state.stage = target
        case .backFromCustomNode:
            state.reviewedNode = nil; state.candidate = nil; state.expectedNodeKey = ""; state.builtinPin = nil; state.normalized = nil
            if let target = nodeReturnStage {
                nodeReturnStage = nil
                state.stage = target
            } else if state.nodes.contains(where: \.canCreateAccount) {
                state.stage = .connection
            } else {
                cleanup(dismiss: true)
            }
        case .builtinNode(let address):
            guard let node = state.builtinNodes.first(where: { $0.address == address }), let normalized = try? NodeAddress(node.address) else { return }
            state.reviewedNode = nil; state.candidate = nil; state.address = node.address; state.normalized = normalized; state.builtinPin = node.operatorPin
            state.stage = .verifying
            run { [nodes] in .node(await nodes.inspect(normalized.origin)) }
        case .enterOperatorKey(let id):
            guard let node = state.nodes.first(where: { $0.id == id && $0.keyChanged }) else { return }
            state.reviewedNode = nil; state.candidate = nil; state.expectedNodeKey = ""; state.normalized = nil
            state.address = String(node.origin.prefix(2048)); state.stage = .address
        case .checkAddress:
            do { state.normalized = try NodeAddress(state.address); state.stage = .normalizedAddress }
            catch { state.failure = .invalidInput }
        case .inspectOrigin:
            guard let normalized = state.normalized else { return }
            state.stage = .verifying
            run { [nodes] in .node(await nodes.inspect(normalized.origin)) }
        case .reviewNodeKey:
            guard state.canReviewFingerprint, let candidate = state.candidate, candidate.fingerprint != nil else { state.failure = .nodeKeyMismatch; return }
            state.reviewedNode = candidate
        case .saveNode:
            guard let candidate = state.candidate, state.reviewedNode == candidate, candidate.fingerprint != nil else { state.failure = .nodeKeyMismatch; return }
            guard !state.expectedNodeKey.isEmpty, state.expectedNodeKey == candidate.publicKey else { state.failure = .nodeKeyMismatch; return }
            let expectedKey = state.expectedNodeKey
            state.stage = .saving
            run { [nodes] in .saved(await nodes.save(candidate, expectedPublicKey: expectedKey, operationID: UUID().uuidString), "operator") }
        case .trustNode:
            // One tap trusts the node just shown. An operator key the user entered must match the key shown and pins as
            // `operator`; without one the first connection is pinned as `tofu`, https only (a plain http node needs the operator key).
            guard let candidate = state.candidate, let key = candidate.publicKey, candidate.fingerprint != nil else { state.failure = .nodeKeyMismatch; return }
            // A changed key is never trusted on first use, and an equal or stronger pin is never downgraded: both would be refused.
            guard !state.candidateAlreadyTrusted else { send(.continueTrusted); return }
            if !state.expectedNodeKey.isEmpty {
                guard state.expectedNodeKey == key else { state.failure = .nodeKeyMismatch; return }
                state.reviewedNode = candidate; state.stage = .saving
                run { [nodes] in .saved(await nodes.save(candidate, expectedPublicKey: key, operationID: UUID().uuidString), "operator") }
            } else {
                guard !state.candidateKeyChanged else { state.failure = .nodeKeyMismatch; return }
                guard NodeAddress.isHTTPS(candidate.origin) else { state.failure = .unavailableResource("onboarding.node.httpsRequired"); return }
                state.stage = .saving
                run { [nodes] in .saved(await nodes.trust(candidate, operationID: UUID().uuidString), "tofu") }
            }
        case .continueTrusted:
            guard state.stage == .identity, state.candidateAlreadyTrusted, let pinned = state.pinnedCandidate else { return }
            state.candidate = pinned; state.reviewedNode = nil; state.expectedNodeKey = ""
            if pinned.canCreateAccount { state.selectedNodeID = pinned.id }
            state.stage = .saved
        case .setDefault:
            guard let candidate = state.candidate else { return }
            run { [nodes] in .defaultSet(await nodes.setDefault(candidate, operationID: UUID().uuidString)) }
        case .beginCreation:
            guard !unresolvedConfirmation else { state.failure = .outcomeUnknown; return }
            guard !state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { state.failure = .invalidInput; return }
            guard let node = state.selectedNodeID, state.nodes.contains(where: { $0.id == node && $0.canCreateAccount }) else { state.failure = .nodeRequired; return }
            let name = state.name
            run { [repository] in .began(await repository.begin(name: name, nodeID: node)) }
        case .showPhrase:
            run { [repository] in .display(await repository.showPhrase()) }
        case .revealPhrase:
            guard state.stage == .savePhrase else { return }
            if state.displayID != nil || (state.hasPhraseSnapshot && secureSlot.hasVolatileSnapshot) {
                state.phraseRevealed = true
            } else {
                run { [repository] in .display(await repository.showPhrase()) }
            }
        case .concealPhrase:
            if state.stage == .savePhrase { state.phraseRevealed = false }
        case .savePhraseToKeychain(let prompt):
            guard state.stage == .savePhrase else { return }
            let accountName = state.name
            if state.displayID != nil {
                let snapshotted = secureSlot.snapshotFromDisplay()
                if snapshotted { state.hasPhraseSnapshot = true }
            }
            let existingPhrase = secureSlot.copyDisplayPhraseBytes()
            let existingPositions = state.positions
            state.awaitingSystemAuth = true
            run { [repository, credentials] in
                if let existingPhrase {
                    let saved = await credentials.saveRecoveryPhrase(existingPhrase, accountName: accountName, prompt: prompt)
                    if case .failure(let credErr) = saved { return .keychainSaveRefused(credErr, fetchedDisplay: nil) }
                    if existingPositions.count == 3 {
                        return .keychainSaved(.success(existingPositions), phraseSnapshot: nil)
                    }
                    return .keychainSaved(await repository.hideAndChallenge(), phraseSnapshot: nil)
                }
                switch await repository.showPhrase() {
                case .failure(let error):
                    return .keychainSaveFailed(error)
                case .success(let display):
                    guard let forKeychain = display.copyPhraseBytes(), let forVerify = display.copyPhraseBytes() else {
                        return .keychainSaveRefused(.saveFailed, fetchedDisplay: display)
                    }
                    let saved = await credentials.saveRecoveryPhrase(forKeychain, accountName: accountName, prompt: prompt)
                    if case .failure(let credErr) = saved {
                        forVerify.erase()
                        return .keychainSaveRefused(credErr, fetchedDisplay: display)
                    }
                    let challenge = await repository.hideAndChallenge()
                    return .keychainSaved(challenge, phraseSnapshot: forVerify)
                }
            }
        case .hidePhrase:
            if state.positions.count == 3, secureSlot.hasVolatileSnapshot {
                // Returning to the phrase challenge after stepping back to review the phrase:
                // reuse the active Core ceremony and its challenge positions without calling `hideAndChallenge` again.
                secureSlot.revokeDisplayOnly()
                state.displayID = nil
                state.phraseRevealed = false
                state.hasPhraseSnapshot = true
                state.chipPoolCount = secureSlot.buildChipPool(targetPositions: state.positions)
                state.selectedChipSlots = [nil, nil, nil]
                state.activeChallengeSlot = 0
                state.mismatchedSlots = []
                state.chipMismatchError = false
                state.confirmingDiscardCeremony = false
                state.stage = .confirmPhrase
                return
            }
            // Snapshot the 24 words strictly into the erasable volatile buffer before revoking the display and calling Core.
            let hadSnapshot = secureSlot.snapshotFromDisplay()
            state.hasPhraseSnapshot = hadSnapshot
            if hadSnapshot {
                secureSlot.revokeDisplayOnly()
            } else {
                emit(.revokeRecovery)
            }
            state.displayID = nil
            state.phraseRevealed = false
            run { [repository] in .challenge(await repository.hideAndChallenge()) }
        case .backFromConfirmPhrase:
            guard state.stage == .confirmPhrase else { return }
            if secureSlot.hasVolatileSnapshot {
                state.selectedChipSlots = [nil, nil, nil]
                state.activeChallengeSlot = 0
                state.mismatchedSlots = []
                state.chipMismatchError = false
                state.confirmingDiscardCeremony = false
                state.phraseRevealed = false
                state.hasPhraseSnapshot = true
                state.stage = .savePhrase
            } else {
                state.confirmingDiscardCeremony = true
            }
        case .confirmDiscardCeremony(let confirmed):
            state.confirmingDiscardCeremony = false
            if confirmed { cleanup(dismiss: true) }
        case .selectChip(let chipIndex):
            guard state.stage == .confirmPhrase, chipIndex >= 0, chipIndex < state.chipPoolCount else { return }
            state.chipMismatchError = false
            if let existing = state.selectedChipSlots.firstIndex(of: chipIndex) {
                state.selectedChipSlots[existing] = nil
                state.mismatchedSlots.remove(existing)
                state.activeChallengeSlot = existing
                return
            }
            let targetSlot: Int
            if (0..<3).contains(state.activeChallengeSlot), state.selectedChipSlots[state.activeChallengeSlot] == nil {
                targetSlot = state.activeChallengeSlot
            } else if let firstEmpty = state.selectedChipSlots.firstIndex(where: { $0 == nil }) {
                targetSlot = firstEmpty
            } else {
                targetSlot = min(max(state.activeChallengeSlot, 0), 2)
            }
            state.selectedChipSlots[targetSlot] = chipIndex
            state.mismatchedSlots.remove(targetSlot)
            if let nextEmpty = state.selectedChipSlots.firstIndex(where: { $0 == nil }) {
                state.activeChallengeSlot = nextEmpty
            }
        case .clearChallengeSlot(let slot):
            guard state.stage == .confirmPhrase, (0..<3).contains(slot) else { return }
            state.selectedChipSlots[slot] = nil
            state.mismatchedSlots.remove(slot)
            state.chipMismatchError = false
            state.activeChallengeSlot = slot
        case .verifyPhraseChips:
            guard state.stage == .confirmPhrase, state.positions.count == 3 else { return }
            let chosen = state.selectedChipSlots.compactMap { $0 }
            guard chosen.count == 3 else { return }
            let mismatches = secureSlot.verifySelectedChips(chosen, targetPositions: state.positions)
            if !mismatches.isEmpty {
                state.mismatchedSlots = mismatches
                state.chipMismatchError = true
                state.activeChallengeSlot = mismatches.min() ?? 0
                return
            }
            state.verifiedWordsReady = true
            state.hasPhraseSnapshot = false
            state.chipPoolCount = 0
            state.selectedChipSlots = [nil, nil, nil]
            state.mismatchedSlots = []
            state.chipMismatchError = false
            refreshBiometricState(resetManualChoice: true)
            state.stage = .localUnlock
        case .protectWithBiometrics(let prompt):
            guard state.stage == .localUnlock, !state.unlockingSavedAccount, !state.confirmationConsumed,
                  state.positions.count == 3, state.verifiedWordsReady else { return }
            if state.phraseBackedUpInKeychain, state.biometricKind.isAvailable {
                // Route B just verified the device owner via LAContext to save the phrase to iCloud Keychain;
                // skip a redundant second Face ID / Touch ID popup while still sealing with `.biometryCurrentSet`.
                confirmWithGeneratedBiometricCode()
            } else {
                state.awaitingSystemAuth = true
                run { [credentials] in .biometricAuthenticated(await credentials.authenticateBiometrics(prompt: prompt)) }
            }
        case .chooseManualAccountCode(let manual):
            guard state.stage == .localUnlock, !state.unlockingSavedAccount else { return }
            state.useManualAccountCode = manual
        case .unlockSavedWithBiometrics(let prompt):
            guard state.stage == .localUnlock, state.unlockingSavedAccount, !state.recoveryAccount.isEmpty else { return }
            let id = state.recoveryAccount
            state.awaitingSystemAuth = true
            run { [credentials, repository] in
                switch await credentials.loadBiometricUnlockCode(accountID: id, prompt: prompt) {
                case .success(let code):
                    let submission = SensitiveSubmission(accountCode: code, rule: .existing)
                    return .confirmed(await repository.unlock(accountID: id, submission: submission))
                case .failure(let error):
                    return .biometricUnlockRefused(error)
                }
            }
        case .loadRecoveryFromKeychain(let prompt):
            guard state.stage == .recover, state.metadata != nil else { return }
            let hint = state.knownAccountName?.isEmpty == false ? state.knownAccountName : (state.recoveryAccount.isEmpty ? nil : state.recoveryAccount)
            state.awaitingSystemAuth = true
            run { [credentials] in .recoveryPhraseLoaded(await credentials.loadRecoveryPhrase(accountHint: hint, prompt: prompt)) }
        case .clearKeychainRecoveryPhrase:
            secureSlot.clearRecoveryPhrase()
            state.recoveryPhraseLoadedFromKeychain = false
        case .beginRecovery:
            guard !unresolvedConfirmation else { state.failure = .outcomeUnknown; return }
            guard !state.recoveryAccount.isEmpty else { state.failure = .invalidInput; return }
            let id = state.recoveryAccount
            run { [repository] in .recovery(await repository.beginRecovery(accountID: id)) }
        case .continueUnlock:
            if state.stage == .confirmPhrase {
                refreshBiometricState(resetManualChoice: true)
                state.stage = .localUnlock
            }
        case .submit(let input):
            guard !state.confirmationConsumed else { input.erase(); return }
            // A code the SDK would refuse must not spend the single-attempt confirmation.
            if let issue = input.accountCodeIssue { input.erase(); state.failure = .accountCode(issue); return }
            if state.stage == .link {
                guard case .setAccountCode = state.link.step, let invitation = pendingInvitation else { input.erase(); state.failure = .invalidInput; return }
                pendingInvitation = nil
                let accountID = "acct-" + UUID().uuidString.lowercased()
                let deviceName = state.link.deviceName
                linkAccountID = accountID; linkConfirmedTranscript = nil
                linkFallbackOperation = invitation.requestID.map { PairingOperation(id: $0, generation: 1) }
                linkFallbackExpiresAt = invitation.expiresAt
                state.link.step = .joining
                run { [pairing] in .linkJoined(await pairing.join(account: accountID, invitation: invitation, submission: input, deviceName: deviceName, operationID: UUID().uuidString)) }
            } else if state.unlockingSavedAccount {
                guard !state.recoveryAccount.isEmpty else { input.erase(); state.failure = .invalidInput; return }
                let id = state.recoveryAccount
                run { [repository] in .confirmed(await repository.unlock(accountID: id, submission: input)) }
            } else if state.stage == .recover {
                // The anchor is the SDK's own (from `account.recover.begin`): nothing the user ticks or compares gates it.
                guard let anchor = state.metadata?.anchor else { input.erase(); state.failure = .invalidInput; return }
                let submission: SensitiveSubmission
                if !input.hasPhrase, state.recoveryPhraseLoadedFromKeychain, let phrase = secureSlot.takeRecoveryPhrase() {
                    state.recoveryPhraseLoadedFromKeychain = false
                    guard let code = input.extractPassphraseCopy() else {
                        phrase.erase(); input.erase(); state.failure = .invalidInput; return
                    }
                    input.erase()
                    submission = SensitiveSubmission(phrase: phrase, accountCode: code)
                } else {
                    secureSlot.clearRecoveryPhrase()
                    state.recoveryPhraseLoadedFromKeychain = false
                    submission = input
                }
                state.confirmationConsumed = true
                run { [repository] in .confirmed(await repository.confirmRecovery(anchor: anchor, submission: submission)) }
            } else {
                guard state.stage == .localUnlock, state.positions.count == 3 else { input.erase(); return }
                let submission: SensitiveSubmission
                if !input.hasWords, state.verifiedWordsReady, let verified = secureSlot.takeVerifiedWords() {
                    state.verifiedWordsReady = false
                    guard let code = input.extractPassphraseCopy() else {
                        verified.forEach { $0.erase() }; input.erase(); state.failure = .invalidInput; return
                    }
                    input.erase()
                    submission = SensitiveSubmission(accountCode: code, preverifiedWords: verified, rule: .new)
                } else {
                    submission = input
                }
                state.confirmationConsumed = true
                state.confirmingAccountKey = true
                run { [repository] in .confirmed(await repository.confirm(submission)) }
            }
        case .done: if let account = state.completedAccount { emit(state.creatingAccount ? .accountCreated(account) : .completed(account)) }
        default: break
        }
    }

    private func confirmWithGeneratedBiometricCode() {
        guard let words = secureSlot.takeVerifiedWords(),
              let (codeForCore, codeForKeychain) = AccountCode.generateRandomCodePair() else {
            state.failure = .localFailure
            return
        }
        state.verifiedWordsReady = false
        let submission = SensitiveSubmission(accountCode: codeForCore, preverifiedWords: words, rule: .new)
        state.confirmationConsumed = true
        state.confirmingAccountKey = true
        run { [repository, credentials] in
            defer { codeForKeychain.erase() }
            let result = await repository.confirm(submission)
            if case .success(let account) = result {
                _ = await credentials.saveBiometricUnlockCode(codeForKeychain, accountID: account.id)
            }
            return .confirmed(result)
        }
    }

    private func refreshBiometricState(resetManualChoice: Bool = false) {
        state.biometricKind = credentials.biometricKind
        if resetManualChoice || !state.biometricKind.isAvailable {
            state.useManualAccountCode = !state.biometricKind.isAvailable
        }
        if state.unlockingSavedAccount, !state.recoveryAccount.isEmpty {
            state.hasBiometricUnlockForSavedAccount = credentials.hasBiometricUnlock(accountID: state.recoveryAccount)
        }
    }

    private enum Completion: Sendable {
        case nodes(RepositoryResult<[NodeRecord]>), node(RepositoryResult<NodeRecord>), saved(RepositoryResult<Void>, String), defaultSet(RepositoryResult<Void>)
        case began(RepositoryResult<CeremonyMetadata>), display(RepositoryResult<RecoveryDisplay>), challenge(RepositoryResult<[Int]>)
        case keychainSaveFailed(AppFailure)
        case keychainSaveRefused(SystemCredentialError, fetchedDisplay: RecoveryDisplay?)
        case keychainSaved(RepositoryResult<[Int]>, phraseSnapshot: SecretBytes?)
        case biometricAuthenticated(Result<Void, SystemCredentialError>)
        case biometricUnlockRefused(SystemCredentialError)
        case recoveryPhraseLoaded(Result<SecretBytes, SystemCredentialError>)
        case recovery(RepositoryResult<CeremonyMetadata>), confirmed(RepositoryResult<AccountRecord>)
        /// A new recovery ceremony started after a wrong phrase, while the form and its refusal line stay on screen.
        case recoveryRestarted(RepositoryResult<CeremonyMetadata>)
        case linkJoined(RepositoryResult<PairingProgress>)
        case linkUpdated(RepositoryResult<PairingProgress>, confirmedTranscript: String?)
        case linkCancelled(RepositoryResult<PairingProgress>)
        case recoveryDeleted(RepositoryResult<AccountDeleteReceipt>)
    }

    private func run(_ operation: @escaping @Sendable () async -> Completion) {
        generation &+= 1; let epoch = generation; state.busy = true
        work = Task { [weak self] in
            let result = await operation()
            guard !Task.isCancelled, let self, self.generation == epoch else {
                switch result {
                case .display(.success(let display)): display.erase()
                case .keychainSaveRefused(_, let display): display?.erase()
                case .keychainSaved(_, let snapshot): snapshot?.erase()
                case .recoveryPhraseLoaded(.success(let secret)): secret.erase()
                default: break
                }
                return
            }
            self.state.busy = false; self.apply(result)
        }
    }

    private func apply(_ completion: Completion) {
        if case .confirmed(.failure(.outcomeUnknown)) = completion { unresolvedConfirmation = true }
        switch completion {
        case .nodes(.success(let nodes)):
            state.nodes = nodes; state.nodesLoaded = true
            // Preserve an already-selected usable node (such as a custom node just trusted or chosen in this session);
            // otherwise select the default node when usable, or the first trusted node.
            if let current = state.selectedNodeID, nodes.contains(where: { $0.id == current && $0.canCreateAccount }) {
                // Keep current selection.
            } else {
                state.selectedNodeID = (nodes.first(where: { $0.isDefault && $0.canCreateAccount }) ?? nodes.first(where: \.canCreateAccount))?.id
            }
            // No node at all (a first run, or a removal that took the last one): the welcome asks for the node address, not an error card.
            if nodes.isEmpty, state.stage == .connection { state.stage = .address }
        // A built-in node arrives with the operator key from the build's list, so trusting it pins `operator`; a key that
        // differs is refused by the same check as a typed operator key.
        case .node(.success(let node)): state.reviewedNode = nil; state.expectedNodeKey = state.builtinPin ?? ""; state.builtinPin = nil; state.candidate = node; state.stage = .identity
        case .saved(.success, let pinSource):
            if let candidate = state.candidate {
                let wasDefault = state.nodes.first(where: { $0.id == candidate.id })?.isDefault ?? candidate.isDefault
                let confirmed = NodeRecord(id: candidate.id, origin: candidate.origin, fingerprint: candidate.fingerprint,
                    publicKey: candidate.publicKey, isDefault: wasDefault, enabled: candidate.enabled,
                    isConfirmed: true, pinSource: pinSource)
                state.candidate = confirmed; state.nodes.removeAll { $0.id == confirmed.id }; state.nodes.append(confirmed)
                state.selectedNodeID = confirmed.id
            }
            state.stage = .saved
        case .defaultSet(.success):
            if let id = state.candidate?.id {
                state.nodes = state.nodes.map { node in
                    NodeRecord(id: node.id, origin: node.origin, fingerprint: node.fingerprint,
                               publicKey: node.publicKey, isDefault: node.id == id, enabled: node.enabled,
                               isConfirmed: node.isConfirmed, pinSource: node.pinSource, safetyWarnings: node.safetyWarnings)
                }
                if let updated = state.nodes.first(where: { $0.id == id }) {
                    state.candidate = updated
                }
                state.selectedNodeID = id
            }
            state.stage = .saved
        case .began(.success(let metadata)):
            state.metadata = metadata
            state.phraseRevealed = false
            state.hasPhraseSnapshot = false
            state.confirmingDiscardCeremony = false
            state.phraseBackedUpInKeychain = false
            state.positions = []
            state.chipPoolCount = 0
            state.selectedChipSlots = [nil, nil, nil]
            state.activeChallengeSlot = 0
            state.mismatchedSlots = []
            state.chipMismatchError = false
            state.verifiedWordsReady = false
            state.confirmingAccountKey = false
            state.stage = .savePhrase
            scheduleExpiry(metadata)
        case .display(.success(let display)):
            let id = UUID()
            secureSlot.install(id: id, display: display)
            state.displayID = id
            state.phraseRevealed = true
            emit(.presentRecovery(id, display))
        case .challenge(.success(let positions)):
            state.positions = positions
            state.chipPoolCount = secureSlot.buildChipPool(targetPositions: positions)
            state.selectedChipSlots = [nil, nil, nil]
            state.activeChallengeSlot = 0
            state.mismatchedSlots = []
            state.chipMismatchError = false
            state.stage = .confirmPhrase
        case .keychainSaveFailed(let error):
            state.awaitingSystemAuth = false
            state.failure = (error == .failed || error == .invalidData) ? .onboardingProtocol : error
        case .keychainSaveRefused(let credError, let fetchedDisplay):
            state.awaitingSystemAuth = false
            if let fetchedDisplay {
                let id = UUID()
                secureSlot.install(id: id, display: fetchedDisplay)
                state.displayID = id
                emit(.presentRecovery(id, fetchedDisplay))
            }
            if credError != .cancelled {
                state.failure = .unavailableResource(credError.failureKey)
            }
        case .keychainSaved(.success(let positions), let phraseSnapshot):
            state.awaitingSystemAuth = false
            secureSlot.revokeDisplayOnly()
            state.displayID = nil
            state.phraseRevealed = false
            state.hasPhraseSnapshot = false
            let extracted: Bool
            if let phraseSnapshot {
                extracted = secureSlot.installVerifiedWords(from: phraseSnapshot, targetPositions: positions)
            } else {
                extracted = secureSlot.extractVerifiedWordsFromSnapshot(targetPositions: positions)
            }
            state.positions = positions
            state.phraseBackedUpInKeychain = true
            state.verifiedWordsReady = extracted
            refreshBiometricState(resetManualChoice: true)
            state.stage = .localUnlock
        case .keychainSaved(.failure(let error), let phraseSnapshot):
            state.awaitingSystemAuth = false
            phraseSnapshot?.erase()
            secureSlot.revoke()
            state.displayID = nil
            state.phraseRevealed = false
            state.hasPhraseSnapshot = false
            state.failure = (error == .failed || error == .invalidData) ? .onboardingProtocol : error
        case .biometricAuthenticated(.success):
            state.awaitingSystemAuth = false
            confirmWithGeneratedBiometricCode()
        case .biometricAuthenticated(.failure(let error)):
            state.awaitingSystemAuth = false
            if error != .cancelled {
                state.failure = .unavailableResource(error.failureKey)
            }
        case .biometricUnlockRefused(let error):
            state.awaitingSystemAuth = false
            if error == .notFound {
                state.hasBiometricUnlockForSavedAccount = false
            }
            if error != .cancelled {
                state.failure = .unavailableResource(error.failureKey)
            }
        case .recoveryPhraseLoaded(.success(let secret)):
            state.awaitingSystemAuth = false
            secureSlot.installRecoveryPhrase(secret)
            state.recoveryPhraseLoadedFromKeychain = true
        case .recoveryPhraseLoaded(.failure(let error)):
            state.awaitingSystemAuth = false
            if error != .cancelled {
                state.failure = .unavailableResource(error.failureKey)
            }
        case .recovery(.success(let metadata)): state.metadata = metadata; scheduleExpiry(metadata)
        case .recoveryRestarted(.success(let metadata)):
            state.metadata = metadata; state.confirmationConsumed = false; scheduleExpiry(metadata)
        case .recoveryRestarted(.failure(let error)):
            // No new ceremony: back to step 1, which shows why.
            state.metadata = nil; state.confirmationConsumed = false
            state.failure = (error == .failed || error == .invalidData) ? .onboardingProtocol : error
        case .confirmed(.success(let account)):
            expiry?.cancel(); secureSlot.revoke()
            state.awaitingSystemAuth = false
            state.confirmingAccountKey = false
            state.verifiedWordsReady = false; state.recoveryPhraseLoadedFromKeychain = false
            state.completedAccount = account; state.stage = .complete
            if account.networking != .live { watchNetwork(account) }
        case .confirmed(.failure(let error)) where state.stage == .recover && error != .outcomeUnknown:
            state.confirmingAccountKey = false
            recoveryRefused(error)
        case .linkJoined(.success(let progress)):
            applyLinkProgress(progress)
        case .linkJoined(.failure(.outcomeUnknown)), .linkJoined(.failure(.pairing(.busy))):
            if let operation = linkFallbackOperation, linkAccountID != nil {
                state.failure = nil
                state.link.step = .waiting(PairingProgress(operation: operation, phase: .commitments, expiresAt: linkFallbackExpiresAt ?? now()))
                scheduleLinkPoll(immediately: true)
            } else {
                failLink(.outcomeUnknown)
            }
        case .linkJoined(.failure(let error)):
            failLink(error)
        case .linkUpdated(.success(let progress), let confirmed):
            if let confirmed { linkConfirmedTranscript = confirmed }
            applyLinkProgress(progress)
        case .linkUpdated(.failure(let error), _):
            failLink(error)
        case .linkCancelled:
            resetLinkState()
        case .recoveryDeleted(.success):
            state.recoveryDeleteDone = true
            state.failure = nil
        case .recoveryDeleted(.failure(let error)):
            state.failure = error
        case .nodes(.failure(let error)), .node(.failure(let error)), .saved(.failure(let error), _), .defaultSet(.failure(let error)), .began(.failure(let error)), .display(.failure(let error)), .challenge(.failure(let error)), .recovery(.failure(let error)), .confirmed(.failure(let error)):
            state.awaitingSystemAuth = false
            state.confirmingAccountKey = false
            state.failure = (error == .failed || error == .invalidData) ? .onboardingProtocol : error
            if state.stage == .verifying { state.stage = .connectionFailed }
            if state.stage == .saving { state.stage = .saveFailed }
        }
    }

    /// A recovery confirmation the SDK refused with a named reason. The ceremony is gone. A wrong phrase changes no counter,
    /// so a new ceremony starts at once and the form stays on screen (its fields erased) with the reason under it; any other
    /// refusal starts again at step 1 with the reason shown. In the lock cover, the refusals that move the lock screen (the
    /// code wait after an accepted phrase, a wrong code, exhausted checks) hand over to the host, which closes the recovery
    /// and reads the state.
    private func recoveryRefused(_ error: AppFailure) {
        expiry?.cancel(); expiry = nil
        state.failure = error
        if error == .recoveryPhraseMismatch, !state.recoveryAccount.isEmpty {
            // The spent ceremony's metadata keeps the form mounted; the submit stays disabled until the new one arrives.
            let id = state.recoveryAccount
            run { [repository] in .recoveryRestarted(await repository.beginRecovery(accountID: id)) }
            return
        }
        state.confirmationConsumed = false; state.metadata = nil
        guard state.recoversLockedAccount else { return }
        switch error {
        case .accountCodeWait, .accountCode(.retryLater), .accountCode(.wrong), .accountCode(.attemptsExhausted): emit(.lockRecoveryEnded(error))
        default: break
        }
    }

    private func scheduleExpiry(_ metadata: CeremonyMetadata) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(metadata.expiresInMilliseconds)) }
            catch { return }
            self?.send(.expired)
        }
    }

    /// Follows `account.status` after creation or unlock until the SDK reports networking live, so the
    /// completion step shows the real state instead of the confirmation's snapshot.
    private func watchNetwork(_ account: AccountRecord) {
        network?.cancel(); state.watchingNetwork = true
        let plan = networkWatch
        network = Task { [weak self, repository] in
            for _ in 0..<plan.attempts {
                do { try await Task.sleep(for: plan.interval) } catch { return }
                guard case .success(let networking) = await repository.networking(accountID: account.id) else { continue }
                guard let self, !Task.isCancelled, self.state.completedAccount?.id == account.id else { return }
                if networking == .live {
                    self.state.completedAccount = AccountRecord(id: account.id, displayName: account.displayName, isLocked: account.isLocked, networking: .live)
                    self.state.watchingNetwork = false; return
                }
            }
            self?.state.watchingNetwork = false
        }
    }

    /// Test barrier for the networking watch.
    func settleNetwork() async { await network?.value }
    /// Test barrier for the pairing join status poll.
    func settleLinkPoll() async { await linkPoll?.value }

    private func applyLinkProgress(_ progress: PairingProgress) {
        guard state.stage == .link else { return }
        if progress.phase == .completed {
            stopLinkPolling()
            let accountID = linkAccountID ?? ""
            let displayName = progress.peerName.flatMap { NativePairingRepository.validName($0) } ?? state.link.deviceName
            let account = AccountRecord(id: accountID, displayName: displayName, isLocked: false, networking: .networkingPending)
            state.completedAccount = account
            state.stage = .complete
            watchNetwork(account)
            return
        }
        if progress.phase.isTerminal {
            stopLinkPolling()
            state.link.step = .failed(progress)
            if let result = progress.result, let issue = PairingIssue.sdk(result) { state.failure = .pairing(issue) }
            return
        }
        if progress.canCompare && progress.transcriptHash != linkConfirmedTranscript {
            state.link.step = .compare(progress)
        } else {
            state.link.step = .waiting(progress)
        }
        scheduleLinkPoll()
    }

    private func failLink(_ failure: AppFailure) {
        state.failure = failure
        if case .joining = state.link.step {
            stopLinkPolling(); state.link.step = .failed(nil); return
        }
        if case .pairing(let issue) = failure, issue != .busy, issue != .comparisonChanged, issue != .publicationPending, issue != .deviceName, issue != .notFound {
            stopLinkPolling(); state.link.step = .failed(nil); return
        }
        if state.link.operation != nil { scheduleLinkPoll() }
    }

    private func scheduleLinkPoll(immediately: Bool = false) {
        guard state.stage == .link, let accountID = linkAccountID, let operation = state.link.operation else { return }
        linkPoll?.cancel()
        let epoch = generation, interval = pairingPollInterval
        linkPoll = Task { [weak self, pairing] in
            if !immediately { try? await Task.sleep(for: interval) }
            guard !Task.isCancelled, let self, self.generation == epoch, !self.state.busy,
                  self.state.stage == .link, self.state.link.operation == operation else { return }
            let result = await pairing.status(account: accountID, operation: operation)
            guard !Task.isCancelled, self.generation == epoch, !self.state.busy, self.state.stage == .link else { return }
            switch result {
            case .success(let progress): self.state.failure = nil; self.applyLinkProgress(progress)
            case .failure(let failure): self.failLink(failure)
            }
        }
    }

    private func stopLinkPolling() { linkPoll?.cancel(); linkPoll = nil }

    private func resetLinkState() {
        stopLinkPolling()
        pendingInvitation?.erase(); pendingInvitation = nil
        linkAccountID = nil; linkConfirmedTranscript = nil
        linkFallbackOperation = nil; linkFallbackExpiresAt = nil
        state.link = LinkJoinState()
    }

    private func cleanup(dismiss: Bool) {
        network?.cancel(); network = nil
        stopLinkPolling()
        pendingInvitation?.erase(); pendingInvitation = nil
        let cancelLink: (account: String, operation: PairingOperation)? = {
            guard state.stage == .link, let accountID = linkAccountID, let operation = state.link.operation else { return nil }
            if case .waiting(let progress) = state.link.step, progress.isFinalizing { return nil }
            return (accountID, operation)
        }()
        linkAccountID = nil; linkConfirmedTranscript = nil
        nodeReturnStage = nil
        generation &+= 1; let epoch = generation
        secureSlot.revoke()
        emit(.revokeRecovery); expiry?.cancel(); expiry = nil
        let previous = work; previous?.cancel()
        // Preserve non-secret device node records & selection so cancelling a step never forgets saved/trusted custom nodes.
        let preservedNodes = state.nodes
        let preservedNodesLoaded = state.nodesLoaded
        let preservedSelectedNodeID = state.selectedNodeID
        state = base
        if !preservedNodes.isEmpty || preservedNodesLoaded {
            state.nodes = preservedNodes
            state.nodesLoaded = preservedNodesLoaded
            if let preservedSelectedNodeID, preservedNodes.contains(where: { $0.id == preservedSelectedNodeID && $0.canCreateAccount }) {
                state.selectedNodeID = preservedSelectedNodeID
            } else {
                state.selectedNodeID = (preservedNodes.first(where: { $0.isDefault && $0.canCreateAccount }) ?? preservedNodes.first(where: \.canCreateAccount))?.id
            }
        }
        refreshBiometricState(resetManualChoice: true)
        state.busy = true
        work = Task { [weak self, repository, pairing] in
            await previous?.value
            if let cancelLink {
                _ = await pairing.cancel(account: cancelLink.account, operation: cancelLink.operation, operationID: UUID().uuidString)
            }
            let result = await repository.cancel()
            let unresolved = await repository.confirmationUnresolved()
            guard let self, self.generation == epoch else { return }
            self.state.busy = false
            self.unresolvedConfirmation = unresolved
            self.state.confirmationConsumed = unresolved
            if unresolved { self.state.failure = .outcomeUnknown }
            if case .failure(let error) = result { self.state.failure = error; self.state.confirmationConsumed = true }
            if dismiss { self.emit(.dismissed) }
        }
    }

    public func settle() async { await work?.value }
    deinit { work?.cancel(); expiry?.cancel(); network?.cancel(); linkPoll?.cancel(); pendingInvitation?.erase() }
}
