// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC

/// The core closed the subscription for good: an account really locked, or a permission check failed. The terminal
/// notice is a `stream.lagged` event with `ok:false`, `error.code:"app_locked"` and the body
/// `{reason:"app_locked", terminal:true, resubscribe:true, last_delivered_seq:null}`; an explicit lock adds
/// `locked_account_id`. The stream ends with this error instead of resubscribing: a fresh subscription is opened only
/// after the account is unlocked again, and `last_delivered_seq` is never carried over.
/// Any other `stream.lagged` frame (no `terminal:true`) is not a termination.
public struct SubscriptionTerminated: Error, Equatable, Sendable {
    public let reason: String
    /// The account whose lock closed the subscription, when the core names one.
    public let lockedAccountID: String?
    /// The account the closed subscription was scoped to (`account_id` of the frame), if any.
    public let accountID: String?
    public init(reason: String, lockedAccountID: String?, accountID: String?) {
        self.reason = reason; self.lockedAccountID = lockedAccountID; self.accountID = accountID
    }
    /// The termination a frame announces, or nil for every other frame (including a non-terminal `stream.lagged`).
    public init?(frame: JSONValue) {
        guard frame["method"]?.string == "stream.lagged", let body = frame["body"], body["terminal"]?.bool == true,
              let reason = body["reason"]?.string, reason == "app_locked" else { return nil }
        let locked = body["locked_account_id"]?.string
        self.init(reason: reason, lockedAccountID: locked?.isEmpty == false ? locked : nil, accountID: frame["account_id"]?.string)
    }
    /// The account to show locked: the named one, else the subscription's own account.
    public var account: String? { lockedAccountID ?? accountID }
}
