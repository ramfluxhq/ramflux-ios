// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
public enum SettingsEvent: Equatable, Sendable { case navigate(AppRoute), locked, appearanceChanged(AppearanceMode)
    /// A backup was restored onto this install as a new account. The account stays closed: the host opens its unlock with the
    /// code just set.
    case restored(String)
    /// Start the recovery ceremony for this restored, networking-pending account (`account.recover.begin`), bound to it.
    case recoverNetworking(String)
    /// Open the system settings page of this app, where iOS offers the per-app language.
    case openSystemSettings
    /// The app lock of the account was configured (`enabled`); the session follows it at once.
    case appLockChanged(Bool)
    /// The account was removed from this device; the name was read before the call, for the toast.
    case removed(String)
    /// The account was permanently deleted (`account.delete`); the name was read before the call, for the notice.
    case deleted(String)
    /// This secondary mobile device was unlinked (`device.unlink_self`); the name was read before the call, for the notice.
    case unlinked(String)
    /// A peer device was revoked (`device.revoke`); pop any open detail route for this device back to `.devices`.
    case deviceRevoked(String)
}
