// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Push

/// A stable small number per account on this phone, so each account has one local notification slot
/// (`ramflux.message.local.<n>`). Numbers are handed out in the order accounts are first seen.
public enum AccountSlots {
    private static let key = "push.accountSlots.v1"
    private static let lock = NSLock()
    public static func localIdentifier(account: String, defaults: UserDefaults = .standard) -> String {
        MessageNotificationSlot.localIdentifier(slot: index(for: account, defaults: defaults))
    }
    /// Removes the local notification slot mapping for an account that has been deleted or unlinked.
    public static func remove(account: String, defaults: UserDefaults = .standard) {
        lock.lock(); defer { lock.unlock() }
        var slots = defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
        guard slots.removeValue(forKey: account) != nil else { return }
        defaults.set(slots, forKey: key)
    }
    static func index(for account: String, defaults: UserDefaults) -> Int {
        lock.lock(); defer { lock.unlock() }
        var slots = defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
        if let known = slots[account] { return known }
        let next = (slots.values.max() ?? -1) + 1
        slots[account] = next; defaults.set(slots, forKey: key)
        return next
    }
}
