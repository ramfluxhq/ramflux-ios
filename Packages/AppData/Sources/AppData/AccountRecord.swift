// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFLocalization
public enum AccountNetworking: String, Sendable, Equatable { case networkingPending = "networking_pending", live }

/// Capability mode advertised by Core (`account.status` / `account.list` `account_details[]`) for self-service deletion.
public enum AccountDeleteMode: String, Sendable, Equatable {
    case primaryReauth = "primary_reauth"
    case recoveryPhraseOnly = "recovery_phrase_only"
    case unavailable = "unavailable"
}

/// Wire `auth_mode` accepted by `account.delete`.
public enum AccountDeleteAuthMode: String, Sendable, Equatable {
    case reauth = "reauth"
    case recoveryPhrase = "recovery_phrase"
}

/// Verified receipt returned by `account.delete` or `account.delete_with_recovery`.
public struct AccountDeleteReceipt: Equatable, Sendable {
    public let accountID: String?
    public let accountAnchor: String?
    public let operationID: String
    public let deleted: Bool
    public let nodeDeleted: Bool
    public let centralSyncState: String
    public let usernameVacated: Bool
    public let cooldownUntil: Int64?
    public let localErased: Bool
    public init(accountID: String? = nil, accountAnchor: String? = nil, operationID: String,
                deleted: Bool = true, nodeDeleted: Bool = true, centralSyncState: String = "completed",
                usernameVacated: Bool = false, cooldownUntil: Int64? = nil, localErased: Bool = true) {
        self.accountID = accountID
        self.accountAnchor = accountAnchor
        self.operationID = operationID
        self.deleted = deleted
        self.nodeDeleted = nodeDeleted
        self.centralSyncState = centralSyncState
        self.usernameVacated = usernameVacated
        self.cooldownUntil = cooldownUntil
        self.localErased = localErased
    }
}

public struct AccountRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let networking: AccountNetworking?
    public let isLocked: Bool
    public let localDeviceIsPrimary: Bool
    public let canDeleteAccount: Bool
    public let accountDeleteMode: AccountDeleteMode
    public let accountDeleteUnavailableReason: String?
    public init(id: String, displayName: String, isLocked: Bool, networking: AccountNetworking? = nil,
                localDeviceIsPrimary: Bool = false, canDeleteAccount: Bool = false,
                accountDeleteMode: AccountDeleteMode = .unavailable,
                accountDeleteUnavailableReason: String? = nil) {
        self.id = id; self.displayName = displayName; self.isLocked = isLocked; self.networking = networking
        self.localDeviceIsPrimary = localDeviceIsPrimary
        self.canDeleteAccount = canDeleteAccount
        self.accountDeleteMode = accountDeleteMode
        self.accountDeleteUnavailableReason = accountDeleteUnavailableReason
    }
}

public extension AccountRecord {
    /// The name the account is shown by: its display name, or "Account" when it has none. Never the raw id.
    func title(locale: Locale = .current) -> String {
        displayName.isEmpty ? AppDataStrings.text("account.unnamed", locale: locale) : displayName
    }
    /// The one-line short id (`xxxx xxxx`) that separates two accounts that share a name.
    var shortID: String { RFIdentifier.shortAccountID(id) }
    /// The first letter of the display name, for the avatar; empty when the account has no name, so the avatar draws a generic
    /// person glyph instead of the first letter of the fallback word (which would read like the account's own initial).
    func initial(locale: Locale = .current) -> String { displayName.isEmpty ? "" : String(displayName.prefix(1)).uppercased(with: locale) }
    /// Returns a copy preserving deletion capability metadata while overriding display name or lock state.
    func updating(displayName: String? = nil, isLocked: Bool? = nil) -> AccountRecord {
        AccountRecord(
            id: id,
            displayName: displayName ?? self.displayName,
            isLocked: isLocked ?? self.isLocked,
            networking: networking,
            localDeviceIsPrimary: localDeviceIsPrimary,
            canDeleteAccount: canDeleteAccount,
            accountDeleteMode: accountDeleteMode,
            accountDeleteUnavailableReason: accountDeleteUnavailableReason
        )
    }
}
