// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
import AppData
import FeatureCards
import FeatureChat
@testable import FeatureMlsGroups

private func decodeCardTree(_ batchJSON: String) throws -> CardTree {
    let value = try JSONDecoder().decode(JSONValue.self, from: Data(batchJSON.utf8))
    let batch = try CardMutationBatch.decode(value)
    return try CardTree().applying(batch)
}

private let sampleFormBatchJSON = #"""
{
  "schema": "ramflux.card.mutations.v1",
  "session": 1,
  "previous_version": 0,
  "version": 1,
  "signed_version": 1,
  "signed_hash": "h-form",
  "edit_seq": 0,
  "locale": "en",
  "format_locale": "en",
  "direction": "ltr",
  "host_slots": [],
  "mutations": [
    {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": ["title", "notes", "submit"], "kind": "Column", "scope": "root", "attrs": {}}},
    {"op": "upsert", "parent": "root", "index": 0, "node": {"key": "title", "component_id": "title", "parent_key": "root", "children": [], "kind": "Text", "scope": "root", "attrs": {"text": "Incident Report"}}},
    {"op": "upsert", "parent": "root", "index": 1, "node": {"key": "notes", "component_id": "notes", "parent_key": "root", "children": [], "kind": "TextField", "scope": "root", "attrs": {"label": "Notes", "value": "Initial"}}},
    {"op": "upsert", "parent": "root", "index": 2, "node": {"key": "submit", "component_id": "submit", "parent_key": "root", "children": ["submit_label"], "kind": "Button", "scope": "root", "attrs": {"variant": "primary"}}},
    {"op": "upsert", "parent": "submit", "index": 0, "node": {"key": "submit_label", "component_id": "submit_label", "parent_key": "submit", "children": [], "kind": "Text", "scope": "root", "attrs": {"text": "Submit"}}}
  ]
}
"""#

private let sampleChartBatchJSON = #"""
{
  "schema": "ramflux.card.mutations.v1",
  "session": 2,
  "previous_version": 0,
  "version": 1,
  "signed_version": 1,
  "signed_hash": "h-chart",
  "edit_seq": 0,
  "locale": "en",
  "format_locale": "en",
  "direction": "ltr",
  "host_slots": [],
  "mutations": [
    {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": ["chart"], "kind": "Column", "scope": "root", "attrs": {}}},
    {"op": "upsert", "parent": "root", "index": 0, "node": {"key": "chart", "component_id": "chart", "parent_key": "root", "children": [], "kind": "Chart", "scope": "root", "attrs": {"kind": "bar", "unit": "ms", "series": [{"id": "s1", "label": "Latency", "points": [{"label": "Mon", "value": 40}, {"label": "Tue", "value": 75}]}]}}}
  ]
}
"""#

private final class StubMlsCardGroupRepository: MlsGroupRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var group: MlsGroupInfo
    private var posts: [MlsPost]
    private var continuation: AsyncStream<MlsGroupEvent>.Continuation?

    init(groupID: String, name: String, posts: [MlsPost]) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: 3, agents: 1, myRole: .owner, lastLogSeq: Int64(posts.count), lastActivityAt: 1_767_225_660_000)
        self.posts = posts
    }

    func emit(_ event: MlsGroupEvent) {
        let cont = lock.withLock { continuation }
        cont?.yield(event)
    }

    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        lock.withLock { .success(MlsGroupPage(groups: [group], cursor: nil)) }
    }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        lock.withLock { .success(group) }
    }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> {
        .success(MlsMemberPage(rows: [], cursor: nil))
    }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> { .failure(.unavailable) }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        lock.withLock {
            let last = posts.compactMap(\.logSeq).max() ?? 0
            return .success(MlsHistoryPage(posts: posts, floorLogSeq: 0, lastLogSeq: last, more: false))
        }
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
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
    func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> { .success(MlsGroupAvatarResult(avatar: nil, path: nil)) }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> { .failure(.unavailable) }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> { .failure(.unavailable) }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> {
        AsyncStream { cont in
            self.lock.withLock { self.continuation = cont }
        }
    }
}

private final class StubCardsRepository: CardsRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var listedByConversation: [String: [CardSurface]]
    private var displaysByRef: [String: CardDisplay]
    var eventHandler: (@Sendable (String, String, CardHostEvent) -> RepositoryResult<CardStep>)?
    private(set) var listedConversations: [String] = []
    private(set) var refreshedRefs: [String] = []
    private(set) var presentedCalls: [(ref: String, locale: String, dark: Bool)] = []
    private(set) var retainedSets: [Set<String>] = []
    private(set) var imageRequests: [String] = []

    init(listed: [String: [CardSurface]], displays: [String: CardDisplay]) {
        self.listedByConversation = listed
        self.displaysByRef = displays
    }

    func setDisplay(_ display: CardDisplay, for ref: String) {
        lock.withLock { displaysByRef[ref] = display }
    }

    func surfaces(account: String, conversation: String, cursor: String?) async -> RepositoryResult<CardSurfacePage> {
        lock.withLock {
            listedConversations.append(conversation)
            return .success(CardSurfacePage(surfaces: listedByConversation[conversation] ?? [], nextCursor: nil))
        }
    }

    func open(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        await refresh(account: account, surface: surface, locale: locale, dark: dark)
    }

    func refresh(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        lock.withLock {
            refreshedRefs.append(surface.surfaceRef)
            guard let display = displaysByRef[surface.surfaceRef] else { return .failure(.invalidData) }
            return .success(display)
        }
    }

    func present(account: String, surfaceRef: String, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        lock.withLock {
            presentedCalls.append((surfaceRef, locale, dark))
            guard let display = displaysByRef[surfaceRef] else { return .failure(.invalidData) }
            return .success(display)
        }
    }

    func event(account: String, surfaceRef: String, key: String, event: CardHostEvent) async -> RepositoryResult<CardStep> {
        let handler = lock.withLock { eventHandler }
        if let handler { return handler(surfaceRef, key, event) }
        return .failure(.typedRefusal("card_session_refused"))
    }

    func image(account: String, surfaceRef: String, attachment: JSONValue?) async -> CardImageResult {
        lock.withLock { imageRequests.append(surfaceRef) }
        return .unavailable
    }

    func retain(account: String, surfaceRefs: Set<String>) async {
        lock.withLock { retainedSets.append(surfaceRefs) }
    }

    func observe(account: String) async -> RepositoryObservation {
        let (stream, continuation) = AsyncStream<RepositoryUpdate>.makeStream()
        return RepositoryObservation(stream: stream, onStop: { continuation.finish() })
    }
}

@Suite(.timeLimit(.minutes(1))) struct MlsGroupCardTests {
    @MainActor private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test @MainActor func groupHistoryAndLiveCardPostsOpenViaFeatureCardsAndFailClosedOnNullRef() async throws {
        let formTree = try decodeCardTree(sampleFormBatchJSON)
        let chartTree = try decodeCardTree(sampleChartBatchJSON)
        let agent = MlsAuthor(anchor: "a-agent", display: "Nova", aiFlag: true, isMe: false)

        let textPost = MlsPost(logSeq: 1, postID: "p-text", author: MlsAuthor(anchor: "a-me", display: "Me", isMe: true), appendedAt: 1_767_225_600_000, kind: .text, body: .text("Status?"))
        let formPost = MlsPost(logSeq: 2, postID: "p-form", author: agent, appendedAt: 1_767_225_610_000, kind: .card, body: .card(surfaceRef: "ref-form", surfaceID: "form-1"), replyTo: "p-text", reactions: [MlsReaction(token: "👍", count: 2, mine: false)])
        let nullCardPost = MlsPost(logSeq: 3, postID: "p-null", author: agent, appendedAt: 1_767_225_620_000, kind: .card, body: .card(surfaceRef: nil, surfaceID: nil))

        let groupRepo = StubMlsCardGroupRepository(groupID: "grp-cards", name: "Ops", posts: [textPost, formPost, nullCardPost])
        let formSurface = CardSurface(surfaceRef: "ref-form", conversationID: "grp-cards", messageID: "p-form", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let formDisplay = CardDisplay(surfaceRef: "ref-form", tree: formTree, renderAllowed: true, fallbackText: "Incident Report", resident: true, phase: .live)
        let chartDisplay = CardDisplay(surfaceRef: "ref-chart", tree: chartTree, renderAllowed: true, fallbackText: "Latency", resident: true, phase: .live)
        let cardsRepo = StubCardsRepository(
            listed: ["grp-cards": [formSurface]],
            displays: ["ref-form": formDisplay, "ref-chart": chartDisplay]
        )

        let session = MlsGroupSession(account: "acc-1", repository: groupRepo)
        await session.start()
        let coordinator = MlsGroupsCoordinator(session: session, account: "acc-1", cards: cardsRepo)
        let model = coordinator.chat("grp-cards")
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.state.cards["p-form"]?.display?.renderAllowed == true }

        // Positive control 1: history card opened through `CardsRepository` with `conversationID = groupID`.
        #expect(cardsRepo.listedConversations.contains("grp-cards"))
        #expect(cardsRepo.refreshedRefs == ["ref-form"])
        let formCard = try #require(model.state.cards["p-form"])
        #expect(formCard.surface.conversationID == "grp-cards")
        #expect(formCard.display?.tree?.nodes["notes"]?.kind == "TextField")
        #expect(formCard.display?.tree?.nodes["submit"]?.kind == "Button")

        // Author, reply, reactions, and timestamp remain intact on the timeline record.
        let formMsg = try #require(model.state.messages.first { $0.id == "p-form" })
        #expect(formMsg.sender == "Nova")
        #expect(formMsg.replyTo == "p-text")
        #expect(formMsg.replyPreview == "Status?")
        #expect(formMsg.reactions == [MessageReaction(token: "👍", count: 2)])
        #expect(formMsg.timestamp == 1_767_225_610)

        // Negative control 1: `surfaceRef == nil` never opens a card session and never renders "Attachment".
        #expect(model.state.cards["p-null"] == nil)
        let nullMsg = try #require(model.state.messages.first { $0.id == "p-null" })
        #expect(nullMsg.kind == .unsupported(AppDataStrings.text("chat.message.unsupported")))
        #expect(nullMsg.kind != .unsupported(FeatureChatStrings.text("group.message.attachment")))

        // Positive control 2: live `group.event` Bar Chart card post opens through `card.session.open` / `refresh`.
        let liveChartPost = MlsPost(logSeq: 4, postID: "p-chart", author: agent, appendedAt: 1_767_225_630_000, kind: .card, body: .card(surfaceRef: "ref-chart", surfaceID: "chart-1"))
        groupRepo.emit(.post(groupID: "grp-cards", seq: 4, at: 1_767_225_630_000, post: liveChartPost))

        await waitUntil { model.state.cards["p-chart"]?.display?.tree?.nodes["chart"]?.kind == "Chart" }
        #expect(cardsRepo.refreshedRefs.contains("ref-chart"))

        // Appearance forwarding re-presents resident group cards.
        model.send(.appearance(dark: true, locale: "zh-CN"))
        await waitUntil { cardsRepo.presentedCalls.contains { $0.ref == "ref-form" && $0.dark && $0.locale == "zh-CN" } }

        // Card image provider forwards to `CardsRepository.image`.
        _ = await model.cardImages.load("ref-form", nil)
        #expect(cardsRepo.imageRequests == ["ref-form"])

        // Negative control 2: deleting a group card post clears its card state and disposes its retained surface ref.
        groupRepo.emit(.postDeleted(groupID: "grp-cards", postID: "p-form", postLogSeq: 2, logSeq: 5))
        await waitUntil {
            model.state.cards["p-form"] == nil &&
            model.state.messages.first { $0.id == "p-form" }?.kind == .deleted
        }
        await waitUntil { cardsRepo.retainedSets.last == Set(["ref-chart"]) }
        #expect(model.state.cards["p-chart"] != nil)
    }

    @Test @MainActor func readOnlyGroupCardActionRefusalBehavesCleanlyWithoutCrashing() async throws {
        let formTree = try decodeCardTree(sampleFormBatchJSON)
        let agent = MlsAuthor(anchor: "a-agent", display: "Nova", aiFlag: true, isMe: false)
        let formPost = MlsPost(logSeq: 1, postID: "p-form", author: agent, appendedAt: 1_767_225_610_000, kind: .card, body: .card(surfaceRef: "ref-form", surfaceID: "form-1"))
        let groupRepo = StubMlsCardGroupRepository(groupID: "grp-ro-card", name: "Ops", posts: [formPost])
        let liveDisplay = CardDisplay(surfaceRef: "ref-form", tree: formTree, renderAllowed: true, fallbackText: "Incident Report", resident: true, phase: .live)
        let refusedDisplay = CardDisplay(surfaceRef: "ref-form", tree: formTree, renderAllowed: true, fallbackText: "Incident Report", resident: true, phase: .refused("card_session_refused"))
        let cardsRepo = StubCardsRepository(listed: [:], displays: ["ref-form": liveDisplay])
        cardsRepo.eventHandler = { _, _, _ in
            .success(CardStep(display: refusedDisplay))
        }

        let session = MlsGroupSession(account: "acc-1", repository: groupRepo)
        let model = MlsGroupChatModel(session: session, groupID: "grp-ro-card", title: "Ops", cards: cardsRepo, openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.state.cards["p-form"]?.display?.phase == .live }

        // SDK read-only group submit refusal (`result: "refused"`, `reason: "card_session_refused"`).
        model.send(.cardEvent(surfaceRef: "ref-form", key: "submit", event: .activate))
        await waitUntil { model.state.cards["p-form"]?.display?.phase == .refused("card_session_refused") && model.state.cards["p-form"]?.sending == false }
        #expect(model.state.cards["p-form"]?.display?.tree?.nodes["notes"]?.kind == "TextField")
        #expect(model.state.failure == nil)
        #expect(model.state.mls?.actionError == nil)

        // Error-path refusal also settles cleanly onto the card without crashing or faulting the group screen.
        cardsRepo.eventHandler = { _, _, _ in
            .failure(.typedRefusal("card_session_refused"))
        }
        model.send(.cardEvent(surfaceRef: "ref-form", key: "submit", event: .activate))
        await waitUntil { model.state.cards["p-form"]?.failure == .typedRefusal("card_session_refused") && model.state.cards["p-form"]?.sending == false }
        #expect(model.state.failure == nil)
    }

    @Test @MainActor func unavailableCardsRepositoryFailsClosedToUnsupportedCopyNeverAttachment() async throws {
        let agent = MlsAuthor(anchor: "a-agent", display: "Nova", aiFlag: true, isMe: false)
        let cardPost = MlsPost(logSeq: 1, postID: "p-form", author: agent, appendedAt: 1_767_225_610_000, kind: .card, body: .card(surfaceRef: "ref-form", surfaceID: "form-1"))
        let groupRepo = StubMlsCardGroupRepository(groupID: "grp-no-cards", name: "Ops", posts: [cardPost])
        let session = MlsGroupSession(account: "acc-1", repository: groupRepo)
        let model = MlsGroupChatModel(session: session, groupID: "grp-no-cards", title: "Ops", cards: UnavailableCardsRepository(), openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { !model.state.loading && !model.state.messages.isEmpty }
        // Give the background `loadCards()` task time to settle against `UnavailableCardsRepository`.
        try? await Task.sleep(for: .milliseconds(50))

        #expect(model.state.cards.isEmpty)
        let msg = try #require(model.state.messages.first { $0.id == "p-form" })
        #expect(msg.kind == .unsupported(AppDataStrings.text("chat.message.unsupported")))
        #expect(msg.kind != .unsupported(FeatureChatStrings.text("group.message.attachment")))
    }
}
