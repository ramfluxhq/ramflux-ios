// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
#if os(iOS)
import UserNotifications
#endif
import RamfluxCore

/// One `prx.history.erase.changed` event: the PRX agent history of a conversation being erased after a delete for
/// everyone. `agentID` is the PRX target (`main` or a named agent), nil when PRX could not name it.
public struct HistoryEraseUpdate: Equatable, Sendable {
    public enum State: String, Sendable { case inProgress = "in_progress", completed, failedFinal = "failed_final" }
    public let conversationID: String
    public let agentID: String?
    public let attempt: Int
    public let state: State
    public init(conversationID: String, agentID: String?, attempt: Int, state: State) { self.conversationID = conversationID; self.agentID = agentID; self.attempt = attempt; self.state = state }
    /// The event body, or nil when it is not a well-formed erase event.
    public static func parse(_ body: JSONValue) -> Self? {
        guard let conversation = body["conversation_id"]?.string, !conversation.isEmpty, conversation.utf8.count <= 512,
              let state = body["state"]?.string.flatMap(State.init(rawValue:)), let attempt = ProxyGateway.integer(body["attempt"]), (1...8).contains(attempt) else { return nil }
        let agent: String?
        switch body["agent_id"] { case .string(let value)? where !value.isEmpty && value.utf8.count <= 256: agent = value; case nil, .null?: agent = nil; default: return nil }
        return Self(conversationID: conversation, agentID: agent, attempt: Int(attempt), state: state)
    }
}

/// What the chat shows for an erase: running, done for every target, or stopped for good on at least one target.
public enum HistoryEraseStatus: Equatable, Sendable {
    case erasing, erased, failed
    /// The status of every target's latest state: a final failure wins, then any target still running.
    public static func aggregate(_ targets: some Collection<HistoryEraseUpdate.State>) -> Self? {
        guard !targets.isEmpty else { return nil }
        if targets.contains(.failedFinal) { return .failed }
        if targets.contains(.inProgress) { return .erasing }
        return .erased
    }
}

/// The last delete for everyone per conversation, so Retry can issue that same delete again: PRX starts a new erase
/// cycle on the next delete for everyone after a final failure. Memory only; bounded.
actor EveryoneDeleteMemory {
    struct Entry: Sendable { let message: String; let operationID: String }
    private var entries: [String: Entry] = [:]
    func remember(_ scope: String, _ entry: Entry) {
        if entries[scope] == nil, entries.count >= 256 { entries.removeAll() }
        entries[scope] = entry
    }
    func entry(_ scope: String) -> Entry? { entries[scope] }
    func forget(account: String) { entries = entries.filter { !$0.key.hasPrefix(account + "\u{0}") } }
}

/// The local notification that an agent history was erased. Generic text only: no conversation, agent or content.
enum HistoryErasedNotification {
    static func post() async {
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus), settings.alertSetting == .enabled || settings.notificationCenterSetting == .enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = AppDataStrings.text("notification.historyErased.title")
        content.sound = settings.soundSetting == .enabled ? .default : nil
        try? await center.add(UNNotificationRequest(identifier: "ramflux.history-erased." + UUID().uuidString, content: content, trigger: nil))
        #endif
    }
}
