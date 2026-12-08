// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import Foundation
import CryptoKit
import Synchronization
import RamfluxCore
@testable import AppData

/// Keys held in memory instead of the keychain (the test host has no keychain entitlement).
final class MemoryVaultKeys: ChatVaultKeys {
    let keys = Mutex<[String: SymmetricKey]>([:])
    /// Key uses per account: every load of an existing sealed file and every write asks for the key.
    private let counts = Mutex<[String: Int]>([:])
    /// How often the account's sealed outbox was loaded or written.
    func uses(_ account: String) -> Int { counts.withLock { $0[MediaStore.hash(account), default: 0] } }
    /// Holds the next key request (a load or a write of the sealed file) until the gate opens.
    let holdNext = Mutex<AsyncGate?>(nil)
    func key(account: String, sealedFile: URL) async throws -> SymmetricKey {
        counts.withLock { $0[account, default: 0] += 1 }
        if let gate = holdNext.withLock({ held -> AsyncGate? in defer { held = nil }; return held }) { await gate.pass() }
        return keys.withLock { stored in
            if let key = stored[account], FileManager.default.fileExists(atPath: sealedFile.path) { return key }
            let key = SymmetricKey(size: .bits256); stored[account] = key; return key
        }
    }
    func remove(account: String) async { _ = keys.withLock { $0.removeValue(forKey: account) } }
    var count: Int { keys.withLock { $0.count } }
}

/// A one-shot gate a test opens: `pass` waits until it is open.
final class AsyncGate: Sendable {
    private struct State { var entered = false; var open = false; var waiter: CheckedContinuation<Void, Never>? }
    private let state = Mutex(State())
    var entered: Bool { state.withLock { $0.entered } }
    func pass() async {
        await withCheckedContinuation { continuation in
            let go = state.withLock { state -> Bool in
                state.entered = true
                if state.open { return true }
                state.waiter = continuation; return false
            }
            if go { continuation.resume() }
        }
    }
    func open() { state.withLock { state -> CheckedContinuation<Void, Never>? in state.open = true; defer { state.waiter = nil }; return state.waiter }?.resume() }
}

final class RecordingAssertion: MediaBackgroundAssertion {
    let log = Mutex<[String]>([])
    private struct Token: MediaBackgroundToken { let owner: RecordingAssertion; func end() async { owner.log.withLock { $0.append("end") } } }
    func begin(_ name: String) async -> any MediaBackgroundToken { log.withLock { $0.append(name) }; return Token(owner: self) }
}

extension WorkerHoldingSuites {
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
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status": return .object(["phase": .string("uncommitted"), "delivered": .null])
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
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status": return .object(["phase": .string("uncommitted"), "delivered": .null])
            case "attachment.transfer.list":
                return .object(["transfers": .array([.object(["prepare_id": .string("p-op:0"), "paused": .bool(false), "total_bytes": .number(2_000), "unique_bytes": .number(500)])])])
            case "conversation.send":
                guard online.withLock({ $0 }) else { throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
                return .object(["message_id": .string("m"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let first = repository(transport, keys: keys)
        _ = await first.resumeAfterUnlock(account: "a")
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

    /// Waits until `condition` holds (see `waitUntil`), for steps that end in a task the test does not await.
    private func eventually(_ condition: @Sendable () async -> Bool) async throws {
        await waitUntil(condition)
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
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
        // At unlock the drained upload is listed paused; later checks find it running.
        peer.listPaused.withLock { $0 = [true, false] }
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
        _ = await repo.resumeAfterUnlock(account: "a")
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
        _ = await repo.resumeAfterUnlock(account: "a")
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
        let twin: @Sendable () throws -> JSONValue = { throw MediaPeer.reconciliation }
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }, twin, twin,
                                    { .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }] }
        let transport = ProxyTransport(peer.handle)
        let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
        let file = try await stage(repo)
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "big.bin", mime: "application/octet-stream")], operationID: "op") == .success([]))
        #expect(await repo.outbox(account: "a", conversation: "c").first?.state == .queued)
        // The replay steps aside at its first wait for the earlier copy, then ends on its own.
        _ = await repo.resumeAfterUnlock(account: "a")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(peer.mediaSends == 4)
    }

    @Test func aSuccessThatLandsWhileSealedIsReconciledWithTheSameKeyAfterUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(), gate = DispatchSemaphore(value: 0)
        let sent: @Sendable () throws -> JSONValue = { .object(["message_id": .string("m-op"), "conversation_id": .string("c"), "delivery_state": .string("submitted")]) }
        peer.sends.withLock { $0 = [{ gate.wait(); return try sent() }, sent] }
        let transport = ProxyTransport(peer.handle)
        let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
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

    // MARK: Lock gating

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
        let issued = outbox.appendingPathComponent("gone2"); try Data([1]).write(to: issued)
        _ = await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: staged, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op")
        _ = await first.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: issued, fileName: "b.bin", mime: "application/octet-stream")], operationID: "op2")
        // "op2" stored its prepares and request (it may have been sent); "op" was never issued.
        try await first.queue.recordPrepares("a", "c", operationID: "op2", prepares: [(id: "p-1", generation: 2)], body: .object(["conversation_id": .string("c")]))
        await first.sealForLock(account: "a")
        try FileManager.default.removeItem(at: staged); try FileManager.default.removeItem(at: issued)
        let second = repository(transport, keys: keys)
        // Never issued and its files gone: dropped at restore with no core call. Issued: kept, failed.
        #expect(await second.outbox(account: "a", conversation: "c").map(\.operationID) == ["op2"])
        #expect(await second.outbox(account: "a", conversation: "c").first?.state == .failed(.localStorage))
        // A failed entry whose files are gone cannot be retried.
        _ = await second.retryOutbox(account: "a", conversation: "c", operationID: "op2")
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
            if request.method == "attachment.transfer.list" { return .object(["transfers": .array([])]) }
            if request.method == "conversation.send.pending" { return .object(["sends": .array([]), "next_cursor": .null]) }
            if request.method == "conversation.send.status" { return .object(["phase": .string("uncommitted"), "delivered": .null]) }
            guard request.method == "attachment.revoke" else { Issue.record("Unexpected \(request.method)"); return .null }
            revokes.withLock { $0 += 1 }
            guard online.withLock({ $0 }) else { throw CoreFailure(code: 9, effect: .none, typedName: "authority_unavailable") }
            return .object(["message_id": .string("msg"), "state": .string("relay_erased")])
        }
        let first = repository(transport, keys: keys)
        _ = await first.resumeAfterUnlock(account: "a")
        guard case .failure = await first.revokeMedia(account: "a", message: "msg") else { Issue.record("Offline revoke must fail"); return }
        await first.sealForLock(account: "a")
        let second = repository(transport, keys: keys)
        online.withLock { $0 = true }
        _ = await second.resumeAfterUnlock(account: "a")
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
            case "attachment.transfer.list": return .object(["transfers": .array([])])
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status": return .object(["phase": .string("uncommitted"), "delivered": .null])
            case "conversation.send": return .object(["message_id": .string("m"), "conversation_id": .string("c"), "delivery_state": .string("submitted")])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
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
            case "attachment.transfer.list": return .object(["transfers": .array([])])
            case "conversation.send.pending": return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status": return .object(["phase": .string("uncommitted"), "delivered": .null])
            default: Issue.record("Unexpected \(request.method)"); return .null
            }
        }
        let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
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
        _ = await repo.resumeAfterUnlock(account: "a")
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("f"); try Data([1]).write(to: file)
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "a.bin", mime: "application/octet-stream")], operationID: "op")
        _ = await repo.download(account: "a", attachment: AttachmentRecord(id: "x#0", name: "", mime: "image/jpeg", messageID: "x", conversationID: "c", availableUntil: 4_000_000_000))
        #expect(assertion.log.withLock { $0 } == ["ramflux.media.upload", "end", "ramflux.media.download", "end"])
    }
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
