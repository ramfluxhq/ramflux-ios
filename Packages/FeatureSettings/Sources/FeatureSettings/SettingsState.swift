// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// State for the self-service Delete Account modal (`account.delete`).
public struct DeleteAccountModalState: Equatable, Sendable {
    public enum AuthFlow: Equatable, Sendable {
        case primaryReauth
        case recoveryPhrase
    }
    public var flow: AuthFlow
    /// True while Core has asked for the 6-digit account code via the credential provider (after biometrics
    /// were unavailable, declined, or failed).
    public var askingAccountCode = false
    /// True after `unlock_attempts_exhausted`, `device_unlock_unavailable`, `stale_authority_epoch`, or
    /// invalidated biometrics so the 24-word recovery phrase fallback is prominently offered.
    public var recommendRecoveryPhraseFallback = false
    public var operationID: String
    public init(flow: AuthFlow, operationID: String = UUID().uuidString) {
        self.flow = flow
        self.operationID = operationID
    }
}

public struct SettingsState: Equatable, Sendable {
    public var route: AppRoute
    public var snapshot = SettingsSnapshot()
    public var appearance: AppearanceMode = .system
    public var retentionSeconds: Int64 = 604800
    public var loading = false
    /// True once at least one snapshot read has completed for this settings page; prevents background
    /// refreshes (such as returning from `PhotosPicker` or receiving an avatar-changed event) from
    /// flashing a full-page "Loading settings" banner over already-visible content.
    public var hasLoaded = false
    /// True while a silent background refresh or pull-to-refresh is running after initial load.
    public var refreshing = false
    public var busy = false
    public var attended = false
    public var failure: AppFailure?
    public var pendingMutation: PendingSettingsMutation?
    public var unknownMutation = false
    public var pendingRevoke: DeviceRecord?
    /// The confirmation for signing out of the account on this phone is open.
    public var confirmingSignOut = false
    /// The confirmation before the networking recovery of a restored account starts is open.
    public var confirmingNetworkingRecovery = false
    /// The confirmation for removing the account from this phone is open.
    public var confirmingRemoval = false
    /// The "I understand" switch of that confirmation; the red Remove stays disabled until it is on.
    public var removalAcknowledged = false
    /// The self-service Delete Account modal (`account.delete`); nil while closed.
    public var deleteAccount: DeleteAccountModalState?
    /// The confirmation for unlinking this secondary mobile device (`device.unlink_self`) is open.
    public var confirmingUnlinkSelf = false
    /// True after `device.unlink_self` returned `home_node_unreachable` so offline local force-unlink is offered.
    public var unlinkSelfOfflineForceOffered = false
    /// The change-code sheet is open; `codeChanged` confirms a finished change.
    public var changingCode = false
    public var codeChanged = false
    /// This account's username status as the username directory reports it; nil until it has been read.
    public var username: UsernameStatus?
    /// The username status is being read.
    public var usernameLoading = false
    /// The claim sheet of the Username page; nil while it is closed.
    public var claim: UsernameClaim?
    /// The account's app lock as the SDK reports it; nil until the App lock page has read it.
    public var appLock: AppLockRecord?
    /// Core asked for the account code of a weakening change: the code sheet is open.
    public var codePrompt = false
    /// The moment the next account-code check is allowed (core's `code_retry_after_secs`, read on a monotonic clock); nil when no wait applies.
    public var codeRetryDeadline: ContinuousClock.Instant?
    /// The change that opened or is waiting for the code turns the lock off (otherwise it only lengthens the timeout).
    public var appLockTurningOff = false
    /// An account is open for this page (the view model was given one). Not the snapshot: a snapshot is empty until it is read.
    public var accountOpen = false
    /// The open account as `account.list` names it: its display name and short id appear on the removal confirmation.
    public var account: AccountRecord?
    /// Own profile avatar loaded from `profile.avatar.get`; nil until loaded.
    public var ownAvatar: OwnAvatarRecord?
    /// An avatar upload or removal is currently in flight.
    public var avatarBusy = false
    /// Inline failure for an avatar mutation (never replaces the whole settings page).
    public var avatarFailure: AppFailure?
    /// True when the last avatar mutation hit `avatar_conflict` and reloaded the current revision for retry.
    public var avatarConflict = false
    /// True while the confirmation dialog for removing the own avatar is open.
    public var confirmingRemoveAvatar = false
    /// Open-account messaging reach state (`account.reach.get` / `set`); nil when unavailable or not yet loaded.
    public var accountReach: AccountReachState?
    /// True while an `account.reach.set` update is in flight.
    public var accountReachBusy = false
    /// Inline failure for an open-account reach update.
    public var accountReachFailure: AppFailure?
    /// Relay-only call transport setting (`call.settings.get` / `set`); nil when unavailable or not yet loaded.
    public var callAlwaysRelay: Bool?
    /// True while a `call.settings.set` update is in flight.
    public var callAlwaysRelayBusy = false
    /// Inline failure for a call relay setting update.
    public var callAlwaysRelayFailure: AppFailure?
    /// True while sanitized diagnostic export is running.
    public var exportingDiagnostics = false
    /// Temporary JSON file URL exported by sanitized diagnostics; non-nil presents the Share Sheet.
    public var diagnosticExportURL: URL?
    /// True when the local device in `snapshot` is the roster primary device.
    public var localIsPrimary: Bool {
        snapshot.localDeviceIsPrimary || snapshot.devices.contains(where: { $0.isLocal && $0.isPrimary })
    }
    /// Core allows only the primary device to initiate device pairing (`pairing.begin` refuses secondary devices with `PrimaryRequired`).
    public var canLinkNewDevice: Bool {
        snapshot.accountID != nil && localIsPrimary && !busy && !unknownMutation
    }
    /// True once the devices snapshot has loaded for an open secondary device, so primary-device guidance is shown under the disabled row.
    public var showsPrimaryRequiredForLinking: Bool {
        snapshot.accountID != nil && (hasLoaded || !snapshot.devices.isEmpty) && !loading && !localIsPrimary
    }
    /// Core allows only the primary device to revoke non-local, non-primary peer devices.
    public func canRevoke(_ device: DeviceRecord) -> Bool {
        localIsPrimary && !device.isLocal && !device.isPrimary
    }
    public init(route: AppRoute = .settings) { self.route = route }
}
