// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFLocalization
public enum AppDataStrings {
    public static func status(_ value: String?, locale: Locale = .current) -> String {
        let key: String = switch value {
        case "backup": "status.backup"
        case "restore": "status.restore"
        case "preparing": "status.preparing"
        case "writing": "status.writing"
        case "verifying": "status.verifying"
        case "verified": "status.verified"
        case "installing": "status.installing"
        case "done": "status.done"
        case "failed": "status.failed"
        case "cancelled": "status.cancelled"
        case "pending": "status.pending"
        case "accepted": "status.accepted"
        case "declined": "status.declined"
        case "blocked": "status.blocked"
        case "manual": "status.manual"
        case "auto_accept": "status.auto_accept"
        case "accept": "status.accept"
        case "decline": "status.decline"
        case "block": "status.block"
        case "sent": "status.sent"
        case "delivered": "status.delivered"
        case "read": "status.read"
        case "unavailable": "status.unavailable"
        default: "status.unavailable"
        }
        return text(key, locale: locale)
    }
    public static func text(_ key: String, locale: Locale = .current) -> String {
        CatalogLookup.text(key, bundle: .module, locale: locale)
    }
    /// The wrong-code line with the failures left, with the language's plural form.
    public static func attemptsLeft(_ count: Int, locale: Locale = .current) -> String {
        let resolved = CatalogLookup.resolve("accountCode.failure.wrongAttempts %lld", in: .module, locale: locale)
        return String(localized: "accountCode.failure.wrongAttempts \(count)", bundle: resolved.bundle, locale: resolved.locale)
    }
    public static func format(_ key: String, _ arguments: CVarArg..., locale: Locale = .current) -> String {
        CatalogLookup.format(key, arguments, bundle: .module, locale: locale)
    }
}
