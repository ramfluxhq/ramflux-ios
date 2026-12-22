// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
/// An agent of this account as `agent.list` and `agent.get` return it (protocol `AgentRecord`).
public struct AgentRecord: Identifiable, Equatable, Sendable {
    /// The agent anchor: the stable SDK id.
    public let id: String
    public let persona: AgentPersona
    public let lifecycle: String
    public let role: String
    public let access: AgentAccess
    public init(id: String, persona: AgentPersona, lifecycle: String, role: String, access: AgentAccess) {
        self.id = id; self.persona = persona; self.lifecycle = lifecycle; self.role = role; self.access = access
    }
}
/// Peer-controlled display facts of an agent (protocol `AgentPersona`).
public struct AgentPersona: Equatable, Sendable {
    public var name: String
    public var avatar: String
    public var responsibility: String
    public init(name: String, avatar: String, responsibility: String) { self.name = name; self.avatar = avatar; self.responsibility = responsibility }
}
/// Who may reach the agent (protocol `AgentAccessPolicy`).
public struct AgentAccess: Equatable, Sendable {
    public let dm: String
    public let groupInviters: String
    public let allowedHumans: [String]
    public init(dm: String, groupInviters: String, allowedHumans: [String]) { self.dm = dm; self.groupInviters = groupInviters; self.allowedHumans = allowedHumans }
}
/// One page of agents plus the journal cursor `agent.watch` continues from.
public struct AgentPage: Equatable, Sendable {
    public let page: RowPage<AgentRecord>
    public let journalCursor: String
    public init(page: RowPage<AgentRecord>, journalCursor: String) { self.page = page; self.journalCursor = journalCursor }
}
/// A desktop-started agent creation waiting for this account's decision (protocol `AgentCustodyStatus`).
public struct AgentCreationRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let state: String
    public let agentAnchor: String?
    /// Unix seconds.
    public let expiresAt: Int64?
    public let failureReason: String?
    /// `register_plan_hash` of the frozen plan, repeated back to `agent.creation.decide`.
    public let requestHash: String
    public let displayName: String?
    public let provider: String?
    public let model: String?
    public let responsibility: String?
    public let desktopDeviceID: String?
    public init(
        id: String,
        state: String,
        agentAnchor: String?,
        expiresAt: Int64?,
        failureReason: String?,
        requestHash: String = "",
        displayName: String? = nil,
        provider: String? = nil,
        model: String? = nil,
        responsibility: String? = nil,
        desktopDeviceID: String? = nil
    ) {
        self.id = id
        self.state = state
        self.agentAnchor = agentAnchor
        self.expiresAt = expiresAt
        self.failureReason = failureReason
        self.requestHash = requestHash
        self.displayName = displayName
        self.provider = provider
        self.model = model
        self.responsibility = responsibility
        self.desktopDeviceID = desktopDeviceID
    }
}
/// Agent capabilities the pinned SDK does not offer to this phone.
public enum AgentUnavailable: String, Equatable, Sendable, CaseIterable {
    /// `agent.access.set` needs the record's event identity as `base`; `agent.list`/`agent.get` do not return it.
    case access
    /// `agent.creation.decide` requires `request_hash` from the pending creation status.
    case creationDecision
    /// The agent anchor is not a canonical root anchor (or is this account's own root), so no direct conversation id can be derived for it.
    case chat
    /// No SDK methods: pausing, hiding and goal settings.
    case pause, hide, goal
}
