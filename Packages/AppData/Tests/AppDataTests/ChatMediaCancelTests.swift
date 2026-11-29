// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Testing
import Foundation
import Synchronization
import RamfluxCore
@testable import AppData

/// The local cancel before a send's request, one cancel sequence per send at a time, and the commit
/// point that stores the prepares and the request before `conversation.send`, against `MediaPeer`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ChatMediaCancelTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-cancel-\(UUID().uuidString)", isDirectory: true)
    var vaultDirectory: URL { root.appendingPathComponent("vault") }

    private func repository(_ transport: ProxyTransport, keys: MemoryVaultKeys) -> NativeChatRepository {
        NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root.appendingPathComponent("media"),
                             vaultRoot: vaultDirectory, vaultKeys: keys, pause: { _ in })
    }
    private func vault(_ keys: MemoryVaultKeys) -> ChatVault { ChatVault(base: vaultDirectory, keys: keys, outbox: { [root] in MediaStore(base: root.appendingPathComponent("media")).outbox($0) }) }
    private func methods(_ transport: ProxyTransport, _ method: String) -> [CoreRequest] { transport.calls.withLock { $0 }.filter { $0.method == method } }
    private func mediaSends(_ transport: ProxyTransport) -> [CoreRequest] { methods(transport, "conversation.send").filter { $0.body["prepares"] != nil } }
    private func eventually(_ condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !(await condition()), ContinuousClock.now < deadline { await Task.yield() }
        try #require(await condition())
    }
    private func stage(_ repo: NativeChatRepository, _ name: String, bytes: Int = 2_000) async throws -> MediaUpload {
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent(name); try Data(count: bytes).write(to: file)
        return MediaUpload(file: file, fileName: name + ".bin", mime: "application/octet-stream")
    }
    private func row(_ repo: NativeChatRepository, _ operation: String = "op") async -> OutboxEntry? { await repo.outbox(account: "a", conversation: "c").first { $0.operationID == operation } }
    private func enqueue(_ repo: NativeChatRepository, _ items: [MediaUpload], operation: String = "op") -> Task<RepositoryResult<[SendOutcome]>, Never> {
        Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: items, operationID: operation) }
    }
    /// A held SDK call: `entered` turns true when it is held; `gate.signal()` lets it go on.
    final class Held: Sendable { let gate = DispatchSemaphore(value: 0); let entered = Mutex(false); var isEntered: Bool { entered.withLock { $0 } } }
    /// Holds the `n`th call of `method` (1-based).
    private func hold(_ peer: MediaPeer, _ method: String, call n: Int) -> Held {
        let held = Held(), seen = Mutex(0)
        @Sendable func arm() {
            peer.hooks.withLock { $0[method] = {
                let count = seen.withLock { $0 += 1; return $0 }
                if count == n { held.entered.withLock { $0 = true }; held.gate.wait() } else { arm() }
            } }
        }
        arm()
        return held
    }
    /// The vault refuses (or accepts again) every write: the directory becomes read-only.
    private func refuseWrites(_ refuse: Bool) throws {
        try FileManager.default.createDirectory(at: vaultDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: refuse ? 0o500 : 0o700], ofItemAtPath: vaultDirectory.path)
    }
    private func cleanup() { try? refuseWrites(false); try? FileManager.default.removeItem(at: root) }

    // MARK: Cancel before the request

    @Test func cancelDuringTheFirstUploadStoresTheMarkFirstAndNeverSends() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        // Item 0 takes three chunks; the second one is held.
        let items = [try await stage(repo, "f0", bytes: ChatMediaEngine.chunk * 2 + 10), try await stage(repo, "f1")]
        let held = hold(peer, "attachment.prepare.chunk", call: 2)
        let send = enqueue(repo, items)
        try await eventually { held.isEntered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        // The mark is stored before Cancel answers, while the upload is still held.
        #expect(await vault(keys).load("a").outbox["c"]?.first?.failure == "c")
        #expect(await row(repo)?.state == .cancelled)
        held.gate.signal()
        _ = await send.value
        #expect(methods(transport, "attachment.prepare.chunk").count == 2)
        #expect(methods(transport, "attachment.prepare.finish").isEmpty)
        #expect(methods(transport, "attachment.prepare.status").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        #expect(peer.state("p-op:0") == "fenced")
        #expect(methods(transport, "attachment.prepare.begin").map { $0.body["operation_id"] } == [.string("op:0")])
        #expect(mediaSends(transport).isEmpty)
        let entry = try #require(await row(repo))
        #expect(entry.state == .cancelled); #expect(entry.sendAgainOffered)
    }

    @Test func cancelWhileBeginIsInFlightCancelsTheLatePrepare() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let repo = repository(transport, keys: MemoryVaultKeys())
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.begin", call: 1)
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { held.isEntered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        held.gate.signal()
        _ = await send.value
        #expect(methods(transport, "attachment.prepare.status").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        #expect(peer.state("p-op:0") == "fenced")
        #expect(methods(transport, "attachment.prepare.chunk").isEmpty)
        #expect(mediaSends(transport).isEmpty)
        #expect(await row(repo)?.state == .cancelled)
    }

    @Test func theStoppedSendCancelsItsPreparesOnlyAfterTheMarkIsStored() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.begin", call: 1)
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { held.isEntered }
        // The Cancel's stored mark is held in the store while the send stops.
        let write = AsyncGate()
        keys.holdNext.withLock { $0 = write }
        let cancel = Task { await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") }
        try await eventually { write.entered }
        held.gate.signal()
        try await eventually {
            if await repo.media.entryRunWaiting("a", operationID: "op") == 1 { return true }
            return !methods(transport, "attachment.prepare.status").isEmpty
        }
        // The stopped send waits for the Cancel's lock: nothing reached core before the mark is stored.
        #expect(methods(transport, "attachment.prepare.status").isEmpty); #expect(methods(transport, "attachment.prepare.cancel").isEmpty)
        write.open()
        #expect(await cancel.value == .cancelled)
        _ = await send.value
        #expect(peer.state("p-op:0") == "fenced")
        #expect(mediaSends(transport).isEmpty)
    }

    @Test func aCancelledEntryKeepsItsStateWhateverTheStoppedSendAnswers() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        // The send is picked by the queue but has not reached the engine yet (it waits for its
        // background assertion), so no running send can be told to stop.
        let assertion = GatedAssertion()
        let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root.appendingPathComponent("media"),
                                        vaultRoot: vaultDirectory, vaultKeys: keys, background: assertion, pause: { _ in })
        _ = await repo.resumeAfterUnlock(account: "a")
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { assertion.gate.entered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        // The send then ends without reaching a checkpoint: the account locked under it.
        await repo.media.closeAccount("a")
        assertion.gate.open()
        _ = await send.value
        #expect(await row(repo)?.state == .cancelled)
        _ = await repo.resumeAfterUnlock(account: "a")
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(methods(transport, "attachment.prepare.begin").isEmpty); #expect(mediaSends(transport).isEmpty)
        #expect(await row(repo)?.state == .cancelled)
    }

    @Test func aStoredCancelSurvivesProcessDeath() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.chunk", call: 1)
        let send = enqueue(repo, [try await stage(repo, "f0", bytes: ChatMediaEngine.chunk + 10)])
        try await eventually { held.isEntered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        // The process dies while the send is still held: a new one starts from the same store.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let restarted = repository(second, keys: keys)
        _ = await restarted.resumeAfterUnlock(account: "a")
        _ = await restarted.flushOutbox(account: "a", conversation: "c")
        for method in ["attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish", "conversation.send"] { #expect(methods(second, method).isEmpty) }
        #expect(await row(restarted)?.state == .cancelled)
        held.gate.signal(); _ = await send.value
    }

    enum Step: String, CaseIterable, Sendable { case reopen, lockAndUnlock, restart }

    @Test(arguments: Step.allCases) func aStoredCancelIsNeverSentAgainAutomatically(_ step: Step) async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); var repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.begin", call: 1)
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { held.isEntered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        held.gate.signal(); _ = await send.value
        let before = transport.calls.withLock { $0 }.count
        switch step {
        case .reopen: _ = await repo.flushOutbox(account: "a", conversation: "c")
        case .lockAndUnlock: await repo.sealAllForLock(); _ = await repo.resumeAfterUnlock(account: "a")
        case .restart: repo = repository(transport, keys: keys); _ = await repo.resumeAfterUnlock(account: "a")
        }
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        let after = transport.calls.withLock { $0 }.dropFirst(before).map(\.method)
        #expect(!after.contains("attachment.prepare.begin")); #expect(!after.contains("conversation.send")); #expect(!after.contains("attachment.prepare.chunk"))
        #expect(await row(repo)?.state == .cancelled)
    }

    @Test func aCancelMarkThatCannotBeStoredErasesTheFilesAndOffersNoSendAgain() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.begin", call: 1)
        let file = try await stage(repo, "f0")
        let send = enqueue(repo, [file])
        try await eventually { held.isEntered }
        try refuseWrites(true)
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        let entry = try #require(await row(repo))
        #expect(entry.state == .cancelled); #expect(entry.cancelUnsaved); #expect(!entry.sendAgainOffered)
        #expect(!FileManager.default.fileExists(atPath: file.file.path))
        // A restart finds the entry as it was stored (waiting), sees it was never issued and its files
        // are gone, and drops it with no core call.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let restarted = repository(second, keys: keys)
        _ = await restarted.resumeAfterUnlock(account: "a")
        #expect(await restarted.outbox(account: "a", conversation: "c").isEmpty)
        #expect(second.calls.withLock { $0 }.allSatisfy { $0.method == "attachment.transfer.list" })
        held.gate.signal(); _ = await send.value
        // This process never sends it; "Send again" does nothing; Delete stores the removal.
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        #expect(mediaSends(transport).isEmpty)
        #expect(!(await repo.discardOutbox(account: "a", conversation: "c", operationID: "op")))
        try refuseWrites(false)
        #expect(await repo.discardOutbox(account: "a", conversation: "c", operationID: "op"))
        #expect(await row(repo) == nil)
    }

    @Test func sendAgainOnAStoredCancelMintsANewKeyAndDeliversOnce() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.chunked.withLock { $0 = true }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let held = hold(peer, "attachment.prepare.begin", call: 1)
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { held.isEntered }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        held.gate.signal(); _ = await send.value
        let oldKeyCalls = transport.calls.withLock { $0 }.count
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        let delivered = Set(peer.deliveries.withLock { $0 }.map(\.operation))
        #expect(delivered.count == 1); #expect(!delivered.contains("op"))
        // Nothing under the old key after the cancel.
        let later = transport.calls.withLock { $0 }.dropFirst(oldKeyCalls)
        #expect(later.allSatisfy { $0.operationID?.rawValue.hasPrefix("op:") != true && $0.operationID?.rawValue != "op" })
        #expect(later.allSatisfy { $0.body["prepare_id"]?.string?.hasPrefix("p-op:") != true })
    }

    // MARK: One cancel sequence per send

    @Test func cancelRacingTheCommitPointBecomesTheDelete() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.steps.withLock { $0 = [.park] }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        // The commit point's write is held: the begin arms the hold of the next sealed write.
        let write = AsyncGate()
        peer.hooks.withLock { $0["attachment.prepare.begin"] = { keys.holdNext.withLock { $0 = write } } }
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { write.entered }
        let cancel = Task { await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") }
        try await eventually { await repo.media.entryRunWaiting("a", operationID: "op") == 1 }
        write.open()
        // The cancel waited for the commit point, read the entry again and found it stored.
        #expect(await cancel.value == .tooLate)
        let entry = try #require(await row(repo))
        #expect(entry.state != .cancelled); #expect(entry.mayHaveBeenIssued); #expect(entry.deletableWhileSending)
        try await eventually { peer.isParked("op") }
        peer.deleteConfirmed.withLock { $0 = true }
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        _ = await send.value
        try await eventually { await row(repo) == nil }
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.deliveries.withLock { $0 }.isEmpty)
    }

    @Test func aCommitWaitingForTheLockStopsWhenTheAccountCloses() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        // Another sequence of the same send holds the lock.
        await repo.media.beginEntryRun("a", operationID: "op")
        let send = enqueue(repo, [try await stage(repo, "f0")])
        try await eventually { await repo.media.entryRunWaiting("a", operationID: "op") == 1 }
        // The account closes in the engine (its outbox is not sealed yet) while the commit waits.
        await repo.media.closeAccount("a"); peer.close("a")
        await repo.media.endEntryRun("a", operationID: "op")
        _ = await send.value
        // Nothing was stored for the closed account and nothing was sent; the entry keeps its key.
        let entry = try #require(await repo.queue.entries("a", "c").first)
        #expect(entry.prepareIDs.isEmpty); #expect(entry.state == .queued)
        #expect(await vault(keys).load("a").outbox["c"]?.first?.prepareIDs == nil)
        #expect(peer.violations.withLock { $0 }.isEmpty)
        #expect(methods(transport, "attachment.prepare.cancel").isEmpty)
        // After the unlock exactly one send goes, under the same key.
        peer.reopen("a")
        _ = await repo.resumeAfterUnlock(account: "a")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(mediaSends(transport).map { $0.operationID?.rawValue } == ["op"])
        #expect(peer.deliveries.withLock { $0 }.count == 2)
    }

    // MARK: Stored before sent

    @Test func aFailingCommitWriteSendsNothingAndASameKeyRetryDeliversOnce() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let directory = vaultDirectory
        peer.hooks.withLock { $0["attachment.prepare.begin"] = { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) } }
        _ = await enqueue(repo, [try await stage(repo, "f0")]).value
        let entry = try #require(await row(repo))
        #expect(entry.state == .failed(.failed)); #expect(!entry.mayHaveBeenIssued); #expect(entry.cancellable == false)
        #expect(mediaSends(transport).isEmpty)
        #expect(methods(transport, "attachment.prepare.cancel").isEmpty)
        #expect(peer.state("p-op:0") == "accepted")
        try refuseWrites(false)
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(mediaSends(transport).map { $0.operationID?.rawValue } == ["op"])
        #expect(Set(peer.deliveries.withLock { $0 }.map(\.operation)) == ["op"])
        #expect(methods(transport, "attachment.prepare.begin").allSatisfy { $0.body["operation_id"] == .string("op:0") })
    }

    @Test func theCommitRefusesAMissingCancelledOrDeletingEntry() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport, keys: MemoryVaultKeys())
        let prepares = [(id: "p-1", generation: UInt64(2))]
        let body: JSONValue = .object(["conversation_id": .string("c")])
        await #expect(throws: OutboxStoreRefusal.noMatch) { try await repo.queue.recordPrepares("a", "c", operationID: "missing", prepares: prepares, body: body) }
        for operation in ["cancelled", "deleting"] {
            await repo.queue.enqueue("a", "c", entry: OutboxEntry(operationID: operation, text: "", created: 1, state: .queued, media: [try await stage(repo, operation)]))
        }
        #expect(await repo.queue.markCancelled("a", "c", operationID: "cancelled") == .stored)
        #expect(try await repo.queue.markDeleting("a", "c", operationID: "deleting") != nil)
        await #expect(throws: OutboxStoreRefusal.cancelled) { try await repo.queue.recordPrepares("a", "c", operationID: "cancelled", prepares: prepares, body: body) }
        await #expect(throws: OutboxStoreRefusal.deleting) { try await repo.queue.recordPrepares("a", "c", operationID: "deleting", prepares: prepares, body: body) }
        // The delete's own record of the prepares (no request) goes only to a deleting entry.
        await #expect(throws: OutboxStoreRefusal.noMatch) { try await repo.queue.recordPrepares("a", "c", operationID: "cancelled", prepares: prepares, body: nil) }
        try await repo.queue.recordPrepares("a", "c", operationID: "deleting", prepares: prepares, body: nil)
        #expect(await repo.queue.entries("a", "c").first { $0.operationID == "deleting" }?.prepareIDs == ["p-1"])
        #expect(await repo.queue.entries("a", "c").first { $0.operationID == "cancelled" }?.prepareIDs == [])
    }

    @Test func anUnreadableStoreIsNeverOverwritten() async throws {
        defer { cleanup() }
        let keys = MemoryVaultKeys()
        let file = vault(keys).file("a")
        try FileManager.default.createDirectory(at: vaultDirectory, withIntermediateDirectories: true)
        let garbage = Data((0..<200).map { UInt8($0 % 251) })
        try garbage.write(to: file)
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        _ = await enqueue(repo, [try await stage(repo, "f0")]).value
        _ = await repo.enqueue(account: "a", conversation: "d", text: "hello", operationID: "t1")
        await repo.sealForLock(account: "a")
        #expect(try Data(contentsOf: file) == garbage)
        #expect(mediaSends(transport).isEmpty)
    }

    @Test func aLateOlderWriteNeverDropsTheStoredRequest() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); peer.steps.withLock { $0 = [.park] }
        let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        let file = try await stage(repo, "f0")
        await repo.queue.enqueue("a", "c", entry: OutboxEntry(operationID: "op", text: "Caption", created: 1, state: .queued, media: [file]))
        // An unrelated write of the whole outbox starts first and is held inside the store.
        let older = AsyncGate()
        keys.holdNext.withLock { $0 = older }
        let revoke = Task { await repo.queue.addRevoke("a", message: "m-other") }
        try await eventually { older.entered }
        // The send's commit point stores the prepares and the request meanwhile.
        let send = Task { await repo.flushOutbox(account: "a", conversation: "c") }
        try await eventually {
            if await repo.queue.writersWaiting("a") >= 1 { return true }
            return await vault(keys).load("a").outbox["c"]?.first?.prepareIDs != nil
        }
        older.open()
        _ = await revoke.value
        try await eventually { peer.isParked("op") }
        let stored = try #require(await vault(keys).load("a").outbox["c"]?.first)
        #expect(stored.prepareIDs == ["p-op:0"]); #expect(stored.sendBody != nil)
        peer.release("op"); _ = await send.value
    }

    @Test func aRefusedDeleteMarkMakesNoCoreCall() async throws {
        defer { cleanup() }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.sends.withLock { $0.append({ throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }) }
        _ = await enqueue(repo, [try await stage(repo, "f0")]).value
        #expect(await row(repo)?.mayHaveBeenIssued == true)
        peer.setStates(["p-op:0": "uploading"])
        let before = transport.calls.withLock { $0 }.count
        try refuseWrites(true)
        peer.deleteConfirmed.withLock { $0 = true }
        #expect(!(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op")))
        #expect(transport.calls.withLock { $0 }.count == before)
        let entry = try #require(await row(repo))
        #expect(!entry.deleting); #expect(entry.state == .queued)
        // The confirm can be repeated once the store writes again.
        try refuseWrites(false)
        #expect(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        try await eventually { await row(repo) == nil }
        #expect(peer.state("p-op:0") == "fenced")
        #expect(peer.clientDeliveriesAfterDelete == 0)
    }
}

/// A background assertion that holds each transfer until its gate opens.
final class GatedAssertion: MediaBackgroundAssertion {
    private struct Token: MediaBackgroundToken { func end() async {} }
    let gate = AsyncGate()
    func begin(_ name: String) async -> any MediaBackgroundToken { await gate.pass(); return Token() }
}
