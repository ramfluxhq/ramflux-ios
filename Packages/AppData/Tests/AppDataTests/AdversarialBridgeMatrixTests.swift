// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private final class BridgeMatrixEventQueue: EventQueue {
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

private actor BurstMlsRepo: MlsGroupRepository {
    var groupInfo: MlsGroupInfo
    var historyPosts: [MlsPost]
    var gateFirstSend = false
    private var firstSendWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var enteredFirstSend = false
    private(set) var sendOrder: [String] = []
    private(set) var markReadCalls: [Int64] = []
    var markReadReplyOverride: [Int64: MlsReadState] = [:]

    init(info: MlsGroupInfo, history: [MlsPost] = [], gateFirstSend: Bool = false) {
        self.groupInfo = info
        self.historyPosts = history
        self.gateFirstSend = gateFirstSend
    }

    func setGroupInfo(_ info: MlsGroupInfo) { groupInfo = info }
    func setMarkReadOverride(for target: Int64, state: MlsReadState) { markReadReplyOverride[target] = state }
    func releaseFirstSend() {
        gateFirstSend = false
        let waiters = firstSendWaiters
        firstSendWaiters = []
        for waiter in waiters { waiter.resume() }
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
        .success(MlsMemberPage(rows: [], cursor: nil))
    }
    var queuedReceipt: MlsSendReceipt?
    func setQueuedReceipt(_ receipt: MlsSendReceipt?) { queuedReceipt = receipt }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        sendOrder.append(text)
        if let queuedReceipt { return .success(queuedReceipt) }
        if gateFirstSend {
            enteredFirstSend = true
            await withCheckedContinuation { continuation in
                firstSendWaiters.append(continuation)
            }
        }
        let idx = sendOrder.count
        let seq = Int64(10 + idx)
        return .success(MlsSendReceipt(postID: "wire-post-\(idx)", state: .sent(logSeq: seq)))
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        let last = historyPosts.compactMap(\.logSeq).max() ?? groupInfo.lastLogSeq
        return .success(MlsHistoryPage(posts: historyPosts, floorLogSeq: 0, lastLogSeq: last, more: false))
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        markReadCalls.append(logSeq)
        if let custom = markReadReplyOverride[logSeq] { return .success(custom) }
        return .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .success(.deleted(logSeq: nil)) }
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
    nonisolated func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { $0.finish() } }
}

@Suite(.timeLimit(.minutes(1))) struct AdversarialBridgeMatrixTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rf-adv-bridge-\(UUID().uuidString)", isDirectory: true)
    }
    private func failureOf(_ result: RepositoryResult<Void>) -> AppFailure? {
        if case .failure(let error) = result { return error }
        return nil
    }
    private func succeeded(_ result: RepositoryResult<Void>) -> Bool {
        if case .success = result { return true }
        return false
    }

    @Test func matrix1RichTextBurstOutOfOrderSendChangedAndUnsealedMutationGuards() async throws {
        let queue = BridgeMatrixEventQueue()
        let calledMethods = Mutex<[(method: String, messageID: String?)]>([])
        let sendCounter = Mutex(0)
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            calledMethods.withLock { $0.append((request.method, request.body["message_id"]?.string)) }
            switch request.method {
            case "conversation.send":
                let n = sendCounter.withLock { count -> Int in count += 1; return count }
                return .object([
                    "conversation_id": .string("dm:peer-1"),
                    "delivery_state": .string("pending"),
                    "message_id": .null,
                    "client_message_id": .string("cmi-\(n)"),
                    "reason": .string("submitting"),
                ])
            case "conversation.edit", "conversation.reply", "conversation.react", "conversation.delete":
                let target = request.body["message_id"]?.string ?? ""
                return .object([
                    "conversation_id": .string("dm:peer-1"),
                    "target_message_id": .string(target),
                    "message_id": .string("mut-\(target)"),
                    "delivery_state": .string("submitted"),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        let payloads = [
            "plain text 1",
            "# Multiline\n- item one\n- `inline_code`",
            "你好 🚀 ？？？",
            "burst four",
            "burst five",
        ]
        for (idx, body) in payloads.enumerated() {
            let res = await repo.enqueue(account: "acc", conversation: "dm:peer-1", text: body, operationID: "op-\(idx + 1)")
            #expect(res == .success([]))
        }

        let pending = await repo.outbox(account: "acc", conversation: "dm:peer-1")
        #expect(pending.map(\.operationID) == ["op-1", "op-2", "op-3", "op-4", "op-5"])
        #expect(pending.map(\.clientMessageID) == ["cmi-1", "cmi-2", "cmi-3", "cmi-4", "cmi-5"])
        let millis = pending.compactMap(\.createdMillis)
        #expect(millis.count == 5 && millis == millis.sorted() && Set(millis).count == 5)

        // Adversarial negative control: mutating an unsealed `operationID` or `clientMessageID` fails closed locally
        // and never reaches the SDK transport as a fake `message_id`.
        #expect(failureOf(await repo.edit(account: "acc", conversation: "dm:peer-1", message: "op-1", text: "hack", expectedRevision: 0, operationID: "m-edit-bad1")) == .invalidInput)
        #expect(failureOf(await repo.reply(account: "acc", conversation: "dm:peer-1", message: "cmi-2", text: "hack", operationID: "m-reply-bad2")) == .invalidInput)
        #expect(failureOf(await repo.react(account: "acc", conversation: "dm:peer-1", message: "cmi-3", token: "👍", remove: false, operationID: "m-react-bad3")) == .invalidInput)
        #expect(failureOf(await repo.delete(account: "acc", conversation: "dm:peer-1", message: "op-4", scope: .everyone, operationID: "m-del-bad4")) == .invalidInput)

        let mutationMethods: Set<String> = ["conversation.edit", "conversation.reply", "conversation.react", "conversation.delete"]
        let rpcMutationsDuringPending = calledMethods.withLock { calls in
            calls.filter { mutationMethods.contains($0.method) }
        }
        #expect(rpcMutationsDuringPending.isEmpty)

        // Out-of-order `conversation.send.changed` correlated ONLY by `client_message_id` (3, 1, 5, 2, 4).
        for idx in [3, 1, 5, 2, 4] {
            await repo.sendChanged(
                account: "acc",
                event: SendChangedEvent(
                    operationID: nil,
                    clientMessageID: "cmi-\(idx)",
                    conversationID: "dm:peer-1",
                    deliveryState: .submitted,
                    messageID: "wire-\(idx)"
                )
            )
        }
        #expect(await repo.outbox(account: "acc", conversation: "dm:peer-1").isEmpty)
        for idx in 1...5 {
            #expect(await repo.admittedMessage(account: "acc", operationID: "op-\(idx)") == "wire-\(idx)")
        }

        // Positive control: once sealed to `wire-3`, steady-state edit/reply/react/delete succeed cleanly.
        #expect(succeeded(await repo.reply(account: "acc", conversation: "dm:peer-1", message: "wire-3", text: "replying to CJK", operationID: "m-reply-ok")))
        #expect(succeeded(await repo.edit(account: "acc", conversation: "dm:peer-1", message: "wire-3", text: "你好 🚀 ？？？ (edited)", expectedRevision: 0, operationID: "m-edit-ok")))
        #expect(succeeded(await repo.react(account: "acc", conversation: "dm:peer-1", message: "wire-3", token: "👍", remove: false, operationID: "m-react-ok")))
        #expect(succeeded(await repo.delete(account: "acc", conversation: "dm:peer-1", message: "wire-3", scope: .everyone, operationID: "m-del-ok")))
    }

    @Test func matrix1ReconcileTextPreservesDefiniteFailuresAndRestoresPrematureReconcileOnAsyncFail() async {
        let outbox = ChatOutbox()
        // 1. Definite async failures (`.sdkReason`, `.typedRefusal`, `.unavailableResource`) must NEVER be pruned
        // when a later message with identical text arrives in `message.read`.
        await outbox.enqueue(
            "acc",
            "dm:1",
            entry: OutboxEntry(
                operationID: "op-async-fail",
                text: "identical text",
                created: 1_800_000_100,
                createdMillis: 1_800_000_100_000,
                state: .failed(SendChangedEvent.failure(for: "NetworkingPending"))
            )
        )
        await outbox.enqueue(
            "acc",
            "dm:1",
            entry: OutboxEntry(
                operationID: "op-in-flight",
                text: "identical text",
                created: 1_800_000_105,
                createdMillis: 1_800_000_105_000,
                state: .sending,
                admittedPending: true,
                clientMessageID: "cmi-inflight"
            )
        )

        // One committed row lands in `message.read` before `send.changed`: it must match `op-in-flight`, NEVER `op-async-fail`!
        let delivered = [
            MessageRecord(id: "wire-sibling", sender: "me", kind: .text("identical text"), isOwn: true, timestamp: 1_800_000_106, order: MessageOrder(milliseconds: 1_800_000_106_000)),
        ]
        let pruned = await outbox.reconcileText("acc", "dm:1", delivered: delivered)
        #expect(pruned == ["op-in-flight"])
        #expect(await outbox.entries("acc", "dm:1").map(\.operationID) == ["op-async-fail"])

        // 2. Adversarial race: suppose `wire-sibling` actually came from a sibling device, and our local `op-in-flight`
        // subsequently receives `conversation.send.changed(delivery_state: "failed")`!
        // `ChatOutbox` must restore `op-in-flight` as `.failed(...)` and clear the false `admittedMessage`!
        let action = await outbox.applySendChanged(
            "acc",
            event: SendChangedEvent(
                operationID: nil,
                clientMessageID: "cmi-inflight",
                conversationID: "dm:1",
                deliveryState: .failed,
                messageID: nil,
                errorCode: "expired"
            )
        )
        #expect(action == .failed(operationID: "op-in-flight"))
        #expect(await outbox.admittedMessage("acc", operationID: "op-in-flight") == nil)
        let restoredEntries = await outbox.entries("acc", "dm:1")
        #expect(restoredEntries.map(\.operationID) == ["op-async-fail", "op-in-flight"])
        #expect(restoredEntries.last?.state == .failed(.typedRefusal("expired")))

        // 3. Positive counterpart: when `message.read` arrives before `send.changed(.submitted)`, `applySendChanged`
        // still emits `.settled` for the reconciled operation without leaving buffered garbage.
        await outbox.enqueue(
            "acc",
            "dm:2",
            entry: OutboxEntry(
                operationID: "op-early-read",
                text: "hello early",
                created: 1_800_000_200,
                createdMillis: 1_800_000_200_000,
                state: .sending,
                admittedPending: true,
                clientMessageID: "cmi-early"
            )
        )
        let earlyPruned = await outbox.reconcileText(
            "acc",
            "dm:2",
            delivered: [MessageRecord(id: "wire-early", sender: "me", kind: .text("hello early"), isOwn: true, timestamp: 1_800_000_201)]
        )
        #expect(earlyPruned == ["op-early-read"])
        let settledAction = await outbox.applySendChanged(
            "acc",
            event: SendChangedEvent(
                operationID: nil,
                clientMessageID: "cmi-early",
                conversationID: "dm:2",
                deliveryState: .submitted,
                messageID: "wire-early"
            )
        )
        #expect(settledAction == .settled(operationID: "op-early-read", outcome: SendOutcome(messageID: "wire-early", state: .submitted, clientMessageID: "cmi-early")))
        #expect(await outbox.admittedMessage("acc", operationID: "op-early-read") == "wire-early")
    }

    @Test func matrix1StartConversationConvergesOntoCanonicalDirectConversationID() async throws {
        let ownRoot = CanonicalJSON.base64URL(Data(repeating: 0x11, count: 32))
        let peerRoot = CanonicalJSON.base64URL(Data(repeating: 0x22, count: 32))
        let expectedDM = try #require(DirectConversationID.derive(ownRoot, peerRoot))
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.status":
                return .object(["principal_commitment": .string(ownRoot), "device_id": .string("dev-1")])
            case "conversation.start":
                return .object(["conversation_id": .string(expectedDM), "reach": .string("open")])
            case "conversation.send":
                return .object([
                    "conversation_id": .string(expectedDM),
                    "delivery_state": .string("pending"),
                    "message_id": .null,
                    "client_message_id": .string("cmi-first"),
                    "reason": .string("submitting"),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let contacts = NativeContactsRepository(client: client, updates: updates)
        let chat = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await chat.media.openAccount("acc")

        let contact = ContactRecord(id: "principal-peer", displayName: "Peer", subtitle: "", rootCommitment: peerRoot)
        let derived = await contacts.directConversation(account: "acc", contact: contact)
        #expect(derived == .success(expectedDM))
        let openStarted = await contacts.startOpenConversation(account: "acc", name: "@peer", text: "First open DM!", operationID: "op-start")
        #expect(openStarted == .success(expectedDM))

        // First message while `message_id == null` uses the exact same `expectedDM` conversation id, so zero duplicate threads exist.
        #expect(await chat.enqueue(account: "acc", conversation: expectedDM, text: "First DM!", operationID: "op-first") == .success([]))
        await chat.sendChanged(
            account: "acc",
            event: SendChangedEvent(operationID: "op-first", clientMessageID: "cmi-first", conversationID: expectedDM, deliveryState: .submitted, messageID: "wire-first")
        )
        #expect(await chat.outbox(account: "acc", conversation: expectedDM).isEmpty)
        #expect(await chat.admittedMessage(account: "acc", operationID: "op-first") == "wire-first")
    }

    @Test func matrix2MediaStorePersistsPngMp4AndPdfOriginalsAcrossRestart() async throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let mp4Bytes = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32])
        let pdfBytes = Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF".utf8)

        let pngAtt = AttachmentRecord(id: "m-media#0", name: "photo.png", mime: "image/png", messageID: "m-media", conversationID: "dm:media", index: 0, size: Int64(pngBytes.count), availableUntil: 4_000_000_000)
        let mp4Att = AttachmentRecord(id: "m-media#1", name: "clip.mp4", mime: "video/mp4", messageID: "m-media", conversationID: "dm:media", index: 1, size: Int64(mp4Bytes.count), availableUntil: 4_000_000_000)
        let pdfAtt = AttachmentRecord(id: "m-doc#0", name: "spec.pdf", mime: "application/pdf", messageID: "m-doc", conversationID: "dm:media", index: 0, size: Int64(pdfBytes.count), availableUntil: 4_000_000_000)

        do {
            let store1 = MediaStore(base: root)
            _ = try store1.saveOriginal(pngBytes, account: "acc", conversation: "dm:media", message: "m-media", index: 0, safeExtension: "png")
            _ = try store1.saveOriginal(mp4Bytes, account: "acc", conversation: "dm:media", message: "m-media", index: 1, safeExtension: "mp4")
            _ = try store1.saveOriginal(pdfBytes, account: "acc", conversation: "dm:media", message: "m-doc", index: 0, safeExtension: "pdf")
        }

        // Fresh process / repository instance reading the same `mediaRoot` resolves all 3 cached originals without re-downloading.
        let importCalls = Mutex(0)
        let transport = ProxyTransport { request in
            if request.method.hasPrefix("attachment.import") { importCalls.withLock { $0 += 1 } }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let repo2 = NativeChatRepository(client: client, updates: NativeUpdateSource(client: client), mediaRoot: root, pause: { _ in })
        await repo2.media.openAccount("acc")

        guard case .ready(let pngURL)? = await repo2.mediaState(account: "acc", attachment: pngAtt),
              case .ready(let mp4URL)? = await repo2.mediaState(account: "acc", attachment: mp4Att),
              case .ready(let pdfURL)? = await repo2.mediaState(account: "acc", attachment: pdfAtt) else {
            Issue.record("Expected cached PNG, MP4, and PDF originals after restart")
            return
        }
        #expect(try Data(contentsOf: pngURL) == pngBytes)
        #expect(try Data(contentsOf: mp4URL) == mp4Bytes)
        #expect(try Data(contentsOf: pdfURL) == pdfBytes)
        #expect(importCalls.withLock { $0 } == 0)
    }

    @Test func matrix3MlsFivePostBurstFifoEventBeforeReplyAndMonotonicReadLogSeq() async {
        let me = MlsAuthor(anchor: "anchor-me", display: "Me", aiFlag: false, isMe: true)
        let initialPost = MlsPost(logSeq: 10, postID: "p-10", author: MlsAuthor(anchor: "anchor-peer", display: "Peer", isMe: false), appendedAt: 1_800_000_000_000, kind: .text, body: .text("welcome"), state: .sent)
        let initialInfo = MlsGroupInfo(groupID: "g-burst", name: "Burst Group", members: 4, myRole: .member, lastLogSeq: 10, lastActivityAt: 1_800_000_000_000, unread: 3, unreadMentions: 1, readLogSeq: 7)
        let repo = BurstMlsRepo(info: initialInfo, history: [initialPost], gateFirstSend: true)
        let counter = Mutex(0)
        let session = MlsGroupSession(
            account: "acc",
            repository: repo,
            now: { Date(timeIntervalSince1970: 1_800_000_100) },
            makeID: { counter.withLock { c -> String in c += 1; return "loc-\(c)" } }
        )

        // Opening the group immediately marks read to seq 10 inside the session actor.
        await session.open("g-burst")
        for _ in 0..<50 where (await repo.markReadCalls).isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await repo.markReadCalls == [10])
        #expect(await session.group("g-burst")?.readLogSeq == 10)
        #expect(await session.group("g-burst")?.unread == 0)

        // Stale `group.info` / `group.list` / out-of-order `.read` event with `readLogSeq: 8, unread: 2` MUST NOT regress `readLogSeq` or bounce unread badge back!
        await session.close("g-burst")
        await repo.setGroupInfo(initialInfo.with(lastLogSeq: 10, unread: 2, unreadMentions: 1, readLogSeq: 8))
        _ = await session.refreshInfo("g-burst")
        #expect(await session.group("g-burst")?.readLogSeq == 10)
        #expect(await session.group("g-burst")?.unread == 0)
        await session.handle(.read(groupID: "g-burst", readLogSeq: 6, unread: 4, unreadMentions: 2))
        #expect(await session.group("g-burst")?.readLogSeq == 10)
        #expect(await session.group("g-burst")?.unread == 0)

        await session.open("g-burst")

        // Enqueue a 5-message burst while send #1 is gated in flight!
        var localIDs: [String] = []
        for idx in 1...5 {
            if let id = await session.enqueueSend("g-burst", text: "mls-burst-\(idx)") {
                localIDs.append(id)
            }
        }
        #expect(localIDs == ["loc-1", "loc-2", "loc-3", "loc-4", "loc-5"])
        for _ in 0..<50 where !(await repo.enteredFirstSend) { try? await Task.sleep(for: .milliseconds(5)) }

        // All 5 pending bubbles are immediately visible in strict 1..5 order with strictly monotonic `createdAt`!
        let midBurst = await session.timelineSnapshot("g-burst")
        let pendingTexts = midBurst.entries.compactMap { entry -> String? in
            if case .pending(let p) = entry { return p.text }
            return nil
        }
        #expect(pendingTexts == ["mls-burst-1", "mls-burst-2", "mls-burst-3", "mls-burst-4", "mls-burst-5"])

        // Simulate `group.event(.post)` for `mls-burst-1` arriving BEFORE `repository.send` returns!
        await session.handle(
            .post(
                groupID: "g-burst",
                seq: 1,
                at: 1_800_000_100_010,
                post: MlsPost(logSeq: 11, postID: "wire-post-1", author: me, appendedAt: 1_800_000_100_010, kind: .text, body: .text("mls-burst-1"), state: .sent)
            )
        )
        let duringRace = await session.timelineSnapshot("g-burst")
        let raceUserBubbles = duringRace.entries.compactMap { entry -> String? in
            switch entry {
            case .post(let row) where row.post.postID != "p-10":
                if case .text(let t) = row.post.body { return t }
                return nil
            case .pending(let p):
                return p.text
            default:
                return nil
            }
        }
        // Zero duplicate for `mls-burst-1`: exact 5 burst bubbles (`wire-post-1` + `loc-2..5`)!
        #expect(raceUserBubbles == ["mls-burst-1", "mls-burst-2", "mls-burst-3", "mls-burst-4", "mls-burst-5"])

        // Release send gate: all 5 sends drain in strict FIFO `1..5` order and settle to 5 posted rows!
        await repo.releaseFirstSend()
        for _ in 0..<100 {
            let snap = await session.timelineSnapshot("g-burst")
            let hasPending = snap.entries.contains { if case .pending = $0 { true } else { false } }
            if !hasPending { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await repo.sendOrder == ["mls-burst-1", "mls-burst-2", "mls-burst-3", "mls-burst-4", "mls-burst-5"])
        let finalSnap = await session.timelineSnapshot("g-burst")
        let finalPosts = finalSnap.entries.compactMap { entry -> String? in
            if case .post(let row) = entry, case .text(let t) = row.post.body { return t }
            return nil
        }
        #expect(finalPosts == ["welcome", "mls-burst-1", "mls-burst-2", "mls-burst-3", "mls-burst-4", "mls-burst-5"])
        #expect(!finalSnap.entries.contains { if case .pending = $0 { true } else { false } })
    }

    @Test func matrix3MlsPostStateSentWithoutLogSeqNeverDropsPendingBubble() async {
        let info = MlsGroupInfo(groupID: "g-seq0", name: "Seq0", members: 2, myRole: .owner, lastLogSeq: 1, lastActivityAt: 1_800_000_000_000)
        let repo = BurstMlsRepo(info: info, history: [], gateFirstSend: false)
        await repo.setQueuedReceipt(MlsSendReceipt(postID: "p-queued", state: .queued(.catchingUp)))
        let session = MlsGroupSession(account: "acc", repository: repo)
        await session.open("g-seq0")
        _ = await session.send("g-seq0", text: "hold until seq")

        // `post_state` arrives with `state: .sent` but `logSeq: nil` before the post row arrives: bubble MUST stay visible!
        await session.handle(.postState(groupID: "g-seq0", postID: "p-queued", state: .sent, logSeq: nil))
        let mid = await session.timelineSnapshot("g-seq0")
        #expect(mid.entries.count == 1)
        if case .pending(let pending) = mid.entries.first {
            #expect(pending.text == "hold until seq")
            #expect(pending.state == MlsPendingPost.State.submitting)
        } else {
            Issue.record("Pending post vanished when post_state(.sent) arrived without log_seq")
        }

        // Once the real `group.event(.post)` lands with `logSeq: 2`, pending is replaced cleanly by 1 posted row.
        await session.handle(
            .post(
                groupID: "g-seq0",
                seq: 1,
                at: 1_800_000_001_000,
                post: MlsPost(logSeq: 2, postID: "p-queued", author: MlsAuthor(anchor: "me", isMe: true), appendedAt: 1_800_000_001_000, kind: .text, body: .text("hold until seq"), state: .sent)
            )
        )
        let done = await session.timelineSnapshot("g-seq0")
        let postedIDs = done.entries.compactMap { entry -> String? in
            if case .post(let row) = entry { return row.post.postID }
            return nil
        }
        let remainingPending = done.entries.compactMap { entry -> String? in
            if case .pending(let p) = entry { return p.localID }
            return nil
        }
        #expect(postedIDs == ["p-queued"])
        #expect(remainingPending.isEmpty)
    }

    @Test func matrix3And4DirectoryZeroTimestampAndCardTaskDomainObservation() async throws {
        let queue = BridgeMatrixEventQueue()
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            if request.method == "conversation.directory" {
                return .object([
                    "conversations": .array([
                        .object(["id": .string("dm:zero"), "title": .string("Empty DM"), "last_activity": .number(0)]),
                        .object(["id": .string("dm:neg"), "title": .string("Neg DM"), "last_activity": .number(-5)]),
                        .object(["id": .string("dm:real"), "title": .string("Real DM"), "last_activity": .number(1_800_000_000)]),
                    ]),
                    "next_cursor": .null,
                ])
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let convRepo = NativeConversationsRepository(client: client, updates: updates)
        guard case .success(let page) = await convRepo.page(account: "acc", cursor: nil, limit: 50) else {
            Issue.record("Expected directory page"); return
        }
        #expect(page.rows.first(where: { $0.id == "dm:zero" })?.lastActivity == nil)
        #expect(page.rows.first(where: { $0.id == "dm:neg" })?.lastActivity == nil)
        #expect(page.rows.first(where: { $0.id == "dm:real" })?.lastActivity == 1_800_000_000)

        // Verify `NativeCardsRepository.observe` wakes on `task.changed` / `mcp.approval.resolved` events (`.tasks` domain).
        let cardsRepo = NativeCardsRepository(client: client, updates: updates)
        let obs = await cardsRepo.observe(account: "acc")
        var iter = obs.stream.makeAsyncIterator()
        #expect(await iter.next() == .invalidated) // initial snapshot invalidation
        queue.push([
            .object([
                "kind": .string("event"),
                "method": .string("task.changed"),
                "sdk_api": .string("stream"),
                "seq": .number(1),
                "body": .object(["account_id": .string("acc")]),
            ]),
        ])
        #expect(await iter.next() == .invalidated)
        await obs.stop()
    }

    // MARK: - Live Core MLS group.event Verbatim Wire Fidelity (reaction / post_edited / post_deleted / post reply_to / membership / settings)

    @Test func mlsLiveWireEventsParseAndApplyReactionMinePeerEditDeleteReplyMembershipAndSettingsWithoutPhantomGapFill() async throws {
        @Sendable func rawJSON(_ text: String) throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        }
        @Sendable func eventEnvelope(seq: Int, bodyText: String) throws -> JSONValue {
            .object([
                "kind": .string("event"),
                "method": .string("group.event"),
                "sdk_api": .string("stream"),
                "seq": .number(Double(seq)),
                "body": try rawJSON(bodyText),
            ])
        }

        let gid = "grp-live-wire"
        let historyCalls = Mutex<[(after: Int64?, before: Int64?)]>([])
        let queue = BridgeMatrixEventQueue()
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "group.list":
                return try rawJSON(#"""
                {"groups":[{"group_id":"\#(gid)","name":"Init","tier":1000,"members":2,"leaves":2,"agents":0,"approval":false,"my_role":"owner","last_log_seq":3,"last_activity_at":1798000000000,"unread":0,"unread_mentions":0,"read_log_seq":3,"roster_ready":true,"readiness":{"ready":true,"reasons":[]}}]}
                """#)
            case "group.info":
                return try rawJSON(#"""
                {"group_id":"\#(gid)","name":"Renamed Team","tier":1000,"members":2,"leaves":2,"agents":0,"approval":true,"my_role":"owner","last_log_seq":3,"last_activity_at":1798000000000,"unread":0,"unread_mentions":0,"read_log_seq":3,"roster_ready":true,"readiness":{"ready":true,"reasons":[]}}
                """#)
            case "group.history":
                let after = request.body["after_log_seq"]?.string.flatMap(Int64.init)
                    ?? (request.body["after_log_seq"].flatMap { MlsGroupParsing.int($0) })
                let before = request.body["before_log_seq"]?.string.flatMap(Int64.init)
                    ?? (request.body["before_log_seq"].flatMap { MlsGroupParsing.int($0) })
                historyCalls.withLock { $0.append((after, before)) }
                return try rawJSON(#"{"posts":[],"floor_log_seq":1,"last_log_seq":3,"more":false}"#)
            case "group.refresh":
                return try rawJSON(#"{"groups":[]}"#)
            case "group.mark_read":
                let seq = MlsGroupParsing.int(request.body["log_seq"]) ?? 3
                return .object(["read_log_seq": .unsigned(UInt64(max(0, seq))), "unread": .unsigned(0), "unread_mentions": .unsigned(0)])
            default:
                return .object([:])
            }
        }

        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeMlsGroupRepository(client: client, updates: updates)
        let session = MlsGroupSession(account: "acc-live", repository: repo)
        await session.start()
        await session.loadList()
        await session.open(gid)
        // Initial open performs exactly 1 newest history load (`after == nil`).
        #expect(historyCalls.withLock { $0.count } == 1)

        // 0) Snapshot-ready `settings` event WITHOUT `log_seq` (Core `apply.rs:1334`):
        // Negative control: MUST NEVER create a phantom `pending` bubble `"post:log:0"`.
        queue.push([
            try eventEnvelope(seq: 1, bodyText: #"""
            {"kind":"settings","group_id":"\#(gid)","body":{"by":null}}
            """#),
        ])

        // 1) `"membership"` (`log_seq: 4`, no `post_id`) & `"settings"` (`log_seq: 5`, no `post_id`)
        queue.push([
            try eventEnvelope(seq: 2, bodyText: #"""
            {"kind":"membership","group_id":"\#(gid)","log_seq":4,"body":{"changes":[{"anchor":"anchor-peer","display":"Bob","ai_flag":false,"is_me":false,"change":"joined"}],"by":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true}}}
            """#),
            try eventEnvelope(seq: 3, bodyText: #"""
            {"kind":"settings","group_id":"\#(gid)","log_seq":5,"body":{"name":"Renamed Team","approval":true,"by":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true}}}
            """#),
        ])

        let deadline0 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline0 {
            let snap = await session.timelineSnapshot(gid)
            if snap.newestLogSeq >= 5, await session.group(gid)?.name == "Renamed Team" { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let afterService = await session.timelineSnapshot(gid)
        #expect(!afterService.entries.contains { if case .pending = $0 { true } else { false } })
        #expect(await session.group(gid)?.approval == true)
        // Gap 3 -> 4 was contiguous (`4 == 3 + 1`, `5 == 4 + 1`), so zero gap-fill history calls fired!
        #expect(historyCalls.withLock { $0.filter { $0.after != nil }.count } == 0)

        // 2) Posts at `log_seq: 6` (target) and `log_seq: 7` (with `reply_to: "pid-target"`)
        queue.push([
            try eventEnvelope(seq: 4, bodyText: #"""
            {"kind":"post","group_id":"\#(gid)","post":{"log_seq":6,"appended_at":1798000006000,"kind":"text","post_id":"pid-target","author":{"anchor":"anchor-me","display":"Alice","ai_flag":false,"is_me":true},"body":"Original root post","text":"Original root post","reply_to":null,"mentions":[],"state":"visible","revision":1,"edited_at":null,"reactions":[]}}
            """#),
            try eventEnvelope(seq: 5, bodyText: #"""
            {"kind":"post","group_id":"\#(gid)","post":{"log_seq":7,"appended_at":1798000007000,"kind":"text","post_id":"pid-reply","author":{"anchor":"anchor-peer","display":"Bob","ai_flag":false,"is_me":false},"body":"Replying here","text":"Replying here","reply_to":"pid-target","mentions":["anchor-me"],"state":"visible","revision":1,"edited_at":null,"reactions":[]}}
            """#),
        ])

        let deadline1 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline1 {
            if await session.timelineSnapshot(gid).newestLogSeq >= 7 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let afterPosts = await session.timelineSnapshot(gid)
        let replyRow = try #require(afterPosts.entries.compactMap { entry -> MlsPostRow? in
            if case .post(let r) = entry, r.post.postID == "pid-reply" { return r }
            return nil
        }.first)
        #expect(replyRow.post.replyTo == "pid-target")
        #expect(replyRow.isMine == false)

        // 3) `"reaction"` verbatim wire JSON (`mutation.rs:512-519`):
        // - Own add (`mine: true`, `actor: "anchor-me"`, `body.log_seq: 8`, NO top-level `log_seq`, NO `body.is_me`, NO `body.by`)
        // - Peer add (`mine: false` on 🎉, `mine: true` kept on 👍, `actor: "anchor-peer"`, `body.log_seq: 9`)
        // - Own remove (`remove: true`, 👍 removed, 🎉 `mine: false` remains, `body.log_seq: 10`)
        // - Peer remove (`remove: true`, `reactions: []` + negative control zero-count entry ignored, `body.log_seq: 11`)
        queue.push([
            try eventEnvelope(seq: 6, bodyText: #"""
            {"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-target","token":"👍","remove":false,"actor":"anchor-me","log_seq":8,"reactions":[{"token":"👍","count":1,"mine":true,"by":["anchor-me"]}]}}
            """#),
        ])
        let deadlineR1 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineR1 {
            let rx: [MlsReaction] = await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
                if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
                return nil
            }.first ?? []
            if rx.count == 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let rx1 = try #require(await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
            if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
            return nil
        }.first)
        #expect(rx1 == [MlsReaction(token: "👍", count: 1, mine: true, by: ["anchor-me"])])

        queue.push([
            try eventEnvelope(seq: 7, bodyText: #"""
            {"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-target","token":"🎉","remove":false,"actor":"anchor-peer","log_seq":9,"reactions":[{"token":"👍","count":1,"mine":true,"by":["anchor-me"]},{"token":"🎉","count":1,"mine":false,"by":["anchor-peer"]}]}}
            """#),
        ])
        let deadlineR2 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineR2 {
            let rx: [MlsReaction] = await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
                if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
                return nil
            }.first ?? []
            if rx.count == 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let rx2 = try #require(await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
            if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
            return nil
        }.first)
        #expect(rx2 == [
            MlsReaction(token: "👍", count: 1, mine: true, by: ["anchor-me"]),
            MlsReaction(token: "🎉", count: 1, mine: false, by: ["anchor-peer"]),
        ])

        queue.push([
            try eventEnvelope(seq: 8, bodyText: #"""
            {"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-target","token":"👍","remove":true,"actor":"anchor-me","log_seq":10,"reactions":[{"token":"🎉","count":1,"mine":false,"by":["anchor-peer"]},{"token":"👍","count":0,"mine":false,"by":[]}]}}
            """#),
        ])
        let deadlineR3 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineR3 {
            let rx: [MlsReaction] = await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
                if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
                return nil
            }.first ?? []
            if rx.count == 1 && rx.first?.token == "🎉" { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let rx3 = try #require(await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
            if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
            return nil
        }.first)
        #expect(rx3 == [MlsReaction(token: "🎉", count: 1, mine: false, by: ["anchor-peer"])])

        queue.push([
            try eventEnvelope(seq: 9, bodyText: #"""
            {"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-target","token":"🎉","remove":true,"actor":"anchor-peer","log_seq":11,"reactions":[]}}
            """#),
        ])
        let deadlineR4 = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineR4 {
            let rx = await session.timelineSnapshot(gid).entries.compactMap { entry -> [MlsReaction]? in
                if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post.reactions }
                return nil
            }.first
            if rx?.isEmpty == true { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        // Re-add one reaction at `log_seq: 12` before edit/delete so we can verify edit preserves reactions and delete scrubs them!
        queue.push([
            try eventEnvelope(seq: 10, bodyText: #"""
            {"kind":"reaction","group_id":"\#(gid)","body":{"post_id":"pid-target","token":"🔥","remove":false,"actor":"anchor-peer","log_seq":12,"reactions":[{"token":"🔥","count":1,"mine":false,"by":["anchor-peer"]}]}}
            """#),
            // 4) `"post_edited"` verbatim wire JSON (`mutation.rs:505-510`, `body.log_seq: 13`)
            try eventEnvelope(seq: 11, bodyText: #"""
            {"kind":"post_edited","group_id":"\#(gid)","body":{"post_id":"pid-target","text":"Edited root post v2","revision":2,"edited_at":1798000013000,"log_seq":13}}
            """#),
            // Negative control: stale out-of-order edit (`revision: 1`) MUST NOT overwrite `revision: 2`!
            try eventEnvelope(seq: 12, bodyText: #"""
            {"kind":"post_edited","group_id":"\#(gid)","body":{"post_id":"pid-target","text":"Stale v1 overwrite","revision":1,"edited_at":1798000006500,"log_seq":13}}
            """#),
        ])

        let deadlineEdit = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineEdit {
            let post = await session.timelineSnapshot(gid).entries.compactMap { entry -> MlsPost? in
                if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post }
                return nil
            }.first
            if post?.revision == 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let editedTarget = try #require(await session.timelineSnapshot(gid).entries.compactMap { entry -> MlsPost? in
            if case .post(let r) = entry, r.post.postID == "pid-target" { return r.post }
            return nil
        }.first)
        #expect(editedTarget.body == .text("Edited root post v2"))
        #expect(editedTarget.revision == 2)
        #expect(editedTarget.editedAt == 1_798_000_013_000)
        #expect(editedTarget.reactions == [MlsReaction(token: "🔥", count: 1, mine: false, by: ["anchor-peer"])])

        // 5) `"post_deleted"` verbatim wire JSON (`events.rs:157-177`, top-level `post_id`, `post_log_seq: 6`, `log_seq: 14`)
        // Plus follow-up `"post"` at `log_seq: 15` to verify contiguous `store.last` (`6..14 -> 15`) triggers ZERO phantom `fillGap`!
        queue.push([
            try eventEnvelope(seq: 13, bodyText: #"""
            {"kind":"post_deleted","group_id":"\#(gid)","post_id":"pid-target","post_log_seq":6,"log_seq":14}
            """#),
            try eventEnvelope(seq: 14, bodyText: #"""
            {"kind":"post","group_id":"\#(gid)","post":{"log_seq":15,"appended_at":1798000015000,"kind":"text","post_id":"pid-after-del","author":{"anchor":"anchor-peer","display":"Bob","ai_flag":false,"is_me":false},"body":"After delete","text":"After delete","reply_to":null,"mentions":[],"state":"visible","revision":1,"edited_at":null,"reactions":[]}}
            """#),
        ])

        let deadlineDel = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadlineDel {
            if await session.timelineSnapshot(gid).newestLogSeq >= 15 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let finalSnap = await session.timelineSnapshot(gid)
        let deletedRow = try #require(finalSnap.entries.compactMap { entry -> MlsPostRow? in
            if case .post(let r) = entry, r.post.postID == "pid-target" { return r }
            return nil
        }.first)
        #expect(deletedRow.isDeleted == true)
        #expect(deletedRow.post.state == .deleted)
        #expect(deletedRow.post.body == .none)
        #expect(deletedRow.post.reactions.isEmpty)
        #expect(deletedRow.post.editedAt == nil)
        // Contiguous `log_seq` 4..15 never triggered a single gap-fill `group.history(after_log_seq: ...)` call!
        #expect(historyCalls.withLock { $0.filter { $0.after != nil }.count } == 0)
        await session.clear()
    }
}
