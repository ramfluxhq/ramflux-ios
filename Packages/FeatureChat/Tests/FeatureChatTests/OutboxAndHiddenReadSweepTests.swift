// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureChat

private actor BurstAndHiddenReadChatFake: ChatRepository {
    enum SendBehavior: Sendable {
        case syncRefused(AppFailure)
        case asyncPending
        case syncSubmitted(prefix: String)
    }

    private var entriesByConv: [String: [OutboxEntry]] = [:]
    private var admittedByOp: [String: String] = [:]
    private var behavior: SendBehavior = .asyncPending
    private var page: MessageWindowPage = MessageWindowPage(records: [], snapshotSequence: 1)
    private var changeBatches: [MessageChangeBatch] = []
    private var progressFeeds: [AsyncStream<MediaSendProgress>.Continuation] = []
    private var observationFeeds: [AsyncStream<RepositoryUpdate>.Continuation] = []
    private(set) var sendCalls: [(operationID: String, text: String)] = []
    private(set) var markedReadIDs: [String] = []

    func setBehavior(_ next: SendBehavior) { behavior = next }
    func setPage(_ next: MessageWindowPage) { page = next }
    func pushChangeBatch(_ batch: MessageChangeBatch) {
        changeBatches.append(batch)
        for feed in observationFeeds { feed.yield(.invalidated) }
    }

    nonisolated func unavailable(_ capability: ChatCapability) -> AppFailure { .unsupported }

    func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage> {
        .success(page)
    }

    func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch> {
        guard !changeBatches.isEmpty else {
            return .success(MessageChangeBatch(changes: [], nextAfter: after, more: false))
        }
        return .success(changeBatches.removeFirst())
    }

    func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        sendCalls.append((operationID, text))
        switch behavior {
        case .syncRefused(let failure):
            return .failure(failure)
        case .asyncPending:
            return .success(SendOutcome(messageID: nil, state: .pending, clientMessageID: "cmi-" + operationID, reason: "submitting"))
        case .syncSubmitted(let prefix):
            let wireID = prefix + "-" + String(sendCalls.count)
            let record = MessageRecord(id: wireID, sender: "me", kind: .text(text), isOwn: true, timestamp: 1_800_000_500, order: MessageOrder(milliseconds: Int64(1_800_000_500_000 + sendCalls.count)))
            page = MessageWindowPage(records: [record] + page.records, snapshotSequence: (page.snapshotSequence ?? 1) + 1)
            changeBatches.append(MessageChangeBatch(changes: [.row(record)], nextAfter: page.snapshotSequence ?? 2, more: false))
            return .success(SendOutcome(messageID: wireID, state: .submitted))
        }
    }

    func outbox(account: String, conversation: String) async -> [OutboxEntry] {
        entriesByConv[conversation] ?? []
    }

    func admittedMessage(account: String, operationID: String) async -> String? {
        admittedByOp[operationID]
    }

    func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        var list = entriesByConv[conversation] ?? []
        let createdMs = max(Int64(1_800_000_100_000 + sendCalls.count), (list.compactMap(\.createdMillis).max() ?? 0) + 1)
        list.append(OutboxEntry(operationID: operationID, text: text, created: createdMs / 1_000, createdMillis: createdMs, state: .queued))
        entriesByConv[conversation] = list
        return .success(await flushOutbox(account: account, conversation: conversation))
    }

    func flushOutbox(account: String, conversation: String) async -> [SendOutcome] {
        var outcomes: [SendOutcome] = []
        while let idx = entriesByConv[conversation]?.firstIndex(where: { $0.state == .queued }) {
            entriesByConv[conversation]?[idx].state = .sending
            let entry = entriesByConv[conversation]![idx]
            let result = await send(account: account, conversation: conversation, text: entry.text, operationID: entry.operationID)
            guard let curIdx = entriesByConv[conversation]?.firstIndex(where: { $0.operationID == entry.operationID }) else { continue }
            switch result {
            case .success(let outcome) where outcome.state == .submitted:
                entriesByConv[conversation]?.remove(at: curIdx)
                if let mid = outcome.messageID { admittedByOp[entry.operationID] = mid }
                outcomes.append(outcome)
            case .success(let outcome) where outcome.state == .pending:
                entriesByConv[conversation]?[curIdx].state = .sending
                entriesByConv[conversation]?[curIdx].admittedPending = true
                entriesByConv[conversation]?[curIdx].clientMessageID = outcome.clientMessageID
            case .success(let outcome):
                entriesByConv[conversation]?[curIdx].state = .failed(SendChangedEvent.failure(for: outcome.errorCode))
            case .failure(let err):
                entriesByConv[conversation]?[curIdx].state = .failed(err)
            }
        }
        return outcomes
    }

    func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome] {
        if let idx = entriesByConv[conversation]?.firstIndex(where: { $0.operationID == operationID }) {
            entriesByConv[conversation]?[idx].state = .queued
            entriesByConv[conversation]?[idx].admittedPending = false
        }
        return await flushOutbox(account: account, conversation: conversation)
    }

    func sendProgress(account: String, conversation: String) -> AsyncStream<MediaSendProgress> {
        let pair = AsyncStream<MediaSendProgress>.makeStream(bufferingPolicy: .bufferingNewest(32))
        progressFeeds.append(pair.continuation)
        return pair.stream
    }

    func observe(account: String) -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observationFeeds.append(pair.continuation)
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }

    func emitSendFailed(account: String, conversation: String, operationID: String, errorCode: String) async {
        if let idx = entriesByConv[conversation]?.firstIndex(where: { $0.operationID == operationID }) {
            entriesByConv[conversation]?[idx].state = .failed(SendChangedEvent.failure(for: errorCode))
            entriesByConv[conversation]?[idx].admittedPending = false
            for feed in progressFeeds {
                feed.yield(MediaSendProgress(endOf: operationID, admitted: nil))
            }
        }
    }

    func markRead(account: String, conversation: String, message: String) async -> RepositoryResult<Void> {
        markedReadIDs.append(message)
        return .success(())
    }

    func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct OutboxAndHiddenReadSweepTests {
    @Test func rapidFiveBurstContactRequestPendingTransitionsAllFiveBubblesToFailedAndManualRetryProducesNoDuplicates() async {
        // 1. Synchronous `contact_request_pending` refusal across rapid 5-burst
        let syncFake = BurstAndHiddenReadChatFake()
        await syncFake.setBehavior(.syncRefused(.typedRefusal("contact_request_pending")))
        let syncModel = ChatViewModel(repository: syncFake, account: "acc", conversation: "dm:pending", isNetworkOffline: { false }, emit: { _ in })
        syncModel.send(.appeared); await syncModel.settle()

        for idx in 1...5 {
            syncModel.send(.draftChanged("\(idx)-OF-5"))
            syncModel.send(.send)
        }
        await syncModel.settle()
        #expect(syncModel.state.outbox.map(\.text) == ["1-OF-5", "2-OF-5", "3-OF-5", "4-OF-5", "5-OF-5"])
        #expect(syncModel.state.outbox.allSatisfy { $0.state == .failed(.typedRefusal("contact_request_pending")) })
        syncModel.send(.disappeared)

        // 2. Asynchronous out-of-order `conversation.send.changed(failed)` across rapid 5-burst
        let asyncFake = BurstAndHiddenReadChatFake()
        await asyncFake.setBehavior(.asyncPending)
        var events: [ChatEvent] = []
        let asyncModel = ChatViewModel(repository: asyncFake, account: "acc", conversation: "dm:pending", isNetworkOffline: { false }, emit: { events.append($0) })
        asyncModel.send(.appeared); await asyncModel.settle()

        for idx in 1...5 {
            asyncModel.send(.draftChanged("\(idx)-OF-5"))
            asyncModel.send(.send)
        }
        await asyncModel.settle()
        #expect(asyncModel.state.outbox.count == 5)
        let opIDs = asyncModel.state.outbox.map(\.operationID)

        // Deliver async `ContactRequestPending` failures in scrambled order (2, 3, 5, 1, 4): ZERO tail bubbles may stay in `.queued` or `.sending`!
        for idx in [1, 2, 4, 0, 3] {
            await asyncFake.emitSendFailed(account: "acc", conversation: "dm:pending", operationID: opIDs[idx], errorCode: "ContactRequestPending")
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            await asyncModel.settle()
            if asyncModel.state.outbox.count == 5,
               asyncModel.state.outbox.allSatisfy({ $0.state == .failed(.typedRefusal("contact_request_pending")) }) {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(asyncModel.state.outbox.map(\.text) == ["1-OF-5", "2-OF-5", "3-OF-5", "4-OF-5", "5-OF-5"])
        #expect(asyncModel.state.outbox.allSatisfy { $0.state == .failed(.typedRefusal("contact_request_pending")) })

        // Manual retry after acceptance transitions cleanly to committed `messages` with zero duplicate outbox/message rows.
        await asyncFake.setBehavior(.syncSubmitted(prefix: "wire"))
        asyncModel.send(.retryOutbox(opIDs[0]))
        await asyncModel.settle()
        #expect(asyncModel.state.messages.map(\.id) == ["wire-6"])
        #expect(asyncModel.state.outbox.map(\.text) == ["2-OF-5", "3-OF-5", "4-OF-5", "5-OF-5"])
        #expect(events.contains(.messageSubmitted("wire-6")))
        asyncModel.send(.disappeared)
    }

    @Test func trailingHiddenPeerTaskAndSurfaceRowsAdvanceReadReceiptWithoutMarkingUnseenScrolledMessages() async {
        // Case A: Agent DM whose only peer rows are `kind == "task"` / `"surface"` (zero visible peer messages)
        // marks the trailing hidden peer row read immediately on open and on live change arrival!
        let fakeA = BurstAndHiddenReadChatFake()
        await fakeA.setPage(
            MessageWindowPage(
                records: [
                    MessageRecord(id: "own-1", sender: "me", kind: .text("Run check"), isOwn: true, timestamp: 100, order: MessageOrder(milliseconds: 100_000)),
                ],
                snapshotSequence: 10,
                hiddenPeerReadMark: PeerReadMark(id: "task-row-11", order: MessageOrder(milliseconds: 110_000))
            )
        )
        let modelA = ChatViewModel(repository: fakeA, account: "acc", conversation: "dm:agent", isNetworkOffline: { false }, emit: { _ in })
        modelA.send(.appeared); await modelA.settle()
        #expect(await fakeA.markedReadIDs == ["task-row-11"])

        // Live `surface` row arrives at `120_000`: immediately marked read while chat is open.
        await fakeA.pushChangeBatch(
            MessageChangeBatch(
                changes: [.hidden("surface-row-12")],
                nextAfter: 11,
                more: false,
                hiddenPeerReadMark: PeerReadMark(id: "surface-row-12", order: MessageOrder(milliseconds: 120_000))
            )
        )
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            await modelA.settle()
            if (await fakeA.markedReadIDs).contains("surface-row-12") { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await fakeA.markedReadIDs == ["task-row-11", "surface-row-12"])
        modelA.send(.disappeared)

        // Case B: Visible incoming messages `m-old` (`50_000`) and `m-newest` (`100_000`) followed by trailing peer `task` row `task-tail` (`150_000`).
        // Negative control: displaying `m-old` while scrolled up marks ONLY `m-old` (NOT `m-newest` or `task-tail`).
        // Positive control: displaying `m-newest` upgrades the read receipt through `task-tail`!
        let fakeB = BurstAndHiddenReadChatFake()
        await fakeB.setPage(
            MessageWindowPage(
                records: [
                    MessageRecord(id: "m-newest", sender: "agent", kind: .text("Newest visible"), isOwn: false, timestamp: 100, order: MessageOrder(milliseconds: 100_000)),
                    MessageRecord(id: "m-old", sender: "agent", kind: .text("Older visible"), isOwn: false, timestamp: 50, order: MessageOrder(milliseconds: 50_000)),
                ],
                snapshotSequence: 20,
                hiddenPeerReadMark: PeerReadMark(id: "task-tail", order: MessageOrder(milliseconds: 150_000))
            )
        )
        let modelB = ChatViewModel(repository: fakeB, account: "acc", conversation: "dm:agent-2", isNetworkOffline: { false }, emit: { _ in })
        modelB.send(.appeared); await modelB.settle()
        // Not automatically marked before `m-newest` is displayed!
        #expect(await fakeB.markedReadIDs.isEmpty)

        modelB.send(.displayed("m-old"))
        await modelB.settle()
        #expect(await fakeB.markedReadIDs == ["m-old"])

        modelB.send(.displayed("m-newest"))
        await modelB.settle()
        #expect(await fakeB.markedReadIDs == ["m-old", "task-tail"])
        modelB.send(.disappeared)

        // Case C: Reopening a DM where Core's `read_through_message_id` (`readThroughMark`) only covers `m-old` (negative control)
        // vs already covers `m-newest` (positive control, clearing trailing `task`/`surface` rows immediately on open).
        let fakeC = BurstAndHiddenReadChatFake()
        await fakeC.setPage(
            MessageWindowPage(
                records: [
                    MessageRecord(id: "m-newest", sender: "agent", kind: .text("Unread visible"), isOwn: false, timestamp: 100, order: MessageOrder(milliseconds: 100_000)),
                    MessageRecord(id: "m-old", sender: "agent", kind: .text("Already read"), isOwn: false, timestamp: 50, order: MessageOrder(milliseconds: 50_000)),
                ],
                snapshotSequence: 30,
                hiddenPeerReadMark: PeerReadMark(id: "task-tail-c1", order: MessageOrder(milliseconds: 150_000)),
                readThroughMark: PeerReadMark(id: "m-old", order: MessageOrder(milliseconds: 50_000))
            )
        )
        let modelC1 = ChatViewModel(repository: fakeC, account: "acc", conversation: "dm:agent-3", isNetworkOffline: { false }, emit: { _ in })
        modelC1.send(.appeared); await modelC1.settle()
        #expect(await fakeC.markedReadIDs.isEmpty)
        modelC1.send(.disappeared)

        await fakeC.setPage(
            MessageWindowPage(
                records: [
                    MessageRecord(id: "u-own", sender: "me", kind: .text("Follow-up"), isOwn: true, timestamp: 160, order: MessageOrder(milliseconds: 160_000)),
                    MessageRecord(id: "m-newest", sender: "agent", kind: .text("Already read"), isOwn: false, timestamp: 100, order: MessageOrder(milliseconds: 100_000)),
                ],
                snapshotSequence: 31,
                hiddenPeerReadMark: PeerReadMark(id: "task-tail-c2", order: MessageOrder(milliseconds: 150_000)),
                readThroughMark: PeerReadMark(id: "m-newest", order: MessageOrder(milliseconds: 100_000))
            )
        )
        let modelC2 = ChatViewModel(repository: fakeC, account: "acc", conversation: "dm:agent-3", isNetworkOffline: { false }, emit: { _ in })
        modelC2.send(.appeared); await modelC2.settle()
        #expect(await fakeC.markedReadIDs == ["task-tail-c2"])
        modelC2.send(.disappeared)
    }

    @Test func mlsChatMappingDoesNotMarkRevisionOneUneditedPostAsEdited() {
        let author = MlsAuthor(anchor: "anchor-me", display: "Me", aiFlag: false, isMe: true)
        let unedited = MlsPost(logSeq: 1, postID: "p-1", author: author, appendedAt: 1_800_000_000_000, kind: .text, body: .text("Initial"), state: .sent, revision: 1, editedAt: nil)
        let uneditedRecord = MlsChatMapping.record(MlsPostRow(post: unedited, isMine: true, isDeleted: false), locale: Locale(identifier: "en"), previews: [:])
        #expect(uneditedRecord.edited == false)
        #expect(uneditedRecord.revision == 1)

        let editedByRevision = MlsPost(logSeq: 1, postID: "p-1", author: author, appendedAt: 1_800_000_000_000, kind: .text, body: .text("Updated"), state: .sent, revision: 2, editedAt: nil)
        let editedRevRecord = MlsChatMapping.record(MlsPostRow(post: editedByRevision, isMine: true, isDeleted: false), locale: Locale(identifier: "en"), previews: [:])
        #expect(editedRevRecord.edited == true)

        let editedByTimestamp = MlsPost(logSeq: 1, postID: "p-1", author: author, appendedAt: 1_800_000_000_000, kind: .text, body: .text("Updated"), state: .sent, revision: 1, editedAt: 1_800_000_001_000)
        let editedTsRecord = MlsChatMapping.record(MlsPostRow(post: editedByTimestamp, isMine: true, isDeleted: false), locale: Locale(identifier: "en"), previews: [:])
        #expect(editedTsRecord.edited == true)
    }
}
