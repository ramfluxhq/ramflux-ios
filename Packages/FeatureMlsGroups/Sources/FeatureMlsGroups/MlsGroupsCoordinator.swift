// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
import FeatureChat

/// What the groups module presents over its list.
public enum MlsSheet: Identifiable, Equatable, Sendable {
    case create, join, joinPrefilled(String)
    /// `fromCreate`: the panel opened right after a create; closing it shows the one-time host notice.
    case invite(group: String, fromCreate: Bool)
    case hostNotice(host: String)
    public var id: String {
        switch self {
        case .create: "create"
        case .join: "join"
        case .joinPrefilled: "join-prefilled"
        case .invite(let group, _): "invite:" + group
        case .hostNotice: "notice"
        }
    }
}
public enum MlsRoute: Hashable, Sendable { case chat(String), info(String), members(String), requests(String), settings(String), bans(String), transferOwner(String) }

/// The MLS groups module for one account: the list, the join sheet and the navigation. All state of a call lives in the
/// `MlsGroupSession`; this reads its snapshots and sends intents (S4).
@Observable @MainActor public final class MlsGroupsCoordinator {
    public let session: MlsGroupSession
    public let account: String
    public private(set) var list = MlsListSnapshot()
    public private(set) var join = MlsJoinSnapshot()
    public var path: [MlsRoute] = []
    public var sheet: MlsSheet?
    /// The create sheet's own state: creating, and the typed error of the last attempt.
    public private(set) var creating = false
    public private(set) var createError: MlsGroupError?
    /// The group a joined outcome names, once `group.info` knows it.
    public private(set) var joinedName: String?
    public private(set) var invitableContacts: [ContactRecord] = []
    public private(set) var inviteSentCount: Int?
    /// Cached group avatar image bytes keyed by `groupID`, fetched lazily when a row advertises an avatar.
    public private(set) var groupAvatars: [String: Data] = [:]
    @ObservationIgnored private var loadedAvatarIDs: [String: String] = [:]
    @ObservationIgnored private var avatarTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let contacts: (any ContactsRepository)?
    @ObservationIgnored private let chat: (any ChatRepository)?
    @ObservationIgnored private let conversations: (any ConversationsRepository)?
    @ObservationIgnored private let agents: (any AgentsRepository)?
    @ObservationIgnored private let settings: (any SettingsRepository)?
    @ObservationIgnored public let cards: any CardsRepository
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var chats: [String: MlsGroupChatModel] = [:]
    @ObservationIgnored private var details: [String: MlsGroupModel] = [:]

    public init(session: MlsGroupSession, account: String, defaults: UserDefaults = .standard, initialList: MlsListSnapshot = MlsListSnapshot(), contacts: (any ContactsRepository)? = nil, chat: (any ChatRepository)? = nil, conversations: (any ConversationsRepository)? = nil, agents: (any AgentsRepository)? = nil, settings: (any SettingsRepository)? = nil, cards: any CardsRepository = UnavailableCardsRepository()) {
        self.session = session; self.account = account; self.defaults = defaults; self.list = initialList; self.contacts = contacts; self.chat = chat; self.conversations = conversations; self.agents = agents; self.settings = settings; self.cards = cards
    }

    public func start() {
        guard observer == nil else { return }
        observer = Task { [weak self] in
            guard let session = self?.session else { return }
            let changes = await session.changes()
            await session.start()
            await self?.reload()
            await session.loadList()
            for await _ in changes { await self?.reload() }
        }
    }
    public func stop() {
        observer?.cancel(); observer = nil
        for task in avatarTasks.values { task.cancel() }
        avatarTasks.removeAll()
    }
    private func reload() async {
        list = await session.listSnapshot()
        join = await session.joinSnapshot()
        if case .joined(let id)? = join.outcome { joinedName = await session.group(id)?.name }
        syncGroupAvatars(for: list.rows)
    }
    private func syncGroupAvatars(for rows: [MlsGroupInfo]) {
        let activeIDs = Set(rows.map(\.groupID))
        for stale in Array(groupAvatars.keys) where !activeIDs.contains(stale) {
            groupAvatars[stale] = nil
            loadedAvatarIDs[stale] = nil
            avatarTasks[stale]?.cancel()
            avatarTasks[stale] = nil
        }
        for row in rows {
            guard let avatar = row.avatar else {
                groupAvatars[row.groupID] = nil
                loadedAvatarIDs[row.groupID] = nil
                avatarTasks[row.groupID]?.cancel()
                avatarTasks[row.groupID] = nil
                continue
            }
            if loadedAvatarIDs[row.groupID] == avatar.avatarID { continue }
            loadedAvatarIDs[row.groupID] = avatar.avatarID
            avatarTasks[row.groupID]?.cancel()
            let groupID = row.groupID
            let avatarID = avatar.avatarID
            avatarTasks[groupID] = Task { [weak self, session] in
                guard case .success(let result) = await session.avatarGet(groupID),
                      !Task.isCancelled,
                      let path = result.path, !path.isEmpty else {
                    if let self, self.loadedAvatarIDs[groupID] == avatarID {
                        self.loadedAvatarIDs[groupID] = nil
                    }
                    return
                }
                let data = await Task.detached(priority: .utility) {
                    try? Data(contentsOf: URL(fileURLWithPath: path))
                }.value
                guard !Task.isCancelled, let self, self.loadedAvatarIDs[groupID] == avatarID else { return }
                if let data, !data.isEmpty {
                    self.groupAvatars[groupID] = data
                }
            }
        }
    }

    // MARK: List
    public func refresh() { Task { await session.loadList() } }
    public func loadMore() { Task { await session.loadMoreList() } }
    /// Pages in when the row is within 10 rows of the end.
    public func rowAppeared(_ id: String) {
        guard let index = list.rows.firstIndex(where: { $0.groupID == id }), index >= list.rows.count - 10, list.moreAvailable, !list.loadingMore else { return }
        loadMore()
    }

    // MARK: Join (one call per explicit tap)
    public func joinTapped(link: String) { Task { await session.join(link: link) } }
    public func closeJoin() { Task { await session.dismissJoin() }; sheet = nil }
    public func openJoined(_ group: String) { closeJoin(); open(group) }
    public func openJoinSheet() { sheet = .join }
    public func openJoinSheet(link: String) { sheet = .joinPrefilled(link) }
    public func cancelPendingJoin(_ requestID: String) {
        let opID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        Task { _ = await session.cancelPendingJoin(requestID, operationID: opID) }
    }

    // MARK: Create & Invite Contacts via DM
    public func loadInvitableContacts() {
        guard let contacts else { return }
        Task { [weak self, account] in
            if case .success(let rows) = await contacts.contacts(account: account) {
                self?.invitableContacts = rows.filter { !$0.blocked }
            }
        }
    }
    public func sendInviteLink(_ link: String, to selectedIDs: Set<String>) async -> Int {
        guard !selectedIDs.isEmpty else { return 0 }
        let rawInvite: String
        if link.hasPrefix("ramflux://group/join?l="),
           let url = URL(string: link),
           case .groupJoin(let parsed)? = AppRoute.parse(url) {
            rawInvite = parsed
        } else {
            rawInvite = link
        }
        let deepLink: String
        if link.hasPrefix("ramflux://group/join?l=") { deepLink = link }
        else {
            let encoded = link.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? link
            deepLink = "ramflux://group/join?l=" + encoded
        }
        var ownedAgents: Set<String> = []
        if let agents {
            var cursor: String?
            var seen: Set<String> = []
            for _ in 0..<20 {
                guard case .success(let result) = await agents.page(account: account, cursor: cursor, limit: 100) else { break }
                for record in result.page.rows {
                    let retired = record.lifecycle == "X" || record.lifecycle.caseInsensitiveCompare("retired") == .orderedSame
                    if !retired, !record.id.isEmpty { ownedAgents.insert(record.id) }
                }
                guard let next = result.page.nextCursor, !next.isEmpty, seen.insert(next).inserted else { break }
                cursor = next
            }
        }
        var dmByPeer: [String: String] = [:]
        if let conversations, case .success(let page) = await conversations.page(account: account, cursor: nil, limit: 200) {
            for row in page.rows where row.groupID == nil {
                if let peer = row.peer { dmByPeer[peer] = row.id }
            }
        }
        var sent = 0
        for contact in invitableContacts where selectedIDs.contains(contact.id) {
            let opID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let ownedAgentID: String? = [contact.id, contact.rootCommitment].compactMap { $0 }.first { ownedAgents.contains($0) }
            if let agentID = ownedAgentID {
                if case .success = await session.agentGroupJoin(agentID: agentID, invite: rawInvite, operationID: opID) {
                    sent += 1
                    continue
                }
            }
            guard let chat else { continue }
            var resolvedConversation = dmByPeer[contact.id] ?? contact.rootCommitment.flatMap { dmByPeer[$0] }
            if resolvedConversation == nil, let contacts,
               case .success(let derived) = await contacts.directConversation(account: account, contact: contact),
               !derived.isEmpty {
                resolvedConversation = derived
            }
            guard let convID = resolvedConversation, !convID.isEmpty else { continue }
            if case .success(let outcomes) = await chat.enqueue(account: account, conversation: convID, text: deepLink, operationID: opID),
               !outcomes.contains(where: { $0.state == .failed }) {
                sent += 1
            }
        }
        inviteSentCount = sent
        return sent
    }
    public func clearInviteSentCount() { inviteSentCount = nil }

    public func create(name: String, approval: Bool, inviteContactIDs: Set<String> = []) {
        guard !creating, case .ok(let clean) = MlsGroupsText.checkName(name) else { return }
        creating = true; createError = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await session.create(name: clean, approval: approval)
            creating = false
            switch result {
            case .success(let created)?:
                sheet = nil
                open(created.groupID)
                if !inviteContactIDs.isEmpty {
                    _ = await sendInviteLink(created.invite.link, to: inviteContactIDs)
                }
                // The invite panel opens over the new group; the host notice follows once, when it closes.
                try? await Task.sleep(for: .milliseconds(400))
                sheet = .invite(group: created.groupID, fromCreate: true)
            case .failure(let error)?: createError = error
            case nil: break
            }
        }
    }
    public func clearCreateError() { createError = nil }
    public func openCreateSheet() { createError = nil; sheet = .create }

    // MARK: Navigation and the one-time host notice
    /// When hosted inside the app shell's `NavigationStack`, delegates opening a group to the outer stack
    /// so no nested `NavigationStack` is mounted.
    public var onOpenGroup: ((String) -> Void)?
    /// Pushes an `AppRoute` (such as `.groupInfo`, `.groupMembers`, `.groupInvites`) onto the outer shell `NavigationStack`.
    public var onOpenRoute: ((AppRoute) -> Void)?
    /// Shared device-permission requester forwarded from `AppComposition` (e.g. camera / photo library add).
    public var onRequestPermission: ((DevicePermission, @escaping @MainActor (Bool) -> Void) -> Void)?
    public func open(_ group: String) {
        if let onOpenGroup { onOpenGroup(group) } else { path.append(.chat(group)) }
    }
    public func inviteClosed(group: String, fromCreate: Bool) {
        sheet = nil
        guard fromCreate else { return }
        Task { [weak self] in
            guard let self, let host = await session.group(group)?.visibleHost else { return }
            let key = Self.noticeKey(account: account, group: group)
            guard !defaults.bool(forKey: key) else { return }
            defaults.set(true, forKey: key)
            sheet = .hostNotice(host: host)
        }
    }
    /// The notice is remembered per account and group; the key holds neither the link nor any name.
    /// "/" separates the parts because account and group ids may contain dots but never a slash.
    static func noticeKey(account: String, group: String) -> String { "mls.hostNotice/" + account + "/" + group }
    /// Account removal: the remembered notices of the account go with it.
    public static func purgeNoticeFlags(account: String, defaults: UserDefaults = .standard) {
        let prefix = "mls.hostNotice/" + account + "/"
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
    }

    // MARK: Per-group models (kept while the module lives)
    public func chat(_ group: String) -> MlsGroupChatModel {
        if let model = chats[group] { return model }
        let model = MlsGroupChatModel(
            session: session,
            groupID: group,
            title: list.rows.first { $0.groupID == group }?.name ?? "",
            cards: cards,
            openInfo: { [weak self] in self?.path.append(.info(group)) },
            openInvite: { [weak self] in self?.sheet = .invite(group: group, fromCreate: false) },
            requestPermission: { [weak self] permission, resolved in
                if let handler = self?.onRequestPermission { handler(permission, resolved) } else { resolved(false) }
            }
        )
        chats[group] = model; return model
    }
    public func detail(_ group: String) -> MlsGroupModel {
        if let model = details[group] { return model }
        let model = MlsGroupModel(session: session, groupID: group, agents: agents, settings: settings)
        details[group] = model; return model
    }
    /// Lock or removal: the session is cleared by the owner; the models drop their snapshots too.
    public func reset() { chats = [:]; details = [:]; path = []; sheet = nil }
}
