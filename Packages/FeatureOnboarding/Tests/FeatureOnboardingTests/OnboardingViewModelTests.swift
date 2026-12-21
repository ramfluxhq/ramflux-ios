// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureOnboarding
private actor FlowFake: OnboardingRepository, NodeRepository {
    let gate: MutationGate?
    private let confirmSucceeds: Bool
    init(gate: MutationGate? = nil, confirmSucceeds: Bool = false) { self.gate = gate; self.confirmSucceeds = confirmSucceeds }

    private(set) var origins: [String] = []
    private(set) var saved: [NodeRecord] = []
    private(set) var confirmations = 0
    private(set) var cancellations = 0
    func list() -> RepositoryResult<[NodeRecord]> { .success([]) }
    func inspect(_ origin: String) -> RepositoryResult<NodeRecord> { origins.append(origin); return .success(NodeRecord(id: "node", origin: origin, fingerprint: "fingerprint", publicKey: "observed-key")) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) -> RepositoryResult<Void> { saved.append(node); return .success(()) }
    func setDefault(_ node: NodeRecord, operationID: String) -> RepositoryResult<Void> { .success(()) }
    private(set) var trusts = 0
    func trust(_ node: NodeRecord, operationID: String) -> RepositoryResult<Void> { trusts += 1; return .success(()) }
    func begin(name: String, nodeID: String?) -> RepositoryResult<CeremonyMetadata> { .success(CeremonyMetadata(id: "ceremony", expiresInMilliseconds: 60_000)) }
    func showPhrase() -> RepositoryResult<RecoveryDisplay> { .failure(.unsupported) }
    func hideAndChallenge() -> RepositoryResult<[Int]> { .success([3, 7, 11]) }
    func confirmationUnresolved() async -> Bool { confirmations > 0 && !confirmSucceeds }
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { confirmations += 1; if let gate { await gate.wait() }; submission.erase(); return confirmSucceeds ? .success(AccountRecord(id: "new-account", displayName: "New account", isLocked: false)) : .failure(.outcomeUnknown) }
    func beginRecovery(accountID: String) -> RepositoryResult<CeremonyMetadata> { .success(CeremonyMetadata(id: "recovery", expiresInMilliseconds: 60_000, anchor: "fingerprint")) }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> { confirmations += 1; submission.erase(); return .success(AccountRecord(id: "account", displayName: "Account", isLocked: false)) }
    private(set) var unlocked: [String] = []
    func unlock(accountID: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> { unlocked.append(accountID); submission.erase(); return .failure(.locked) }
    func cancel() -> RepositoryResult<Void> { cancellations += 1; return .success(()) }
    private(set) var networkReads = 0
    func networking(accountID: String) -> RepositoryResult<AccountNetworking> { networkReads += 1; return .success(networkReads >= 2 ? .live : .networkingPending) }
}
private struct ListedNodes: NodeRepository {
    let nodes: [NodeRecord]
    func list() async -> RepositoryResult<[NodeRecord]> { .success(nodes) }
    func inspect(_ origin: String) async -> RepositoryResult<NodeRecord> { .failure(.unsupported) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func setDefault(_ node: NodeRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
}
/// A locked account's recovery: the device-wide node list is refused as the app lock refuses it, and the first
/// confirmation is refused for a phrase that is not the account's.
private actor LockedRecoveryFake: OnboardingRepository, NodeRepository {
    private(set) var nodeLists = 0
    private(set) var begins = 0
    private(set) var confirmations = 0
    var beginFails = false
    func failNextBegin() { beginFails = true }
    func list() -> RepositoryResult<[NodeRecord]> { nodeLists += 1; return .failure(.locked) }
    func inspect(_ origin: String) -> RepositoryResult<NodeRecord> { .failure(.unsupported) }
    func save(_ node: NodeRecord, expectedPublicKey: String, operationID: String) -> RepositoryResult<Void> { .failure(.unsupported) }
    func setDefault(_ node: NodeRecord, operationID: String) -> RepositoryResult<Void> { .failure(.unsupported) }
    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) -> RepositoryResult<CeremonyMetadata> { .failure(.unsupported) }
    func showPhrase() -> RepositoryResult<RecoveryDisplay> { .failure(.unsupported) }
    func hideAndChallenge() -> RepositoryResult<[Int]> { .failure(.unsupported) }
    func confirm(_ submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.unsupported) }
    private(set) var begunFor: [String] = []
    func beginRecovery(accountID: String) -> RepositoryResult<CeremonyMetadata> {
        begins += 1; begunFor.append(accountID)
        if beginFails { beginFails = false; return .failure(.offline) }
        return .success(CeremonyMetadata(id: "recovery-\(begins)", expiresInMilliseconds: 60_000, anchor: "anchor-\(begins)"))
    }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> {
        confirmations += 1; submission.erase(); return .failure(.recoveryPhraseMismatch)
    }
    func unlock(accountID: String, submission: SensitiveSubmission) -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.unsupported) }
    func cancel() -> RepositoryResult<Void> { .success(()) }
}
@MainActor private final class EventLog {
    private(set) var items: [OnboardingEvent] = []
    func append(_ event: OnboardingEvent) { items.append(event) }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct OnboardingViewModelTests {
    /// A built-in node is checked like a typed address, with the operator key from the build's list: a matching key pins
    /// it as `operator`, a different key is refused as a key mismatch and nothing is saved.
    @Test func builtinNodeUsesTheListedOperatorKey() async {
        for (pin, saves) in [("observed-key", 1), ("other-key", 0)] {
            let fake = FlowFake()
            var initial = OnboardingState(stage: .address)
            initial.builtinNodes = [BuiltinNode(address: "https://node.example:8443", operatorPin: pin, label: "Test node")]
            let model = OnboardingViewModel(repository: fake, nodes: fake, state: initial, emit: { _ in })
            #expect(model.state.offeredBuiltinNodes.count == 1)
            model.send(.builtinNode("https://node.example:8443")); await model.settle()
            #expect(await fake.origins == ["https://node.example:8443"]); #expect(model.state.stage == .identity); #expect(model.state.expectedNodeKey == pin)
            model.send(.trustNode); await model.settle()
            #expect(await fake.saved.count == saves); #expect(await fake.trusts == 0)
            #expect(model.state.failure == (saves == 0 ? .nodeKeyMismatch : nil))
        }
    }
    /// The recovery inside the lock cover opens on a neutral step 1: it never asks for the device-wide node list, whose
    /// app-lock refusal would otherwise show as a failure there. A wrong phrase keeps the form on screen with its reason
    /// under it, on a new ceremony; when that new ceremony cannot start, step 1 shows why.
    @Test func lockRecoveryStartsNeutralAndAWrongPhraseKeepsTheForm() async {
        let fake = LockedRecoveryFake()
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: .recoverLockedAccount("account-a"), emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(await fake.nodeLists == 0)
        #expect(model.state.failure == nil); #expect(model.state.stage == .recover); #expect(model.state.metadata == nil)
        model.send(.beginRecovery); await model.settle()
        #expect(model.state.metadata?.anchor == "anchor-1")
        model.send(.submit(SensitiveSubmission(values: ["phrase": "words", "passphrase": "135790"])))
        await model.settle(); await model.settle()
        #expect(await fake.confirmations == 1); #expect(await fake.begins == 2)
        #expect(model.state.failure == .recoveryPhraseMismatch)
        #expect(model.state.metadata?.anchor == "anchor-2"); #expect(!model.state.confirmationConsumed); #expect(!model.state.busy)
        await fake.failNextBegin()
        model.send(.submit(SensitiveSubmission(values: ["phrase": "words", "passphrase": "135790"])))
        await model.settle(); await model.settle()
        #expect(model.state.metadata == nil); #expect(model.state.failure == .offline); #expect(!model.state.confirmationConsumed)
        // The onboarding outside the lock cover still reads the node list (its refusal stays a failure there).
        let plain = OnboardingViewModel(repository: fake, nodes: fake, emit: { _ in })
        plain.send(.appeared); await plain.settle()
        #expect(await fake.nodeLists == 1); #expect(plain.state.failure == .locked)
    }
    /// The recovery of a restored account is bound to that account: no id to type, no backup entry, and the ceremony
    /// begins for it. It is not the lock cover: no lock-recovery hand-over is emitted.
    @Test func restoredAccountRecoveryIsBoundToTheRestoredAccount() async {
        let fake = LockedRecoveryFake(), events = EventLog()
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: .recoverRestoredAccount("restored-a", name: "Ada"), emit: { events.append($0) })
        #expect(model.state.recoveryAccountFixed); #expect(!model.state.recoversLockedAccount); #expect(model.state.stage == .recover)
        model.send(.recoveryAccountChanged("someone-else")); #expect(model.state.recoveryAccount == "restored-a")
        model.send(.restoreBackup); #expect(events.items.isEmpty)
        model.send(.beginRecovery); await model.settle()
        #expect(await fake.begunFor == ["restored-a"]); #expect(model.state.metadata?.anchor == "anchor-1")
    }
    /// A trusted node is pinned without becoming the default: after a relaunch it is still the selected node.
    @Test func aTrustedNodeIsSelectedWithoutADefault() async {
        let pending = NodeRecord(id: "pending", origin: "https://pending.example.org")
        let trusted = NodeRecord(id: "trusted", origin: "https://node.example.org", publicKey: "key", isConfirmed: true, pinSource: "tofu")
        let model = OnboardingViewModel(repository: FlowFake(), nodes: ListedNodes(nodes: [pending, trusted]), state: OnboardingState(), emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(model.state.selectedNodeID == "trusted")
        let preferred = NodeRecord(id: "default", origin: "https://default.example.org", publicKey: "key", isDefault: true, isConfirmed: true, pinSource: "operator")
        let withDefault = OnboardingViewModel(repository: FlowFake(), nodes: ListedNodes(nodes: [trusted, preferred]), state: OnboardingState(), emit: { _ in })
        withDefault.send(.appeared); await withDefault.settle()
        #expect(withDefault.state.selectedNodeID == "default")
        let none = OnboardingViewModel(repository: FlowFake(), nodes: ListedNodes(nodes: [pending]), state: OnboardingState(), emit: { _ in })
        none.send(.appeared); await none.settle()
        #expect(none.state.selectedNodeID == nil)
        // A node whose key changed, a plain http node without an operator pin and a disabled node are never selected,
        // neither as the default nor as the fallback, nor by tapping their row, and creation refuses them.
        let keyChanged = NodeRecord(id: "changed", origin: "https://changed.example.org", publicKey: "key", isConfirmed: true, pinSource: "tofu", safetyWarnings: ["key_changed"])
        let changedDefault = NodeRecord(id: "changed-default", origin: "https://default.example.org", publicKey: "key", isDefault: true, isConfirmed: true, pinSource: "operator", safetyWarnings: ["key_changed"])
        let plainHTTP = NodeRecord(id: "http", origin: "http://plain.example.org", publicKey: "key", isConfirmed: true, pinSource: "tofu")
        let disabled = NodeRecord(id: "disabled", origin: "https://disabled.example.org", publicKey: "key", enabled: false, isConfirmed: true, pinSource: "operator")
        let refused = OnboardingViewModel(repository: FlowFake(), nodes: ListedNodes(nodes: [changedDefault, keyChanged, plainHTTP, disabled]), state: OnboardingState(), emit: { _ in })
        refused.send(.appeared); await refused.settle()
        #expect(refused.state.selectedNodeID == nil)
        for id in ["changed-default", "changed", "http", "disabled"] { refused.send(.nodeSelected(id)); #expect(refused.state.selectedNodeID == nil) }
        refused.send(.create); refused.send(.nameChanged("Account")); refused.send(.beginCreation); await refused.settle()
        #expect(refused.state.failure == .nodeRequired); #expect(refused.state.stage == .create)
        // Next to a usable node the refused ones are passed over.
        let mixed = OnboardingViewModel(repository: FlowFake(), nodes: ListedNodes(nodes: [changedDefault, keyChanged, plainHTTP, disabled, trusted]), state: OnboardingState(), emit: { _ in })
        mixed.send(.appeared); await mixed.settle()
        #expect(mixed.state.selectedNodeID == "trusted")
        // The key-changed row's way on is the address step for that node, prefilled with its address. The node is
        // still not selected, and the action does nothing for a node whose key did not change.
        mixed.send(.create); mixed.send(.enterOperatorKey(nodeID: "trusted")); #expect(mixed.state.stage == .create); #expect(mixed.state.address.isEmpty)
        mixed.send(.enterOperatorKey(nodeID: "changed"))
        #expect(mixed.state.stage == .address); #expect(mixed.state.address == "https://changed.example.org")
        #expect(mixed.state.candidate == nil); #expect(mixed.state.expectedNodeKey.isEmpty); #expect(mixed.state.selectedNodeID == "trusted")
        mixed.send(.checkAddress); #expect(mixed.state.stage == .normalizedAddress); #expect(mixed.state.normalized?.origin == "https://changed.example.org")
    }
    /// A listed node the core flagged `key_changed` is never "already trusted", even when discovery shows the pinned key again
    /// without the warning: the key-changed warning is shown and only an operator key moves on.
    @Test func aListedKeyChangedNodeIsNeverTrustedAgainOnFirstUse() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .identity)
        state.nodes = [NodeRecord(id: "node", origin: "https://example.org", publicKey: "key", isConfirmed: true, pinSource: "tofu", safetyWarnings: ["key_changed"])]
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: "key", pinSource: "tofu")
        #expect(state.candidateKeyChanged); #expect(!state.candidateAlreadyTrusted); #expect(state.pinnedCandidate == nil)
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        vm.send(.continueTrusted); #expect(vm.state.stage == .identity)
        vm.send(.trustNode); await vm.settle()
        #expect(vm.state.failure == .nodeKeyMismatch); #expect(await fake.trusts == 0); #expect(await fake.saved.isEmpty); #expect(vm.state.selectedNodeID == nil)
    }
    @Test func concealAfterConfirmationDispatchKeepsRepositoryFenceAfterCleanup() async {
        let gate = MutationGate(), fake = FlowFake(gate: gate)
        defer { gate.release() }
        var state = OnboardingState(stage: .localUnlock); state.positions = [3,7,11]
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        model.send(.submit(SensitiveSubmission(values: [:])))
        var dispatched = gate.entered.stream.makeAsyncIterator(); _ = await dispatched.next()
        model.send(.conceal); gate.release(); await model.settle()
        #expect(model.state.confirmationConsumed); #expect(model.state.failure == .outcomeUnknown)
        model.send(.create); model.send(.nameChanged("Fresh")); model.send(.beginCreation); await model.settle()
        #expect(model.state.failure == .outcomeUnknown); #expect(await fake.confirmations == 1)
    }
    @Test func refusedAccountCodeDoesNotSpendTheSingleConfirmation() async {
        let fake = FlowFake(confirmSucceeds: true)
        var state = OnboardingState(stage: .localUnlock); state.positions = [3, 7, 11]
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        let words = ["word1": "a", "word2": "b", "word3": "c"]
        model.send(.submit(SensitiveSubmission(values: words.merging(["passphrase": "111111", "passphraseRepeat": "111111"]) { $1 }, accountCode: .new)))
        #expect(model.state.failure == .accountCode(.trivial)); #expect(!model.state.confirmationConsumed)
        model.send(.submit(SensitiveSubmission(values: words.merging(["passphrase": "135790", "passphraseRepeat": "135709"]) { $1 }, accountCode: .new)))
        #expect(model.state.failure == .accountCode(.mismatch)); #expect(await fake.confirmations == 0)
        model.send(.submit(SensitiveSubmission(values: words.merging(["passphrase": "135790", "passphraseRepeat": "135790"]) { $1 }, accountCode: .new))); await model.settle()
        #expect(await fake.confirmations == 1); #expect(model.state.stage == .complete)
    }
    @Test func completionFollowsTheSDKNetworkingStateUntilLive() async {
        let fake = FlowFake(confirmSucceeds: true)
        var state = OnboardingState(stage: .localUnlock); state.positions = [3, 7, 11]
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        model.networkWatch = (5, .milliseconds(1))
        let words = ["word1": "a", "word2": "b", "word3": "c", "passphrase": "135790", "passphraseRepeat": "135790"]
        model.send(.submit(SensitiveSubmission(values: words, accountCode: .new))); await model.settle()
        #expect(model.state.stage == .complete); #expect(model.state.completedAccount?.networking != .live)
        await model.settleNetwork()
        #expect(model.state.completedAccount?.networking == .live); #expect(!model.state.watchingNetwork)
        #expect(await fake.networkReads == 2)
    }
    @Test func onlyStepsWithAKitHeaderHideTheSystemBackControl() {
        #expect(!OnboardingScreen.drawsOwnBack(OnboardingState(stage: .connection)))
        #expect(!OnboardingScreen.drawsOwnBack(OnboardingState(stage: .welcome)))
        #expect(OnboardingScreen.drawsOwnBack(OnboardingState(stage: .start)))
        #expect(OnboardingScreen.drawsOwnBack(OnboardingState(stage: .address)))
        #expect(OnboardingScreen.drawsOwnBack(.unlockKnown(account: "a", name: "A")))
    }
    @Test func knownAccountUnlockAsksOnlyForTheCodeAndCanForgetARefusedAccount() async {
        let fake = FlowFake(); var events: [OnboardingEvent] = []
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: .unlockKnown(account: "account-a", name: "Ada"), emit: { events.append($0) })
        #expect(model.state.stage == .localUnlock && model.state.unlockingSavedAccount && model.state.knownAccountName == "Ada")
        // The account id is fixed by the SDK's account list, not typed.
        model.send(.recoveryAccountChanged("account-other")); #expect(model.state.recoveryAccount == "account-a")
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "135790"], accountCode: .existing))); await model.settle()
        #expect(await fake.unlocked == ["account-a"]); #expect(model.state.failure == .locked)
        // Removal from this phone asks for a confirmation first.
        model.send(.forgetKnownAccount); #expect(model.state.confirmingForget && events.isEmpty)
        model.send(.confirmForget(true))
        #expect(events.contains(.forgetAccount("account-a")))
        // A conceal returns to the same unlock step, not to the start of onboarding.
        model.send(.conceal); await model.settle()
        #expect(model.state.stage == .localUnlock && model.state.recoveryAccount == "account-a" && model.state.knownAccountName == "Ada")
    }
    @Test func restoreFromBackupHandsOverToTheBackupScreenWithoutTouchingTheRepository() async {
        let fake = FlowFake(); var events: [OnboardingEvent] = []
        let model = OnboardingViewModel(repository: fake, nodes: fake, emit: { events.append($0) })
        #expect(model.state.stage == .connection)
        model.send(.getStarted); #expect(model.state.stage == .welcome)
        model.send(.restoreBackup)
        #expect(events == [.restoreBackup]); #expect(model.state.stage == .welcome); #expect(!model.state.busy)
    }
    @Test func startBoardsLeadToTheExistingIdentityAndUnlockInformation() async {
        let fake = FlowFake()
        let model = OnboardingViewModel(repository: fake, nodes: fake, emit: { _ in })
        model.send(.existingAccount); #expect(model.state.stage == .start)
        model.send(.unlockInfo(true)); #expect(model.state.showingUnlockInfo)
        model.send(.unlockExisting)
        #expect(model.state.stage == .localUnlock && model.state.unlockingSavedAccount && !model.state.showingUnlockInfo)
        model.send(.getStarted); #expect(model.state.stage == .localUnlock, "get started only leaves the start board")
        model.send(.cancel); await model.settle()
        #expect(model.state.stage == .connection && !model.state.showingUnlockInfo)
    }
    @Test func originMustBeReviewedBeforeNetworkAndSavedKeyIsExact() async {
        let fake = FlowFake(); let model = OnboardingViewModel(repository: fake, nodes: fake, emit: { _ in })
        model.send(.customNode); model.send(.addressChanged("example.org/invite?token=secret")); model.send(.checkAddress)
        #expect(model.state.stage == .normalizedAddress); #expect(await fake.origins.isEmpty)
        model.send(.inspectOrigin); await model.settle()
        #expect(await fake.origins == ["https://example.org"])
        model.send(.expectedNodeKeyChanged("observed-key")); model.send(.reviewNodeKey); model.send(.saveNode); await model.settle()
        #expect(await fake.saved.first?.publicKey == "observed-key")
        #expect(model.state.stage == .saved)
    }
    @Test func aChangedNodeKeyIsNeverTrustedOnFirstUse() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .identity)
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: "new-key", safetyWarnings: ["tofu_unverified", "key_changed"])
        #expect(state.candidateKeyChanged); #expect(!state.candidateAlreadyTrusted)
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        vm.send(.trustNode); await vm.settle()
        #expect(vm.state.failure == .nodeKeyMismatch); #expect(vm.state.stage == .identity); #expect(await fake.trusts == 0); #expect(await fake.saved.isEmpty)
        vm.send(.expectedNodeKeyChanged("new-key")); vm.send(.trustNode); await vm.settle()
        #expect(await fake.trusts == 0); #expect(await fake.saved.count == 1); #expect(vm.state.nodes.first?.pinSource == "operator")
    }
    @Test func aStoredPinWithAnotherKeyCountsAsChangedEvenWithoutTheWarning() {
        var state = OnboardingState(stage: .identity)
        state.nodes = [NodeRecord(id: "node", origin: "https://example.org", publicKey: "old-key", isConfirmed: true, pinSource: "operator")]
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: "new-key")
        #expect(state.candidateKeyChanged); #expect(!state.candidateAlreadyTrusted)
    }
    @Test func aNodeAlreadyPinnedWithTheSameKeyContinuesWithoutTrusting() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .identity)
        state.nodes = [NodeRecord(id: "node", origin: "https://example.org", publicKey: "key", isConfirmed: true, pinSource: "operator")]
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: "key", pinSource: "operator")
        #expect(state.candidateAlreadyTrusted)
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        vm.send(.trustNode); await vm.settle()
        #expect(vm.state.stage == .saved); #expect(vm.state.selectedNodeID == "node"); #expect(vm.state.candidate?.pinSource == "operator")
        #expect(await fake.trusts == 0); #expect(await fake.saved.isEmpty); #expect(vm.state.failure == nil)
    }
    @Test func aNewNodeStillGetsTheFirstConnectionTrust() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .identity)
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: "key")
        #expect(!state.candidateKeyChanged); #expect(!state.candidateAlreadyTrusted)
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        vm.send(.trustNode); await vm.settle()
        #expect(await fake.trusts == 1); #expect(vm.state.nodes.first?.pinSource == "tofu")
    }
    @Test func plainDiscoveryRequiresMatchingOperatorKeyBeforeSavingOrCreation() async {
        let fake = FlowFake(); let model = OnboardingViewModel(repository: fake, nodes: fake, emit: { _ in })
        model.send(.create); model.send(.nameChanged("Account")); model.send(.beginCreation); await model.settle()
        #expect(model.state.failure == .nodeRequired)
        model.send(.customNode); model.send(.addressChanged("http://example.org:80/path?query=1")); model.send(.checkAddress)
        #expect(model.state.normalized?.origin == "http://example.org")
        model.send(.inspectOrigin); await model.settle()
        model.send(.expectedNodeKeyChanged("different")); model.send(.saveNode); await model.settle()
        #expect(model.state.failure == .nodeKeyMismatch); #expect(await fake.saved.isEmpty)
        model.send(.expectedNodeKeyChanged("observed-key")); model.send(.reviewNodeKey); model.send(.saveNode); await model.settle()
        #expect(await fake.saved.count == 1); #expect(model.state.nodes.first?.pinSource == "operator")
        #expect(model.state.nodes.first?.canCreateAccount == true)
        model.send(.create); model.send(.beginCreation); await model.settle()
        #expect(model.state.stage == .savePhrase)
    }
    @Test func discoveryKeyIsNeverPresentationCopyAndFingerprintNeedsIndependentEntry() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .identity)
        let key = String(repeating: "k", count: 200)
        state.candidate = NodeRecord(id: "node", origin: "https://example.org", fingerprint: "fp", publicKey: key)
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        #expect(vm.state.visibleNodeFingerprint == nil)
        vm.send(.saveNode); await vm.settle(); #expect(await fake.saved.isEmpty)
        vm.send(.expectedNodeKeyChanged("mismatch")); vm.send(.reviewNodeKey)
        #expect(vm.state.failure == .nodeKeyMismatch); #expect(vm.state.visibleNodeFingerprint == nil)
        vm.send(.expectedNodeKeyChanged(key)); #expect(vm.state.expectedNodeKey == key)
        #expect(vm.state.visibleNodeFingerprint == nil)
        vm.send(.reviewNodeKey); #expect(vm.state.visibleNodeFingerprint == "fp")
        #expect(await fake.saved.isEmpty)
        vm.send(.expectedNodeKeyChanged("changed")); #expect(vm.state.visibleNodeFingerprint == nil)
        vm.send(.saveNode); await vm.settle(); #expect(await fake.saved.isEmpty)
    }
    @Test func successfulCreationEmitsNotificationOfferOnlyAfterDone() async {
        let fake = FlowFake(confirmSucceeds: true)
        var state = OnboardingState()
        state.nodes = [NodeRecord(id: "node", origin: "https://example.org", isConfirmed: true, pinSource: "operator")]
        state.selectedNodeID = "node"
        var events: [OnboardingEvent] = []
        let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { events.append($0) })
        vm.send(.create); vm.send(.nameChanged("New account")); vm.send(.beginCreation); await vm.settle()
        #expect(events.isEmpty)
        vm.send(.hidePhrase); await vm.settle(); vm.send(.continueUnlock)
        vm.send(.submit(SensitiveSubmission(values: [:]))); await vm.settle()
        #expect(vm.state.stage == .complete); #expect(!events.contains { if case .accountCreated = $0 { true } else { false } })
        vm.send(.done)
        #expect(events.contains { if case .accountCreated(let account) = $0 { account.id == "new-account" } else { false } })
    }
    @Test func notificationOfferEventIsOnlyForCreationNotUnlockOrRecovery() {
        let fake = FlowFake()
        for created in [false, true] {
            var state = OnboardingState(stage: .complete); state.creatingAccount = created
            let account = AccountRecord(id: "account", displayName: "Account", isLocked: false)
            state.completedAccount = account
            var events: [OnboardingEvent] = []
            let vm = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { events.append($0) })
            vm.send(.done)
            #expect(events == [created ? .accountCreated(account) : .completed(account)])
        }
    }
    @Test func confirmationIsOneAttemptAndUnknownOutcomeDoesNotRetry() async {
        let fake = FlowFake(); var state = OnboardingState(stage: .localUnlock); state.positions = [3,7,11]
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        model.send(.submit(SensitiveSubmission(values: [:]))); await model.settle()
        #expect(model.state.failure == .outcomeUnknown)
        model.send(.submit(SensitiveSubmission(values: [:]))); await model.settle()
        #expect(await fake.confirmations == 1)
    }
    /// No fingerprint ceremony. Nothing is submitted before the recovery began (no SDK anchor yet); once it began,
    /// the form submits with the SDK's own anchor and nothing to tick or compare.
    @Test func recoveryNeedsNoFingerprintCeremony() async {
        let fake = FlowFake(); let model = OnboardingViewModel(repository: fake, nodes: fake, emit: { _ in })
        model.send(.recover); model.send(.recoveryAccountChanged("existing-account"))
        model.send(.submit(SensitiveSubmission(values: [:]))); await model.settle()
        #expect(await fake.confirmations == 0)
        model.send(.beginRecovery); await model.settle()
        model.send(.submit(SensitiveSubmission(values: [:]))); await model.settle()
        #expect(await fake.confirmations == 1)
        #expect(model.state.stage == .complete)
        model.send(.conceal); await model.settle()
        #expect(model.state.metadata == nil); #expect(model.state.displayID == nil)
        #expect(await fake.cancellations == 1)
    }
    @Test func explicitExpiryCancelsBackendAndConcealsAllSecretState() async {
        let fake = FlowFake(); var state = OnboardingState()
        state.nodes = [NodeRecord(id: "node", origin: "https://example.org", isConfirmed: true, pinSource: "operator")]; state.selectedNodeID = "node"
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: state, emit: { _ in })
        model.send(.create); model.send(.nameChanged("Account")); model.send(.beginCreation); await model.settle()
        #expect(model.state.stage == .savePhrase)
        model.send(.expired); await model.settle()
        #expect(model.state.metadata == nil); #expect(model.state.displayID == nil)
        #expect(await fake.cancellations == 1)
    }
    @Test func unavailableRepositoryNeverCompletesCreation() async {
        let model = OnboardingViewModel(repository: UnavailableOnboardingRepository(), nodes: UnavailableNodeRepository(), emit: { _ in })
        model.send(.create); model.send(.nameChanged("Account")); model.send(.beginCreation); await model.settle()
        #expect(model.state.failure == .nodeRequired); #expect(model.state.completedAccount == nil)
    }
    @Test func everyScreenHasStableIdentityAndSecretActionsAreRedacted() {
        #expect(OnboardingPreviews.states.count == OnboardingStage.allCases.count)
        #expect(Set(OnboardingPreviews.states.map(\.stage.board)).count == OnboardingStage.allCases.count)
        #expect(String(describing: OnboardingAction.submit(SensitiveSubmission(values: ["phrase":"private"]))) == "submit")
        #expect(String(describing: OnboardingAction.linkInvitationChanged("ramflux-pair-v2:secret")) == "linkInvitationChanged")
    }
    @Test func linkExistingAccountCompletesJoinConfirmPollAndDone() async {
        let fake = FlowFake()
        let op = PairingOperation(id: "OP-JOIN-1", generation: 1)
        let sasProgress = PairingProgress(operation: op, phase: .sasPending, expiresAt: Date(timeIntervalSince1970: 1_900_000_300),
                                          transcriptHash: "TH-1", emoji: [0, 1, 2, 3, 4, 5, 6], peerDeviceID: "DEV-PRIMARY", peerName: "Primary Mac")
        let waitingProgress = PairingProgress(operation: op, phase: .mutuallyConfirmed, expiresAt: Date(timeIntervalSince1970: 1_900_000_300),
                                              transcriptHash: "TH-1", peerDeviceID: "DEV-PRIMARY", peerName: "Primary Mac")
        let completedProgress = PairingProgress(operation: op, phase: .completed, expiresAt: Date(timeIntervalSince1970: 1_900_000_300),
                                                transcriptHash: "TH-1", peerDeviceID: "DEV-PRIMARY", peerName: "Primary Mac")
        let pairing = LinkPairingFake(joinResult: .success(sasProgress), confirmResult: .success(waitingProgress), statusResults: [.success(completedProgress)])
        var events: [OnboardingEvent] = []
        let model = OnboardingViewModel(repository: fake, nodes: fake, pairing: pairing, now: { Date(timeIntervalSince1970: 1_900_000_000) }, emit: { events.append($0) })
        model.pairingPollInterval = .milliseconds(5)
        model.networkWatch = (1, .milliseconds(1))

        model.send(.link)
        #expect(model.state.stage == .link && model.state.failure == nil)
        if case .enterInvitation = model.state.link.step { } else { Issue.record("expected enterInvitation") }

        // Bad invitation is refused locally without calling SDK.
        model.send(.linkInvitationChanged("not-a-code"))
        model.send(.linkContinueInvitation)
        #expect(model.state.failure == .pairing(.invalidInput))

        // Valid invitation moves to setAccountCode and clears raw invitation string from state.
        let validJSON = #"{"invitation":{"body":{"expires_at":1900000300,"node_key":"nk","request_id":"OP-JOIN-1"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        model.send(.linkDeviceNameChanged("My iPhone"))
        model.send(.linkInvitationChanged(validJSON))
        model.send(.linkContinueInvitation)
        #expect(model.state.link.invitationCode.isEmpty)
        #expect(model.state.link.step == .setAccountCode)

        // Trivial account code is refused locally without calling pairing.join.
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "111111", "passphraseRepeat": "111111"], accountCode: .new)))
        #expect(model.state.failure == .accountCode(.trivial))
        #expect(await pairing.joinCalls == 0)

        // Valid 6-digit account code invokes pairing.join and lands on SAS compare.
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model.settle()
        #expect(await pairing.joinCalls == 1)
        #expect(model.state.link.step == .compare(sasProgress))

        // Confirming matching symbols transitions to waiting, then poll completes onboarding.
        model.send(.linkSymbolsMatch(true))
        await model.settle()
        #expect(await pairing.confirmCalls == 1)
        #expect(model.state.link.step == .waiting(waitingProgress))
        await model.settleLinkPoll()
        #expect(model.state.stage == .complete)
        #expect(model.state.completedAccount?.displayName == "Primary Mac")

        model.send(.done)
        #expect(events.count == 1)
        if case .completed(let account) = events.first {
            #expect(account.displayName == "Primary Mac")
        } else {
            Issue.record("expected completed event")
        }
    }
    @Test func linkCancelWhileFinalizingIsIgnoredAndWhileWaitingCancelsCeremony() async {
        let fake = FlowFake()
        let op = PairingOperation(id: "OP-JOIN-2", generation: 1)
        let finalizing = PairingProgress(operation: op, phase: .locallyInstalled, expiresAt: Date(timeIntervalSince1970: 1_900_000_300))
        let waiting = PairingProgress(operation: op, phase: .mutuallyConfirmed, expiresAt: Date(timeIntervalSince1970: 1_900_000_300))
        let pairing = LinkPairingFake(joinResult: .success(finalizing), confirmResult: .success(waiting), statusResults: [])
        let model = OnboardingViewModel(repository: fake, nodes: fake, pairing: pairing, now: { Date(timeIntervalSince1970: 1_900_000_000) }, emit: { _ in })
        model.pairingPollInterval = .seconds(60)
        let validJSON = #"{"invitation":{"body":{"expires_at":1900000300,"node_key":"nk","request_id":"OP-JOIN-2"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        model.send(.link)
        model.send(.linkInvitationChanged(validJSON))
        model.send(.linkContinueInvitation)
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model.settle()
        #expect(model.state.link.step == .waiting(finalizing))

        // Finalizing ceremony cannot be cancelled.
        model.send(.linkCancel)
        await model.settle()
        #expect(await pairing.cancelCalls == 0)
        #expect(model.state.link.step == .waiting(finalizing))

        // Non-finalizing waiting ceremony can be cancelled.
        let pairing2 = LinkPairingFake(joinResult: .success(waiting), confirmResult: .success(waiting), statusResults: [])
        let model2 = OnboardingViewModel(repository: fake, nodes: fake, pairing: pairing2, now: { Date(timeIntervalSince1970: 1_900_000_000) }, emit: { _ in })
        model2.pairingPollInterval = .seconds(60)
        model2.send(.link)
        model2.send(.linkInvitationChanged(validJSON))
        model2.send(.linkContinueInvitation)
        model2.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model2.settle()
        model2.send(.linkCancel)
        await model2.settle()
        #expect(await pairing2.cancelCalls == 1)
        #expect(model2.state.link.step == .enterInvitation)
    }
    @Test func linkJoinOutcomeUnknownRecoversViaStatusPollToSasCompare() async {
        let fake = FlowFake()
        let op = PairingOperation(id: "OP-JOIN-RECOVER", generation: 1)
        let sasProgress = PairingProgress(operation: op, phase: .sasPending, expiresAt: Date(timeIntervalSince1970: 1_900_000_300),
                                          transcriptHash: "TH-REC", emoji: [0, 1, 2, 3, 4, 5, 6], peerDeviceID: "DEV-PRIMARY", peerName: "Primary Phone")
        let pairing = LinkPairingFake(joinResult: .failure(.outcomeUnknown), confirmResult: .success(sasProgress), statusResults: [.success(sasProgress)])
        let model = OnboardingViewModel(repository: fake, nodes: fake, pairing: pairing, now: { Date(timeIntervalSince1970: 1_900_000_000) }, emit: { _ in })
        model.pairingPollInterval = .milliseconds(5)
        let validJSON = #"{"invitation":{"body":{"expires_at":1900000300,"node_key":"nk","request_id":"OP-JOIN-RECOVER"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        model.send(.link)
        model.send(.linkInvitationChanged(validJSON))
        model.send(.linkContinueInvitation)
        model.send(.submit(SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)))
        await model.settle()
        await model.settleLinkPoll()
        #expect(model.state.failure == nil)
        #expect(model.state.link.step == .compare(sasProgress))
    }

    @Test func onboardingWithExistingAccountsOffersBackExitAndDismissesOnCancel() async {
        let getStarted = OnboardingState(stage: .connection)
        let welcome = OnboardingState(stage: .welcome)
        #expect(!OnboardingScreen.drawsOwnBack(getStarted, canDismiss: false))
        #expect(OnboardingScreen.drawsOwnBack(getStarted, canDismiss: true))
        #expect(!OnboardingScreen.drawsOwnBack(welcome, canDismiss: false))
        #expect(OnboardingScreen.drawsOwnBack(welcome, canDismiss: true))
        var dismissed = false
        let fake = FlowFake()
        let model = OnboardingViewModel(repository: fake, nodes: fake, state: welcome) { event in
            if case .dismissed = event { dismissed = true }
        }
        model.send(.cancel)
        await model.settle()
        #expect(dismissed)
    }

    /// MOB-S04 preserves and exposes saved/trusted custom nodes, setDefault updates default flags in state,
    /// MOB-S19 preserves the selected custom node without resetting to the built-in official node, and
    /// negative controls reject untrusted/key-changed/disabled/plain-HTTP TOFU saved nodes.
    @Test func customNodePreservesSavedTrustedNodesAndSelectionAcrossS04AndS19() async {
        let official = NodeRecord(id: "official", origin: "https://node.ramflux.org", publicKey: "official-key", isDefault: true, enabled: true, isConfirmed: true, pinSource: "builtin")
        let custom = NodeRecord(id: "custom-node", origin: "https://custom.example.org:8443", publicKey: "custom-key", isDefault: false, enabled: true, isConfirmed: true, pinSource: "tofu")
        let keyChanged = NodeRecord(id: "changed", origin: "https://changed.example.org", publicKey: "k", isConfirmed: true, pinSource: "tofu", safetyWarnings: ["key_changed"])
        let unconfirmed = NodeRecord(id: "unconfirmed", origin: "https://pending.example.org", isConfirmed: false)
        let disabled = NodeRecord(id: "disabled", origin: "https://disabled.example.org", publicKey: "k", enabled: false, isConfirmed: true, pinSource: "operator")
        let plainHTTP = NodeRecord(id: "http-tofu", origin: "http://plain.example.org", publicKey: "k", isConfirmed: true, pinSource: "tofu")

        let repo = FlowFake()
        let nodesRepo = ListedNodes(nodes: [official, custom, keyChanged, unconfirmed, disabled, plainHTTP])
        let model = OnboardingViewModel(repository: repo, nodes: nodesRepo, emit: { _ in })

        model.send(.appeared); await model.settle()
        #expect(model.state.nodes.count == 6)
        #expect(model.state.selectedNodeID == official.id)

        // Open MOB-S19 (create), type a name, then tap node card to open MOB-S04: saved nodes stay visible!
        model.send(.getStarted)
        model.send(.create)
        model.send(.nameChanged("Ada"))
        model.send(.customNode)
        #expect(model.state.stage == .address)
        #expect(model.state.nodes.contains(where: { $0.id == custom.id }))

        // Negative controls: selecting keyChanged, unconfirmed, disabled, or plain-HTTP TOFU saved node is refused.
        for badID in [keyChanged.id, unconfirmed.id, disabled.id, plainHTTP.id] {
            model.send(.selectSavedNode(badID))
            #expect(model.state.stage == .address)
            #expect(model.state.selectedNodeID == official.id)
        }

        // Selecting the saved custom node switches selection and returns to MOB-S19 preserving typed display name.
        model.send(.selectSavedNode(custom.id))
        #expect(model.state.stage == .create)
        #expect(model.state.selectedNodeID == custom.id)
        #expect(model.state.name == "Ada")

        // Re-appearing (refreshing node list from SDK) MUST NOT overwrite the selected custom node back to official!
        model.send(.appeared); await model.settle()
        #expect(model.state.selectedNodeID == custom.id)

        // Returning to MOB-S04 and pressing Back preserves saved nodes, custom selection, and typed name.
        model.send(.customNode)
        #expect(model.state.stage == .address)
        #expect(model.state.nodes.contains(where: { $0.id == custom.id }))
        model.send(.backFromCustomNode)
        #expect(model.state.stage == .create)
        #expect(model.state.selectedNodeID == custom.id)
        #expect(model.state.name == "Ada")

        // Cancelling a step (cleanup) preserves saved device nodes and custom node selection instead of forgetting them.
        model.send(.cancel); await model.settle()
        #expect(model.state.nodes.contains(where: { $0.id == custom.id }))
        #expect(model.state.selectedNodeID == custom.id)

        // Adding a brand-new custom node and calling setDefault updates isDefault accurately,
        // and custom default nodes are NEVER mislabelled as the built-in official node.
        let freshModel = OnboardingViewModel(repository: repo, nodes: repo, emit: { _ in })
        freshModel.send(.customNode)
        freshModel.send(.addressChanged("https://custom-default.example.org:8443"))
        freshModel.send(.checkAddress)
        freshModel.send(.inspectOrigin); await freshModel.settle()
        freshModel.send(.trustNode); await freshModel.settle()
        #expect(freshModel.state.stage == .saved)
        #expect(freshModel.state.selectedNodeID == "node")
        freshModel.send(.setDefault); await freshModel.settle()
        let savedCustom = freshModel.state.nodes.first(where: { $0.id == "node" })
        #expect(savedCustom?.isDefault == true)
        #expect(savedCustom.map { OnboardingScreen.isOfficialNode($0) } == false)
        #expect(OnboardingScreen.isOfficialNode(official))
    }
}

private actor LinkPairingFake: PairingRepository {
    let joinResult: RepositoryResult<PairingProgress>
    let confirmResult: RepositoryResult<PairingProgress>
    var statusResults: [RepositoryResult<PairingProgress>]
    var joinCalls = 0
    var confirmCalls = 0
    var cancelCalls = 0
    init(joinResult: RepositoryResult<PairingProgress>, confirmResult: RepositoryResult<PairingProgress>, statusResults: [RepositoryResult<PairingProgress>]) {
        self.joinResult = joinResult; self.confirmResult = confirmResult; self.statusResults = statusResults
    }
    func begin(account: String, deviceName: String, operationID: String, rendezvousQR: String?) async -> RepositoryResult<PairingInvitation> { .failure(.sdkUnavailable) }
    func join(account: String, invitation: PairingJoinInput, submission: SensitiveSubmission, deviceName: String, operationID: String) async -> RepositoryResult<PairingProgress> {
        invitation.erase(); submission.erase(); joinCalls += 1; return joinResult
    }
    func status(account: String, operation: PairingOperation) async -> RepositoryResult<PairingProgress> {
        statusResults.isEmpty ? .failure(.sdkUnavailable) : statusResults.removeFirst()
    }
    func confirm(account: String, shown: PairingProgress, matches: Bool, operationID: String) async -> RepositoryResult<PairingProgress> {
        confirmCalls += 1; return confirmResult
    }
    func approve(account: String, reviewed: PairingProgress, approved: Bool, operationID: String) async -> RepositoryResult<PairingProgress> { .failure(.sdkUnavailable) }
    func cancel(account: String, operation: PairingOperation, operationID: String) async -> RepositoryResult<PairingProgress> {
        cancelCalls += 1; return .success(PairingProgress(operation: operation, phase: .cancelled, expiresAt: .distantFuture))
    }
}
