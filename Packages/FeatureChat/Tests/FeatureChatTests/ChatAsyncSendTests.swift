// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import AppData
@testable import FeatureChat

/// ChatRepository test double using the real `ChatOutbox` to drive asynchronous `conversation.send`
/// flows (`pending` -> parked `pending` -> `submitted` / `failed`) through `ChatViewModel`.
private actor AsyncSendChatFake: ChatRepository {
    let queue = ChatOutbox()
    private(set) var sendAttempts: [(operationID: String, text: String)] = []
    var mode: Mode = .asyncPending(clientMessageID: "VT3bvEhz", reason: "submitting")
    var history: [MessageRecord] = [record("m0", ms: 1_000)]
    var pendingChanges: [MessageChangeBatch.Change] = []
    var journal: UInt64 = 10
    private var progressFeeds: [AsyncStream<MediaSendProgress>.Continuation] = []
    private var observationFeeds: [AsyncStream<RepositoryUpdate>.Continuation] = []

    enum Mode: Sendable {
        case syncSubmitted(messageID: String)
        case asyncPending(clientMessageID: String, reason: String)
    }

    init() {}
    func setMode(_ mode: Mode) { self.mode = mode }
    func setRetryDelays(_ delays: [Duration]) async { await queue.setRetryDelays(delays) }

    nonisolated func unavailable(_ capability: ChatCapability) -> AppFailure { .unsupported }

    func messages(account: String, conversation: String, before: MessageCursor?) -> RepositoryResult<MessageWindowPage> {
        .success(MessageWindowPage(records: history, nextBefore: nil, snapshotSequence: journal))
    }

    func changes(account: String, conversation: String, after: UInt64) -> RepositoryResult<MessageChangeBatch> {
        let batch = MessageChangeBatch(changes: pendingChanges, nextAfter: after + UInt64(pendingChanges.count), more: false)
        pendingChanges = []
        return .success(batch)
    }

    func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        sendAttempts.append((operationID, text))
        switch mode {
        case .syncSubmitted(let messageID):
            return .success(SendOutcome(messageID: messageID, state: .submitted))
        case .asyncPending(let clientMessageID, let reason):
            return .success(SendOutcome(messageID: nil, state: .pending, clientMessageID: clientMessageID, reason: reason))
        }
    }

    func outbox(account: String, conversation: String) async -> [OutboxEntry] {
        await queue.entries(account, conversation)
    }

    func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        await queue.enqueue(account, conversation, entry: OutboxEntry(operationID: operationID, text: text, created: 1_796_825_090, state: .queued))
        return .success(await flushOutbox(account: account, conversation: conversation))
    }

    func flushOutbox(account: String, conversation: String) async -> [SendOutcome] {
        await queue.flush(account, conversation) { entry in
            await self.send(account: account, conversation: conversation, text: entry.text, operationID: entry.operationID)
        }
    }

    func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome] {
        await queue.requeue(account, conversation, operationID: operationID)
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

    func emitSendChanged(account: String, event: SendChangedEvent, committedRow: MessageRecord? = nil) async {
        if let committedRow {
            history.insert(committedRow, at: 0)
            pendingChanges.append(.row(committedRow))
        }
        switch await queue.applySendChanged(account, event: event) {
        case .none:
            break
        case .settled(let operationID, let outcome):
            for feed in progressFeeds { feed.yield(MediaSendProgress(endOf: operationID, admitted: outcome)) }
            for obs in observationFeeds { obs.yield(.invalidated) }
        case .failed(let operationID):
            for feed in progressFeeds { feed.yield(MediaSendProgress(endOf: operationID, admitted: nil)) }
        case .triggerDeletes:
            break
        }
    }

    func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func reply(account: String, conversation: String, message: String, text: String, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) -> RepositoryResult<Void> { .success(()) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct ChatAsyncSendTests {
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func pendingParkedAndSubmittedPromoteBubbleWithoutFlickerOrDuplicate() async {
        let fake = AsyncSendChatFake()
        await fake.setRetryDelays([.milliseconds(10), .milliseconds(20)])
        var events: [ChatEvent] = []
        let model = ChatViewModel(repository: fake, account: "acc", conversation: "dm:OXhDd7a", isNetworkOffline: { false }, emit: { events.append($0) })
        model.send(.appeared); await model.settle()

        model.send(.draftChanged("Hello async"))
        model.send(.send)
        await model.settle()

        // Pending keeps outgoing bubble cleanly in `.sending` without emitting `.messageSubmitted` or offline banner.
        #expect(model.state.outbox.count == 1)
        #expect(model.state.outbox.first?.state == .sending)
        #expect(model.state.outbox.first?.admittedPending == true)
        #expect(!model.state.offline)
        #expect(events.isEmpty)
        let opID = model.state.outbox.first?.operationID ?? ""
        #expect(!opID.isEmpty)

        // Intermediate parked `awaiting_device_add` keeps bubble cleanly in `.sending` with no retry loop.
        await fake.emitSendChanged(
            account: "acc",
            event: SendChangedEvent(
                operationID: opID,
                clientMessageID: "VT3bvEhz",
                conversationID: "dm:OXhDd7a",
                deliveryState: .pending,
                messageID: nil,
                reason: "awaiting_device_add"
            )
        )
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.state.outbox.count == 1)
        #expect(model.state.outbox.first?.state == .sending)
        #expect(await fake.sendAttempts.count == 1)

        // Terminal `submitted` binds `message_id`, clears outbox, emits `.messageSubmitted` once, and shows one timeline bubble.
        let committed = record("n7TX9YtG", own: true, text: "Hello async", ms: 1_796_825_096_000)
        await fake.emitSendChanged(
            account: "acc",
            event: SendChangedEvent(
                operationID: opID,
                clientMessageID: "VT3bvEhz",
                conversationID: "dm:OXhDd7a",
                deliveryState: .submitted,
                messageID: "n7TX9YtG"
            ),
            committedRow: committed
        )
        await waitUntil { model.state.outbox.isEmpty && model.state.messages.contains(where: { $0.id == "n7TX9YtG" }) }
        await model.settle()

        #expect(model.state.outbox.isEmpty)
        #expect(model.state.messages.filter { $0.id == "n7TX9YtG" }.count == 1)
        #expect(events.filter { $0 == .messageSubmitted("n7TX9YtG") }.count == 1)
        #expect(await fake.sendAttempts.count == 1)
        model.send(.disappeared)
    }

    @Test func asyncFailedTransitionsBubbleToFailedAndTapToRetryReusesOperationID() async {
        let fake = AsyncSendChatFake()
        await fake.setRetryDelays([.milliseconds(10), .milliseconds(20)])
        var events: [ChatEvent] = []
        let model = ChatViewModel(repository: fake, account: "acc", conversation: "dm:OXhDd7a", isNetworkOffline: { false }, emit: { events.append($0) })
        model.send(.appeared); await model.settle()

        model.send(.draftChanged("Async fail then retry"))
        model.send(.send)
        await model.settle()
        let opID = model.state.outbox.first?.operationID ?? ""
        #expect(model.state.outbox.first?.state == .sending)

        // Async `NetworkingPending` failure transitions cleanly to `.failed` without retry storm.
        await fake.emitSendChanged(
            account: "acc",
            event: SendChangedEvent(
                operationID: opID,
                clientMessageID: "VT3bvEhz",
                conversationID: "dm:OXhDd7a",
                deliveryState: .failed,
                messageID: nil,
                errorCode: "NetworkingPending"
            )
        )
        await waitUntil { model.state.outbox.first?.state == .failed(.sdkReason("NetworkingPending")) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await fake.sendAttempts.count == 1)
        #expect(model.state.outbox.first?.state == .failed(.sdkReason("NetworkingPending")))
        #expect(events.isEmpty)

        // User taps red `!` / `Tap to retry`: reuses original operation id and delivers.
        await fake.setMode(.syncSubmitted(messageID: "n7TX9YtG"))
        model.send(.retryOutbox(opID))
        await model.settle()
        #expect(model.state.outbox.isEmpty)
        #expect(events == [.messageSubmitted("n7TX9YtG")])
        let attempts = await fake.sendAttempts
        #expect(attempts.count == 2)
        #expect(attempts[0].operationID == opID)
        #expect(attempts[1].operationID == opID)
        model.send(.disappeared)
    }

    @Test func syncSubmittedContinuesWorkingWithoutRegression() async {
        let fake = AsyncSendChatFake()
        await fake.setMode(.syncSubmitted(messageID: "m-sync"))
        var events: [ChatEvent] = []
        let model = ChatViewModel(repository: fake, account: "acc", conversation: "dm:OXhDd7a", isNetworkOffline: { false }, emit: { events.append($0) })
        model.send(.appeared); await model.settle()

        model.send(.draftChanged("Sync message"))
        model.send(.send)
        await model.settle()
        #expect(model.state.outbox.isEmpty)
        #expect(events == [.messageSubmitted("m-sync")])
        model.send(.disappeared)
    }
}
