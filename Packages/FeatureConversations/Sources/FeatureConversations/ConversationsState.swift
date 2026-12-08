// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
public struct ConversationsState: Equatable, Sendable {
    public var accountID: String?
    /// Display name shown under the title. Never the account id.
    public var accountTitle = ""
    public var strangersDetail = ""
    public var strangersUnread: UInt?
    public var rows: [ConversationRecord] = []
    public var loading = false
    public var failure: AppFailure?
    public var query = ""
    public init(rows: [ConversationRecord] = [], loading: Bool = false, failure: AppFailure? = nil) { self.rows = rows; self.loading = loading; self.failure = failure }
}
