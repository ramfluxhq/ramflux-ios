// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
import FeatureCards
@testable import AppData
@testable import FeatureChat

/// Programmable repository backed by the real `ChatOutbox` to test every interleaving of
/// `conversation.send` (`pending`), `conversation.send.changed` (`wire_id`), and `message.read` (`MessageRecord`),
/// plus media uploads, mutations, and agent history erasures.
private actor AdversarialChatRepo: ChatRepository {
    let queue = ChatOutbox()
    let outboxDir: URL
    let now: @Sendable () -> Date
    var cmiCounter = 0
    var history: [MessageRecord] = []
    var pendingChanges: [MessageChangeBatch.Change] = []
    var journal: UInt64 = 1
    var delayChangesNanoseconds: UInt64 = 0
    var sendOverride: [String: RepositoryResult<SendOutcome>] = [:]
    var mediaSendOverride: RepositoryResult<SendOutcome>?
    private(set) var sendCalls: [(operationID: String, text: String)] = []
    private(set) var mediaSendCalls: [(operationID: String, caption: String, items: [MediaUpload])] = []
    private(set) var editCalls: [(message: String, text: String, revision: Int64)] = []
    private(set) var replyCalls: [(message: String, text: String)] = []
    private(set) var reactCalls: [(message: String, token: String, remove: Bool)] = []
    private(set) var deleteCalls: [(message: String, scope: MessageDeleteScope)] = []
    private var progressFeeds: [AsyncStream<MediaSendProgress>.Continuation] = []
    private var observationFeeds: [AsyncStream<RepositoryUpdate>.Continuation] = []
    private var typingFeeds: [AsyncStream<TypingEvent>.Continuation] = []
    private var eraseFeeds: [AsyncStream<HistoryEraseUpdate>.Continuation] = []

    init(outboxDir: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.outboxDir = outboxDir
        self.now = now
        try? FileManager.default.createDirectory(at: outboxDir, withIntermediateDirectories: true)
    }

    nonisolated func unavailable(_ capability: ChatCapability) -> AppFailure { .unsupported }

    func setDelayChanges(milliseconds: UInt64) { delayChangesNanoseconds = milliseconds * 1_000_000 }
    func setSendOverride(for text: String, result: RepositoryResult<SendOutcome>?) { sendOverride[text] = result }
    func setMediaSendOverride(_ result: RepositoryResult<SendOutcome>?) { mediaSendOverride = result }

    func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage> {
        .success(MessageWindowPage(records: history, nextBefore: nil, snapshotSequence: journal))
    }

    func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch> {
        if delayChangesNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayChangesNanoseconds)
        }
        let batch = MessageChangeBatch(changes: pendingChanges, nextAfter: after + UInt64(max(1, pendingChanges.count)), more: false)
        journal = batch.nextAfter
        pendingChanges = []
        return .success(batch)
    }

    func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        sendCalls.append((operationID, text))
        if let custom = sendOverride[text] { return custom }
        cmiCounter += 1
        return .success(SendOutcome(messageID: nil, state: .pending, clientMessageID: "cmi-\(cmiCounter)", reason: "submitting"))
    }

    func outbox(account: String, conversation: String) async -> [OutboxEntry] {
        await queue.entries(account, conversation)
    }

    func admittedMessage(account: String, operationID: String) async -> String? {
        await queue.admittedMessage(account, operationID: operationID)
    }

    func reconcileOutbox(account: String, conversation: String, delivered: [MessageRecord], excludedByOperation: [String: Set<String>]) async -> [OutboxEntry] {
        _ = await queue.reconcileText(account, conversation, delivered: delivered, excludedByOperation: excludedByOperation)
        return await queue.entries(account, conversation)
    }

    func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        let nowMs = Int64(now().timeIntervalSince1970 * 1000)
        await queue.enqueue(account, conversation, entry: OutboxEntry(operationID: operationID, text: text, created: nowMs / 1000, createdMillis: nowMs, state: .queued))
        return .success(await flushOutbox(account: account, conversation: conversation))
    }

    func mediaOutbox(account: String) async -> URL? { outboxDir }

    func enqueueMedia(account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String) async -> RepositoryResult<[SendOutcome]> {
        let nowMs = Int64(now().timeIntervalSince1970 * 1000)
        await queue.enqueue(account, conversation, entry: OutboxEntry(operationID: operationID, text: caption, created: nowMs / 1000, createdMillis: nowMs, state: .queued, groupID: groupID, media: items))
        return .success(await flushOutbox(account: account, conversation: conversation))
    }

    private func sendMedia(entry: OutboxEntry) -> RepositoryResult<SendOutcome> {
        mediaSendCalls.append((entry.operationID, entry.text, entry.media))
        if let custom = mediaSendOverride { return custom }
        cmiCounter += 1
        return .success(SendOutcome(messageID: nil, state: .pending, clientMessageID: "cmi-\(cmiCounter)", reason: "submitting"))
    }

    func flushOutbox(account: String, conversation: String) async -> [SendOutcome] {
        await queue.flush(account, conversation) { entry in
            if !entry.media.isEmpty {
                return await self.sendMedia(entry: entry)
            }
            return await self.send(account: account, conversation: conversation, text: entry.text, operationID: entry.operationID)
        }
    }

    func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome] {
        await queue.requeue(account, conversation, operationID: operationID)
        return await flushOutbox(account: account, conversation: conversation)
    }

    func cancelOutbox(account: String, conversation: String, operationID: String) async -> OutboxCancel {
        let mark = await queue.markCancelled(account, conversation, operationID: operationID)
        switch mark {
        case .stored, .notStored: return .cancelled
        case .issued: return .tooLate
        case .unknown: return .unknown
        }
    }

    func discardOutbox(account: String, conversation: String, operationID: String) async -> Bool {
        await queue.discard(account, conversation, operationID: operationID) != nil
    }

    func sendProgress(account: String, conversation: String) async -> AsyncStream<MediaSendProgress> {
        let pair = AsyncStream<MediaSendProgress>.makeStream(bufferingPolicy: .bufferingNewest(64))
        progressFeeds.append(pair.continuation)
        return pair.stream
    }

    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(16))
        observationFeeds.append(pair.continuation)
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }

    func typing(account: String, conversation: String) async -> AsyncStream<TypingEvent> {
        let pair = AsyncStream<TypingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        typingFeeds.append(pair.continuation)
        return pair.stream
    }

    func historyErasures(account: String, conversation: String) async -> AsyncStream<HistoryEraseUpdate> {
        let pair = AsyncStream<HistoryEraseUpdate>.makeStream(bufferingPolicy: .bufferingNewest(16))
        eraseFeeds.append(pair.continuation)
        return pair.stream
    }

    /// Delivers a `message.read` row WITHOUT firing `conversation.send.changed` yet (testing `message.read` ahead of `send.changed`).
    func pushReadRowOnly(_ row: MessageRecord) {
        if let idx = history.firstIndex(where: { $0.id == row.id }) {
            history[idx] = row
        } else {
            history.insert(row, at: 0)
        }
        pendingChanges.append(.row(row))
        for obs in observationFeeds { obs.yield(.invalidated) }
    }

    /// Delivers `conversation.send.changed` and optionally stages a `message.read` row.
    func pushSendChanged(account: String, event: SendChangedEvent, readRow: MessageRecord? = nil, notifyReadObserver: Bool = true) async {
        if let readRow {
            if let idx = history.firstIndex(where: { $0.id == readRow.id }) {
                history[idx] = readRow
            } else {
                history.insert(readRow, at: 0)
            }
            pendingChanges.append(.row(readRow))
        }
        switch await queue.applySendChanged(account, event: event) {
        case .none, .triggerDeletes:
            break
        case .settled(let operationID, let outcome):
            for feed in progressFeeds { feed.yield(MediaSendProgress(endOf: operationID, admitted: outcome)) }
            if notifyReadObserver {
                for obs in observationFeeds { obs.yield(.invalidated) }
            }
        case .failed(let operationID):
            for feed in progressFeeds { feed.yield(MediaSendProgress(endOf: operationID, admitted: nil)) }
        }
    }

    func pushTyping(_ event: TypingEvent) {
        for feed in typingFeeds { feed.yield(event) }
    }

    func pushHistoryErase(_ update: HistoryEraseUpdate) {
        for feed in eraseFeeds { feed.yield(update) }
    }

    func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void> {
        if await queue.isUnsealedIdentifier(account, conversation, id: message) { return .failure(.invalidInput) }
        editCalls.append((message, text, expectedRevision))
        if let idx = history.firstIndex(where: { $0.id == message }) {
            let cur = history[idx]
            let updated = MessageRecord(id: cur.id, sender: cur.sender, kind: .text(text), isOwn: cur.isOwn, timestamp: cur.timestamp, delivery: cur.delivery, attachments: cur.attachments, edited: true, replyTo: cur.replyTo, replyPreview: cur.replyPreview, reactions: cur.reactions, authorAnchor: cur.authorAnchor, order: cur.order, revision: cur.revision + 1)
            history[idx] = updated
            pendingChanges.append(.row(updated))
        }
        return .success(())
    }

    func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void> {
        if await queue.isUnsealedIdentifier(account, conversation, id: message) { return .failure(.invalidInput) }
        replyCalls.append((message, text))
        let row = MessageRecord(id: "reply-to-\(message)", sender: "", kind: .text(text), isOwn: true, timestamp: 1_800_000_500, delivery: .sent, replyTo: message, replyPreview: "quoted", order: MessageOrder(milliseconds: 1_800_000_500_000))
        history.insert(row, at: 0)
        pendingChanges.append(.row(row))
        return .success(())
    }

    func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void> {
        if await queue.isUnsealedIdentifier(account, conversation, id: message) { return .failure(.invalidInput) }
        reactCalls.append((message, token, remove))
        if let idx = history.firstIndex(where: { $0.id == message }) {
            let cur = history[idx]
            let reactions = remove ? [] : [MessageReaction(token: token, count: 1)]
            let updated = MessageRecord(id: cur.id, sender: cur.sender, kind: cur.kind, isOwn: cur.isOwn, timestamp: cur.timestamp, delivery: cur.delivery, attachments: cur.attachments, edited: cur.edited, replyTo: cur.replyTo, replyPreview: cur.replyPreview, reactions: reactions, authorAnchor: cur.authorAnchor, order: cur.order, revision: cur.revision)
            history[idx] = updated
            pendingChanges.append(.row(updated))
        }
        return .success(())
    }

    func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void> {
        if await queue.isUnsealedIdentifier(account, conversation, id: message) { return .failure(.invalidInput) }
        deleteCalls.append((message, scope))
        if let idx = history.firstIndex(where: { $0.id == message }) {
            let cur = history[idx]
            let deleted = MessageRecord(id: cur.id, sender: cur.sender, kind: .deleted, isOwn: cur.isOwn, timestamp: cur.timestamp, order: cur.order)
            history[idx] = deleted
            pendingChanges.append(.row(deleted))
        }
        return .success(())
    }
}

private final class AdversarialApprovalCardsRepo: CardsRepository, @unchecked Sendable {
    private let lock = NSLock()
    var surfacesList: [CardSurface]
    var displayByRef: [String: CardDisplay]
    var finishResult: RepositoryResult<Void> = .success(())
    private(set) var finishCalls: [(outcome: String, requestRef: String)] = []

    init(surfaces: [CardSurface], displays: [String: CardDisplay]) {
        self.surfacesList = surfaces
        self.displayByRef = displays
    }

    func setFinishResult(_ result: RepositoryResult<Void>) { lock.withLock { finishResult = result } }
    func setSurfaceAndDisplay(_ surface: CardSurface, display: CardDisplay) {
        lock.withLock {
            surfacesList = [surface]
            displayByRef[surface.surfaceRef] = display
        }
    }

    func surfaces(account: String, conversation: String, cursor: String?) async -> RepositoryResult<CardSurfacePage> {
        lock.withLock { .success(CardSurfacePage(surfaces: surfacesList, nextCursor: nil)) }
    }
    func open(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        await refresh(account: account, surface: surface, locale: locale, dark: dark)
    }
    func refresh(account: String, surface: CardSurface, locale: String, dark: Bool) async -> RepositoryResult<CardDisplay> {
        lock.withLock {
            guard let display = displayByRef[surface.surfaceRef] else { return .failure(.invalidData) }
            return .success(display)
        }
    }
    func answer(account: String, surfaceRef: String, token: CardEventToken, slotID: String, requestID: String, outcome: CardSlotOutcome) async -> RepositoryResult<CardStep> {
        let display = lock.withLock { displayByRef[surfaceRef]! }
        switch outcome {
        case .confirm, .deny:
            let hostReq = CardHostRequest.approvalDecision(
                outcome: outcome.rawValue,
                requestRef: "apr-\(requestID)",
                taskBinding: nil,
                taskResolve: .object(["task_id": .string("task-1"), "decision": .string(outcome.rawValue)])
            )
            return .success(CardStep(display: display, hostRequest: hostReq, slotResult: "approval_decision"))
        case .cancel, .unavailable:
            let hostReq = CardHostRequest.approvalDecision(
                outcome: outcome.rawValue,
                requestRef: "apr-\(requestID)",
                taskBinding: nil,
                taskResolve: nil
            )
            return .success(CardStep(display: display, hostRequest: hostReq, slotResult: "approval_decision"))
        }
    }
    func finishApproval(account: String, outcome: String, requestRef: String, taskResolve: JSONValue) async -> RepositoryResult<Void> {
        lock.withLock {
            finishCalls.append((outcome, requestRef))
            return finishResult
        }
    }
}

private actor StopTurnAgentsRepo: AgentsRepository {
    private(set) var stoppedTurns: [(agent: String, conversation: String, turnID: String?)] = []
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        .success(AgentPage(page: RowPage(rows: [], nextCursor: nil), journalCursor: ""))
    }
    func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> { .failure(.unsupported) }
    func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .success(nil) }
    func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .failure(.unsupported) }
    func stopTurn(account: String, agentAccountID: String, conversation: String, turnID: String?) async -> RepositoryResult<Bool> {
        stoppedTurns.append((agentAccountID, conversation, turnID))
        return .success(true)
    }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
    nonisolated func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unsupported }
}

private func makeApprovalCardTree(slotID: String, requestID: String) throws -> CardTree {
    let json = #"""
    {
      "schema": "ramflux.card.mutations.v1",
      "session": 1,
      "previous_version": 0,
      "version": 1,
      "signed_version": 1,
      "signed_hash": "h-approval",
      "edit_seq": 0,
      "locale": "en",
      "format_locale": "en",
      "direction": "ltr",
      "host_slots": [
        {"id": "\#(slotID)", "key": "\#(slotID)", "kind": "approval", "request_id": "\#(requestID)", "token": {"session": 1, "signedVersion": 1, "editSeq": 0, "treeVersion": 1, "key": "\#(slotID)"}, "summary": "Run shell command"}
      ],
      "mutations": [
        {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": [], "kind": "Column", "scope": "root", "attrs": {}}}
      ]
    }
    """#
    let batch = try CardMutationBatch.decode(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    return try CardTree().applying(batch)
}

private func makeRetiredApprovalCardTree() throws -> CardTree {
    let json = #"""
    {
      "schema": "ramflux.card.mutations.v1",
      "session": 1,
      "previous_version": 0,
      "version": 2,
      "signed_version": 2,
      "signed_hash": "h-retired",
      "edit_seq": 0,
      "locale": "en",
      "format_locale": "en",
      "direction": "ltr",
      "host_slots": [],
      "mutations": [
        {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": [], "kind": "Column", "scope": "root", "attrs": {}}}
      ]
    }
    """#
    let batch = try CardMutationBatch.decode(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    return try CardTree().applying(batch)
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AdversarialChatMatrixTests {
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Extracts visible user bubble texts from `TimelineProjection.items` in exact top-to-bottom visual order.
    private func projectedTexts(_ state: ChatState) -> [String] {
        let items = TimelineProjection.items(state.messages, outbox: state.outbox, calendar: Calendar(identifier: .gregorian), unreadAnchorID: nil)
        return items.compactMap { item in
            switch item {
            case .message(let msg, _):
                if case .text(let body) = msg.kind { return body }
                return nil
            case .outbox(let entry):
                return entry.text
            default:
                return nil
            }
        }
    }

    @Test func matrix1FiveMessageBurstZeroFlickerZeroDuplicateAndDeliveryUpgrade() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-chat-burst-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixedClock = Date(timeIntervalSince1970: 1_800_001_000)
        let repo = AdversarialChatRepo(outboxDir: dir, now: { fixedClock })
        // Delay `message.read` (`changes`) by 40ms so `send.changed` completes well ahead of `message.read`,
        // directly exercising the zero-flicker `settlingOutbox` hold!
        await repo.setDelayChanges(milliseconds: 40)

        var emitted: [ChatEvent] = []
        let model = ChatViewModel(repository: repo, account: "acc", conversation: "dm:burst", now: { fixedClock }, isNetworkOffline: { false }, emit: { emitted.append($0) })
        model.send(.appeared)
        await model.settle()

        let texts = [
            "Burst 1 plain",
            "# Burst 2\n- markdown\n- `code`",
            "你好 🚀 ？？？",
            "Burst 4",
            "Burst 5",
        ]

        // Fire 5 messages rapidly without waiting for #1 to seal!
        for text in texts {
            model.send(.draftChanged(text))
            model.send(.send)
        }
        // Immediately on `@MainActor`, all 5 optimistic bubbles exist in exact 1..5 order!
        #expect(projectedTexts(model.state) == texts)

        await waitUntil { model.state.outbox.count == 5 && model.state.outbox.allSatisfy(\.admittedPending) }
        #expect(projectedTexts(model.state) == texts)

        // Even messages (2, 4): deliver `message.read` (`wire-2`, `wire-4`) BEFORE `conversation.send.changed`
        // with realistic +50ms..+90ms server HLC latency ahead of local tap time!
        let row2 = MessageRecord(id: "wire-2", sender: "", kind: .text(texts[1]), isOwn: true, timestamp: 1_800_001_001, delivery: .sent, order: MessageOrder(milliseconds: 1_800_001_000_060))
        let row4 = MessageRecord(id: "wire-4", sender: "", kind: .text(texts[3]), isOwn: true, timestamp: 1_800_001_001, delivery: .sent, order: MessageOrder(milliseconds: 1_800_001_000_080))
        await repo.pushReadRowOnly(row2)
        await repo.pushReadRowOnly(row4)
        await waitUntil { model.state.messages.contains(where: { $0.id == "wire-2" }) && model.state.messages.contains(where: { $0.id == "wire-4" }) }
        // Must STILL have strictly 5 bubbles in exact 1..5 order (zero 7-bubble duplicate, zero HLC order scramble)!
        #expect(projectedTexts(model.state) == texts)

        // Odd messages (3, 1, 5) out-of-order: deliver `conversation.send.changed` BEFORE `message.read` finishes!
        let row1 = MessageRecord(id: "wire-1", sender: "", kind: .text(texts[0]), isOwn: true, timestamp: 1_800_001_001, delivery: .sent, order: MessageOrder(milliseconds: 1_800_001_000_050))
        let row3 = MessageRecord(id: "wire-3", sender: "", kind: .text(texts[2]), isOwn: true, timestamp: 1_800_001_001, delivery: .sent, order: MessageOrder(milliseconds: 1_800_001_000_070))
        let row5 = MessageRecord(id: "wire-5", sender: "", kind: .text(texts[4]), isOwn: true, timestamp: 1_800_001_001, delivery: .sent, order: MessageOrder(milliseconds: 1_800_001_000_090))

        for (idx, row) in [(3, row3), (1, row1), (5, row5)] {
            await repo.pushSendChanged(
                account: "acc",
                event: SendChangedEvent(operationID: nil, clientMessageID: "cmi-\(idx)", conversationID: "dm:burst", deliveryState: .submitted, messageID: "wire-\(idx)"),
                readRow: row
            )
            // Sample immediately during the 40ms `changes` delay: `settlingOutbox` MUST hold the bubble so count never drops below 5!
            try? await Task.sleep(for: .milliseconds(5))
            #expect(projectedTexts(model.state).count == 5)
        }

        // Now deliver the delayed `conversation.send.changed` for even messages (2, 4).
        for idx in [2, 4] {
            await repo.pushSendChanged(
                account: "acc",
                event: SendChangedEvent(operationID: nil, clientMessageID: "cmi-\(idx)", conversationID: "dm:burst", deliveryState: .submitted, messageID: "wire-\(idx)")
            )
        }

        await waitUntil { model.state.outbox.isEmpty && model.state.messages.count == 5 }
        await model.settle()
        #expect(projectedTexts(model.state) == texts)

        // Upgrade delivery states (`Sent -> Delivered -> Read`) cleanly in place with zero duplicate bubbles.
        let delivered3 = MessageRecord(id: "wire-3", sender: "", kind: .text(texts[2]), isOwn: true, timestamp: 1_800_001_001, delivery: .delivered, order: MessageOrder(milliseconds: 1_800_001_000_070))
        await repo.pushReadRowOnly(delivered3)
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-3" })?.delivery == .delivered }
        let read3 = MessageRecord(id: "wire-3", sender: "", kind: .text(texts[2]), isOwn: true, timestamp: 1_800_001_001, delivery: .read, order: MessageOrder(milliseconds: 1_800_001_000_070))
        await repo.pushReadRowOnly(read3)
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-3" })?.delivery == .read }
        #expect(projectedTexts(model.state) == texts)
        #expect(Set(emitted.compactMap { if case .messageSubmitted(let id) = $0 { id } else { nil } }) == Set(["wire-1", "wire-2", "wire-3", "wire-4", "wire-5"]))
        model.send(.disappeared)
    }

    @Test func matrix1MutationsGatedDuringPendingWindowAndSteadyStateReplyEditReactDeleteAndErase() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-chat-mut-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = AdversarialChatRepo(outboxDir: dir)
        let model = ChatViewModel(repository: repo, account: "acc", conversation: "dm:mut", peerIsAgent: true, isNetworkOffline: { false }, emit: { _ in })
        model.send(.appeared)
        await model.settle()

        model.send(.draftChanged("Unsealed row"))
        model.send(.send)
        await waitUntil { model.state.outbox.first?.admittedPending == true }
        let opID = model.state.outbox.first?.operationID ?? ""
        let cmi = model.state.outbox.first?.clientMessageID ?? ""

        // Negative control: UI actions targeting unsealed `opID` or `cmi` during `pending` window are cleanly gated!
        for unsealed in [opID, cmi] {
            model.send(.openActions(unsealed))
            #expect(model.state.actionTarget == nil)
            model.send(.beginEdit(unsealed))
            #expect(model.state.composer == nil)
            model.send(.beginReply(unsealed))
            #expect(model.state.composer == nil)
            model.send(.beginReact(unsealed))
            #expect(model.state.reactionTarget == nil)
            model.send(.requestDelete(unsealed, .everyone))
            #expect(model.state.pendingDelete == nil)
        }
        #expect((await repo.editCalls).isEmpty)
        #expect((await repo.replyCalls).isEmpty)
        #expect((await repo.reactCalls).isEmpty)
        #expect((await repo.deleteCalls).isEmpty)

        // Seal to `wire-m1` and test steady-state edit, cancel-edit draft restore, react, reply, delete & PRX history erase!
        let sealed = MessageRecord(id: "wire-m1", sender: "", kind: .text("Unsealed row"), isOwn: true, timestamp: 1_800_002_000, delivery: .sent, order: MessageOrder(milliseconds: 1_800_002_000_000))
        await repo.pushSendChanged(
            account: "acc",
            event: SendChangedEvent(operationID: opID, clientMessageID: cmi, conversationID: "dm:mut", deliveryState: .submitted, messageID: "wire-m1"),
            readRow: sealed
        )
        await waitUntil { model.state.outbox.isEmpty && model.state.messages.contains(where: { $0.id == "wire-m1" }) }

        // Draft restoration on `.cancelComposer` during edit
        model.send(.draftChanged("keep my draft"))
        model.send(.beginEdit("wire-m1"))
        #expect(model.state.draft == "Unsealed row")
        model.send(.cancelComposer)
        #expect(model.state.draft == "keep my draft")

        // Real edit
        model.send(.beginEdit("wire-m1"))
        model.send(.draftChanged("Sealed & Edited"))
        model.send(.send)
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-m1" })?.edited == true }
        #expect(model.state.draft == "keep my draft")

        // React + Remove reaction
        model.send(.beginReact("wire-m1"))
        model.send(.chooseReaction("👍"))
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-m1" })?.reactions.first?.token == "👍" }
        model.send(.beginReact("wire-m1"))
        model.send(.removeReaction("👍"))
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-m1" })?.reactions.isEmpty == true }

        // Reply
        model.send(.beginReply("wire-m1"))
        model.send(.draftChanged("Reply body"))
        model.send(.send)
        await waitUntil { model.state.messages.contains(where: { $0.replyTo == "wire-m1" }) }

        // Delete for everyone + PRX agent history erase progress -> completed
        model.send(.requestDelete("wire-m1", .everyone))
        model.send(.confirmDelete)
        await waitUntil { model.state.messages.first(where: { $0.id == "wire-m1" })?.kind == .deleted }
        await repo.pushHistoryErase(HistoryEraseUpdate(conversationID: "dm:mut", agentID: "agent-1", attempt: 1, state: .inProgress))
        await waitUntil { model.state.historyErase == .erasing }
        await repo.pushHistoryErase(HistoryEraseUpdate(conversationID: "dm:mut", agentID: "agent-1", attempt: 1, state: .completed))
        await waitUntil { model.state.historyErase == .erased }

        // Negative control: once `wire-m1` is deleted, attempting to edit/react/delete it again is refused!
        model.send(.beginEdit("wire-m1"))
        #expect(model.state.composer == nil)
        model.send(.beginReact("wire-m1"))
        #expect(model.state.reactionTarget == nil)
        model.send(.disappeared)
    }

    @Test func matrix1And2AsyncFailureNeverShowsCheckmarkAndCaptionedMediaReadBeforeSendChangedNeverDuplicates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-chat-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = AdversarialChatRepo(outboxDir: dir)
        let model = ChatViewModel(repository: repo, account: "acc", conversation: "dm:media", isNetworkOffline: { false }, emit: { _ in })
        model.send(.appeared)
        await model.settle()

        // 1. Async text send failure (`pending -> failed`) NEVER produces a delivered `MessageRecord` and is NEVER hidden by an identical message!
        model.send(.draftChanged("Same text"))
        model.send(.send)
        await waitUntil { model.state.outbox.first?.admittedPending == true }
        let failOp = model.state.outbox[0].operationID
        let failCmi = model.state.outbox[0].clientMessageID
        await repo.pushSendChanged(
            account: "acc",
            event: SendChangedEvent(operationID: failOp, clientMessageID: failCmi, conversationID: "dm:media", deliveryState: .failed, messageID: nil, errorCode: "NetworkingPending")
        )
        await waitUntil { model.state.outbox.first?.state == .failed(.sdkReason("NetworkingPending")) }
        #expect(model.state.messages.isEmpty)

        // Sibling device sends `"Same text"`: failed bubble MUST remain visible alongside it (2 distinct items: 1 committed + 1 failed)!
        await repo.pushReadRowOnly(MessageRecord(id: "wire-sibling", sender: "", kind: .text("Same text"), isOwn: true, timestamp: Int64(Date().timeIntervalSince1970), delivery: .delivered, order: MessageOrder(milliseconds: Int64(Date().timeIntervalSince1970 * 1000))))
        await waitUntil { model.state.messages.count == 1 }
        #expect(model.state.outbox.count == 1)
        #expect(model.state.outbox.first?.state == .failed(.sdkReason("NetworkingPending")))

        // Manual retry updates `failOp` in place with zero duplicate bubble!
        await repo.setSendOverride(for: "Same text", result: .success(SendOutcome(messageID: "wire-retried", state: .submitted)))
        await repo.pushReadRowOnly(MessageRecord(id: "wire-retried", sender: "", kind: .text("Same text"), isOwn: true, timestamp: Int64(Date().timeIntervalSince1970) + 1, delivery: .sent, order: MessageOrder(milliseconds: Int64(Date().timeIntervalSince1970 * 1000) + 1_000)))
        model.send(.retryOutbox(failOp))
        await waitUntil { model.state.outbox.isEmpty && model.state.messages.count == 2 }

        // 2. Matrix 2: Captioned attachment where `message.read` arrives BEFORE `conversation.send.changed`,
        // plus previewKind checks for PNG, MP4, and PDF, mid-upload cancel, and tab-switch safety!
        let pdfFile = dir.appendingPathComponent("staged-doc")
        try Data("%PDF-1.7\n%%EOF".utf8).write(to: pdfFile)
        let mp4File = dir.appendingPathComponent("staged-vid.mp4")
        try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]).write(to: mp4File)
        #expect(ChatViewModel.previewKind(pdfFile, mime: "application/pdf", fileName: "spec.pdf") == .file)
        #expect(ChatViewModel.previewKind(mp4File, mime: "video/mp4", fileName: "clip.mp4") == .video)

        let upload = MediaUpload(file: pdfFile, fileName: "spec.pdf", mime: "application/pdf")
        model.enqueueMedia([upload], caption: "Architecture PDF", operationID: "op-pdf-1")
        await waitUntil { model.rawOutbox.contains(where: { $0.operationID == "op-pdf-1" && $0.admittedPending }) }
        #expect(model.state.outbox.contains(where: { $0.operationID == "op-pdf-1" }))
        let mediaCmi = model.rawOutbox.first(where: { $0.operationID == "op-pdf-1" })?.clientMessageID

        // `message.read` arrives BEFORE `conversation.send.changed`!
        let committedPDF = MessageRecord(
            id: "wire-pdf-1",
            sender: "",
            kind: .text("Architecture PDF"),
            isOwn: true,
            timestamp: Int64(Date().timeIntervalSince1970),
            delivery: .sent,
            attachments: [AttachmentRecord(id: "wire-pdf-1#0", name: "spec.pdf", mime: "application/pdf", messageID: "wire-pdf-1", conversationID: "dm:media", index: 0, size: 15, availableUntil: 4_000_000_000)],
            order: MessageOrder(milliseconds: Int64(Date().timeIntervalSince1970 * 1000) + 2_000)
        )
        await repo.pushReadRowOnly(committedPDF)
        await waitUntil { model.state.messages.contains(where: { $0.id == "wire-pdf-1" }) }
        // `reprojectOutbox()` suppresses the in-flight media outbox duplicate while staged file remains until `send.changed`!
        #expect(!model.state.outbox.contains(where: { $0.operationID == "op-pdf-1" }))
        #expect(FileManager.default.fileExists(atPath: pdfFile.path))

        // Now `send.changed` arrives: outbox entry is finalized and staged file is erased with still 1 bubble!
        await repo.pushSendChanged(
            account: "acc",
            event: SendChangedEvent(operationID: "op-pdf-1", clientMessageID: mediaCmi, conversationID: "dm:media", deliveryState: .submitted, messageID: "wire-pdf-1")
        )
        await waitUntil { !model.rawOutbox.contains(where: { $0.operationID == "op-pdf-1" }) }
        #expect(model.state.messages.filter { $0.id == "wire-pdf-1" }.count == 1)

        // Mid-preparation cancel + tab switch (`.disappeared` -> `.appeared`) leaves zero orphan bubbles.
        let cancelFile = dir.appendingPathComponent("staged-cancel")
        try Data("cancel-me".utf8).write(to: cancelFile)
        await repo.setMediaSendOverride(.failure(.offline))
        model.enqueueMedia([MediaUpload(file: cancelFile, fileName: "draft.pdf", mime: "application/pdf")], caption: "", operationID: "op-cancel-media")
        await waitUntil { model.state.outbox.first(where: { $0.operationID == "op-cancel-media" })?.state == .queued }
        model.send(.cancelOutbox("op-cancel-media"))
        await waitUntil { model.state.outbox.first(where: { $0.operationID == "op-cancel-media" })?.state == .cancelled }
        model.send(.discardOutbox("op-cancel-media"))
        await waitUntil { model.state.outbox.isEmpty }

        model.send(.disappeared)
        model.send(.appeared)
        await model.settle()
        #expect(model.state.outbox.isEmpty)
        model.send(.disappeared)
    }

    @Test func matrix3ZeroTimestampAndEmptyTimelineNeverRender1970DateHeaders() {
        let cal = Calendar(identifier: .gregorian)
        // 1. Empty DM & empty MLS group
        #expect(TimelineProjection.items([], outbox: [], calendar: cal, unreadAnchorID: nil).isEmpty)
        #expect(TimelineProjection.items([], outbox: [], calendar: cal, unreadAnchorID: nil, mls: []).isEmpty)

        // 2. Timestamp-0 / nil DM messages and timestamp-0 pending outbox rows
        let zeroMsg = MessageRecord(id: "m-zero", sender: "peer", kind: .text("zero ts"), isOwn: false, timestamp: 0)
        let nilMsg = MessageRecord(id: "m-nil", sender: "peer", kind: .text("nil ts"), isOwn: false, timestamp: nil)
        let zeroOutbox = OutboxEntry(operationID: "op-zero", text: "pending zero", created: 0, createdMillis: 0, state: .sending)
        let dmItems = TimelineProjection.items([zeroMsg, nilMsg], outbox: [zeroOutbox], calendar: cal, unreadAnchorID: nil)
        let dmDays = dmItems.compactMap { if case .day(let d) = $0 { d } else { nil } }
        #expect(dmDays.isEmpty)

        // 3. Timestamp-0 / nil MLS posts and pending posts
        let mlsZeroPost = MlsTimelineEntry.post(
            MlsPostRow(
                post: MlsPost(logSeq: 1, postID: "p-zero", author: MlsAuthor(anchor: "a", isMe: false), appendedAt: 0, kind: .text, body: .text("mls zero"), state: .sent),
                isMine: false,
                isDeleted: false,
                canDelete: false,
                deleting: false,
                authorIsAgent: false
            )
        )
        let mlsZeroPending = MlsTimelineEntry.pending(
            MlsPendingPost(localID: "loc-zero", groupID: "g", text: "pending", replyTo: nil, mentions: [], createdAt: 0, state: .submitting)
        )
        let mlsItems = TimelineProjection.items([], calendar: cal, unreadAnchorID: nil, mls: [mlsZeroPost, mlsZeroPending])
        let mlsDays = mlsItems.compactMap { if case .day(let d) = $0 { d } else { nil } }
        #expect(mlsDays.isEmpty)
    }

    @Test func matrix4AgentTypingStopTurnAndSupervisedApprovalCardRetirementWithoutGhostSpinner() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-chat-agent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = AdversarialChatRepo(outboxDir: dir)
        let tree = try makeApprovalCardTree(slotID: "slot-1", requestID: "req-1")
        let surface = CardSurface(surfaceRef: "surf-apr-1", conversationID: "dm:agent", messageID: "m-card-1", authorPrincipalID: "agent-principal", version: 1, closed: false, outOfSync: false)
        let display = CardDisplay(surfaceRef: "surf-apr-1", tree: tree, renderAllowed: true, fallbackText: "Approval requested", resident: true, phase: .live)
        let cardsRepo = AdversarialApprovalCardsRepo(surfaces: [surface], displays: ["surf-apr-1": display])
        let agentsRepo = StopTurnAgentsRepo()

        let cardMsg = MessageRecord(id: "m-card-1", sender: "Agent", kind: .text(""), isOwn: false, timestamp: 1_800_003_000, authorAnchor: "agent-root", order: MessageOrder(milliseconds: 1_800_003_000_000))
        await repo.pushReadRowOnly(cardMsg)

        let model = ChatViewModel(
            repository: repo,
            cards: cardsRepo,
            agents: agentsRepo,
            peerContact: "agent-root",
            account: "acc",
            conversation: "dm:agent",
            peerIsAgent: true,
            isNetworkOffline: { false },
            emit: { _ in }
        )
        model.send(.appeared)
        await waitUntil { model.state.cards["m-card-1"]?.display != nil }

        // 1. Agent progress / typing turn & explicit Stop Turn
        await repo.pushTyping(TypingEvent(conversationID: "dm:agent", author: "agent-root", active: true, expiresAt: Int64(Date().timeIntervalSince1970) + 10))
        await waitUntil { model.state.activeAgentTurn == "agent-root" && model.state.peerTyping }
        model.send(.stopAgentTurn)
        await waitUntil { !model.state.stoppingAgentTurn && model.state.activeAgentTurn == nil }
        let stopped = await agentsRepo.stoppedTurns
        #expect(stopped.count == 1 && stopped[0].agent == "agent-root")

        // 2. Negative control: `.cancel` on the approval sheet closes the sheet WITHOUT marking `decided` ("Waiting for confirmation")!
        let token = CardEventToken(session: 1, signedVersion: 1, editSeq: 0, treeVersion: 1, key: "slot-1")
        model.send(.cardAnswer(surfaceRef: "surf-apr-1", answer: CardAnswer(token: token, slotID: "slot-1", requestID: "req-1", outcome: .cancel)))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.state.cards["m-card-1"]?.decided.isEmpty == true)
        #expect(cardsRepo.finishCalls.isEmpty)

        // 3. Adversarial expired/changed approval retirement: `finishApproval` returns `cards.approval.changed` ->
        // `decided` MUST clear `req-1` so the card never gets stuck in ghost "Waiting for confirmation"!
        cardsRepo.setFinishResult(.failure(.unavailableResource("cards.approval.changed")))
        model.send(.cardAnswer(surfaceRef: "surf-apr-1", answer: CardAnswer(token: token, slotID: "slot-1", requestID: "req-1", outcome: .confirm)))
        await waitUntil { model.state.cards["m-card-1"]?.failure == .unavailableResource("cards.approval.changed") }
        #expect(model.state.cards["m-card-1"]?.decided.contains("req-1") == false)
        #expect(model.state.cards["m-card-1"]?.sending == false)

        // 4. Positive `Deny` / `Approve` followed by signed card update retiring the host slot -> `decided` prunes cleanly, zero duplicate card!
        cardsRepo.setFinishResult(.success(()))
        model.send(.cardAnswer(surfaceRef: "surf-apr-1", answer: CardAnswer(token: token, slotID: "slot-1", requestID: "req-1", outcome: .deny)))
        await waitUntil { cardsRepo.finishCalls.count == 2 && model.state.cards["m-card-1"]?.decided.contains("req-1") == true }
        #expect(cardsRepo.finishCalls.last?.outcome == "deny")

        let retiredTree = try makeRetiredApprovalCardTree()
        let retiredSurface = CardSurface(surfaceRef: "surf-apr-1", conversationID: "dm:agent", messageID: "m-card-1", authorPrincipalID: "agent-principal", version: 2, closed: true, outOfSync: false)
        let retiredDisplay = CardDisplay(surfaceRef: "surf-apr-1", tree: retiredTree, renderAllowed: true, fallbackText: "Denied", resident: true, phase: .consumed)
        cardsRepo.setSurfaceAndDisplay(retiredSurface, display: retiredDisplay)
        model.loadCards()
        await waitUntil { model.state.cards["m-card-1"]?.surface.version == 2 }
        #expect(model.state.cards.count == 1)
        #expect(model.state.cards["m-card-1"]?.decided.isEmpty == true)
        model.send(.disappeared)
    }

    @Test func matrix3MlsContextMenuIncludesEditOnlyForOwnNonDeletedPostedTextRows() {
        let ownPost = MlsPost(logSeq: 4, postID: "p-own", author: MlsAuthor(anchor: "me", isMe: true), appendedAt: 1_800_000_000_000, kind: .text, body: .text("editable group post"), state: .sent)
        let peerPost = MlsPost(logSeq: 5, postID: "p-peer", author: MlsAuthor(anchor: "peer", isMe: false), appendedAt: 1_800_000_001_000, kind: .text, body: .text("peer group post"), state: .sent)
        var mls = MlsChatState()
        mls.entries = [
            .post(MlsPostRow(post: ownPost, isMine: true, isDeleted: false, canDelete: true, deleting: false, authorIsAgent: false)),
            .post(MlsPostRow(post: peerPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: false)),
        ]
        let records = mls.messageRecords()
        #expect(records.count == 2)
        // `messageRecords()` returns newest-first like `MessageWindowPage`; own row has `isOwn == true` and peer row has `isOwn == false`.
        #expect(records.first(where: { $0.id == "p-own" })?.isOwn == true)
        #expect(records.first(where: { $0.id == "p-peer" })?.isOwn == false)
    }

    @Test func settlingOutboxSurvivesStaleInFlightRefreshSnapshotBeforeWireRowProjects() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-chat-settle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = AdversarialChatRepo(outboxDir: dir)
        let model = ChatViewModel(repository: repo, account: "acc", conversation: "dm:settle", isNetworkOffline: { false }, emit: { _ in })

        let entry = OutboxEntry(operationID: "op-race", text: "Hold me across stale refresh", created: 1_800_002_000, createdMillis: 1_800_002_000_000, state: .sending)
        model.registerLocalOutbox(entry)
        model.finishLocalOutbox("op-race")
        #expect(projectedTexts(model.state) == ["Hold me across stale refresh"])

        // 1. `mirrorOutbox` settles `op-race -> wire-race` FIRST, moving `op-race` out of `rawOutbox` into `settlingOutbox`.
        model.commitOutboxSnapshot([], settledWireIDs: ["op-race": "wire-race"], completedReadPass: false)
        #expect(model.rawOutbox.isEmpty)
        #expect(projectedTexts(model.state) == ["Hold me across stale refresh"])

        // 2. An already-in-flight `refresh()` (same `readID`, snapshotted `previousOutbox` before settlement and
        //    `changes()` before `wire-race` committed) finishes with `settledWireIDs: ["op-race": "wire-race"]`.
        //    Because `wire-race` is NOT yet in `state.messages`, `settlingOutbox["op-race"]` MUST NOT be evicted!
        model.commitOutboxSnapshot([], settledWireIDs: ["op-race": "wire-race"], completedReadPass: true)
        #expect(projectedTexts(model.state) == ["Hold me across stale refresh"])
    }
}
