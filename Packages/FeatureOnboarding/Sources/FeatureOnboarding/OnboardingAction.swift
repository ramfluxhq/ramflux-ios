// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
public enum OnboardingAction: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case appeared, disappeared, sceneInactive, conceal, cancel, expired
    case create, recover, restoreBackup, link, customNode, selectSavedNode(String), backFromCustomNode, nameChanged(String), addressChanged(String), recoveryAccountChanged(String), nodeSelected(String), expectedNodeKeyChanged(String)
    case checkAddress, inspectOrigin, reviewNodeKey, saveNode, trustNode, continueTrusted, setDefault, beginCreation, showPhrase, hidePhrase, beginRecovery
    /// Reveal/hide the privacy veil on `.savePhrase`, or back up to iCloud Keychain (Route B).
    case revealPhrase, concealPhrase, savePhraseToKeychain(prompt: String)
    /// Interactive shuffled word-chip verification on `.confirmPhrase` (imToken-style).
    case selectChip(Int), clearChallengeSlot(Int), verifyPhraseChips, backFromConfirmPhrase, confirmDiscardCeremony(Bool)
    /// Hardware biometric local unlock setup/unlock (Route A) and iCloud Keychain recovery fill (Route B).
    case protectWithBiometrics(prompt: String), chooseManualAccountCode(Bool), unlockSavedWithBiometrics(prompt: String)
    case loadRecoveryFromKeychain(prompt: String), clearKeychainRecoveryPhrase
    case unlockExisting, continueUnlock, submit(SensitiveSubmission), done
    /// Get started (MOB-S02) continues to the account choice (MOB-S18).
    case getStarted
    /// Continue with an existing identity on this phone (MOB-A01).
    case existingAccount
    /// Shows or hides the device unlock information (MOB-A07).
    case unlockInfo(Bool)
    /// Asks to remove the account being unlocked from this phone; `confirmForget` confirms or cancels.
    case forgetKnownAccount, confirmForget(Bool)
    /// The way on for a listed node whose key changed: the address step for that node, prefilled with its
    /// address, which leads to the trust step where only a matching operator key moves on. The node is never selected.
    case enterOperatorKey(nodeID: String)
    /// A node from the build's built-in list: its address and operator key are filled in and its identity is checked.
    case builtinNode(String)
    /// Joining an existing account (`device.pair.join`): device name, pasted invitation code, SAS confirmation, cancel, restart.
    case linkDeviceNameChanged(String), linkInvitationChanged(String), linkContinueInvitation, linkSymbolsMatch(Bool), linkCancel, linkRestart
    /// Acceptance of Terms of Use and Community Safety guidelines during onboarding.
    case setTermsAccepted(Bool)
    /// Pre-auth recovery account deletion (`account.delete_with_recovery`) from the welcome screen.
    case deleteAccountWithRecovery, recoveryDeleteNodeSelected(String), submitRecoveryDelete(SensitiveSubmission)
    public var description: String {
        switch self {
        case .submit: "submit"
        case .submitRecoveryDelete: "submitRecoveryDelete"
        case .linkInvitationChanged: "linkInvitationChanged"
        default: "OnboardingAction"
        }
    }
    public var debugDescription: String { description }
}
