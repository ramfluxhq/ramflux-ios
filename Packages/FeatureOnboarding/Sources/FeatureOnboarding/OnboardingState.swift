// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// State for the `device.pair.join` ("Link to existing account") onboarding step.
/// Raw invitation secrets and account codes are never stored here once parsed/submitted.
public struct LinkJoinState: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case enterInvitation
        case setAccountCode
        case joining
        case compare(PairingProgress)
        case waiting(PairingProgress)
        case failed(PairingProgress?)
    }
    public var step: Step = .enterInvitation
    public var deviceName: String = NativePairingRepository.defaultDeviceLabel()
    public var invitationCode = ""
    public init() {}
    public var operation: PairingOperation? {
        switch step {
        case .compare(let progress), .waiting(let progress): progress.operation
        default: nil
        }
    }
}

public struct OnboardingState: Equatable, Sendable {
    public var stage: OnboardingStage = .connection
    public var link = LinkJoinState()
    public var name = ""
    public var address = ""
    public var recoveryAccount = ""
    public var normalized: NodeAddress?
    public var nodes: [NodeRecord] = []
    /// The node list has been read at least once; until then no "no node" card is drawn.
    public var nodesLoaded = false
    public var selectedNodeID: String?
    public var expectedNodeKey = ""
    /// The nodes this build offers (`builtin-nodes.json`) that are not on the device yet.
    public var builtinNodes: [BuiltinNode] = BuiltinNodes.bundled
    /// The operator key of the built-in node being checked; it becomes the expected key when its identity arrives.
    public var builtinPin: String?
    public var offeredBuiltinNodes: [BuiltinNode] { builtinNodes.filter { node in !nodes.contains { $0.origin == node.address } } }
    public var candidate: NodeRecord?
    public var visibleNodeFingerprint: String? { reviewedNode == candidate && canReviewFingerprint ? candidate?.fingerprint : nil }
    public var reviewedNode: NodeRecord?
    public var canReviewFingerprint: Bool { candidate?.publicKey != nil && !expectedNodeKey.isEmpty && expectedNodeKey == candidate?.publicKey }
    /// The node this device already pinned under the candidate's id, when the key is the one just discovered.
    public var pinnedCandidate: NodeRecord? {
        guard let candidate else { return nil }
        return nodes.first { $0.id == candidate.id && $0.isConfirmed && !$0.keyChanged && $0.publicKey != nil && $0.publicKey == candidate.publicKey }
    }
    /// The node was pinned with another key (the SDK's warning on the discovery or on the listed node, or the stored pin
    /// differs): only an operator key moves on.
    public var candidateKeyChanged: Bool {
        guard let candidate else { return false }
        if candidate.keyChanged || nodes.contains(where: { $0.id == candidate.id && $0.keyChanged }) { return true }
        return nodes.contains { $0.id == candidate.id && $0.isConfirmed && $0.publicKey != nil && $0.publicKey != candidate.publicKey }
    }
    /// An equal or stronger pin with the same key already exists: nothing to trust again.
    public var candidateAlreadyTrusted: Bool { !candidateKeyChanged && pinnedCandidate != nil }
    public var busy = false
    public var failure: AppFailure?
    public var metadata: CeremonyMetadata?
    public var displayID: UUID?
    /// Whether the 24-word recovery phrase is currently unveiled on `.savePhrase` (default veiled on entry).
    public var phraseRevealed = false
    /// Opaque flag indicating `SecureRecoverySlot` holds the volatile 24-word snapshot (allows returning from `.confirmPhrase` to `.savePhrase` without discarding the ceremony).
    public var hasPhraseSnapshot = false
    /// True when pressing Back on `.confirmPhrase` cannot return to the phrase and asks confirmation before discarding the ceremony.
    public var confirmingDiscardCeremony = false
    /// True after OS confirmed saving the recovery phrase to iCloud Keychain (Route B).
    public var phraseBackedUpInKeychain = false
    public var positions: [Int] = []
    /// Number of candidate chips in the shuffled verification pool (12 during imToken-style verification).
    public var chipPoolCount = 0
    /// Opaque chip indices (`0..<chipPoolCount`) selected for the 3 target positions. Never holds word strings.
    public var selectedChipSlots: [Int?] = [nil, nil, nil]
    /// Index (`0`, `1`, or `2`) of the currently focused target slot on `.confirmPhrase`.
    public var activeChallengeSlot = 0
    /// Target slot indices (`0`, `1`, `2`) that failed pre-submit verification.
    public var mismatchedSlots: Set<Int> = []
    /// Inline mismatch banner flag on `.confirmPhrase` (pre-submit guard, never consumes Core ceremony).
    public var chipMismatchError = false
    /// True once the 3 challenge words are verified and held in `SecureRecoverySlot` awaiting Core `confirm`.
    public var verifiedWordsReady = false
    /// Local device biometric capability (Route A).
    public var biometricKind: BiometricKind = .none
    /// When true on `.localUnlock` (new account), shows the manual 6-digit account code fallback instead of biometric CTA.
    public var useManualAccountCode = false
    /// True when a biometric-sealed unlock credential exists for the saved account on `MOB-A02`.
    public var hasBiometricUnlockForSavedAccount = false
    /// True when the recovery phrase on `.recover` has been loaded from iCloud Keychain into `SecureRecoverySlot`.
    public var recoveryPhraseLoadedFromKeychain = false
    /// True while Core `account.create.confirm` is deriving and encrypting the local account key.
    public var confirmingAccountKey = false
    /// True while an OS biometric or Keychain authentication sheet (`LAContext`) is active.
    public var awaitingSystemAuth = false
    public var unlockingSavedAccount = false
    public var creatingAccount = false
    public var confirmationConsumed = false
    public var completedAccount: AccountRecord?
    /// The completion step is following the SDK's networking state until it reports live.
    public var watchingNetwork = false
    /// The device unlock information (MOB-A07) is shown over the current step.
    public var showingUnlockInfo = false
    /// The display name of an account held on this phone being unlocked (from `account.list`); the unlock step
    /// then shows this name instead of the account id field.
    public var knownAccountName: String?
    /// The confirmation for removing that account from this phone (`account.remove_local`) is shown.
    public var confirmingForget = false
    /// The recovery of the locked account is shown inside the app lock cover: `recoveryAccount` is that account and
    /// cannot change, and the flow offers no other onboarding entry (no backup restore, no account picker).
    public var recoversLockedAccount = false
    /// The recovery of an account restored from a backup on this phone whose networking is pending: `recoveryAccount` is that
    /// account and cannot change, as in the lock cover, but it is an ordinary page outside the cover.
    public var recoversRestoredAccount = false
    /// True after the user has explicitly accepted the Terms of Use and Community Safety guidelines, acknowledged the Privacy Policy, and confirmed the minimum age requirement on account creation (never pre-ticked).
    public var termsAccepted = false
    /// Selected home node id for pre-auth `account.delete_with_recovery` (defaults to selected/built-in node).
    public var recoveryDeleteNodeID: String?
    /// True once `account.delete_with_recovery` returns `Ok` so the confirmation view is shown.
    public var recoveryDeleteDone = false
    /// The account being recovered is fixed by the host: no id field and no other onboarding entry.
    public var recoveryAccountFixed: Bool { recoversLockedAccount || recoversRestoredAccount }
    public init(stage: OnboardingStage = .connection) { self.stage = stage }
    /// The unlock step for an account this device knows: it asks only for the account code.
    public static func unlockKnown(account: String, name: String) -> OnboardingState {
        var state = OnboardingState(stage: .localUnlock)
        state.unlockingSavedAccount = true; state.recoveryAccount = account; state.knownAccountName = name
        return state
    }
    /// The recovery step for the locked account `account`, bound to that account only.
    public static func recoverLockedAccount(_ account: String, name: String = "") -> OnboardingState {
        var state = OnboardingState(stage: .recover)
        state.recoveryAccount = account; state.recoversLockedAccount = true; state.knownAccountName = name
        return state
    }
    /// The recovery step for `account`, restored from a backup on this phone and waiting for its node, bound to that account only.
    public static func recoverRestoredAccount(_ account: String, name: String = "") -> OnboardingState {
        var state = OnboardingState(stage: .recover)
        state.recoveryAccount = account; state.recoversRestoredAccount = true; state.knownAccountName = name
        return state
    }
}
