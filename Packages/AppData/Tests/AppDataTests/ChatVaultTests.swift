// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Testing
import Foundation
import CryptoKit
import Synchronization
import RamfluxCore
@testable import AppData

/// Keys held in memory instead of the keychain (the test host has no keychain entitlement).
final class MemoryVaultKeys: ChatVaultKeys {
    let keys = Mutex<[String: SymmetricKey]>([:])
    func key(account: String, sealedFile: URL) async throws -> SymmetricKey {
        keys.withLock { stored in
            if let key = stored[account], FileManager.default.fileExists(atPath: sealedFile.path) { return key }
            let key = SymmetricKey(size: .bits256); stored[account] = key; return key
        }
    }
    func remove(account: String) async { _ = keys.withLock { $0.removeValue(forKey: account) } }
    var count: Int { keys.withLock { $0.count } }
}

final class RecordingAssertion: MediaBackgroundAssertion {
    let log = Mutex<[String]>([])
    private struct Token: MediaBackgroundToken { let owner: RecordingAssertion; func end() async { owner.log.withLock { $0.append("end") } } }
    func begin(_ name: String) async -> any MediaBackgroundToken { log.withLock { $0.append(name) }; return Token(owner: self) }
}

@Suite(.timeLimit(.minutes(1))) struct ChatVaultTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-vault-\(UUID().uuidString)", isDirectory: true)

    private func repository(_ transport: ProxyTransport, keys: MemoryVaultKeys, pause: @escaping @Sendable (Int) async throws -> Void = { _ in }) -> NativeChatRepository {
        NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root.appendingPathComponent("media"),
                             vaultRoot: root.appendingPathComponent("vault"), vaultKeys: keys, pause: pause)
    }

    @Test func unsentTextMediaAndDraftsAreSealedRestoredAfterRelaunchAndResumedWithTheirKeys() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeys()
        let online = Mutex(false)
        let calls = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            calls.withLock { $0.append(request.method + "@" + (request.operationID?.rawValue ?? "")) }
            guard online.withLock({ $0 }) else { throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p"), "generation": .number(1), "state": .string("staged")])
            case "conversation.send": return .object(["message_id": .string("m-" + (request.operationID?.rawValue ?? "")), "conversation_id": request.body["conversation_id"] ?? .null, "delivery_state": .string("submitted")])
            case "attachment.transfer.list": return .object(["transfers": .array([])])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let first = repository(transport, keys: keys)
        #expect(await first.enqueue(account: "a", conversation: "c", text: "secret words", operationID: "text-op") == .success([]))
        let outbox = try #require(await first.mediaOutbox(account: "a"))
        let staged = outbox.appendingPathComponent("staged"); try Data("pixels".utf8).write(to: staged)
        #expect(await first.enqueueMedia(account: "a", conversation: "g", groupID: "g", caption: "look", items: [MediaUpload(file: staged, fileName: "IMG_1.jpg", mime: "image/jpeg")], operationID: "media-op") == .success([]))
        await first.saveDraft(account: "a", conversation: "c", text: "half typed")
        await first.sealForLock(account: "a")

        // Nothing readable on disk: one sealed file, no plaintext.
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("vault"), includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let sealed = try Data(contentsOf: try #require(files.first))
        for secret in ["secret words", "half typed", "look", "IMG_1"] { #expect(sealed.range(of: Data(secret.utf8)) == nil) }
        #expect(try root.appendingPathComponent("vault").resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // A new process restores everything after unlock and resumes with the original keys.
        let second = repository(transport, keys: keys)
        #expect(await second.draft(account: "a", conversation: "c") == "half typed")
        let restored = await second.outbox(account: "a", conversation: "g")
        #expect(restored.map(\.operationID) == ["media-op"]); #expect(restored.first?.media.first?.file.lastPathComponent == "staged"); #expect(restored.first?.groupID == "g")
        online.withLock { $0 = true }
        let admitted = await second.resumeAfterUnlock(account: "a")
        #expect(Set(admitted.map(\.messageID)) == ["m-text-op", "m-media-op"])
        #expect(calls.withLock { $0 }.filter { $0.hasPrefix("conversation.send") }.suffix(2).sorted() == ["conversation.send@media-op", "conversation.send@text-op"])
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(await second.outbox(account: "a", conversation: "c").isEmpty)

        // Sent and discarded state leaves the vault; the purge erases the rest with its key.
        await second.saveDraft(account: "a", conversation: "c", text: "")
        await second.sealForLock(account: "a")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("vault").path)) ?? []).isEmpty)
        await second.saveDraft(account: "a", conversation: "c", text: "again")
        await second.sealForLock(account: "a")
        await second.purgeAccount(account: "a")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("vault").path)) ?? []).isEmpty)
        #expect(keys.count == 0)
        #expect(await repository(transport, keys: keys).draft(account: "a", conversation: "c") == "")
    }

    @Test func aPausedUploadStaysPausedAcrossRelaunchUntilTheUserResumesIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeys()
        let online = Mutex(false)
        let calls = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            calls.withLock { $0.append(request.method) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p-" + (request.operationID?.rawValue ?? "")), "generation": .number(1), "state": .string("staged")])
            case "attachment.transfer.list":
                return .object(["transfers": .array([.object(["prepare_id": .string("p-op:0"), "paused": .bool(false), "total_bytes": .number(2_000), "unique_bytes": .number(500)])])])
            case "conversation.send":
                guard online.withLock({ $0 }) else { throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
                return .object(["message_id": .string("m"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let first = repository(transport, keys: keys)
        let outbox = try #require(await first.mediaOutbox(account: "a"))
        let staged = outbox.appendingPathComponent("big"); try Data(count: 1_900).write(to: staged)
        #expect(await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: staged, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") == .success([]))
        // Not uploading in this process (it went offline): the pause is only the user's sealed choice.
        let paused = try #require(await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true))
        #expect(paused.paused); #expect(paused.prepareIDs == ["p-op:0"]); #expect(!calls.withLock { $0 }.contains("attachment.transfer.pause"))
        await first.sealForLock(account: "a")

        // After a relaunch and unlock the entry is still paused, shows the listed fraction and is not sent.
        online.withLock { $0 = true }
        let second = repository(transport, keys: keys)
        #expect(await second.resumeAfterUnlock(account: "a").isEmpty)
        let restored = try #require(await second.outbox(account: "a", conversation: "c").first)
        #expect(restored.paused); #expect(restored.resumable); #expect(restored.progress == .uploading(0.25))
        #expect(await second.flushOutbox(account: "a", conversation: "c").isEmpty)
        #expect(calls.withLock { $0 }.filter { $0 == "conversation.send" }.count == 1)
        // Resume sends it with the same key.
        #expect(await second.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: false)?.paused == false)
        #expect(await second.outbox(account: "a", conversation: "c").isEmpty)
        #expect(calls.withLock { $0 }.filter { $0 == "conversation.send" }.count == 2)
    }

    /// Polls until `condition` holds (bounded), for steps that end in a task the test does not await.
    private func eventually(_ condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()), ContinuousClock.now < deadline { await Task.yield() }
        try #require(await condition())
    }
    private func methods(_ transport: ProxyTransport, _ method: String) -> [CoreRequest] { transport.calls.withLock { $0 }.filter { $0.method == method } }
    private func stage(_ repo: NativeChatRepository, _ name: String = "big") async throws -> URL {
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent(name); try Data(count: 2_000).write(to: file)
        return file
    }
    private func snapshot(_ phase: String, message: String? = nil, uploaded: Double = 500) -> JSONValue {
        var body: [String: JSONValue] = ["direction": .string("upload"), "prepare_id": .string("p-op:0"), "generation": .number(1), "phase": .string(phase), "total_bytes": .number(2_032), "uploaded_bytes": .number(uploaded)]
        if let message { body["message_id"] = .string(message) }
        return .object(body)
    }

    @Test func aLockDuringAnUploadIsResumedAfterUnlockAndATextSentMeanwhileIsDelivered() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
        // The lock drains the running send: its call ends with an unknown outcome. The replay after unlock runs until the test lets it end.
        peer.sends.withLock { $0 = [{ first.wait(); throw CoreFailure(code: 30, effect: .unknown, operationID: "op") },
                                    { second.wait(); return .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        // At unlock the drained upload is listed paused; later checks find it running.
        peer.listPaused.withLock { $0 = [true, false] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        let file = try await stage(repo)
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        try await eventually { peer.mediaSends == 1 }
        await repo.sealForLock(account: "a")
        first.signal()
        #expect(await media.value == .success([]))
        #expect(FileManager.default.fileExists(atPath: file.path))

        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        try await eventually { peer.mediaSends == 2 }
        // The upload the lock left paused was resumed before the replay.
        #expect(methods(transport, "attachment.transfer.resume").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        // A text sent now waits behind the replay.
        #expect(await repo.enqueue(account: "a", conversation: "c", text: "meanwhile", operationID: "text-1") == .success([]))
        #expect(peer.texts.withLock { $0 }.isEmpty)
        // The SDK started the replay paused (the user never paused it): it is resumed, and the text goes.
        await repo.transferChanged(snapshot("paused"))
        #expect(methods(transport, "attachment.transfer.resume").count == 2)
        #expect(await unlock.value == [SendOutcome(messageID: "m-text-1", state: .submitted)])
        #expect(peer.texts.withLock { $0 } == ["text-1"])
        let waiting = try #require(await repo.outbox(account: "a", conversation: "c").first)
        #expect(waiting.operationID == "op"); #expect(!waiting.paused); #expect(waiting.state == .sending)
        second.signal()
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(methods(transport, "attachment.transfer.pause").isEmpty)
    }

    @Test func aUserPauseIsNeverResumedByThePausedSnapshotItCauses() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); return .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await repo.transferChanged(snapshot("paused"))
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: false)
        gate.signal()
        #expect(await media.value == .success([]))
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
    }

    @Test func aReplayRefusedBecauseItsUploadNeverStoppedIsPreparedOnceMoreUnderANewKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "upload_rejected") },
                                    { .object(["message_id": .string("m-new"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        let file = try await stage(repo)
        let admitted = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op")
        #expect(admitted == .success([SendOutcome(messageID: "m-new", state: .submitted)]))
        // The refused prepares were cancelled; the second send used a new key and prepared again.
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        let keys = methods(transport, "attachment.prepare.begin").compactMap { $0.body["operation_id"]?.string }
        #expect(keys.count == 2); #expect(keys.first == "op:0"); #expect(keys.last != "op:0")
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
    }

    @Test func aReplayOfAnUploadThatOutlivedItsCallWaitsForItInsteadOfFailing() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        // Back from the background: the suspended call ended, the upload went on, and the replay is a live twin until it ends.
        let twin: @Sendable () throws -> JSONValue = { throw CoreFailure(code: 1, effect: .none, typedName: "OperationReconciliationRequired") }
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }, twin, twin,
                                    { .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        let file = try await stage(repo)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") == .success([]))
        #expect(await repo.outbox(account: "a", conversation: "c").first?.state == .queued)
        #expect(await repo.resumeAfterUnlock(account: "a") == [SendOutcome(messageID: "m-op", state: .submitted)])
        #expect(peer.mediaSends == 4)
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
    }

    @Test func aSuccessThatLandsWhileSealedIsReconciledWithTheSameKeyAfterUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        let sent: @Sendable () throws -> JSONValue = { .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }
        peer.sends.withLock { $0 = [{ gate.wait(); return try sent() }, sent] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        try await eventually { peer.mediaSends == 1 }
        await repo.sealForLock(account: "a")
        gate.signal()
        _ = await media.value
        // Dropped while sealed, but the staged file is still there: after a relaunch the entry is queued, never "not sent".
        let relaunched = repository(transport, keys: keys)
        #expect(await relaunched.outbox(account: "a", conversation: "c").first?.state == .queued)
        #expect(await relaunched.resumeAfterUnlock(account: "a") == [SendOutcome(messageID: "m-op", state: .submitted)])
        #expect(methods(transport, "conversation.send").last?.operationID?.rawValue == "op")
        #expect(await relaunched.outbox(account: "a", conversation: "c").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Delete for everyone while sending

    /// Everything a finished delete for everyone must have done: scope-everyone delete and revoke of
    /// the message, no staged file, no entry left in memory or in the sealed vault, and nothing sent
    /// on its way.
    private func expectDeleted(_ transport: ProxyTransport, _ peer: MediaPeer, _ file: URL, message: String, keys: MemoryVaultKeys) async {
        let deletes = methods(transport, "conversation.delete")
        #expect(deletes.last?.body["scope"] == .string("everyone")); #expect(deletes.last?.body["message_id"] == .string(message))
        #expect(methods(transport, "attachment.revoke").last?.body["message_id"] == .string(message))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await repository(transport, keys: keys).outbox(account: "a", conversation: "c").isEmpty)
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
    }
    /// A send that was never delivered: the row and its staged file went with no delete, no revoke
    /// and no replay of the send.
    private func expectRemovedWithoutDelete(_ transport: ProxyTransport, _ peer: MediaPeer, _ file: URL, keys: MemoryVaultKeys, sends: Int = 1) async {
        #expect(methods(transport, "conversation.send").count == sends)
        #expect(methods(transport, "conversation.delete").isEmpty); #expect(methods(transport, "attachment.revoke").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await repository(transport, keys: keys).outbox(account: "a", conversation: "c").isEmpty)
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
    }
    /// A delete that cannot be decided: the row stays as "not deleted" with the sealed deleting mark,
    /// nothing was replayed or delivered, and no delete was sent.
    private func expectNotDeleted(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer, sends: Int = 1) async throws {
        let row = try #require(await repo.outbox(account: "a", conversation: "c").first)
        #expect(row.state == .failed(.typedRefusal(OutboxEntry.deleteFailed))); #expect(row.deleting); #expect(!row.neverSent)
        #expect(methods(transport, "conversation.send").count == sends)
        #expect(methods(transport, "conversation.delete").isEmpty); #expect(methods(transport, "attachment.revoke").isEmpty)
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
    }

    /// Sends "op" (caption "Caption"), shows it at 100 %, pauses it, and ends its call without an
    /// outcome, as when the app is terminated after the upload committed and before delivery. The
    /// account is then sealed; a relaunch finds the paused entry with its prepare.
    private func pausedAtFullThenEnded(_ peer: MediaPeer, _ transport: ProxyTransport, keys: MemoryVaultKeys) async throws -> URL {
        let gate = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }] }
        let first = repository(transport, keys: keys)
        let file = try await stage(first)
        var progress = await first.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await first.transferChanged(snapshot("uploading", uploaded: 2_032))
        _ = await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        #expect(await media.value == .success([]))
        gate.signal()
        try await eventually { await first.outbox(account: "a", conversation: "c").first?.state == .queued }
        await first.sealForLock(account: "a")
        return file
    }

    @Test func deleteWhileUploadingAfterCommitUsesTheMessageFromTheSnapshot() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await repo.transferChanged(snapshot("uploading", message: "sealed-m"))
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        gate.signal()
        #expect(await media.value == .success([]))
        #expect(methods(transport, "attachment.prepare.status").isEmpty)
        #expect(methods(transport, "conversation.send").count == 1)
        await expectDeleted(transport, peer, file, message: "sealed-m", keys: keys)
    }

    @Test func deleteWhilePausedStopsTheParkedUploadAndDeletesTheMessage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await repo.transferChanged(snapshot("uploading", message: "paused-m"))
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        #expect(await media.value == .success([]))
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        gate.signal()
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        await expectDeleted(transport, peer, file, message: "paused-m", keys: keys)
    }

    @Test func aDeleteWhoseSendWasRefusedAfterItsCancelRemovesTheRowWithoutADelete() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        // The cancelled upload ends the call with a definite refusal: the message never went out.
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(await repo.outbox(account: "a", conversation: "c").first?.deletingNow == true)
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body } == [.object(["prepare_id": .string("p-op:0"), "generation": .unsigned(2)])])
        gate.signal()
        #expect(await media.value == .success([]))
        // The prepares read `cleaning` after the cancel; they are not cancelled twice.
        #expect(methods(transport, "attachment.prepare.status").count == 1)
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        await expectRemovedWithoutDelete(transport, peer, file, keys: keys)
    }

    @Test func aDeleteWhoseSendEndedWithAnUnknownOutcomeIsNeverReplayedOrShownAsDone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        // The call ends with an unknown outcome after the cancel: delivery may have happened just before.
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 25, effect: .unknown, operationID: "op") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        gate.signal()
        #expect(await media.value == .success([]))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try await expectNotDeleted(repo, transport, peer)
        // The sealed mark survives a relaunch; Retry reads the states again and decides the same way.
        let relaunched = repository(transport, keys: keys)
        try await expectNotDeleted(relaunched, transport, peer)
        #expect(await relaunched.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(methods(transport, "attachment.prepare.status").count == 2)
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        try await expectNotDeleted(relaunched, transport, peer)
    }

    @Test func aSendCommittedButNotDeliveredBeforeTheAppEndedIsDeletedWithoutSendingIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let file = try await pausedAtFullThenEnded(peer, transport, keys: keys)
        // After the relaunch every prepare is committed: the upload finished, the grants and the delivery did not happen.
        peer.status.withLock { $0 = "committed" }
        let second = repository(transport, keys: keys)
        #expect(await second.resumeAfterUnlock(account: "a").isEmpty)
        #expect(await second.outbox(account: "a", conversation: "c").first?.deletableWhileSending == true)
        #expect(await second.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        // No replay: a same-key send of committed prepares would run the send again and deliver it.
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body } == [.object(["prepare_id": .string("p-op:0"), "generation": .unsigned(2)])])
        await expectRemovedWithoutDelete(transport, peer, file, keys: keys)
    }

    @Test func aDeleteOfAGrantedSendCancelsItAndStaysNotDeletedWithoutAReplay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let file = try await pausedAtFullThenEnded(peer, transport, keys: keys)
        // Granted: delivered or not, nobody knows. The cancel retires the grants; nothing is replayed.
        peer.status.withLock { $0 = "granted" }
        let second = repository(transport, keys: keys)
        _ = await second.resumeAfterUnlock(account: "a")
        #expect(await second.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body } == [.object(["prepare_id": .string("p-op:0"), "generation": .unsigned(2)])])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try await expectNotDeleted(second, transport, peer)
        // Sealed as it is; Retry reads `cleaning` now, which after an unknown outcome is still undecided.
        let relaunched = repository(transport, keys: keys)
        try await expectNotDeleted(relaunched, transport, peer)
        #expect(await relaunched.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(methods(transport, "attachment.prepare.status").count == 2)
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        try await expectNotDeleted(relaunched, transport, peer)
    }

    @Test func aDeleteOfAnAdmittedSendLearnsTheStoredMessageByItsKeyAndDeletesIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let file = try await pausedAtFullThenEnded(peer, transport, keys: keys)
        // Admitted: it was delivered and recorded, so the same-key send returns the stored message and sends nothing.
        peer.status.withLock { $0 = "admitted" }
        let second = repository(transport, keys: keys)
        _ = await second.resumeAfterUnlock(account: "a")
        #expect(await second.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        let replay = try #require(methods(transport, "conversation.send").last)
        #expect(methods(transport, "conversation.send").count == 2)
        #expect(replay.operationID?.rawValue == "op"); #expect(replay.body["text"] == .string("Caption")); #expect(replay.body["prepares"] == .array([.object(["prepare_id": .string("p-op:0")])]))
        #expect(Set(methods(transport, "conversation.delete").compactMap { $0.operationID?.rawValue }) == ["delete:op"])
        await expectDeleted(transport, peer, file, message: "m-op", keys: keys)
    }

    @Test func deleteOfAPausedSendAfterARelaunchThatNeverCommittedOnlyStopsIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        let file = try await stage(first)
        _ = await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op")
        _ = await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await first.sealForLock(account: "a")
        let second = repository(transport, keys: keys)
        #expect(await second.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        await expectRemovedWithoutDelete(transport, peer, file, keys: keys)
    }

    @Test func aDeleteInterruptedByTheLockIsDecidedAfterUnlockWithoutOpeningTheSealedAccount() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        // The call ends with a definite refusal while the account is sealed: kept in memory until unlock.
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        await repo.sealForLock(account: "a")
        gate.signal()
        _ = await media.value
        // Nothing ran against the locked account.
        #expect(methods(transport, "attachment.prepare.status").isEmpty); #expect(methods(transport, "conversation.delete").isEmpty)
        #expect(await repo.resumeAfterUnlock(account: "a").isEmpty)
        #expect(methods(transport, "attachment.prepare.status").count == 1)
        await expectRemovedWithoutDelete(transport, peer, file, keys: keys)
    }

    @Test func aDeleteThatFinishesAfterTheLockLeavesTheSealedOutboxAloneAndIsRepeatedAtUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        peer.hooks.withLock { $0["conversation.delete"] = { held.wait() } }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await repo.transferChanged(snapshot("uploading", message: "m-x"))
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        gate.signal()
        try await eventually { methods(transport, "conversation.delete").count == 1 }
        // The account locks while the delete is on its way.
        await repo.sealForLock(account: "a")
        let vault = try #require(try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("vault"), includingPropertiesForKeys: nil).first)
        let sealed = try Data(contentsOf: vault)
        held.signal()
        _ = await media.value
        // The sealed outbox was neither read nor rewritten, and no revoke ran while locked.
        #expect(try Data(contentsOf: vault) == sealed)
        #expect(methods(transport, "attachment.revoke").isEmpty)
        // Unlock repeats the delete under the same key and finishes it.
        #expect(await repo.resumeAfterUnlock(account: "a").isEmpty)
        #expect(methods(transport, "conversation.delete").compactMap { $0.operationID?.rawValue } == ["delete:op", "delete:op"])
        await expectDeleted(transport, peer, file, message: "m-x", keys: keys)
    }

    @Test func aFailedDeleteForEveryoneIsShownWithRetryAndRetriedAsADelete() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); throw CoreFailure(code: 9, effect: .none, typedName: "cancelled") }] }
        peer.deleteFails.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await repo.transferChanged(snapshot("uploading", message: "m-op"))
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        gate.signal()
        _ = await media.value
        // Not done: the row says so and offers Retry; the staged file is already gone, and nothing is sent again.
        let failed = try #require(await repo.outbox(account: "a", conversation: "c").first)
        #expect(failed.state == .failed(.typedRefusal(OutboxEntry.deleteFailed))); #expect(failed.deleting)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(methods(transport, "attachment.revoke").isEmpty)
        // It survives a relaunch as the same failed delete.
        let relaunched = repository(transport, keys: keys)
        #expect(await relaunched.outbox(account: "a", conversation: "c").first?.state == .failed(.typedRefusal(OutboxEntry.deleteFailed)))
        peer.deleteFails.withLock { $0 = false }
        #expect(await relaunched.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(methods(transport, "conversation.send").count == 1)
        #expect(Set(methods(transport, "conversation.delete").compactMap { $0.operationID?.rawValue }) == ["delete:op"])
        await expectDeleted(transport, peer, file, message: "m-op", keys: keys)
    }

    @Test func aDeleteThatLandsJustAfterTheSendWasAdmittedDeletesTheAdmittedMessage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        peer.sends.withLock { $0 = [{ .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        let file = try await stage(repo)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") == .success([SendOutcome(messageID: "m-op", state: .submitted)]))
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(methods(transport, "conversation.send").count == 1)
        await expectDeleted(transport, peer, file, message: "m-op", keys: keys)
    }

    // MARK: Lock gating

    @Test func aLockedAccountGetsNoResumeOrListCallsUntilUnlockAndThenOneResumePass() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), held = DispatchSemaphore(value: 0)
        let sent: @Sendable () throws -> JSONValue = { .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }
        // The first call ends without an outcome; the replay after unlock runs until the test lets it end; the next replay is admitted.
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }, { held.wait(); return try sent() }, sent] }
        peer.listPaused.withLock { $0 = [false] }
        // The checks after a replay wait until the test lets them run.
        let checks = Mutex(false)
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys()) { wait in
            guard wait >= 1_000 else { return }
            while !checks.withLock({ $0 }) { try Task.checkCancellation(); await Task.yield() }
        }
        let file = try await stage(repo)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") == .success([]))
        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        try await eventually { peer.mediaSends == 2 }
        #expect(methods(transport, "attachment.transfer.list").count == 1)
        // The lock drains the replay: its paused snapshot arrives after the seal, and the checks are let go.
        await repo.sealForLock(account: "a")
        await repo.transferChanged(snapshot("paused"))
        checks.withLock { $0 = true }
        for _ in 0..<2_000 { await Task.yield() }
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(methods(transport, "attachment.transfer.list").count == 1)
        held.signal()
        _ = await unlock.value
        // Unlock: the account is open again, and the resume pass runs once for the upload the lock left paused.
        peer.listPaused.withLock { $0 = [true, false] }
        #expect(await repo.resumeAfterUnlock(account: "a") == [SendOutcome(messageID: "m-op", state: .submitted)])
        #expect(methods(transport, "attachment.transfer.resume").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aResumeInFlightNeverOverridesAPauseTheUserJustMade() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        peer.sends.withLock { $0 = [{ gate.wait(); return .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
        let file = try await stage(repo)
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let media = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        // The SDK pauses the upload on its own; the resume is held on its way.
        peer.hooks.withLock { $0["attachment.transfer.resume"] = { held.wait() } }
        let system = Task { await repo.transferChanged(snapshot("paused")) }
        try await eventually { methods(transport, "attachment.transfer.resume").count == 1 }
        // The user pauses meanwhile; the resume then returns.
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        #expect(methods(transport, "attachment.transfer.pause").count == 1)
        held.signal()
        await system.value
        // The pause is sent again after the resume, so the upload stays paused as the row says.
        let transfers = transport.calls.withLock { $0 }.map(\.method).filter { $0 == "attachment.transfer.pause" || $0 == "attachment.transfer.resume" }
        #expect(transfers == ["attachment.transfer.resume", "attachment.transfer.pause", "attachment.transfer.pause"])
        #expect(await repo.outbox(account: "a", conversation: "c").first?.paused == true)
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: false)
        gate.signal()
        _ = await media.value
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
    }

    @Test func aMissingKeyOrStagedFileNeverInventsState() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeys()
        let transport = ProxyTransport { _ in throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
        let first = repository(transport, keys: keys)
        let outbox = try #require(await first.mediaOutbox(account: "a"))
        let staged = outbox.appendingPathComponent("gone"); try Data([1]).write(to: staged)
        _ = await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: staged, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op")
        await first.sealForLock(account: "a")
        try FileManager.default.removeItem(at: staged)
        let second = repository(transport, keys: keys)
        #expect(await second.outbox(account: "a", conversation: "c").first?.state == .failed(.localStorage))
        // A failed entry whose files are gone cannot be retried, only discarded.
        _ = await second.retryOutbox(account: "a", conversation: "c", operationID: "op")
        #expect(await second.outbox(account: "a", conversation: "c").first?.state == .failed(.localStorage))
        await keys.remove(account: MediaStore.hash("a"))
        #expect(await repository(transport, keys: keys).outbox(account: "a", conversation: "c").isEmpty)
    }

    @Test func aFailedRevokeIsKeptAndRetriedOnTheNextFlush() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = MemoryVaultKeys()
        let online = Mutex(false)
        let revokes = Mutex(0)
        let transport = ProxyTransport { request in
            guard request.method == "attachment.revoke" else { Issue.record("Unexpected \(request.method)"); return .null }
            revokes.withLock { $0 += 1 }
            guard online.withLock({ $0 }) else { throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
            return .object(["message_id": .string("msg"), "state": .string("relay_erased")])
        }
        let first = repository(transport, keys: keys)
        guard case .failure = await first.revokeMedia(account: "a", message: "msg") else { Issue.record("Offline revoke must fail"); return }
        await first.sealForLock(account: "a")
        let second = repository(transport, keys: keys)
        online.withLock { $0 = true }
        _ = await second.flushOutbox(account: "a", conversation: "c")
        #expect(revokes.withLock { $0 } == 2)
        _ = await second.flushOutbox(account: "a", conversation: "c")
        #expect(revokes.withLock { $0 } == 2)
    }

    @Test func aResumedPrepareStreamsOnlyBytesTheSDKHasNotAcceptedButHashesAll() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<1_200_000).map { UInt8($0 % 249) })
        var digest = BLAKE3(); digest.update(bytes)
        let expected = digest.hex()
        let offsets = Mutex<[UInt64]>([])
        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p"), "generation": .number(1), "state": .string("accepting"), "accepted_through": .number(600_000)])
            case "attachment.prepare.chunk":
                guard case .unsigned(let offset)? = request.body["offset"], let data = request.body["data_base64"]?.string.flatMap({ ChatMediaEngine.base64URL($0) }) else { return .null }
                offsets.withLock { $0.append(offset) }
                #expect(data == bytes[Int(offset)..<Int(offset) + data.count])
                return .object([:])
            case "attachment.prepare.finish": #expect(request.body["plaintext_digest"] == .string(expected)); return .object([:])
            case "conversation.send": return .object(["message_id": .string("m"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = repository(transport, keys: MemoryVaultKeys())
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("big"); try bytes.write(to: file)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op") == .success([SendOutcome(messageID: "m", state: .submitted)]))
        #expect(offsets.withLock { $0 } == [600_000, 1_048_576])
    }

    @Test func forwardImportsWhenNeededAndQueuesANewMediaSend() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let methods = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            methods.withLock { $0.append(request.method) }
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin":
                #expect(request.body["file_name"] == .string("report.pdf")); #expect(request.body["peer"] == .string("other"))
                return .object(["prepare_id": .string("p"), "generation": .number(1), "state": .string("staged")])
            case "conversation.send":
                #expect(request.body["text"] == .string("see this")); #expect(request.body["conversation_id"] == .string("other"))
                return .object(["message_id": .string("fwd"), "conversation_id": .string("other"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = repository(transport, keys: MemoryVaultKeys())
        let store = MediaStore(base: root.appendingPathComponent("media"))
        try store.prepare(store.conversation("a", "c"))
        try Data("pdf".utf8).write(to: store.file("a", conversation: "c", message: "msg", index: 0))
        let attachment = AttachmentRecord(id: "msg#0", name: ".re\u{202E}port.pdf", mime: "application/pdf", messageID: "msg", conversationID: "c", index: 0)
        #expect(await repo.forward(account: "a", text: "see this", attachments: [attachment], to: "other", groupID: nil, operationID: "fwd-op") == .success([SendOutcome(messageID: "fwd", state: .submitted)]))
        #expect(store.existing("a", attachment) != nil)
        #expect(!methods.withLock { $0 }.contains("attachment.import.begin"))

        // Share uses a temporary copy under the sanitised original name, removed afterwards.
        let copy = try #require(await repo.shareCopy(account: "a", file: store.file("a", attachment), name: attachment.name))
        #expect(copy.lastPathComponent == "report.pdf"); #expect(try Data(contentsOf: copy) == Data("pdf".utf8))
        #expect(await repo.shareCopy(account: "a", file: root.appendingPathComponent("elsewhere"), name: "x") == nil)
        await repo.removeShareCopy(account: "a")
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func storageIsMeasuredAndClearedPerConversationAndAccountWithoutTouchingQueuedSends() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { _ in throw CoreFailure(code: 9, effect: .none) }
        let repo = repository(transport, keys: MemoryVaultKeys())
        let store = MediaStore(base: root.appendingPathComponent("media"))
        for (conversation, size) in [("c1", 100), ("c2", 50)] {
            try store.prepare(store.conversation("a", conversation))
            try Data(count: size).write(to: store.file("a", conversation: conversation, message: "m-" + conversation, index: 0))
        }
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let staged = outbox.appendingPathComponent("queued"); try Data(count: 7).write(to: staged)
        _ = await repo.enqueueMedia(account: "a", conversation: "c1", groupID: nil, caption: "", items: [MediaUpload(file: staged, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op")
        let orphan = outbox.appendingPathComponent("orphan"); try Data(count: 3).write(to: orphan)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: orphan.path)
        let fresh = outbox.appendingPathComponent("fresh"); try Data(count: 3).write(to: fresh)
        #expect(await repo.mediaUsage(account: "a", conversation: "c1") == 100)
        #expect(await repo.mediaUsage(account: "a") == MediaUsage(originals: 150, outbox: 13))
        await repo.purgeConversationMedia(account: "a", conversation: "c1")
        #expect(await repo.mediaUsage(account: "a", conversation: "c1") == 0); #expect(await repo.mediaUsage(account: "a", conversation: "c2") == 50)
        await repo.purgeAccountMedia(account: "a")
        #expect(await repo.mediaUsage(account: "a").originals == 0)
        #expect(FileManager.default.fileExists(atPath: staged.path))
        _ = await repo.resumeAfterUnlock(account: "a")
        #expect(!FileManager.default.fileExists(atPath: orphan.path)); #expect(FileManager.default.fileExists(atPath: fresh.path)); #expect(FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func transfersRunUnderABackgroundAssertionThatEndsWithThem() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.enable": return .object([:])
            case "attachment.prepare.begin": return .object(["prepare_id": .string("p"), "generation": .number(1), "state": .string("staged")])
            case "conversation.send": return .object(["message_id": .string("m"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: throw CoreFailure(code: 9, effect: .none, typedName: "not_grantee")
            }
        }
        let assertion = RecordingAssertion()
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root, background: assertion, pause: { _ in })
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("f"); try Data([1]).write(to: file)
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op")
        _ = await repo.download(account: "a", attachment: AttachmentRecord(id: "x#0", name: "", mime: "image/jpeg", messageID: "x", conversationID: "c", availableUntil: 4_000_000_000))
        #expect(assertion.log.withLock { $0 } == ["ramflux.media.upload", "end", "ramflux.media.download", "end"])
    }
}

/// A stand-in for the shared event source's `message.transient` feed.
final class FakeTransients: ChatTransientSource {
    let bodies: [JSONValue]
    init(_ bodies: [JSONValue]) { self.bodies = bodies }
    func transients(account: String) async -> AsyncStream<JSONValue> {
        AsyncStream { continuation in for body in bodies { continuation.yield(body) }; continuation.finish() }
    }
}

@Suite struct ChatTypingTests {
    static func body(conversation: String, author: String, active: Bool, expires: String = "1767258010", group: Bool = false) -> JSONValue {
        var identity: [String: JSONValue] = ["id": .string("aWQ"), "conversationId": .string(conversation), "author": .object(["accountAnchor": .string(author), "deviceId": .string("d"), "deviceEpoch": .string("1")])]
        if group { identity["groupId"] = .string("g") }
        var typing: [String: JSONValue] = ["expiresAt": .string(expires)]
        if active { typing["active"] = .bool(true) }
        return .object(["accountId": .string("a"), "identity": .object(identity), "content": .object(["typing": .object(typing)])])
    }

    @Test func transientTypingBodiesAreParsedAndFilteredByConversation() async {
        #expect(TypingEvent.parse(Self.body(conversation: "c", author: "peer", active: true)) == TypingEvent(conversationID: "c", author: "peer", active: true, expiresAt: 1_767_258_010))
        #expect(TypingEvent.parse(Self.body(conversation: "c", author: "peer", active: false))?.active == false)
        #expect(TypingEvent.parse(Self.body(conversation: "c", author: "peer", active: true, group: true)) == nil)
        #expect(TypingEvent.parse(Self.body(conversation: "c", author: "peer", active: true, expires: "0")) == nil)
        #expect(TypingEvent.parse(.object(["content": .object(["text": .string("x")])])) == nil)
        let source = FakeTransients([Self.body(conversation: "other", author: "x", active: true), Self.body(conversation: "c", author: "peer", active: true), .object([:])])
        let transport = ProxyTransport { _ in .null }
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: nil, transients: source, pause: { _ in })
        var events: [TypingEvent] = []
        for await event in await repo.typing(account: "a", conversation: "c") { events.append(event) }
        #expect(events.map(\.author) == ["peer"])
        let silent = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: nil, pause: { _ in })
        var none = 0
        for await _ in await silent.typing(account: "a", conversation: "c") { none += 1 }
        #expect(none == 0)
    }
}

/// A scripted SDK for the send, lock and delete paths: media sends take their answers in order (an
/// answer may wait for the test), prepare states, listed pauses and delete failures are set by the test.
///
/// A media send with no scripted answer left behaves like the core's same-key `conversation.send`:
/// with every prepare `admitted` it returns the stored message and sends nothing; with a prepare
/// `cleaning` or `fenced` it is refused as `cancelled`; in any other state it runs the send again and
/// delivers the message, which is recorded in `deliveries`. A cancel moves the prepares to `cleaning`.
final class MediaPeer: Sendable {
    let sends = Mutex<[@Sendable () throws -> JSONValue]>([])
    let status = Mutex("uploading")
    let listPaused = Mutex<[Bool]>([])
    let deleteFails = Mutex(false)
    let texts = Mutex<[String]>([])
    /// Media sends that a replay ran again in full and delivered (operation ids).
    let deliveries = Mutex<[String]>([])
    /// One-shot hooks run before a method is answered (for example to hold it).
    let hooks = Mutex<[String: @Sendable () -> Void]>([:])
    private let started = Mutex(0)
    var mediaSends: Int { started.withLock { $0 } }
    @Sendable func handle(_ request: CoreRequest) throws -> JSONValue {
        if let hook = hooks.withLock({ $0.removeValue(forKey: request.method) }) { hook() }
        switch request.method {
        case "attachment.enable", "attachment.revoke", "attachment.transfer.pause", "attachment.transfer.resume": return .object([:])
        case "attachment.prepare.begin": return .object(["prepare_id": .string("p-" + (request.body["operation_id"]?.string ?? "")), "generation": .number(2), "state": .string("staged")])
        case "attachment.prepare.status": return .object(["state": .string(status.withLock { $0 }), "generation": .number(2)])
        case "attachment.prepare.cancel":
            status.withLock { if $0 != "fenced" { $0 = "cleaning" } }
            return .object(["state": .string("cancelled")])
        case "attachment.transfer.list":
            let paused = listPaused.withLock { flags in flags.count > 1 ? flags.removeFirst() : (flags.first ?? false) }
            return .object(["transfers": .array([.object(["prepare_id": .string("p-op:0"), "paused": .bool(paused), "total_bytes": .number(2_032), "unique_bytes": .number(500)])])])
        case "conversation.delete":
            if deleteFails.withLock({ $0 }) { throw CoreFailure(code: 9, effect: .none, typedName: "not_connected") }
            return .object(["conversation_id": request.body["conversation_id"] ?? .null, "delivery_state": .string("submitted"), "target_message_id": request.body["message_id"] ?? .null])
        case "conversation.send":
            guard request.body["prepares"] != nil else {
                texts.withLock { $0.append(request.operationID?.rawValue ?? "") }
                return .object(["message_id": .string("m-" + (request.operationID?.rawValue ?? "")), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            }
            started.withLock { $0 += 1 }
            if let answer = sends.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return try answer() }
            let operation = request.operationID?.rawValue ?? ""
            let stored: JSONValue = .object(["message_id": .string("m-" + operation), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            switch status.withLock({ $0 }) {
            case "admitted": return stored
            case "cleaning", "fenced": throw CoreFailure(code: 9, effect: .none, typedName: "cancelled")
            default: deliveries.withLock { $0.append(operation) }; return stored
            }
        default: Issue.record("Unexpected \(request.method)"); return .null
        }
    }
}
