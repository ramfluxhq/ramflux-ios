// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct ContactRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let subtitle: String
    public let rootCommitment: String?
    /// Friend link id; `contact.remove`, `contact.block` and `contact.unblock` select the contact by it.
    public let linkID: String?
    public let blocked: Bool
    /// SDK-verified kind; `.aiAgent` shows the AI marker.
    public let classification: PrincipalClassification
    /// Outgoing contact request status from `contact.list` (`"pending"`, `"accepted"`, `"declined"`, or `nil`).
    public let requestState: String?
    /// Outgoing contact request identifier from `contact.list`, when present.
    public let requestID: String?
    /// True while an outgoing contact request has not yet been accepted by the peer.
    public var isPendingOutgoingRequest: Bool { requestState == "pending" }
    public init(id: String, displayName: String, subtitle: String, rootCommitment: String? = nil, linkID: String? = nil, blocked: Bool = false, classification: PrincipalClassification = .unknown, requestState: String? = nil, requestID: String? = nil) {
        self.classification = classification
        self.id = id; self.displayName = displayName; self.subtitle = subtitle; self.rootCommitment = rootCommitment
        self.linkID = linkID; self.blocked = blocked
        self.requestState = requestState; self.requestID = requestID
    }
}
