// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// The display name last seen for each account, kept in memory only. Core strips the row of an app-locked account to its id
/// and lock state unless the request header names that account; the session repository asks for such a name once with that
/// header, and a locked row that arrives without a name gets the name read earlier in this process. The rule is that lock
/// pages name their accounts and nothing else of a locked account is shown. The lock pages are the account's own lock page
/// with its recovery steps, and the account picker (the root lock page with no account open, and the account list), where
/// a locked row shows only the name, the short id and "Locked" and leads only to that lock page; this is why every locked
/// row of the picker carries the name. Nothing is written to disk, logged or put into a notification: an account name never leaves the vault
/// in plaintext. With no name known the row stays unnamed and shows the glossary word. Accounts that are no longer listed
/// are forgotten.
final class AccountNameMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String: String] = [:]

    /// Whether a name is known for `id` in this process.
    func knows(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return names[id] != nil
    }

    /// Fills the rows that came without a name from memory, remembers the names that came, and prunes the rest.
    func remember(_ rows: [AccountRecord]) -> [AccountRecord] {
        lock.lock(); defer { lock.unlock() }
        for row in rows where !row.displayName.isEmpty { names[row.id] = row.displayName }
        let ids = Set(rows.map(\.id))
        names = names.filter { ids.contains($0.key) }
        return rows.map { row in
            row.displayName.isEmpty ? AccountRecord(id: row.id, displayName: names[row.id] ?? "", isLocked: row.isLocked, networking: row.networking) : row
        }
    }
}
