// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
struct EventIdentity: Sendable {
    /// Connection-wide frames `event_poll` hands out ahead of subscription events. `account.app_lock.changed` is
    /// the single control slot (its generation is this subscription's, or 0 for another account or no
    /// subscription). `account.session.changed` is not sent by the pinned core; it is accepted ahead of a core that
    /// sends it, as a frame that needs no subscription and carries no generation. The core does not filter control
    /// frames by generation or account, so the host does not either; subscription events still are.
    static let connectionMethods: Set<String> = ["account.app_lock.changed", "account.session.changed"]
    let generation: UInt64
    let accountID: String?
    init(snapshot: JSONValue, accountID: String?) throws {
        guard let text = snapshot["subscription_generation"]?.string,
              let generation = UInt64(text), generation != 0, String(generation) == text else {
            throw BridgeError.invalidResponse
        }
        self.generation = generation; self.accountID = accountID
    }
    func accepts(_ frame: JSONValue) -> Bool {
        if let method = frame["method"]?.string, Self.connectionMethods.contains(method) { return true }
        guard frame["subscription_generation"] == .string(String(generation)) else { return false }
        return accountID == nil || frame["account_id"] == .string(accountID ?? "")
    }
}
