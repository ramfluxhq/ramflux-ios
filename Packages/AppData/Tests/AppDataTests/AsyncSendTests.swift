// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private final class AsyncSendEventQueue: EventQueue {
    let initialSnapshot: JSONValue = .object([:])
    private let pending = Mutex<[[JSONValue]]>([])
    private let closed = Mutex(false)
    private let signal = DispatchSemaphore(value: 0)
    func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
    func poll() throws -> [JSONValue] {
        while true {
            if closed.withLock({ $0 }) { throw BridgeError.closed }
            if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
            _ = signal.wait(timeout: .now() + 0.02)
        }
    }
    func cancel() { closed.withLock { $0 = true }; signal.signal() }
    func finish() throws {}
}

@Suite(.timeLimit(.minutes(1))) struct AsyncSendTests {
    private static func decodeJSON(_ raw: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rf-asyncsend-\(UUID().uuidString)", isDirectory: true)
    }

    /// Wire payloads for asynchronous `conversation.send` and `conversation.send.changed`.
    private static let pendingSendReplyJSON = """
    {"client_message_id":"VT3bvEhz","conversation_id":"dm:OXhDd7a","deliveries":[],
     "delivery_state":"pending","message_id":null,"reason":"submitting"}
    """

    private static let submittedEventJSON = """
    {"kind":"event","method":"conversation.send.changed","sdk_api":"stream","seq":55,"at":1796825096,
     "body":{"operation_id":"lat-a48e","client_message_id":"VT3bvEhz","conversation_id":"dm:OXhDd7a",
             "delivery_state":"submitted","message_id":"n7TX9YtG",
             "deliveries":[{"target":"device-_","state":"submitted","message_id":"n7TX9YtG"},
                           {"target":"tvNmi-8A","state":"submitted","message_id":"n7TX9YtG"}]}}
    """

    private static let parkedPendingEventJSON = """
    {"kind":"event","method":"conversation.send.changed","sdk_api":"stream","seq":54,"at":1796825095,
     "body":{"operation_id":"lat-a48e","client_message_id":"VT3bvEhz","conversation_id":"dm:OXhDd7a",
             "delivery_state":"pending","message_id":null,"reason":"awaiting_device_add","deliveries":[]}}
    """

    private static let failedExpiredEventJSON = """
    {"kind":"event","method":"conversation.send.changed","sdk_api":"stream","seq":56,"at":1796825097,
     "body":{"operation_id":"lat-a48e","client_message_id":"VT3bvEhz","conversation_id":"dm:OXhDd7a",
             "delivery_state":"failed","message_id":null,"error_code":"expired",
             "deliveries":[{"target":"device-_","state":"submitting","error_code":"expired"}]}}
    """

    private static let failedNetworkingPendingEventJSON = """
    {"kind":"event","method":"conversation.send.changed","sdk_api":"stream","seq":57,"at":1796825098,
     "body":{"operation_id":"lat-net","client_message_id":"CMnet01","conversation_id":"dm:OXhDd7a",
             "delivery_state":"failed","message_id":null,"error_code":"NetworkingPending",
             "deliveries":[{"target":"device-_","state":"submitting","error_code":"NetworkingPending"}]}}
    """

    private static let statusCompletedJSON = """
    {"phase":"completed","delivered":true,"effects":"submitted","message_id":"n7TX9YtG",
     "cancelled":false,"attachments":[]}
    """

    private static let statusFailedJSON = """
    {"phase":"failed","delivered":false,"effects":"none","message_id":null,
     "cancelled":false,"attachments":[]}
    """

    @Test func subscribeTopicsIncludeConversationSendChanged() async throws {
        let queue = AsyncSendEventQueue()
        let filters = Mutex<[SubscriptionFilter]>([])
        let transport = ProxyTransport(onSubscribe: { filter in
            filters.withLock { $0.append(filter) }
            return queue
        }) { _ in .object([:]) }
        let updates = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let observation = await updates.observe(account: "acc")
        var iter = observation.stream.makeAsyncIterator()
        #expect(await iter.next() == .invalidated)
        let filter = try #require(filters.withLock { $0.last })
        guard case .array(let topics)? = filter.body["topics"] else {
            Issue.record("topics missing from SubscriptionFilter"); return
        }
        #expect(topics.contains(.string("conversation.send.changed")))
        await observation.stop()
    }

    @Test func outcomeParserSupportsSyncSubmittedPendingWithNullMessageIdAndFailed() throws {
        let pending = try NativeChatRepository.outcome(Self.decodeJSON(Self.pendingSendReplyJSON), conversation: "dm:OXhDd7a")
        #expect(pending == SendOutcome(messageID: nil, state: .pending, clientMessageID: "VT3bvEhz", reason: "submitting", errorCode: nil))

        let syncSubmitted = try NativeChatRepository.outcome(
            .object(["conversation_id": .string("dm:OXhDd7a"), "delivery_state": .string("submitted"), "message_id": .string("n7TX9YtG")]),
            conversation: "dm:OXhDd7a"
        )
        #expect(syncSubmitted == SendOutcome(messageID: "n7TX9YtG", state: .submitted))

        let failed = try NativeChatRepository.outcome(
            .object(["conversation_id": .string("dm:OXhDd7a"), "delivery_state": .string("failed"), "message_id": .null, "error_code": .string("expired")]),
            conversation: "dm:OXhDd7a"
        )
        #expect(failed == SendOutcome(messageID: nil, state: .failed, errorCode: "expired"))

        #expect(throws: AppFailure.outcomeUnknown) {
            _ = try NativeChatRepository.outcome(
                .object(["conversation_id": .string("dm:OXhDd7a"), "delivery_state": .string("submitted"), "message_id": .null]),
                conversation: "dm:OXhDd7a"
            )
        }
    }

    @Test func asyncPendingThenParkedThenSubmittedSettlesCleanlyWithoutRetryStorm() async throws {
        let queue = AsyncSendEventQueue()
        let sendCalls = Mutex(0)
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            if request.method == "conversation.send" {
                sendCalls.withLock { $0 += 1 }
                return pendingReply
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")
        await repo.queue.setRetryDelays([.milliseconds(10), .milliseconds(20)])

        let obs = await repo.observe(account: "acc")
        var obsIter = obs.stream.makeAsyncIterator()
        #expect(await obsIter.next() == .invalidated)
        var progress = await repo.sendProgress(account: "acc", conversation: "dm:OXhDd7a").makeAsyncIterator()

        let result = await repo.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Hello async", operationID: "lat-a48e")
        #expect(result == .success([]))
        let pendingEntries = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(pendingEntries.count == 1)
        #expect(pendingEntries.first?.state == .sending)
        #expect(pendingEntries.first?.admittedPending == true)
        #expect(pendingEntries.first?.clientMessageID == "VT3bvEhz")

        // Intermediate parked state (`awaiting_device_add`) keeps bubble in `.sending` with no retry loop.
        queue.push([try Self.decodeJSON(Self.parkedPendingEventJSON)])
        try? await Task.sleep(for: .milliseconds(60))
        #expect(sendCalls.withLock { $0 } == 1)
        let parkedEntries = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(parkedEntries.count == 1)
        #expect(parkedEntries.first?.state == .sending)

        // Terminal `submitted` settles outbox, publishes end with message_id, and invalidates observers.
        queue.push([try Self.decodeJSON(Self.submittedEventJSON)])
        let end = await progress.next()
        #expect(end?.isEnd == true)
        #expect(end?.operationID == "lat-a48e")
        #expect(end?.ended?.state == .submitted)
        #expect(end?.ended?.messageID == "n7TX9YtG")
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
        #expect(await repo.queue.admittedMessage("acc", operationID: "lat-a48e") == "n7TX9YtG")
        #expect(await obsIter.next() == .invalidated)
        #expect(sendCalls.withLock { $0 } == 1)
        await obs.stop()
    }

    @Test func eventBeforeResponseRaceMatchedByOperationIDOrClientMessageID() async throws {
        // Variant A: event arrives while `conversation.send` is in flight, matched by `operation_id`.
        let gateA = DispatchSemaphore(value: 0)
        let enteredA = AsyncStream<Void>.makeStream()
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let queueA = AsyncSendEventQueue()
        let transportA = ProxyTransport(onSubscribe: { _ in queueA }) { request in
            if request.method == "conversation.send" {
                enteredA.continuation.yield(())
                gateA.wait()
                return pendingReply
            }
            return .object([:])
        }
        let clientA = RamfluxClient(transport: transportA)
        let updatesA = NativeUpdateSource(client: clientA)
        let repoA = NativeChatRepository(client: clientA, updates: updatesA, mediaRoot: nil, pause: { _ in })
        await repoA.media.openAccount("acc")
        let obsA = await repoA.observe(account: "acc")
        var obsAIter = obsA.stream.makeAsyncIterator()
        _ = await obsAIter.next()
        var progressA = await repoA.sendProgress(account: "acc", conversation: "dm:OXhDd7a").makeAsyncIterator()

        let enqueueTask = Task {
            await repoA.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Race op", operationID: "lat-a48e")
        }
        var enteredIter = enteredA.stream.makeAsyncIterator()
        _ = await enteredIter.next()

        // Event arrives BEFORE `conversation.send` returns.
        queueA.push([try Self.decodeJSON(Self.submittedEventJSON)])
        let endA = await progressA.next()
        #expect(endA?.isEnd == true)
        #expect(endA?.ended?.messageID == "n7TX9YtG")

        // Now `conversation.send` returns `pending`: must NOT re-park the already-settled message.
        gateA.signal()
        _ = await enqueueTask.value
        #expect(await repoA.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
        #expect(await repoA.queue.admittedMessage("acc", operationID: "lat-a48e") == "n7TX9YtG")
        await obsA.stop()

        // Variant B: event carries ONLY `client_message_id` and arrives BEFORE `conversation.send` returns.
        let gateB = DispatchSemaphore(value: 0)
        let enteredB = AsyncStream<Void>.makeStream()
        let transportB = ProxyTransport { request in
            if request.method == "conversation.send" {
                enteredB.continuation.yield(())
                gateB.wait()
                return pendingReply
            }
            return .object([:])
        }
        let clientB = RamfluxClient(transport: transportB)
        let updatesB = NativeUpdateSource(client: clientB)
        let repoB = NativeChatRepository(client: clientB, updates: updatesB, mediaRoot: nil, pause: { _ in })
        await repoB.media.openAccount("acc")

        let enqueueB = Task {
            await repoB.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Race cmid", operationID: "op-cmid-only")
        }
        var enteredBIter = enteredB.stream.makeAsyncIterator()
        _ = await enteredBIter.next()

        // Deliver event with only `client_message_id` before `conversation.send` returns.
        await repoB.sendChanged(
            account: "acc",
            event: SendChangedEvent(
                operationID: nil,
                clientMessageID: "VT3bvEhz",
                conversationID: "dm:OXhDd7a",
                deliveryState: .submitted,
                messageID: "n7TX9YtG"
            )
        )
        gateB.signal()
        let outcomeB = await enqueueB.value
        guard case .success(let admittedB) = outcomeB else {
            Issue.record("Expected buffered submit outcome"); return
        }
        #expect(admittedB.map(\.messageID) == ["n7TX9YtG"])
        #expect(await repoB.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
    }

    @Test func asyncFailedExpiredAndNetworkingPendingTransitionCleanlyWithoutRetryStorm() async throws {
        let queue = AsyncSendEventQueue()
        let sendCalls = Mutex(0)
        let shouldSucceedOnRetry = Mutex(false)
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            if request.method == "conversation.send" {
                sendCalls.withLock { $0 += 1 }
                if shouldSucceedOnRetry.withLock({ $0 }) {
                    return .object([
                        "conversation_id": .string("dm:OXhDd7a"),
                        "delivery_state": .string("submitted"),
                        "message_id": .string("m-retried"),
                    ])
                }
                return pendingReply
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")
        await repo.queue.setRetryDelays([.milliseconds(10), .milliseconds(15), .milliseconds(20)])

        let obs = await repo.observe(account: "acc")
        var obsIter = obs.stream.makeAsyncIterator()
        _ = await obsIter.next()
        var progress = await repo.sendProgress(account: "acc", conversation: "dm:OXhDd7a").makeAsyncIterator()

        // 1. Async `expired` failure
        #expect(await repo.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Will expire", operationID: "lat-a48e") == .success([]))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(sendCalls.withLock { $0 } == 1)

        queue.push([try Self.decodeJSON(Self.failedExpiredEventJSON)])
        let endExpired = await progress.next()
        #expect(endExpired?.isEnd == true)
        #expect(endExpired?.operationID == "lat-a48e")
        #expect(endExpired?.ended == nil)

        try? await Task.sleep(for: .milliseconds(60))
        #expect(sendCalls.withLock { $0 } == 1)
        let failedExpired = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(failedExpired.count == 1)
        #expect(failedExpired.first?.state == .failed(.typedRefusal("expired")))

        // 2. Async `NetworkingPending` failure
        #expect(await repo.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Net pending", operationID: "lat-net") == .success([]))
        queue.push([try Self.decodeJSON(Self.failedNetworkingPendingEventJSON)])
        let endNet = await progress.next()
        #expect(endNet?.isEnd == true)
        #expect(endNet?.operationID == "lat-net")
        #expect(endNet?.ended == nil)

        try? await Task.sleep(for: .milliseconds(60))
        #expect(sendCalls.withLock { $0 } == 2)
        let outboxAfterNet = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(outboxAfterNet.first(where: { $0.operationID == "lat-net" })?.state == .failed(.sdkReason("NetworkingPending")))

        // Manual retry succeeds with the same operation id.
        shouldSucceedOnRetry.withLock { $0 = true }
        let retried = await repo.retryOutbox(account: "acc", conversation: "dm:OXhDd7a", operationID: "lat-net")
        #expect(retried.map(\.messageID) == ["m-retried"])
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").map(\.operationID) == ["lat-a48e"])
        await obs.stop()
    }

    @Test func failedEventBeforePendingResponseIsNotOverwrittenBackToSending() async throws {
        let gate = DispatchSemaphore(value: 0)
        let entered = AsyncStream<Void>.makeStream()
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let transport = ProxyTransport { request in
            if request.method == "conversation.send" {
                entered.continuation.yield(())
                gate.wait()
                return pendingReply
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        let task = Task {
            await repo.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Fail early", operationID: "lat-a48e")
        }
        var enteredIter = entered.stream.makeAsyncIterator()
        _ = await enteredIter.next()

        let failEvent = try #require(SendChangedEvent.parse(try Self.decodeJSON(Self.failedExpiredEventJSON)["body"] ?? .null))
        await repo.sendChanged(account: "acc", event: failEvent)
        gate.signal()
        _ = await task.value

        let entries = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(entries.count == 1)
        #expect(entries.first?.state == .failed(.typedRefusal("expired")))
    }

    @Test func backwardCompatibilityWithSyncSubmittedResponse() async {
        let transport = ProxyTransport { request in
            #expect(request.method == "conversation.send")
            return .object([
                "conversation_id": .string("dm:OXhDd7a"),
                "delivery_state": .string("submitted"),
                "message_id": .string("m-sync-1"),
            ])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        let result = await repo.enqueue(account: "acc", conversation: "dm:OXhDd7a", text: "Sync send", operationID: "op-sync")
        #expect(result == .success([SendOutcome(messageID: "m-sync-1", state: .submitted)]))
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
    }

    @Test func sendStatusCompletedAndFailedReconcileOnUnlock() async throws {
        let completedStatus = try Self.decodeJSON(Self.statusCompletedJSON)
        let failedStatus = try Self.decodeJSON(Self.statusFailedJSON)
        let sendCalls = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.transfer.list": return .object(["transfers": .array([])])
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status":
                switch request.body["operation_id"]?.string {
                case "op-done": return completedStatus
                case "op-fail": return failedStatus
                case "op-fail-no-delivered": return .object(["phase": .string("failed")])
                default: return .object(["phase": .string("uncommitted"), "delivered": .null])
                }
            case "conversation.send":
                sendCalls.withLock { $0 += 1 }
                return .object(["conversation_id": .string("dm:OXhDd7a"), "delivery_state": .string("submitted"), "message_id": .string("should-not-run")])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })

        let epoch = try #require(await repo.openForUnlock(account: "acc"))
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-done", text: "done", created: 1, state: .queued, admittedPending: true, clientMessageID: "cm1"))
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-fail", text: "fail", created: 2, state: .queued, admittedPending: true, clientMessageID: "cm2"))
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-fail-no-delivered", text: "fail2", created: 3, state: .queued, admittedPending: true, clientMessageID: "cm3"))

        let outcomes = await repo.continueUnlock(account: "acc", epoch: epoch)
        #expect(outcomes == [SendOutcome(messageID: "n7TX9YtG", state: .submitted)])
        #expect(sendCalls.withLock { $0 } == 0)

        let remaining = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(remaining.map(\.operationID) == ["op-fail", "op-fail-no-delivered"])
        #expect(remaining.allSatisfy { if case .failed = $0.state { true } else { false } })
    }

    @Test func mediaPendingSendSettlesViaSendChangedAndErasesStagedFiles() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let queue = AsyncSendEventQueue()
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p1"), "generation": .number(1), "state": .string("staged")])
            case "conversation.send": return pendingReply
            default: return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("acc")

        let outboxDir = try #require(await repo.mediaOutbox(account: "acc"))
        let staged = outboxDir.appendingPathComponent("media-item")
        try Data("image-bytes".utf8).write(to: staged)

        let obs = await repo.observe(account: "acc")
        var obsIter = obs.stream.makeAsyncIterator()
        _ = await obsIter.next()
        var progress = await repo.sendProgress(account: "acc", conversation: "dm:OXhDd7a").makeAsyncIterator()

        let result = await repo.enqueueMedia(
            account: "acc",
            conversation: "dm:OXhDd7a",
            groupID: nil,
            caption: "pic",
            items: [MediaUpload(file: staged, fileName: "IMG.jpg", mime: "image/jpeg")],
            operationID: "lat-a48e"
        )
        #expect(result == .success([]))
        // Still pending: staged file stays on disk until `.submitted` arrives.
        #expect(FileManager.default.fileExists(atPath: staged.path))
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").first?.state == .sending)

        queue.push([try Self.decodeJSON(Self.submittedEventJSON)])
        var settled: SendOutcome?
        while let update = await progress.next() {
            if update.isEnd { settled = update.ended; break }
        }
        #expect(settled?.state == .submitted)
        #expect(settled?.messageID == "n7TX9YtG")
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        await obs.stop()
    }

    @Test func deleteReplayStoredResultResolvesPendingViaSendStatus() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let pendingReply = try Self.decodeJSON(Self.pendingSendReplyJSON)
        let completedStatus = try Self.decodeJSON(Self.statusCompletedJSON)
        let statusCalls = Mutex(0)
        let deletedIDs = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.prepare.status":
                return .object(["prepare_id": .string("p1"), "generation": .number(1), "state": .string("cleaning")])
            case "conversation.send.status":
                let count = statusCalls.withLock { c -> Int in c += 1; return c }
                // First check (before storedResult): still submitting; second check (inside storedResult): completed.
                return count == 1 ? .object(["phase": .string("submitting"), "delivered": .null]) : completedStatus
            case "conversation.send":
                return pendingReply
            case "conversation.delete":
                if let id = request.body["message_id"]?.string { deletedIDs.withLock { $0.append(id) } }
                return .object([
                    "conversation_id": .string("dm:OXhDd7a"),
                    "target_message_id": .string("n7TX9YtG"),
                    "message_id": .string("del-event"),
                    "delivery_state": .string("submitted"),
                ])
            case "attachment.revoke":
                return .object([:])
            default:
                return .object([:])
            }
        }
        let engine = ChatMediaEngine(
            gateway: ProxyGateway(proxy: SDKProxy(client: RamfluxClient(transport: transport))),
            store: MediaStore(base: root),
            pause: { _ in }
        )
        let epoch = await engine.openAccount("acc")
        let req = ChatMediaEngine.DeleteRequest(
            account: "acc",
            conversation: "dm:OXhDd7a",
            prepares: ["p1"],
            body: ChatMediaEngine.sendBody(conversation: "dm:OXhDd7a", caption: "pic", prepares: ["p1"], groupID: nil),
            operationID: "lat-a48e",
            message: nil
        )
        let result = await engine.resolveDelete(req, epoch: epoch) { _ in }
        #expect(result == .deleted("n7TX9YtG", revokePending: false))
        #expect(deletedIDs.withLock { $0 } == ["n7TX9YtG"])
    }

    @Test func flushOutboxReconcilesStaleAdmittedPendingViaSendStatusWithoutUnlock() async throws {
        let completedStatus = try Self.decodeJSON(Self.statusCompletedJSON)
        let failedStatus = try Self.decodeJSON(Self.statusFailedJSON)
        let statusCalls = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            switch request.method {
            case "conversation.send.status":
                let op = request.body["operation_id"]?.string ?? ""
                statusCalls.withLock { $0.append(op) }
                return op == "op-missed-done" ? completedStatus : failedStatus
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        // Simulate two `.sending` entries whose `conversation.send.changed` events were missed.
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-missed-done", text: "sent earlier", created: 100, createdMillis: 100_000, state: .sending, admittedPending: true, clientMessageID: "cm1"))
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-missed-fail", text: "failed earlier", created: 101, createdMillis: 101_000, state: .sending, admittedPending: true, clientMessageID: "cm2"))

        let outcomes = await repo.flushOutbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(outcomes == [SendOutcome(messageID: "n7TX9YtG", state: .submitted)])
        #expect(statusCalls.withLock { $0 } == ["op-missed-done", "op-missed-fail"])

        let remaining = await repo.outbox(account: "acc", conversation: "dm:OXhDd7a")
        #expect(remaining.map(\.operationID) == ["op-missed-fail"])
        if case .failed = remaining.first?.state {} else { Issue.record("Expected op-missed-fail to transition to .failed") }
        #expect(remaining.first?.admittedPending == false)
    }

    @Test func foregroundReturnAndNetworkRecoveryReconcileAdmittedPendingSends() async throws {
        let completedStatus = try Self.decodeJSON(Self.statusCompletedJSON)
        let statusCalls = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.transfer.list": return .object(["transfers": .array([])])
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status":
                if let op = request.body["operation_id"]?.string {
                    statusCalls.withLock { $0.append(op) }
                }
                return completedStatus
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })

        // First unlock pass runs once (establishing open epoch).
        let epoch = try #require(await repo.openForUnlock(account: "acc"))
        _ = await repo.continueUnlock(account: "acc", epoch: epoch)

        // 1. Subsequent foreground return (`claimUnlockPass == false`) with an `admittedPending`
        // `.sending` row (no `.queued` rows) must still reconcile via `conversation.send.status`.
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-fg-pending", text: "after wake", created: 200, createdMillis: 200_000, state: .sending, admittedPending: true, clientMessageID: "cm-fg"))
        let fgOutcomes = await repo.continueUnlock(account: "acc", epoch: epoch)
        #expect(fgOutcomes == [SendOutcome(messageID: "n7TX9YtG", state: .submitted)])
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)

        // 2. Network recovery (`flushPendingOutbox`) must also reconcile `admittedPending` `.sending` rows.
        await repo.queue.enqueue("acc", "dm:OXhDd7a", entry: OutboxEntry(operationID: "op-net-pending", text: "after net", created: 201, createdMillis: 201_000, state: .sending, admittedPending: true, clientMessageID: "cm-net"))
        let netOutcomes = await repo.flushPendingOutbox(account: "acc")
        #expect(netOutcomes == [SendOutcome(messageID: "n7TX9YtG", state: .submitted)])
        #expect(await repo.outbox(account: "acc", conversation: "dm:OXhDd7a").isEmpty)
        #expect(statusCalls.withLock { $0 } == ["op-fg-pending", "op-net-pending"])
    }
}
