// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
import AppData
import FeatureCards
import FeatureChat
@testable import FeatureMlsGroups

private actor AdversarialMlsGroupRepo: MlsGroupRepository {
    var groupInfo: MlsGroupInfo
    var memberRows: [MlsMemberRow]
    var historyPosts: [MlsPost]
    var delayMembersMillis: UInt64 = 0
    private(set) var sentPosts: [(text: String, replyTo: String?, mentions: [String])] = []
    private(set) var editedPosts: [(postID: String, text: String, expectedRevision: Int)] = []
    private(set) var reactedPosts: [(postID: String, token: String, remove: Bool)] = []
    private(set) var deletedPosts: [String] = []
    private(set) var markReadSeqs: [Int64] = []
    private(set) var joinedAgents: [(agentID: String, invite: String)] = []
    private let eventHub = Mutex<[UUID: AsyncStream<MlsGroupEvent>.Continuation]>([:])

    init(info: MlsGroupInfo, members: [MlsMemberRow] = [], posts: [MlsPost] = [], delayMembersMillis: UInt64 = 0) {
        self.groupInfo = info
        self.memberRows = members
        self.historyPosts = posts
        self.delayMembersMillis = delayMembersMillis
    }

    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        .success(MlsGroupPage(groups: [groupInfo], cursor: nil))
    }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        .success(groupInfo)
    }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> {
        if delayMembersMillis > 0 {
            try? await Task.sleep(for: .milliseconds(delayMembersMillis))
        }
        return .success(MlsMemberPage(rows: memberRows, cursor: nil))
    }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        sentPosts.append((text, replyTo, mentions))
        let seq = (historyPosts.compactMap(\.logSeq).max() ?? 0) + Int64(sentPosts.count)
        let id = "post-\(seq)"
        return .success(MlsSendReceipt(postID: id, state: .sent(logSeq: seq)))
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        let last = historyPosts.compactMap(\.logSeq).max() ?? groupInfo.lastLogSeq
        return .success(MlsHistoryPage(posts: historyPosts, floorLogSeq: 0, lastLogSeq: last, more: false))
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        markReadSeqs.append(logSeq)
        let nextRead = max(groupInfo.readLogSeq, logSeq)
        groupInfo = MlsGroupInfo(
            groupID: groupInfo.groupID,
            name: groupInfo.name,
            members: groupInfo.members,
            agents: groupInfo.agents,
            myRole: groupInfo.myRole,
            lastLogSeq: groupInfo.lastLogSeq,
            lastActivityAt: groupInfo.lastActivityAt,
            unread: 0,
            unreadMentions: 0,
            readLogSeq: nextRead
        )
        return .success(MlsReadState(readLogSeq: nextRead, unread: 0, unreadMentions: 0))
    }
    func editMessage(account: String, groupID: String, postID: String, text: String, expectedRevision: Int) async -> Result<MlsEditOutcome, MlsGroupError> {
        editedPosts.append((postID, text, expectedRevision))
        return .success(MlsEditOutcome(postID: postID, revision: expectedRevision + 1, editedAt: 1_800_000_999_000, logSeq: nil, queued: false))
    }
    func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool) async -> Result<MlsReactOutcome, MlsGroupError> {
        reactedPosts.append((postID, token, remove))
        let summary = remove ? [] : [MlsReaction(token: token, count: 1, mine: true)]
        return .success(MlsReactOutcome(postID: postID, token: token, remove: remove, reactions: summary, logSeq: nil, queued: false))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> {
        deletedPosts.append(postID)
        return .success(.deleted(logSeq: nil))
    }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> {
        joinedAgents.append((agentID, invite))
        return .success(())
    }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> { .success(MlsRequestsPage(rows: [], cursor: nil)) }
    func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .success(push) }
    func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setGroupInfo(_ next: MlsGroupInfo) { groupInfo = next }
    func emit(_ event: MlsGroupEvent) {
        let sinks = eventHub.withLock { Array($0.values) }
        for sink in sinks { sink.yield(event) }
    }
    nonisolated func events(account: String) -> AsyncStream<MlsGroupEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            eventHub.withLock { $0[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                _ = self?.eventHub.withLock { $0.removeValue(forKey: id) }
            }
        }
    }
}

private actor InviteContactsStub: ContactsRepository {
    let list: [ContactRecord]
    let derivedByID: [String: String]
    init(list: [ContactRecord], derivedByID: [String: String]) {
        self.list = list
        self.derivedByID = derivedByID
    }
    func contacts(account: String) async -> RepositoryResult<[ContactRecord]> { .success(list) }
    func directConversation(account: String, contact: ContactRecord) async -> RepositoryResult<String> {
        if let dm = derivedByID[contact.id] { return .success(dm) }
        return .failure(.invalidInput)
    }
    func requests(account: String) async -> RepositoryResult<[ContactRequestRecord]> { .success([]) }
    func add(account: String, principal: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func decide(account: String, request: String, decision: ContactDecision, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
    nonisolated func unavailable(_ capability: ContactUnavailable) -> AppFailure { .unsupported }
}

private actor InviteChatCapture: ChatRepository {
    private(set) var enqueued: [(conversation: String, text: String)] = []
    nonisolated func unavailable(_ capability: ChatCapability) -> AppFailure { .unsupported }
    func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage> {
        .success(MessageWindowPage(records: [], nextBefore: nil, snapshotSequence: 0))
    }
    func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        .success(SendOutcome(messageID: nil, state: .pending, clientMessageID: "cmi-inv"))
    }
    func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        enqueued.append((conversation, text))
        return .success([SendOutcome(messageID: nil, state: .pending, clientMessageID: "cmi-inv")])
    }
    func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
}

private struct InviteAgentsStub: AgentsRepository {
    let records: [AgentRecord]
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        .success(AgentPage(page: RowPage(rows: cursor == nil ? records : [], nextCursor: nil), journalCursor: "j1"))
    }
    func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> { .failure(.unsupported) }
    func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .success(nil) }
    func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
    func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unsupported }
}

private final class MlsApprovalCardsStub: CardsRepository, @unchecked Sendable {
    private let lock = NSLock()
    var surface: CardSurface
    var display: CardDisplay
    var finishResult: RepositoryResult<Void> = .failure(.unavailableResource("cards.approval.changed"))

    init(surface: CardSurface, display: CardDisplay) {
        self.surface = surface
        self.display = display
    }

    func setFinishResult(_ res: RepositoryResult<Void>) { lock.withLock { finishResult = res } }

    func surfaces(account: String, conversation: String, cursor: String?) async -> RepositoryResult<CardSurfacePage> {
        lock.withLock { .success(CardSurfacePage(surfaces: [surface], nextCursor: nil)) }
    }
    func open(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        lock.withLock { .success(display) }
    }
    func refresh(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        lock.withLock { .success(display) }
    }
    func answer(account: String, surfaceRef: String, token: CardEventToken, slotID: String, requestID: String, outcome: CardSlotOutcome) async -> RepositoryResult<CardStep> {
        let d = lock.withLock { display }
        let hostReq: CardHostRequest = switch outcome {
        case .confirm, .deny:
            .approvalDecision(outcome: outcome.rawValue, requestRef: "apr-1", taskBinding: nil, taskResolve: .object(["task_id": .string("t1")]))
        case .cancel, .unavailable:
            .approvalDecision(outcome: outcome.rawValue, requestRef: "apr-1", taskBinding: nil, taskResolve: nil)
        }
        return .success(CardStep(display: d, hostRequest: hostReq, slotResult: "approval_decision"))
    }
    func finishApproval(account: String, outcome: String, requestRef: String, taskResolve: JSONValue) async -> RepositoryResult<Void> {
        lock.withLock { finishResult }
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AdversarialMlsAndMultiAgentTests {
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func matrix3MlsChatModelBurstReplyEditReactDeleteMentionNegativeControlAndRapidTabSwitch() async {
        let me = MlsAuthor(anchor: "anchor-me", display: "Me", isMe: true)
        let qaB = MlsMemberRow(anchor: "anchor-qa-b", display: "QA-B", role: .member, aiFlag: false, devices: 1, isMe: false, handle: "qab")
        let botA = MlsMemberRow(anchor: "anchor-bot-a", display: "CoderBot", role: .member, aiFlag: true, devices: 1, isMe: false, handle: "coderbot")
        let seedOwn = MlsPost(logSeq: 1, postID: "p-seed-own", author: me, appendedAt: 1_800_000_000_000, kind: .text, body: .text("Initial own post"), state: .sent)
        let seedPeer = MlsPost(logSeq: 2, postID: "p-seed-peer", author: MlsAuthor(anchor: "anchor-qa-b", display: "QA-B", isMe: false), appendedAt: 1_800_000_001_000, kind: .text, body: .text("Hello from QA-B"), state: .sent)

        let info = MlsGroupInfo(groupID: "g-mls-1", name: "QA Large Group", members: 3, agents: 1, myRole: .owner, lastLogSeq: 2, lastActivityAt: 1_800_000_001_000, unread: 2, unreadMentions: 1, readLogSeq: 0)
        // Delay `members` by 80ms to prove rapid tab-switch (`appeared` -> `disappeared` after 25ms) STILL marks read monotonically!
        let repo = AdversarialMlsGroupRepo(info: info, members: [qaB, botA], posts: [seedOwn, seedPeer], delayMembersMillis: 80)
        let session = MlsGroupSession(account: "acc", repository: repo)
        let model = MlsGroupChatModel(session: session, groupID: "g-mls-1", title: "QA Large Group", openInfo: {})

        // Rapid tab switch: open -> wait just long enough for history load -> close before slow `openMembers` returns!
        model.send(.appeared)
        try? await Task.sleep(for: .milliseconds(25))
        model.send(.disappeared)
        for _ in 0..<60 where (await repo.markReadSeqs).isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await repo.markReadSeqs == [2])
        #expect(await session.group("g-mls-1")?.readLogSeq == 2)
        #expect(await session.group("g-mls-1")?.unread == 0)

        // Reopen steady state
        model.send(.appeared)
        await waitUntil { model.state.messages.count == 2 && model.state.mls?.mentionCandidates.count == 2 }

        // `@mention` positive control (`@QA-B`) vs email negative control (`user@example.com` MUST NOT trigger)!
        let candidates = model.state.mls?.mentionCandidates ?? []
        let positiveToken = MlsMentionAutocomplete.activeToken(in: "Hey @QA-B")
        #expect(positiveToken?.query == "QA-B")
        let matched = MlsMentionAutocomplete.filter(candidates, query: positiveToken?.query ?? "")
        #expect(matched.map(\.anchor) == ["anchor-qa-b"])
        #expect(MlsMentionAutocomplete.activeToken(in: "Contact user@example.com please") == nil)

        // Select mention & reply to `p-seed-peer`
        model.send(.beginReply("p-seed-peer"))
        model.send(.draftChanged("Hi @QA"))
        model.send(.mlsMention("anchor-qa-b"))
        #expect(model.state.draft.contains("@QA-B "))
        model.send(.send)
        await waitUntil { model.state.messages.count == 3 }
        let firstSent = await repo.sentPosts
        #expect(firstSent.count == 1 && firstSent[0].replyTo == "p-seed-peer" && firstSent[0].mentions == ["anchor-qa-b"])

        // Edit + cancelComposer draft restoration check
        model.send(.draftChanged("unsent draft before edit"))
        model.send(.beginEdit("p-seed-own"))
        #expect(model.state.draft == "Initial own post")
        model.send(.cancelComposer)
        #expect(model.state.draft == "unsent draft before edit")

        // Commit edit
        model.send(.beginEdit("p-seed-own"))
        model.send(.draftChanged("Edited own post"))
        model.send(.send)
        await waitUntil { model.state.messages.first(where: { $0.id == "p-seed-own" })?.edited == true }
        #expect(await repo.editedPosts.count == 1)

        // React + Remove reaction
        model.send(.beginReact("p-seed-peer"))
        model.send(.chooseReaction("🔥"))
        await waitUntil { model.state.messages.first(where: { $0.id == "p-seed-peer" })?.reactions.first?.token == "🔥" }
        model.send(.beginReact("p-seed-peer"))
        model.send(.removeReaction("🔥"))
        await waitUntil { model.state.messages.first(where: { $0.id == "p-seed-peer" })?.reactions.isEmpty == true }

        // Delete post + negative control ensuring deleted tombstones cannot be edited, reacted to, or re-deleted!
        model.send(.mlsRequestDelete("p-seed-own"))
        #expect(model.state.mls?.deleteTarget == "p-seed-own")
        model.send(.mlsConfirmDelete)
        await waitUntil { model.state.messages.first(where: { $0.id == "p-seed-own" })?.kind == .deleted }

        model.send(.openActions("p-seed-own"))
        #expect(model.state.actionTarget == nil)
        model.send(.beginEdit("p-seed-own"))
        #expect(model.state.composer == nil)
        model.send(.beginReact("p-seed-own"))
        #expect(model.state.reactionTarget == nil)
        model.send(.mlsRequestDelete("p-seed-own"))
        #expect(model.state.mls?.deleteTarget == nil)

        // 5-Message Burst from `MlsGroupChatModel`: strict 1..5 order, zero duplicates!
        for idx in 1...5 {
            model.send(.draftChanged("model-burst-\(idx)"))
            model.send(.send)
        }
        await waitUntil { model.state.messages.count == 8 }
        let allSent = await repo.sentPosts.map(\.text)
        #expect(Array(allSent.suffix(5)) == ["model-burst-1", "model-burst-2", "model-burst-3", "model-burst-4", "model-burst-5"])
        model.send(.disappeared)
    }

    @Test func matrix4MultiAgentGroupInviteJoinsOwnedAgentsDirectlyAndDerivesDirectConversationsForHumans() async {
        let info = MlsGroupInfo(groupID: "g-multi-agent", name: "Multi-Agent Lab", members: 1, myRole: .owner)
        let repo = AdversarialMlsGroupRepo(info: info)
        let session = MlsGroupSession(account: "acc", repository: repo)

        let ownedBot = ContactRecord(id: "principal-bot-1", displayName: "ArchitectBot", subtitle: "", rootCommitment: "anchor-bot-1", classification: .aiAgent)
        let ownedBot2 = ContactRecord(id: "principal-bot-2", displayName: "ReviewerBot", subtitle: "", rootCommitment: "anchor-bot-2", classification: .aiAgent)
        let peerHuman = ContactRecord(id: "principal-human-1", displayName: "Alice", subtitle: "", rootCommitment: "anchor-human-1", classification: .unknown)

        let contactsRepo = InviteContactsStub(
            list: [ownedBot, ownedBot2, peerHuman],
            derivedByID: ["principal-human-1": "dm:derived-alice"]
        )
        let chatRepo = InviteChatCapture()
        let access = AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])
        let agentsRepo = InviteAgentsStub(records: [
            AgentRecord(id: "anchor-bot-1", persona: AgentPersona(name: "ArchitectBot", avatar: "", responsibility: ""), lifecycle: "U", role: "named", access: access),
            AgentRecord(id: "anchor-bot-2", persona: AgentPersona(name: "ReviewerBot", avatar: "", responsibility: ""), lifecycle: "U", role: "named", access: access),
        ])

        let coordinator = MlsGroupsCoordinator(
            session: session,
            account: "acc",
            contacts: contactsRepo,
            chat: chatRepo,
            conversations: nil,
            agents: agentsRepo
        )
        coordinator.loadInvitableContacts()
        await waitUntil { coordinator.invitableContacts.count == 3 }

        let count = await coordinator.sendInviteLink(
            "https://vd2-rf.sylvode.org:8443/g/join#inv-token-123",
            to: ["principal-bot-1", "principal-bot-2", "principal-human-1"]
        )
        #expect(count == 3)
        #expect(coordinator.inviteSentCount == 3)

        // Owned active AI agents joined directly via `agent.group.join`!
        let joinedAgents = await repo.joinedAgents
        #expect(Set(joinedAgents.map(\.agentID)) == Set(["anchor-bot-1", "anchor-bot-2"]))
        #expect(joinedAgents.allSatisfy { $0.invite == "https://vd2-rf.sylvode.org:8443/g/join#inv-token-123" })

        // Human peer without an existing directory row resolved via `contacts.directConversation` (NEVER raw `principal-human-1`)!
        let enqueuedDMs = await chatRepo.enqueued
        #expect(enqueuedDMs.count == 1)
        #expect(enqueuedDMs.first?.conversation == "dm:derived-alice")
        #expect(enqueuedDMs.first?.text.hasPrefix("ramflux://group/join?l=") == true)
    }

    @Test func matrix4MlsSupervisedApprovalCardClearsDecidedOnExpiredFailureWithZeroGhostWaitingChip() async throws {
        let treeJson = #"""
        {
          "schema": "ramflux.card.mutations.v1",
          "session": 1,
          "previous_version": 0,
          "version": 1,
          "signed_version": 1,
          "signed_hash": "h-mls-apr",
          "edit_seq": 0,
          "locale": "en",
          "format_locale": "en",
          "direction": "ltr",
          "host_slots": [
            {"id": "slot-mls", "key": "slot-mls", "kind": "approval", "request_id": "req-mls-1", "token": {"session": 1, "signedVersion": 1, "editSeq": 0, "treeVersion": 1, "key": "slot-mls"}, "summary": "Write file"}
          ],
          "mutations": [
            {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": [], "kind": "Column", "scope": "root", "attrs": {}}}
          ]
        }
        """#
        let batch = try CardMutationBatch.decode(try JSONDecoder().decode(JSONValue.self, from: Data(treeJson.utf8)))
        let tree = try CardTree().applying(batch)
        let cardPost = MlsPost(
            logSeq: 1,
            postID: "p-mls-card",
            author: MlsAuthor(anchor: "anchor-bot", display: "Bot", aiFlag: true, isMe: false),
            appendedAt: 1_800_000_000_000,
            kind: .card,
            body: .card(surfaceRef: "surf-mls-1", surfaceID: "sid-mls-1"),
            state: .sent
        )
        let info = MlsGroupInfo(groupID: "g-card", name: "Card Group", members: 2, agents: 1, myRole: .owner, lastLogSeq: 1, lastActivityAt: 1_800_000_000_000)
        let repo = AdversarialMlsGroupRepo(info: info, posts: [cardPost])
        let session = MlsGroupSession(account: "acc", repository: repo)
        let surface = CardSurface(surfaceRef: "surf-mls-1", conversationID: "g-card", messageID: "p-mls-card", authorPrincipalID: "anchor-bot", version: 1, closed: false, outOfSync: false)
        let display = CardDisplay(surfaceRef: "surf-mls-1", tree: tree, renderAllowed: true, fallbackText: "Approve tool", resident: true, phase: .live)
        let cards = MlsApprovalCardsStub(surface: surface, display: display)

        let model = MlsGroupChatModel(session: session, groupID: "g-card", title: "Card Group", cards: cards, openInfo: {})
        model.send(.appeared)
        await waitUntil { model.state.cards["p-mls-card"]?.display != nil }

        let token = CardEventToken(session: 1, signedVersion: 1, editSeq: 0, treeVersion: 1, key: "slot-mls")
        // Negative control: `.cancel` does not mark `decided`
        model.send(.cardAnswer(surfaceRef: "surf-mls-1", answer: CardAnswer(token: token, slotID: "slot-mls", requestID: "req-mls-1", outcome: .cancel)))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.state.cards["p-mls-card"]?.decided.isEmpty == true)

        // Expired/retired approval refusal removes `req-mls-1` from `decided`!
        model.send(.cardAnswer(surfaceRef: "surf-mls-1", answer: CardAnswer(token: token, slotID: "slot-mls", requestID: "req-mls-1", outcome: .confirm)))
        await waitUntil { model.state.cards["p-mls-card"]?.failure == AppFailure.unavailableResource("cards.approval.changed") }
        #expect(model.state.cards["p-mls-card"]?.decided.contains("req-mls-1") == false)
        #expect(model.state.cards.count == 1)
        model.send(.disappeared)
    }

    @Test @MainActor func mlsChatModelProjectsLiveWireReactionMinePeerEditDeleteReplyMembershipAndSettings() async throws {
        func parseWireEvent(_ raw: String) throws -> MlsGroupEvent {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
            return MlsGroupParsing.event(value)
        }

        let gid = "grp-wire-ui"
        let info = MlsGroupInfo(groupID: gid, name: "Initial Group", members: 2, approval: false, myRole: .owner, lastLogSeq: 3, lastActivityAt: 1_798_000_000_000, readLogSeq: 3)
        let repo = AdversarialMlsGroupRepo(
            info: info,
            members: [
                MlsMemberRow(anchor: "anchor-me", display: "Alice", role: .owner, isMe: true),
                MlsMemberRow(anchor: "anchor-peer", display: "Bob", role: .member, isMe: false),
            ],
            posts: []
        )
        let session = MlsGroupSession(account: "acc-ui", repository: repo)
        await session.start()
        await session.loadList()

        let model = MlsGroupChatModel(session: session, groupID: gid, title: "Initial Group", openInfo: {})
        model.send(.appeared)
        await waitUntil { !model.state.loading }

        // Membership (`log_seq: 4`), Settings (`log_seq: 5`), Root Post (`log_seq: 10`), Reply Post (`log_seq: 11`)
        await repo.setGroupInfo(MlsGroupInfo(groupID: gid, name: "Live QA Group", members: 2, approval: true, myRole: .owner, lastLogSeq: 5, lastActivityAt: 1_798_000_005_000, readLogSeq: 5))
        await repo.emit(try parseWireEvent(#"{"kind":"membership","group_id":"\#(gid)","log_seq":4,"body":{"changes":[{"anchor":"anchor-peer","display":"Bob","ai_flag":false,"is_me":false,"change":"joined"}],"by":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true}}}"#))
        await repo.emit(try parseWireEvent(#"{"kind":"settings","group_id":"\#(gid)","log_seq":5,"body":{"name":"Live QA Group","approval":true,"by":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true}}}"#))
        await repo.emit(try parseWireEvent(#"{"kind":"post","group_id":"\#(gid)","post":{"kind":"text","post_id":"pid-10","author":{"anchor":"anchor-peer","display":"Bob","ai_flag":false,"is_me":false},"body":"Target post","reply_to":null,"log_seq":10,"appended_at":1798000010000,"state":"visible"}}"#))
        await repo.emit(try parseWireEvent(#"{"kind":"post","group_id":"\#(gid)","post":{"kind":"text","post_id":"pid-11","author":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true},"body":"Quoted reply","reply_to":"pid-10","log_seq":11,"appended_at":1798000011000,"state":"visible"}}"#))

        await waitUntil { model.state.messages.count == 2 && model.state.displayTitle == "Live QA Group" }
        let replyRecord = try #require(model.state.messages.first(where: { $0.id == "pid-11" }))
        #expect(replyRecord.replyTo == "pid-10")
        #expect(replyRecord.replyPreview == "Target post")

        // Own reaction (`mine: true`) via verbatim Core wire JSON
        await repo.emit(try parseWireEvent(#"{"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-10","token":"👍","remove":false,"actor":"anchor-me","log_seq":12,"reactions":[{"token":"👍","count":1,"mine":true,"by":["anchor-me"]}]}}"#))
        await waitUntil { model.state.messages.first(where: { $0.id == "pid-10" })?.reactions == [MessageReaction(token: "👍", count: 1, mine: true)] }

        // Peer reaction (`mine: false` on ❤️, `mine: true` preserved on 👍)
        await repo.emit(try parseWireEvent(#"{"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-10","token":"❤️","remove":false,"actor":"anchor-peer","log_seq":13,"reactions":[{"token":"👍","count":1,"mine":true,"by":["anchor-me"]},{"token":"❤️","count":1,"mine":false,"by":["anchor-peer"]}]}}"#))
        await waitUntil {
            model.state.messages.first(where: { $0.id == "pid-10" })?.reactions == [
                MessageReaction(token: "👍", count: 1, mine: true),
                MessageReaction(token: "❤️", count: 1, mine: false),
            ]
        }

        // Quick reaction bar tap on an already-`mine` token ("👍") toggles to `remove: true`!
        model.send(.openActions("pid-10"))
        model.send(.chooseReaction("👍"))
        let reactDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < reactDeadline {
            if await !repo.reactedPosts.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let quickToggle = try #require(await repo.reactedPosts.last)
        #expect(quickToggle.postID == "pid-10" && quickToggle.token == "👍" && quickToggle.remove == true)

        // Peer removes ❤️ via wire event -> reactions empty
        await repo.emit(try parseWireEvent(#"{"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-10","token":"❤️","remove":true,"actor":"anchor-peer","log_seq":14,"reactions":[]}}"#))
        await waitUntil { model.state.messages.first(where: { $0.id == "pid-10" })?.reactions.isEmpty == true }

        // `post_edited` (`body.log_seq: 15`) updates message text, `edited` badge, and quote preview on `pid-11`!
        await repo.emit(try parseWireEvent(#"{"kind":"post_edited","group_id":"\#(gid)","body":{"post_id":"pid-10","text":"Edited target post","revision":1,"edited_at":1798000015000,"log_seq":15}}"#))
        await waitUntil { model.state.messages.first(where: { $0.id == "pid-10" })?.edited == true }
        let editedMsg = try #require(model.state.messages.first(where: { $0.id == "pid-10" }))
        #expect(editedMsg.kind == .text("Edited target post"))
        #expect(model.state.messages.first(where: { $0.id == "pid-11" })?.replyPreview == "Edited target post")

        // `post_deleted` (`post_log_seq: 10, log_seq: 16`) tombstones `pid-10` and scrubs reactions/edited metadata
        await repo.emit(try parseWireEvent(#"{"kind":"post_deleted","group_id":"\#(gid)","post_id":"pid-10","post_log_seq":10,"log_seq":16}"#))
        await waitUntil { model.state.messages.first(where: { $0.id == "pid-10" })?.kind == .deleted }
        let deletedMsg = try #require(model.state.messages.first(where: { $0.id == "pid-10" }))
        #expect(deletedMsg.reactions.isEmpty)
        #expect(deletedMsg.edited == false)

        model.send(.disappeared)
    }
}
