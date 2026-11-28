// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation

/// The display name last seen for each account. The core withholds the name of an account whose app lock is
/// engaged, and the lock page names its own account, so the name read while the account was open is kept and
/// given back for the redacted row. Accounts that are no longer listed are forgotten.
final class AccountNameMemory: @unchecked Sendable {
    private let lock = NSLock()
    private let file: URL?
    private var names: [String: String]

    init(file: URL?) {
        self.file = file
        let stored = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        names = stored ?? [:]
    }

    /// Fills the rows that came without a name from memory, remembers the names that came, and prunes the rest.
    func remember(_ rows: [AccountRecord]) -> [AccountRecord] {
        lock.lock(); defer { lock.unlock() }
        let before = names
        for row in rows where !row.displayName.isEmpty { names[row.id] = row.displayName }
        let ids = Set(rows.map(\.id))
        names = names.filter { ids.contains($0.key) }
        if names != before, let file, let data = try? JSONEncoder().encode(names) {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return rows.map { row in
            row.displayName.isEmpty ? AccountRecord(id: row.id, displayName: names[row.id] ?? "", isLocked: row.isLocked, networking: row.networking) : row
        }
    }
}
