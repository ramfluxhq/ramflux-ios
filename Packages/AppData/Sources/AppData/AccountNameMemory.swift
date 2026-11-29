// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation

/// The display name last seen for each account, kept in memory only. The core withholds the name of an account whose
/// app lock is engaged, and the lock page names its own account, so the name read while the account was open is given
/// back for the redacted row. Nothing is written to disk: an account name never leaves the vault in plaintext. With no
/// name known the row stays unnamed and the cover shows the glossary word. Accounts that are no longer listed are forgotten.
final class AccountNameMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String: String] = [:]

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
