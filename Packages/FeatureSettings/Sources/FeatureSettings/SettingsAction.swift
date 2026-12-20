// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
public enum SettingsAction: Equatable, Sendable, CustomStringConvertible {
    case reconcileOriginal(String)
    case appeared, disappeared, refresh, open(AppRoute), lock, requestRevoke(String), cancelRevoke, confirmRevoke(String)
    case appearance(AppearanceMode), retention(Int64), saveRetention, requestPolicy(autoAccept: Bool), unavailable(SettingsUnavailable)
    case dismissModal, setDefault(String)
    case startChangeCode, submitChangeCode(SensitiveSubmission), cancelChangeCode, openSystemLanguage
    /// Turns the account's app lock on or off with its timeout (milliseconds); the page reads the SDK's answer back.
    case configureAppLock(enabled: Bool, timeoutMilliseconds: UInt64)
    /// The account-code sheet of a weakening change: submit the code (its one copy is taken) or cancel.
    case submitAccountCode(SensitiveSubmission), cancelAccountCode
    /// `requestSignOut` opens the sign-out confirmation; `signOut` (its confirm button) closes the account on this phone. Removal asks for confirmation first.
    case requestSignOut, signOut, requestRemoveLocal, acknowledgeRemoveLocal(Bool), confirmRemoveLocal
    /// Self-service permanent account deletion (`account.delete`) and secondary mobile self-unlink (`device.unlink_self`).
    case requestDeleteAccount, switchDeleteAuthFlow(DeleteAccountModalState.AuthFlow)
    case confirmDeleteAccountPrimary(biometricPrompt: String), submitDeleteAccountCode(SensitiveSubmission), submitDeleteAccountPhrase(SensitiveSubmission), cancelDeleteAccount
    case requestUnlinkSelf, confirmUnlinkSelf(allowOfflineForceLocal: Bool), cancelUnlinkSelf
    /// Username page: open the claim sheet, edit its name, continue to the recovery phrase, submit the phrase, cancel, re-read.
    case startClaimUsername, claimNameChanged(String), continueClaimUsername, submitClaimUsername(SensitiveSubmission), cancelClaimUsername, refreshUsername
    /// The scene leaves `.active`: the claim sheet closes (its phrase field is erased) and a claim in flight is cancelled.
    case conceal
    /// The recovery ceremony that reconnects this restored, networking-pending account to its node: `recoverNetworking` opens
    /// the confirmation that it may sign out the account's other devices, `confirmRecoverNetworking` starts it.
    case recoverNetworking, confirmRecoverNetworking
    /// Own profile avatar: upload new image bytes, open/confirm/cancel removal, or retry after revision conflict.
    case setAvatar(Data), requestRemoveAvatar, confirmRemoveAvatar, cancelRemoveAvatar, retryAvatarConflict
    /// Toggles open-account messaging reach (`account.reach.set`).
    case setAccountReach(open: Bool)
    /// Toggles relay-only call transport (`call.settings.set`).
    case setCallAlwaysRelay(Bool)
    /// Exports sanitized diagnostics to a temporary JSON file for the system Share Sheet, and dismisses the presented URL.
    case exportDiagnostics, dismissDiagnosticExport
    public var description: String { "SettingsAction" }
}
