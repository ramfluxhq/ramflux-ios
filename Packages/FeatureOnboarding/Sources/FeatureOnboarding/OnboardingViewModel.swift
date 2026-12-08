// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
@Observable @MainActor public final class OnboardingViewModel {
    public private(set) var state: OnboardingState
    private let repository: any OnboardingRepository
    private let nodes: any NodeRepository
    private let pairing: any PairingRepository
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
    /// The state a cleanup returns to: the plain start, or the unlock step of a known account.
    @ObservationIgnored private let base: OnboardingState
    public init(repository: any OnboardingRepository, nodes: any NodeRepository, pairing: any PairingRepository = UnavailablePairingRepository(),
                state: OnboardingState = OnboardingState(), now: @escaping @Sendable () -> Date = Date.init,
                emit: @escaping @MainActor (OnboardingEvent) -> Void) {
        self.repository = repository; self.nodes = nodes; self.pairing = pairing; self.state = state; self.base = state; self.now = now; self.emit = emit
    }
    public func send(_ action: OnboardingAction) {
        switch action {
        case .disappeared, .conceal, .cancel: cleanup(dismiss: action == .cancel); return
        case .expired: cleanup(dismiss: false); state.failure = .unavailableResource("onboarding.failure.setupExpired"); return
        default: break
        }
        guard !state.busy else { if case .submit(let input) = action { input.erase() }; return }
        state.failure = nil
        switch action {
        case .appeared:
            // The recovery inside the lock cover has no node step. The node list is a device-wide read that the SDK refuses while
            // an account's app lock is engaged, so asking for it there only produced an unrelated refusal on the recovery page.
            guard !state.recoversLockedAccount else { return }
            run { [nodes] in .nodes(await nodes.list()) }
        case .nameChanged(let value): state.name = String(value.prefix(256))
        case .expectedNodeKeyChanged(let value): state.expectedNodeKey = value.trimmingCharacters(in: .whitespacesAndNewlines); state.reviewedNode = nil
        case .addressChanged(let value): state.address = String(value.prefix(2048)); state.candidate = nil; state.reviewedNode = nil; state.expectedNodeKey = ""; state.builtinPin = nil
        case .recoveryAccountChanged(let value): if state.knownAccountName == nil, !state.recoveryAccountFixed { state.recoveryAccount = String(value.prefix(256)) }
        case .forgetKnownAccount: if state.knownAccountName != nil, !state.recoveryAccount.isEmpty { state.confirmingForget = true }
        case .confirmForget(let confirmed):
            state.confirmingForget = false
            if confirmed, state.knownAccountName != nil, !state.recoveryAccount.isEmpty { emit(.forgetAccount(state.recoveryAccount)) }
        case .nodeSelected(let id): if state.nodes.contains(where: { $0.id == id && $0.canCreateAccount }) { state.selectedNodeID = id }
        case .unlockExisting: state.creatingAccount = false; state.unlockingSavedAccount = true; state.showingUnlockInfo = false; state.stage = .localUnlock
        case .getStarted: if state.stage == .connection { state.stage = .welcome }
        case .existingAccount: state.creatingAccount = false; state.stage = .start
        case .unlockInfo(let visible): state.showingUnlockInfo = visible
        case .create: state.creatingAccount = true; state.unlockingSavedAccount = false; state.stage = .create
        case .recover: state.creatingAccount = false; state.stage = .recover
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
        case .customNode: state.reviewedNode = nil; state.candidate = nil; state.expectedNodeKey = ""; state.builtinPin = nil; state.stage = .address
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
        case .showPhrase: run { [repository] in .display(await repository.showPhrase()) }
        case .hidePhrase:
            emit(.revokeRecovery); state.displayID = nil
            run { [repository] in .challenge(await repository.hideAndChallenge()) }
        case .beginRecovery:
            guard !unresolvedConfirmation else { state.failure = .outcomeUnknown; return }
            guard !state.recoveryAccount.isEmpty else { state.failure = .invalidInput; return }
            let id = state.recoveryAccount
            run { [repository] in .recovery(await repository.beginRecovery(accountID: id)) }
        case .continueUnlock: if state.stage == .confirmPhrase { state.stage = .localUnlock }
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
                state.confirmationConsumed = true
                run { [repository] in .confirmed(await repository.confirmRecovery(anchor: anchor, submission: input)) }
            } else {
                guard state.stage == .localUnlock, state.positions.count == 3 else { input.erase(); return }
                state.confirmationConsumed = true
                run { [repository] in .confirmed(await repository.confirm(input)) }
            }
        case .done: if let account = state.completedAccount { emit(state.creatingAccount ? .accountCreated(account) : .completed(account)) }
        default: break
        }
    }
    private enum Completion: Sendable {
        case nodes(RepositoryResult<[NodeRecord]>), node(RepositoryResult<NodeRecord>), saved(RepositoryResult<Void>, String), defaultSet(RepositoryResult<Void>)
        case began(RepositoryResult<CeremonyMetadata>), display(RepositoryResult<RecoveryDisplay>), challenge(RepositoryResult<[Int]>)
        case recovery(RepositoryResult<CeremonyMetadata>), confirmed(RepositoryResult<AccountRecord>)
        /// A new recovery ceremony started after a wrong phrase, while the form and its refusal line stay on screen.
        case recoveryRestarted(RepositoryResult<CeremonyMetadata>)
        case linkJoined(RepositoryResult<PairingProgress>)
        case linkUpdated(RepositoryResult<PairingProgress>, confirmedTranscript: String?)
        case linkCancelled(RepositoryResult<PairingProgress>)
    }
    private func run(_ operation: @escaping @Sendable () async -> Completion) {
        generation &+= 1; let epoch = generation; state.busy = true
        work = Task { [weak self] in
            let result = await operation()
            guard !Task.isCancelled, let self, self.generation == epoch else {
                if case .display(.success(let display)) = result { display.erase() }; return
            }
            self.state.busy = false; self.apply(result)
        }
    }
    private func apply(_ completion: Completion) {
        if case .confirmed(.failure(.outcomeUnknown)) = completion { unresolvedConfirmation = true }
        switch completion {
        case .nodes(.success(let nodes)):
            state.nodes = nodes; state.nodesLoaded = true
            // The default node when it can take an account, otherwise the first trusted one: trusting a node pins it without
            // making it the default, so after a relaunch a trusted node is still offered instead of "no confirmed node".
            state.selectedNodeID = (nodes.first(where: { $0.isDefault && $0.canCreateAccount }) ?? nodes.first(where: \.canCreateAccount))?.id
            // No node at all (a first run, or a removal that took the last one): the welcome asks for the node address, not an error card.
            if nodes.isEmpty, state.stage == .connection { state.stage = .address }
        // A built-in node arrives with the operator key from the build's list, so trusting it pins `operator`; a key that
        // differs is refused by the same check as a typed operator key.
        case .node(.success(let node)): state.reviewedNode = nil; state.expectedNodeKey = state.builtinPin ?? ""; state.builtinPin = nil; state.candidate = node; state.stage = .identity
        case .saved(.success, let pinSource):
            if let candidate = state.candidate {
                let confirmed = NodeRecord(id: candidate.id, origin: candidate.origin, fingerprint: candidate.fingerprint,
                    publicKey: candidate.publicKey, isDefault: candidate.isDefault, enabled: candidate.enabled,
                    isConfirmed: true, pinSource: pinSource)
                state.candidate = confirmed; state.nodes.removeAll { $0.id == confirmed.id }; state.nodes.append(confirmed)
                state.selectedNodeID = confirmed.id
            }
            state.stage = .saved
        case .defaultSet(.success): state.selectedNodeID = state.candidate?.id; state.stage = .saved
        case .began(.success(let metadata)):
            state.metadata = metadata; state.stage = .savePhrase; scheduleExpiry(metadata)
        case .display(.success(let display)):
            let id = UUID(); state.displayID = id; emit(.presentRecovery(id, display))
        case .challenge(.success(let positions)): state.positions = positions; state.stage = .confirmPhrase
        case .recovery(.success(let metadata)): state.metadata = metadata; scheduleExpiry(metadata)
        case .recoveryRestarted(.success(let metadata)):
            state.metadata = metadata; state.confirmationConsumed = false; scheduleExpiry(metadata)
        case .recoveryRestarted(.failure(let error)):
            // No new ceremony: back to step 1, which shows why.
            state.metadata = nil; state.confirmationConsumed = false
            state.failure = (error == .failed || error == .invalidData) ? .onboardingProtocol : error
        case .confirmed(.success(let account)):
            expiry?.cancel(); state.completedAccount = account; state.stage = .complete
            if account.networking != .live { watchNetwork(account) }
        case .confirmed(.failure(let error)) where state.stage == .recover && error != .outcomeUnknown:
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
        case .nodes(.failure(let error)), .node(.failure(let error)), .saved(.failure(let error), _), .defaultSet(.failure(let error)), .began(.failure(let error)), .display(.failure(let error)), .challenge(.failure(let error)), .recovery(.failure(let error)), .confirmed(.failure(let error)):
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
        generation &+= 1; let epoch = generation
        emit(.revokeRecovery); expiry?.cancel(); expiry = nil
        let previous = work; previous?.cancel()
        state = base; state.busy = true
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
