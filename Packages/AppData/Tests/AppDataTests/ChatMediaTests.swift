// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import Foundation
import Synchronization
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import RamfluxCore
@testable import AppData

private func temporaryRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("rf-media-\(UUID().uuidString)", isDirectory: true) }
private func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

extension WorkerHoldingSuites {
@Suite(.timeLimit(.minutes(1))) struct ChatMediaTests {
    let attachment = AttachmentRecord(id: "msg#1", name: "photo.jpg", mime: "image/jpeg", messageID: "msg", index: 1, size: 700_000, availableUntil: 4_000_000_000)

    @Test func importEnablesOncePollsReadsInChunksAndStoresThePlaintextPrivately() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data((0..<700_000).map { UInt8($0 % 253) })
        let polls = Mutex(0)
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": #expect(request.body == .object(["from_node": .bool(true)])); return .object(["source": .string("node")])
            case "attachment.import.begin":
                #expect(request.body["message_id"] == .string("msg")); #expect(request.body["index"] == .number(1)); #expect(request.body["operation_id"]?.string?.hasPrefix("import:") == true)
                return .object(["import_id": .string("imp"), "generation": .number(1), "state": .string("pending"), "plaintext_length": .number(700_000)])
            case "attachment.import.status":
                let count = polls.withLock { value in value += 1; return value }
                return .object(["import_id": .string("imp"), "generation": .number(1), "state": .string(count < 2 ? "pending" : "ready"), "accepted_through": .number(0), "plaintext_length": .number(700_000)])
            case "attachment.import.read":
                guard case .unsigned(let offset)? = request.body["offset"] else { Issue.record("offset must be unsigned"); return .null }
                #expect(request.body["max_bytes"] == .number(524_288)); #expect(request.body["generation"] == .unsigned(1))
                let end = min(payload.count, Int(offset) + 524_288)
                return .object(["offset": .unsigned(offset), "bytes": .string(base64URL(payload[Int(offset)..<end])), "eof": .bool(end == payload.count)])
            case "attachment.import.finish": return .object(["import_id": .string("imp"), "state": .string("finished")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        guard case .ready(let url) = await repo.download(account: "a", attachment: attachment) else { Issue.record("Import must finish"); return }
        #expect(try Data(contentsOf: url) == payload)
        #expect(url.path.hasPrefix(root.path)); #expect(!url.lastPathComponent.contains("photo"))
        #expect(await repo.mediaState(account: "a", attachment: attachment) == .ready(url))
        #expect(await repo.download(account: "a", attachment: attachment) == .ready(url))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable", "attachment.import.begin", "attachment.import.status", "attachment.import.status", "attachment.import.read", "attachment.import.read", "attachment.import.finish"])
        #expect(await repo.mediaUsage(account: "a").originals == 700_000)
        await repo.purgeAccountMedia(account: "a")
        #expect(await repo.mediaState(account: "a", attachment: attachment) == nil)
    }

    @Test func refusalsBecomeTypedStatesAndExpiredItemsAreNotRequested() async {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let unbounded = AttachmentRecord(id: "msg#1", name: "photo.jpg", mime: "image/jpeg", messageID: "msg", index: 1)
        let cases: [(String, AttachmentRecord, MediaTransferState)] = [
            ("attachment_deleted", attachment, .removed), ("retirement_pending", attachment, .removed), ("not_grantee", attachment, .notAvailable),
            ("integrity_failed", attachment, .failed(.typedRefusal("integrity_failed"), retryable: true)), ("disk_full", attachment, .failed(.typedRefusal("disk_full"), retryable: true)),
            ("cancelled", attachment, .idle), ("expired", unbounded, .expired),
        ]
        for (code, item, expected) in cases {
            let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
                if request.method == "attachment.enable" { return .object([:]) }
                throw CoreFailure(code: 9, effect: .none, typedName: code)
            }
            let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
            await repo.media.openAccount("a")
            #expect(await repo.download(account: "a", attachment: item) == expected, "\(code)")
        }
        let silent = ProxyTransport { _ in Issue.record("An expired item must not reach the SDK"); return .null }
        let repo = NativeChatRepository(client: RamfluxClient(transport: silent), updates: NativeUpdateSource(client: RamfluxClient(transport: silent)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let old = AttachmentRecord(id: "o#0", name: "old.pdf", mime: "application/pdf", messageID: "o", index: 0, availableUntil: 1)
        #expect(await repo.download(account: "a", attachment: old) == .expired)
    }

    @Test func anExpiredImportLeaseInsideTheWindowRestartsOnceUnderANewKey() async {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let enables = Mutex(0)
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": enables.withLock { $0 += 1 }; return .object([:])
            // The attachment is still within its window (availableUntil in the future), so `expired` is the 1-hour handle lease.
            case "attachment.import.begin": throw CoreFailure(code: 9, effect: .none, typedName: "expired")
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        #expect(await repo.download(account: "a", attachment: attachment) == .failed(.typedRefusal("expired"), retryable: true))
        let keys = transport.calls.withLock { $0 }.filter { $0.method == "attachment.import.begin" }.compactMap { $0.body["operation_id"]?.string }
        let base = "import:" + MediaStore.hash("msg") + ":1"
        #expect(keys == [base, base + ":1"])
        // `large_attachments` enables once more and tries again before it is shown.
        let gated = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            if request.method == "attachment.enable" { return .object([:]) }
            throw CoreFailure(code: 9, effect: .none, typedName: "large_attachments")
        }
        let second = NativeChatRepository(client: RamfluxClient(transport: gated), updates: NativeUpdateSource(client: RamfluxClient(transport: gated)), mediaRoot: root, pause: { _ in })
        await second.media.openAccount("a")
        #expect(await second.download(account: "a", attachment: attachment) == .failed(.typedRefusal("large_attachments"), retryable: true))
        #expect(gated.calls.withLock { $0 }.map(\.method) == ["attachment.enable", "attachment.import.begin", "attachment.enable", "attachment.import.begin"])
    }

    @Test func aRepeatedEnableCountsAsEnabled() async {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            if request.method == "attachment.enable" { throw CoreFailure(code: 9, effect: .none, typedName: "duplicate_operation") }
            throw CoreFailure(code: 9, effect: .none, typedName: "not_grantee")
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        #expect(await repo.download(account: "a", attachment: attachment) == .notAvailable)
    }

    @Test func sendStreamsPreparesWithTheBlake3DigestThenSendsOneMessage() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<600_000).map { UInt8($0 % 251) })
        var digest = BLAKE3(); digest.update(bytes)
        let expected = digest.hex()
        let received = Mutex(Data())
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin":
                #expect(request.body["kind"] == .string("dm")); #expect(request.body["peer"] == .string("c")); #expect(request.body["file_name"] == .string("IMG_1.jpg"))
                #expect(request.body["mime"] == .string("image/jpeg")); #expect(request.body["operation_id"] == .string("send-op:0")); #expect(request.operationID?.rawValue == "send-op:0")
                return .object(["prepare_id": .string("p1"), "generation": .number(1), "max_chunk": .number(524_288), "state": .string("accepting")])
            case "attachment.prepare.chunk":
                guard let text = request.body["data_base64"]?.string, !text.contains(where: { "+/=".contains($0) }), let data = ChatMediaEngine.base64URL(text) else { Issue.record("chunk must be unpadded base64url"); return .null }
                #expect(request.body["offset"] == .unsigned(UInt64(received.withLock { $0.count })))
                received.withLock { $0.append(data) }
                return .object(["accepted_through": .number(0)])
            case "attachment.prepare.finish":
                #expect(request.body["plaintext_length"] == .unsigned(600_000)); #expect(request.body["plaintext_digest"] == .string(expected))
                // The staged item's metadata travels with finish: size together, duration as a decimal string, unpadded base64url preview.
                #expect(request.body["width"] == .number(2_560)); #expect(request.body["height"] == .number(1_920)); #expect(request.body["animated"] == .bool(false))
                #expect(request.body["duration_ms"] == .string("1500"))
                #expect(request.body["thumbnail"] == .object(["mime_type": .string("image/jpeg"), "width": .number(320), "height": .number(240), "encoded_image_base64": .string(base64URL(Data([0xFF, 0xD8, 0xFB, 0xFF, 0xD9])))]))
                return .object(["state": .string("staged")])
            case "conversation.send":
                #expect(request.body["prepares"] == .array([.object(["prepare_id": .string("p1")])])); #expect(request.body["text"] == .string("Caption"))
                #expect(request.operationID?.rawValue == "send-op")
                return .object(["message_id": .string("event"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("staged-1")
        try bytes.write(to: file)
        let outside = root.appendingPathComponent("elsewhere"); try bytes.write(to: outside)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [MediaUpload(file: outside, fileName: "x", mime: "image/jpeg")], operationID: "send-op") == .failure(.invalidInput))
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [MediaUpload(file: file, fileName: "IMG_1.jpg", mime: "image/jpeg", metadata: MediaMetadata(width: 2_560, height: 1_920, durationMs: 1_500, animated: false, thumbnail: .init(width: 320, height: 240, jpeg: Data([0xFF, 0xD8, 0xFB, 0xFF, 0xD9]))))], operationID: "send-op") == .success([SendOutcome(messageID: "event", state: .submitted)]))
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
        #expect(received.withLock { $0 } == bytes)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func uploadSnapshotsDriveDeterminateProgressAndPauseReachesEveryPrepare() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let release = DispatchSemaphore(value: 0)
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p" + String(request.body["operation_id"]?.string?.last ?? "?")), "generation": .number(1), "state": .string("staged")])
            case "attachment.transfer.pause", "attachment.transfer.resume": return .object(["prepare_id": request.body["prepare_id"] ?? .null, "paused": .bool(request.method.hasSuffix("pause"))])
            case "conversation.send":
                // The upload runs inside this call; it ends when the test lets it.
                release.wait()
                return .object(["message_id": .string("m1"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let ticks = Mutex(0)
        let start = ContinuousClock.now
        let engine = ChatMediaEngine(gateway: ProxyGateway(proxy: SDKProxy(client: RamfluxClient(transport: transport))), store: MediaStore(base: root),
                                     clock: { start + .seconds(ticks.withLock { value in value += 1; return value }) })
        await engine.openAccount("a")
        let outbox = MediaStore(base: root).outbox("a"); try MediaStore(base: root).prepare(outbox)
        let items = try (0..<2).map { index in
            let file = outbox.appendingPathComponent("f\(index)"); try Data(count: 1_000).write(to: file)
            return MediaUpload(file: file, fileName: "IMG_\(index).jpg", mime: "image/jpeg")
        }
        var updates = await engine.progressUpdates(account: "a", conversation: "c").makeAsyncIterator()
        let sending = Task { await engine.send("a", conversation: "c", groupID: nil, caption: "", items: items, operationID: "op") }
        func next(_ wanted: (OutboxEntry.Progress) -> Bool) async -> OutboxEntry.Progress? {
            while let update = await updates.next() { if wanted(update.progress) { return update.progress } }
            return nil
        }
        // Indeterminate until the first snapshot.
        #expect(await next { if case .uploading = $0 { true } else { false } } == .uploading(nil, tiles: [.init(fraction: nil), .init(fraction: nil)]))
        func snapshot(_ prepare: String, uploaded: Int, total: Int = 1_032, phase: String = "uploading", generation: Int = 1) -> JSONValue {
            .object(["direction": .string("upload"), "prepare_id": .string(prepare), "generation": .number(Double(generation)), "phase": .string(phase), "message_id": .string("m1"),
                     "total_bytes": .number(Double(total)), "uploaded_bytes": .number(Double(uploaded)), "unique_bytes": .number(Double(uploaded))])
        }
        // A prepare without a snapshot counts with its plaintext size: 516 of 1,032 + 1,000.
        await engine.transferChanged(snapshot("p0", uploaded: 516))
        #expect(await next { _ in true } == .uploading(516.0 / 2_032.0, tiles: [.init(fraction: 0.5), .init(fraction: nil)]))
        // A stale lower count within the generation never moves the bar back.
        await engine.transferChanged(snapshot("p0", uploaded: 100))
        #expect(await next { _ in true } == .uploading(516.0 / 2_032.0, tiles: [.init(fraction: 0.5), .init(fraction: nil)]))
        // Pause reaches every prepare of the send; the SDK's paused phase marks the item.
        #expect(await engine.setPaused("a", operationID: "op", paused: true))
        #expect(transport.calls.withLock { $0 }.filter { $0.method == "attachment.transfer.pause" }.map { $0.body["prepare_id"] } == [.string("p0"), .string("p1")])
        await engine.transferChanged(snapshot("p1", uploaded: 0, phase: "paused"))
        // The real ciphertext total of the second item lowers the exact fraction; the shown one holds.
        #expect(await next { _ in true } == .uploading(516.0 / 2_032.0, tiles: [.init(fraction: 0.5), .init(fraction: 0, paused: true)]))
        #expect(await engine.setPaused("a", operationID: "op", paused: false))
        release.signal()
        #expect(await sending.value == .success(SendOutcome(messageID: "m1", state: .submitted)))
        // Once the send has ended, pause has nothing to reach.
        #expect(!(await engine.setPaused("a", operationID: "op", paused: true)))
    }

    @Test func aPausedUploadLetsLaterMessagesGoAndIsSentWhenResumed() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let release = DispatchSemaphore(value: 0)
        let sent = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p0"), "generation": .number(1), "state": .string("staged")])
            case "attachment.transfer.pause", "attachment.transfer.resume": return .object(["prepare_id": .string("p0"), "paused": .bool(request.method.hasSuffix("pause"))])
            case "conversation.send":
                let operation = request.operationID?.rawValue ?? ""
                // The media upload runs inside its call until the test lets it end; text goes at once.
                if request.body["prepares"] != nil { release.wait() }
                sent.withLock { $0.append(operation) }
                return .object(["message_id": .string("m-" + operation), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("video"); try Data(count: 64).write(to: file)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "clip.mp4", mime: "video/mp4")], operationID: "media") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        // While the upload runs, a text keeps its place behind it.
        #expect(await repo.enqueue(account: "a", conversation: "c", text: "first", operationID: "text-1") == .success([]))
        #expect(sent.withLock { $0 }.isEmpty)
        // Paused: the queue goes on with the waiting text, and a later text goes at once.
        #expect(await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "media", paused: true)?.paused == true)
        #expect(await media.value == .success([SendOutcome(messageID: "m-text-1", state: .submitted)]))
        #expect(await repo.enqueue(account: "a", conversation: "c", text: "second", operationID: "text-2") == .success([SendOutcome(messageID: "m-text-2", state: .submitted)]))
        let waiting = await repo.outbox(account: "a", conversation: "c")
        #expect(waiting.map(\.operationID) == ["media"]); #expect(waiting.first?.paused == true); #expect(waiting.first?.state == .sending)
        // Resumed, the same upload finishes on its own; the chat hears that it ended and what it admitted.
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "media", paused: false)
        release.signal()
        while let update = await progress.next() { if update.isEnd { #expect(update.ended == SendOutcome(messageID: "m-media", state: .submitted)); break } }
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
        #expect(sent.withLock { $0 } == ["text-1", "text-2", "media"])
        #expect(transport.calls.withLock { $0 }.filter { $0.method.hasPrefix("attachment.transfer.") }.map(\.method) == ["attachment.transfer.pause", "attachment.transfer.resume"])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func mediaSendsBeyondTheLaneWaitCancellablyForASlot() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let release = DispatchSemaphore(value: 0)
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p-" + (request.body["operation_id"]?.string ?? "")), "generation": .number(1), "state": .string("staged")])
            case "attachment.prepare.status": return .object(["prepare_id": request.body["prepare_id"] ?? .null, "generation": .number(1), "state": .string("accepted")])
            case "attachment.prepare.cancel": return .object(["prepare_id": request.body["prepare_id"] ?? .null, "generation": .number(1), "state": .string("fenced")])
            case "conversation.send":
                release.wait()
                return .object(["message_id": .string("m"), "conversation_id": request.body["conversation_id"] ?? .null, "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let engine = ChatMediaEngine(gateway: ProxyGateway(proxy: SDKProxy(client: RamfluxClient(transport: transport))), store: MediaStore(base: root), laneLimit: 1)
        await engine.openAccount("a")
        let store = MediaStore(base: root); try store.prepare(store.outbox("a"))
        func item(_ name: String) throws -> [MediaUpload] {
            let file = store.outbox("a").appendingPathComponent(name); try Data(count: 8).write(to: file)
            return [MediaUpload(file: file, fileName: name + ".bin", mime: "application/octet-stream")]
        }
        func sends() -> Int { transport.calls.withLock { $0 }.filter { $0.method == "conversation.send" }.count }
        func waitForLane(_ count: Int, sends expected: Int) async throws {
            await waitUntil { await engine.laneWaiting == count && sends() == expected }
            try #require(await engine.laneWaiting == count)
            try #require(sends() == expected)
        }
        let (oneItem, twoItem, threeItem) = (try item("one"), try item("two"), try item("three"))
        let first = Task { await engine.send("a", conversation: "c", groupID: nil, caption: "", items: oneItem, operationID: "one") }
        let second = Task { await engine.send("a", conversation: "d", groupID: nil, caption: "", items: twoItem, operationID: "two") }
        // One send holds the only slot; the other waits before `conversation.send`. Its request is
        // sealed, so it is no longer cancelled locally: its cancel is a delete for everyone, which
        // ends the wait with nothing issued.
        try await waitForLane(1, sends: 1)
        let third = Task { await engine.send("a", conversation: "e", groupID: nil, caption: "", items: threeItem, operationID: "three") }
        try await waitForLane(2, sends: 1)
        #expect(!(await engine.requestCancel("a", operationID: "three")))
        await engine.markDeleteRequested("a", operationID: "three")
        #expect(await third.value == .failure(.typedRefusal(OutboxEntry.userDeleted)))
        #expect(transport.calls.withLock { $0 }.filter { $0.method == "conversation.send" }.allSatisfy { $0.operationID?.rawValue != "three" })
        // The slot passes on when the holder ends.
        release.signal()
        try await waitForLane(0, sends: 2)
        release.signal()
        #expect(await first.value == .success(SendOutcome(messageID: "m", state: .submitted)))
        #expect(await second.value == .success(SendOutcome(messageID: "m", state: .submitted)))
        #expect(sends() == 2)
    }

    @Test func forwardDerivesPreviewAndMetadataFromTheBytesAndRelaysNothingTheOriginalDeclared() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        // A real 400 x 300 PNG, declared by its sender as 1200 x 800 and animated with a preview of its own.
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(encoded as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil); #expect(CGImageDestinationFinalize(destination))
        let picture = encoded as Data
        // Not media at all, declared as a video with a duration and a preview.
        let payload = Data("not a video".utf8)
        let preview = Data([0x52, 0x49, 0x46, 0x46, 0x01, 0x02])
        let finishes = Mutex<[JSONValue]>([])
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.import.begin": return .object(["import_id": .string(request.body["index"] == .number(0) ? "imp-0" : "imp-n"), "generation": .number(1), "state": .string("ready"),
                                                            "plaintext_length": .number(Double(request.body["index"] == .number(0) ? picture.count : payload.count))])
            case "attachment.import.read":
                let bytes = request.body["import_id"] == .string("imp-0") ? picture : payload
                return .object(["offset": .unsigned(0), "bytes": .string(base64URL(bytes)), "eof": .bool(true)])
            case "attachment.import.finish": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p" + String(request.body["operation_id"]?.string?.last ?? "?")), "generation": .number(1), "state": .string("accepting")])
            case "attachment.prepare.chunk": return .object([:])
            case "attachment.prepare.finish": finishes.withLock { $0.append(request.body) }; return .object([:])
            case "conversation.send": return .object(["message_id": .string("fwd"), "conversation_id": .string("target"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let image = AttachmentRecord(id: "msg#0", name: "loop.png", mime: "image/png", messageID: "msg", conversationID: "source", index: 0, size: Int64(picture.count),
                                     thumbnail: AttachmentThumbnail(mime: "image/webp", width: 240, height: 160, data: preview), availableUntil: 4_000_000_000,
                                     width: 1_200, height: 800, animated: true)
        let video = AttachmentRecord(id: "msg#1", name: "clip.mp4", mime: "video/mp4", messageID: "msg", conversationID: "source", index: 1, size: Int64(payload.count),
                                     thumbnail: AttachmentThumbnail(mime: "image/jpeg", width: 160, height: 90, data: preview), availableUntil: 4_000_000_000,
                                     width: 1_280, height: 720, durationMs: 30_500)
        let file = AttachmentRecord(id: "msg#2", name: "notes.txt", mime: "text/plain", messageID: "msg", conversationID: "source", index: 2, size: Int64(payload.count), availableUntil: 4_000_000_000)
        #expect(await repo.forward(account: "a", text: "", attachments: [image, video, file], to: "target", groupID: nil, operationID: "forward") == .success([SendOutcome(messageID: "fwd", state: .submitted)]))
        let bodies = finishes.withLock { $0 }
        try #require(bodies.count == 3)
        // The picture's own size and a preview drawn again on this device; the declared ones are not relayed.
        #expect(bodies[0]["width"] == .number(400)); #expect(bodies[0]["height"] == .number(300)); #expect(bodies[0]["animated"] == .bool(false))
        let thumbnail = try #require(bodies[0]["thumbnail"])
        #expect(thumbnail["mime_type"] == .string("image/jpeg")); #expect(thumbnail["width"] == .number(320)); #expect(thumbnail["height"] == .number(240))
        #expect(thumbnail["encoded_image_base64"] != .string(base64URL(preview)))
        // Bytes the extractor cannot read carry nothing, whatever the original declared.
        for key in ["width", "height", "duration_ms", "animated", "thumbnail"] { #expect(bodies[1][key] == nil); #expect(bodies[2][key] == nil) }
    }

    @Test func sendRefusalsThatARetryCannotFixAreTyped() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            if request.method == "attachment.enable" { return .object([:]) }
            throw CoreFailure(code: 9, effect: .none, typedName: "recipient_limit")
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("f"); try Data([1]).write(to: file)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: "g", caption: "", items: [MediaUpload(file: file, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op") == .success([]))
        #expect(await repo.outbox(account: "a", conversation: "c").first?.state == .failed(.typedRefusal("recipient_limit")))
        // A definite refusal keeps the staged file until the user discards the entry.
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await repo.discardOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func expiredPreparesArePreparedOnceMoreUnderANewKeyAndLargeAttachmentsEnablesAgain() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            if request.method == "attachment.enable" { return .object([:]) }
            throw CoreFailure(code: 9, effect: .none, typedName: request.body["file_name"] == .string("late.bin") ? "expired" : "large_attachments")
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let late = outbox.appendingPathComponent("late"); try Data([1]).write(to: late)
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: late, fileName: "late.bin", mime: "application/octet-stream")], operationID: "op")
        let entry = try #require(await repo.outbox(account: "a", conversation: "c").first)
        #expect(entry.state == .failed(.typedRefusal("expired"))); #expect(entry.reprepared); #expect(entry.operationID != "op")
        #expect(transport.calls.withLock { $0 }.filter { $0.method == "attachment.prepare.begin" }.compactMap { $0.body["operation_id"]?.string } == ["op:0", entry.operationID + ":0"])
        let gated = outbox.appendingPathComponent("gated"); try Data([2]).write(to: gated)
        _ = await repo.enqueueMedia(account: "a", conversation: "d", groupID: nil, caption: "", items: [MediaUpload(file: gated, fileName: "gated.bin", mime: "application/octet-stream")], operationID: "op2")
        #expect(await repo.outbox(account: "a", conversation: "d").first?.state == .failed(.typedRefusal("large_attachments")))
        // The account was enabled by the first send; the refusal makes it enable again before the one retry.
        #expect(transport.calls.withLock { $0 }.suffix(3).map(\.method) == ["attachment.prepare.begin", "attachment.enable", "attachment.prepare.begin"])
    }

    @Test func revokeRetiresGrantsAndErasedRowsDropLocalCopies() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.revoke": #expect(request.body == .object(["message_id": .string("msg")])); return .object(["state": .string("relay_erased")])
            case "account.status": return .object(["device_id": .string("device-me")])
            case "message.read": return .object(["schema": .string("ramflux.message.read_model.v1"), "conversation_id": .string("c"), "messages": .array([
                .object(["id": .string("gone"), "conversation_id": .string("c"), "state": .string("tombstone"), "kind": .string("tombstone"), "erasure": .object(["scope": .string("everyone")])]),
            ]), "next_before": .null])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let store = MediaStore(base: root)
        try store.prepare(store.conversation("a", "c"))
        for message in ["msg", "gone"] { try Data([1, 2]).write(to: store.file("a", conversation: "c", message: message, index: 0)) }
        guard case .success = await repo.revokeMedia(account: "a", message: "msg") else { Issue.record("Revoke must succeed"); return }
        #expect(store.existing("a", AttachmentRecord(id: "msg#0", name: "", messageID: "msg", conversationID: "c")) == nil)
        _ = await repo.messages(account: "a", conversation: "c", before: nil)
        #expect(store.existing("a", AttachmentRecord(id: "gone#0", name: "", messageID: "gone", conversationID: "c")) == nil)
    }

    @Test func policyNeverDownloadsForStrangersAndCapsGroupsAndCellular() {
        let image = AttachmentRecord(id: "i", name: "", mime: "image/jpeg", size: 3_000_000)
        let file = AttachmentRecord(id: "f", name: "", mime: "application/pdf", size: 20_000_000)
        #expect(!MediaPolicy.autoDownload(image, sender: .untrusted, network: .wifi))
        #expect(MediaPolicy.autoDownload(image, sender: .contact, network: .wifi))
        #expect(MediaPolicy.autoDownload(image, sender: .contact, network: .cellular))
        #expect(!MediaPolicy.autoDownload(image, sender: .contact, network: .constrained))
        #expect(MediaPolicy.autoDownload(file, sender: .contact, network: .wifi))
        #expect(!MediaPolicy.autoDownload(file, sender: .group, network: .wifi))
        #expect(!MediaPolicy.autoDownload(image, sender: .group, network: .cellular))
    }

    @Test func groupMediaPreparesForTheGroupIDAndSendsToTheConversation() async throws {
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin":
                #expect(request.body["kind"] == .string("group")); #expect(request.body["group_id"] == .string("group-9")); #expect(request.body["peer"] == nil)
                return .object(["prepare_id": .string("p"), "generation": .number(1), "state": .string("staged")])
            case "conversation.send":
                #expect(request.body["conversation_id"] == .string("conv-1")); #expect(request.body["group_id"] == .string("group-9"))
                return .object(["message_id": .string("m"), "conversation_id": .string("conv-1"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, pause: { _ in })
        await repo.media.openAccount("a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("g"); try Data([1]).write(to: file)
        #expect(await repo.enqueueMedia(account: "a", conversation: "conv-1", groupID: "group-9", caption: "", items: [MediaUpload(file: file, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op") == .success([SendOutcome(messageID: "m", state: .submitted)]))
    }
}
}
