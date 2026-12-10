// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import Foundation
import Synchronization
import RamfluxCore
@testable import AppData

/// Delete for everyone of an unfinished media send, and the lock gate of the media engine, against
/// `MediaPeer`, which keeps the state the core keeps.
extension WorkerHoldingSuites {
@Suite(.serialized, .timeLimit(.minutes(1))) struct ChatMediaDeleteTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-delete-\(UUID().uuidString)", isDirectory: true)

    private func repository(_ transport: ProxyTransport, keys: MemoryVaultKeys = MemoryVaultKeys(), pause: @escaping @Sendable (Int) async throws -> Void = { _ in }) -> NativeChatRepository {
        NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root.appendingPathComponent("media"),
                             vaultRoot: root.appendingPathComponent("vault"), vaultKeys: keys, pause: pause)
    }
    private func methods(_ transport: ProxyTransport, _ method: String) -> [CoreRequest] { transport.calls.withLock { $0 }.filter { $0.method == method } }
    private func eventually(_ condition: @Sendable () async -> Bool) async throws {
        await waitUntil(condition)
        try #require(await condition())
    }
    private func stage(_ repo: NativeChatRepository, _ name: String) async throws -> MediaUpload {
        let outbox = try #require(await repo.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent(name); try Data(count: 2_000).write(to: file)
        return MediaUpload(file: file, fileName: name + ".bin", mime: "application/octet-stream")
    }
    private func row(_ repo: NativeChatRepository, _ operation: String = "op") async -> OutboxEntry? { await repo.outbox(account: "a", conversation: "c").first { $0.operationID == operation } }
    private func body(_ prepares: [String], caption: String = "Caption") -> JSONValue {
        .object(["conversation_id": .string("c"), "text": .string(caption), "prepares": .array(prepares.map { .object(["prepare_id": .string($0)]) })])
    }

    /// Opens "a" and sends "op" with `items` files; its own call ends as `first` decides (by default
    /// with an unknown outcome and no copy left in the core), so the entry waits with its prepares and
    /// its request sealed.
    @discardableResult
    private func waitingSend(_ peer: MediaPeer, _ repo: NativeChatRepository, items: Int = 1, caption: String = "Caption", twin: Bool = false) async throws -> [MediaUpload] {
        _ = await repo.resumeAfterUnlock(account: "a")
        if twin { peer.steps.withLock { $0.append(.suspend) } } else { peer.sends.withLock { $0.append({ throw CoreFailure(code: 30, effect: .unknown, operationID: "op") }) } }
        var uploads: [MediaUpload] = []
        for index in 0..<items { uploads.append(try await stage(repo, "f\(index)")) }
        #expect(await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: caption, items: uploads, operationID: "op") == .success([]))
        #expect(await row(repo)?.state == .queued)
        return uploads
    }
    private func confirmDelete(_ peer: MediaPeer, _ repo: NativeChatRepository) async -> Bool {
        peer.deleteConfirmed.withLock { $0 = true }
        return await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op")
    }
    /// Deleted for everyone with the message core gave.
    private func expectDeleted(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer, message: String = "m-op") async {
        let deletes = methods(transport, "conversation.delete")
        #expect(deletes.last?.body["message_id"] == .string(message)); #expect(deletes.last?.body["scope"] == .string("everyone"))
        #expect(Set(deletes.compactMap { $0.operationID?.rawValue }) == ["delete:op"])
        #expect(methods(transport, "attachment.revoke").last?.body["message_id"] == .string(message))
        #expect(await row(repo) == nil)
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.violations.withLock { $0 }.isEmpty)
    }
    /// Never delivered: the row went with no delete, no revoke and no replay.
    private func expectNeverDelivered(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer, sends: Int = 1) async {
        #expect(methods(transport, "conversation.send").filter { $0.body["prepares"] != nil }.count == sends)
        #expect(methods(transport, "conversation.delete").isEmpty); #expect(methods(transport, "attachment.revoke").isEmpty)
        #expect(await row(repo) == nil)
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.violations.withLock { $0 }.isEmpty)
    }
    /// Undecided: "Not deleted for everyone." with "It may have reached the chat.", Retry and Remove; no delete.
    private func expectUndecided(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer) async throws {
        let entry = try #require(await row(repo))
        #expect(entry.deleteNotDone); #expect(entry.deleteMayHaveReached); #expect(entry.state == .failed(.typedRefusal(OutboxEntry.deleteFailed)))
        #expect(methods(transport, "conversation.delete").isEmpty)
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    // MARK: Delete for everyone

    @Test func fencedAfterCancelIsRemovedWithoutDelete() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        let files = try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        #expect(await confirmDelete(peer, repo))
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        #expect(peer.state("p-op:0") == "fenced")
        #expect(!FileManager.default.fileExists(atPath: files[0].file.path))
        await expectNeverDelivered(repo, transport, peer)
    }

    @Test func twinThatDeliversBetweenReadAndCancelIsDeletedById() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: true)
        peer.setStates(["p-op:0": "uploading"])
        // The read says `uploading`; the parked copy then delivers and completes before the cancel runs.
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { peer.finishTwin("op") } }
        #expect(await confirmDelete(peer, repo))
        #expect(methods(transport, "attachment.prepare.status").first.map { _ in true } == true)
        #expect(peer.state("p-op:0") == "cleaning")
        #expect(peer.deliveries.withLock { $0 }.count == 2)
        await expectDeleted(repo, transport, peer)
    }

    @Test func twinInterruptedMidDeliveryIsUndecided() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: true)
        peer.setStates(["p-op:0": "uploading"])
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { peer.finishTwin("op", completeJournal: false) } }
        #expect(await confirmDelete(peer, repo))
        // The replay is refused `cancelled`: that proves nothing about the copy that delivered.
        #expect(methods(transport, "conversation.send").count == 2)
        try await expectUndecided(repo, transport, peer)
    }

    @Test func albumWithOneFencedIsNeverDelivered() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, items: 2)
        peer.setStates(["p-op:0": "uploading", "p-op:1": "committed"])
        #expect(await confirmDelete(peer, repo))
        #expect(peer.state("p-op:0") == "fenced"); #expect(peer.state("p-op:1") == "cleaning")
        await expectNeverDelivered(repo, transport, peer)
    }

    @Test func allCommittedEndsUndecidedInA() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "committed"])
        #expect(await confirmDelete(peer, repo))
        try await expectUndecided(repo, transport, peer)
    }

    @Test func partialDeliveryUsesTheStoredId() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "granted"]); peer.complete("op", deliveryState: "failed")
        #expect(await confirmDelete(peer, repo))
        await expectDeleted(repo, transport, peer)
    }

    @Test func cancelAlwaysPrecedesTheReplay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, items: 2)
        peer.setStates(["p-op:0": "admitted", "p-op:1": "admitted"]); peer.complete("op")
        let before = transport.calls.withLock { $0 }.count
        #expect(await confirmDelete(peer, repo))
        let order = transport.calls.withLock { $0 }.dropFirst(before).map(\.method).filter { ["attachment.prepare.cancel", "conversation.send", "conversation.delete"].contains($0) }
        #expect(order == ["attachment.prepare.cancel", "attachment.prepare.cancel", "conversation.send", "conversation.delete"])
        await expectDeleted(repo, transport, peer)
    }

    static let preStates = ["accepting", "accepted", "reserved", "sealing", "bound", "uploading", "committed", "granted", "admitted", "cleaning", "fenced"]
    enum Twin: String, CaseIterable, Sendable { case none, parked, continuation }
    static let cases: [(String, Bool, Twin)] = preStates.flatMap { state in
        [false, true].flatMap { completed in Twin.allCases.compactMap { twin in
            // A parked copy or a continuation exists only for a send that has not been admitted or cancelled.
            twin == .none || !["admitted", "cleaning", "fenced"].contains(state) ? (state, completed, twin) : nil
        } }
    }

    @Test(arguments: cases) func noClientCallDeliversAfterTheDelete(_ state: String, _ completed: Bool, _ twin: Twin) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: twin != .none)
        peer.setStates(["p-op:0": state])
        if completed { peer.complete("op") }
        if twin == .continuation { peer.hooks.withLock { $0["attachment.prepare.status"] = { peer.finishTwin("op", completeJournal: completed) } } }
        #expect(await confirmDelete(peer, repo))
        #expect(peer.clientDeliveriesAfterDelete == 0)
        let atCancel = twin == .continuation ? "admitted" : state
        if ["accepting", "accepted", "reserved", "sealing", "bound", "uploading", "fenced"].contains(atCancel) {
            await expectNeverDelivered(repo, transport, peer)
        } else if completed {
            await expectDeleted(repo, transport, peer)
        } else {
            try await expectUndecided(repo, transport, peer)
        }
    }

    @Test func cleaningIsNeverCancelledAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "cleaning"])
        #expect(await confirmDelete(peer, repo))
        // A second cancel would make it `fenced` and wrongly remove the row.
        #expect(methods(transport, "attachment.prepare.cancel").isEmpty)
        try await expectUndecided(repo, transport, peer)
    }

    @Test func ownCallRefusedCancelledIsNoProof() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [file], operationID: "op") }
        try await eventually { peer.isParked("op") }
        peer.setStates(["p-op:0": "committed"])
        #expect(await confirmDelete(peer, repo))
        _ = await send.value
        // The own call was answered `cancelled` (its copy was drained); the rows are `cleaning`.
        #expect(peer.state("p-op:0") == "cleaning")
        try await eventually { await row(repo)?.deleteNotDone == true }
        try await expectUndecided(repo, transport, peer)
    }

    @Test func ownCallSuccessAfterTheTapDeletesById() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [file], operationID: "op") }
        try await eventually { peer.isParked("op") }
        peer.setStates(["p-op:0": "uploading"])
        // The own call returns the message while the delete runs; the record of its completion is lost,
        // so only the message from that call can lead to the delete.
        peer.hooks.withLock { $0["attachment.prepare.status"] = {
            peer.release("op")
            let deadline = Date().addingTimeInterval(5)
            while peer.journal.withLock({ $0["op"]?.completed == nil }), Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
            peer.journal.withLock { $0["op"]?.completed = nil }
            Thread.sleep(forTimeInterval: 0.3)
        } }
        #expect(await confirmDelete(peer, repo))
        _ = await send.value
        try await eventually { await row(repo) == nil }
        await expectDeleted(repo, transport, peer)
    }

    @Test func unknownCancelResultKeepsDeleting() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        peer.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "c")] }
        #expect(await confirmDelete(peer, repo))
        #expect(await row(repo)?.deletingNow == true)
        #expect(methods(transport, "conversation.send").count == 1); #expect(methods(transport, "conversation.delete").isEmpty)
        // At the next open the delete goes on from the read and ends.
        await repo.sealForLock(account: "a")
        _ = await repo.resumeAfterUnlock(account: "a")
        await expectNeverDelivered(repo, transport, peer)
    }

    @Test func staleGenerationIsReadAgainOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        peer.cancelFailures.withLock { $0 = [CoreFailure(code: 1, effect: .none, typedName: "stale_generation")] }
        #expect(await confirmDelete(peer, repo))
        let cancels = methods(transport, "attachment.prepare.cancel")
        #expect(cancels.map { $0.body["generation"] } == [.unsigned(2), .unsigned(3)])
        #expect(methods(transport, "attachment.prepare.status").count == 2)
        await expectNeverDelivered(repo, transport, peer)

        // Twice stale: the outcome is unknown and the delete keeps running.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let repo2 = NativeChatRepository(client: RamfluxClient(transport: second), updates: NativeUpdateSource(client: RamfluxClient(transport: second)),
                                         mediaRoot: root.appendingPathComponent("media2"), pause: { _ in })
        try await waitingSend(other, repo2)
        other.setStates(["p-op:0": "uploading"])
        other.cancelFailures.withLock { $0 = [CoreFailure(code: 1, effect: .none, typedName: "stale_generation"), CoreFailure(code: 1, effect: .none, typedName: "stale_generation")] }
        #expect(await confirmDelete(other, repo2))
        #expect(await row(repo2)?.deletingNow == true)
        #expect(methods(second, "conversation.send").count == 1)
    }

    @Test func replayCarriesTheIdenticalBody() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, items: 2, caption: "  Caption with spaces\u{301} ")
        peer.setStates(["p-op:0": "admitted", "p-op:1": "admitted"]); peer.complete("op")
        #expect(await confirmDelete(peer, repo))
        let sends = methods(transport, "conversation.send")
        #expect(sends.count == 2); #expect(sends[1].operationID?.rawValue == "op"); #expect(sends[1].body == sends[0].body)
        #expect(sends[1].body["group_id"] == nil)
        await expectDeleted(repo, transport, peer)
    }

    @Test func replayAfterRestartCarriesTheIdenticalBody() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first, items: 2, caption: "Caption \u{1F600}")
        // Paused by the person, so the unlock does not replay it before the delete.
        _ = await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await first.sealForLock(account: "a")
        peer.setStates(["p-op:0": "admitted", "p-op:1": "admitted"]); peer.complete("op")
        // The fingerprint tells an absent field from null: such a body is refused.
        var nulled = try #require(peer.journal.withLock { $0["op"]?.body })
        if case .object(var fields) = nulled { fields["group_id"] = .null; nulled = .object(fields) }
        #expect(nulled != peer.journal.withLock { $0["op"]?.body })
        // A new process restores the sealed request and sends it byte for byte.
        let second = repository(transport, keys: keys)
        _ = await second.resumeAfterUnlock(account: "a")
        #expect(await confirmDelete(peer, second))
        let sends = methods(transport, "conversation.send").filter { $0.operationID?.rawValue == "op" }
        #expect(sends.last?.body == sends.first?.body)
        await expectDeleted(second, transport, peer)
    }

    @Test func missingBodyAllCleaningIsUndecided() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first)
        _ = await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await first.sealForLock(account: "a")
        // The sealed request is lost; the prepares remain.
        let vault = ChatVault(base: root.appendingPathComponent("vault"), keys: keys, outbox: { MediaStore(base: root.appendingPathComponent("media")).outbox($0) })
        var snapshot = await vault.load("a")
        snapshot.outbox["c"] = snapshot.outbox["c"]?.map { var entry = $0; entry.sendBody = nil; return entry }
        try await vault.save("a", snapshot)
        peer.setStates(["p-op:0": "committed"]); peer.complete("op")
        let second = repository(transport, keys: keys)
        _ = await second.resumeAfterUnlock(account: "a")
        #expect(await confirmDelete(peer, second))
        #expect(methods(transport, "conversation.send").count == 1)
        try await expectUndecided(second, transport, peer)
    }

    @Test func noPrepareIdsIsUndecided() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        // The first attempt fails before any prepare is begun: no prepare is recorded.
        let transport = ProxyTransport { request in
            if request.method == "attachment.prepare.begin" { throw CoreFailure(code: 9, effect: .none) }
            return try peer.handle(request)
        }
        let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op")
        #expect(await row(repo)?.prepareIDs.isEmpty == true)
        let before = transport.calls.withLock { $0 }.count
        #expect(await confirmDelete(peer, repo))
        #expect(transport.calls.withLock { $0 }.count == before)
        try await expectUndecided(repo, transport, peer)
    }

    @Test func deleteRetriesUnderTheSameKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "admitted"]); peer.complete("op")
        peer.deleteFailures.withLock { $0 = [CoreFailure(code: 9, effect: .none)] }
        #expect(await confirmDelete(peer, repo))
        // Transient: the delete keeps running with the message sealed, and goes on at the next connection.
        let waiting = try #require(await row(repo))
        #expect(waiting.deletingNow); #expect(waiting.deleteMessage == "m-op")
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(methods(transport, "conversation.delete").compactMap { $0.operationID?.rawValue } == ["delete:op", "delete:op"])
        // No cancel after the delete: the one cancel came before it.
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        await expectDeleted(repo, transport, peer)
    }

    @Test func retryOfUndecidedNeverCancelsTwice() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "committed"])
        #expect(await confirmDelete(peer, repo))
        try await expectUndecided(repo, transport, peer)
        #expect(await repo.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        #expect(methods(transport, "conversation.send").count == 3)
        try await expectUndecided(repo, transport, peer)
    }

    @Test func removeFromThisDeviceIsLocalOnly() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        let files = try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "committed"])
        #expect(await confirmDelete(peer, repo))
        try await expectUndecided(repo, transport, peer)
        let before = transport.calls.withLock { $0 }.count
        #expect(await repo.removeOutboxLocally(account: "a", conversation: "c", operationID: "op"))
        #expect(transport.calls.withLock { $0 }.count == before)
        #expect(await row(repo) == nil); #expect(!FileManager.default.fileExists(atPath: files[0].file.path))
        // Only a stopped delete can be removed this way.
        #expect(!(await repo.removeOutboxLocally(account: "a", conversation: "c", operationID: "op")))
    }

    @Test func lockDuringDeleteResumesAtUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "admitted"]); peer.complete("op")
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { entered.withLock { $0 = true }; held.wait() } }
        peer.deleteConfirmed.withLock { $0 = true }
        let delete = Task { await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op") }
        try await eventually { entered.withLock { $0 } }
        await repo.sealForLock(account: "a"); peer.close("a")
        held.signal()
        _ = await delete.value
        #expect(methods(transport, "conversation.send").count == 1); #expect(methods(transport, "conversation.delete").isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
        peer.reopen("a")
        _ = await repo.resumeAfterUnlock(account: "a")
        // From the read again: `cleaning` is not cancelled twice; the replay gives the message.
        #expect(methods(transport, "attachment.prepare.cancel").count == 1)
        await expectDeleted(repo, transport, peer)
    }

    @Test func everyCancelSkipsCleaning() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // The person's Cancel while the send prepares.
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.setStates(["p-op:0": "cleaning", "p-op:1": "cleaning"])
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.prepare.begin"] = { entered.withLock { $0 = true }; held.wait() } }
        let items = [try await stage(repo, "f0"), try await stage(repo, "f1")]
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: items, operationID: "op") }
        try await eventually { entered.withLock { $0 } }
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        held.signal()
        _ = await send.value
        #expect(methods(transport, "attachment.prepare.status").count >= 1)
        #expect(methods(transport, "attachment.prepare.cancel").isEmpty)

        // The workaround for a refused upload: nothing `fenced` after the reads, so no new key; stopped.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let repo2 = NativeChatRepository(client: RamfluxClient(transport: second), updates: NativeUpdateSource(client: RamfluxClient(transport: second)),
                                         mediaRoot: root.appendingPathComponent("media2"), pause: { _ in })
        _ = await repo2.resumeAfterUnlock(account: "a")
        other.setStates(["p-op:0": "cleaning"])
        other.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "upload_rejected") }] }
        let outbox = try #require(await repo2.mediaOutbox(account: "a"))
        let file = outbox.appendingPathComponent("f"); try Data(count: 10).write(to: file)
        _ = await repo2.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [MediaUpload(file: file, fileName: "f.bin", mime: "application/octet-stream")], operationID: "op")
        #expect(methods(second, "attachment.prepare.cancel").isEmpty)
        #expect(methods(second, "attachment.prepare.begin").count == 1)
        let entry = try #require(await repo2.outbox(account: "a", conversation: "c").first)
        #expect(entry.operationID == "op"); #expect(entry.stopped); #expect(!entry.deleting)

        // A stopped send offers no Retry; one asked for anyway sends and cancels nothing.
        let before = second.calls.withLock { $0 }.count
        #expect(await repo2.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(second.calls.withLock { $0 }.count == before)
        #expect(methods(second, "attachment.prepare.cancel").isEmpty)
    }

    @Test func notSentAfterUnknownAttemptIsNotDiscardedLocally() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        // The first attempt reaches one of two devices and ends unknown.
        peer.steps.withLock { $0 = [.interrupt(1)] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [file], operationID: "op")
        #expect(await row(repo)?.state == .queued)
        peer.devices.withLock { $0.append("d3") }
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "recipient_limit") }] }
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        let notSent = try #require(await row(repo))
        #expect(notSent.state == .failed(.typedRefusal("recipient_limit")))
        #expect(notSent.notSentAfterIssue); #expect(notSent.deletableWhileSending)
        #expect(!(await repo.discardOutbox(account: "a", conversation: "c", operationID: "op")))
        #expect(await row(repo) != nil)
        #expect(await confirmDelete(peer, repo))
        #expect(peer.state("p-op:0") == "cleaning")
        try await expectUndecided(repo, transport, peer)
    }

    @Test func reconciliationIsDetectedOnlyByReasonCode() async throws {
        let named = CoreFailure(code: 1, effect: .none, typedName: "OperationReconciliationRequired", statusName: "OperationReconciliationRequired", reason: "OperationReconciliationRequired")
        #expect(!ChatMediaEngine.liveTwin(named))
        #expect(ChatMediaEngine.liveTwin(MediaPeer.reconciliation))
        defer { try? FileManager.default.removeItem(at: root) }
        // A fake one in the replay is "anything else": undecided at once, with no waits.
        for (failure, expectedWaits) in [(named, [Int]()), (MediaPeer.reconciliation, [2_000, 4_000, 8_000])] {
            let peer = MediaPeer(); let transport = ProxyTransport(peer.handle)
            let waits = Mutex<[Int]>([])
            let repo = NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)),
                                            mediaRoot: root.appendingPathComponent(UUID().uuidString), pause: { wait in if wait >= 2_000 { waits.withLock { $0.append(wait) } } })
            try await waitingSend(peer, repo)
            peer.setStates(["p-op:0": "admitted"]); peer.complete("op")
            peer.sends.withLock { $0 = Array(repeating: { throw failure }, count: 4) }
            #expect(await confirmDelete(peer, repo))
            #expect(waits.withLock { $0 } == expectedWaits)
            try await expectUndecided(repo, transport, peer)
        }
    }

    // MARK: Lock gate

    @Test func freshEngineMakesNoCallBeforeOpen() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first)
        peer.setStates(["p-op:0": "committed"])
        peer.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "c")] }
        #expect(await confirmDelete(peer, first))
        #expect(await row(first)?.deletingNow == true)
        await first.sealForLock(account: "a")
        let before = transport.calls.withLock { $0 }.count
        // A new process with a waiting delete: nothing is called before the account opens.
        let second = repository(transport, keys: keys)
        #expect(await second.flushOutbox(account: "a", conversation: "c").isEmpty)
        #expect(await second.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
        #expect(!(await second.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op")))
        await second.transferChanged(.object(["direction": .string("upload"), "prepare_id": .string("p-op:0"), "generation": .number(2), "phase": .string("paused")]))
        #expect(await second.download(account: "a", attachment: AttachmentRecord(id: "x#0", name: "", mime: "image/jpeg", messageID: "x", conversationID: "c", availableUntil: 4_000_000_000)) == .failed(.locked, retryable: true))
        #expect(transport.calls.withLock { $0 }.count == before)
        #expect(await row(second)?.deletingNow == true)
    }

    @Test func appLockedEventClosesTheAccount() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op") }
        try await eventually { peer.isParked("op") }
        await ChatLockFollow.follow(SessionSnapshot(phase: .ready, activeAccountID: "a"), chat: repo)
        #expect(await repo.media.openEpoch("a") != nil)
        // The timeout lock: the next snapshot says the app lock covers the account again.
        await ChatLockFollow.follow(SessionSnapshot(phase: .ready, activeAccountID: "a", appLocked: true), chat: repo)
        #expect(await repo.media.openEpoch("a") == nil)
        await repo.transferChanged(.object(["direction": .string("upload"), "prepare_id": .string("p-op:0"), "generation": .number(2), "phase": .string("paused")]))
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        peer.release("op"); _ = await send.value
    }

    @Test func resultOfACallInFlightAtLockIsNotActedOn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle)
        let checks = Mutex(false)
        let repo = repository(transport) { wait in
            guard wait >= 1_000 else { return }
            await waitUntil { checks.withLock { $0 } }
            try Task.checkCancellation()
        }
        try await waitingSend(peer, repo)
        await repo.sealForLock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        try await eventually { peer.isParked("op") }
        let lists = methods(transport, "attachment.transfer.list").count
        // The check after the replay reads the list; the account locks while that read is on its way.
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.transfer.list"] = { entered.withLock { $0 = true }; held.wait() } }
        checks.withLock { $0 = true }
        try await eventually { entered.withLock { $0 } }
        await repo.sealForLock(account: "a"); peer.close("a")
        _ = peer.transferPaused.withLock { $0.insert("p-op:0") }
        held.signal()
        for _ in 0..<2_000 { await Task.yield() }
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(methods(transport, "attachment.transfer.list").count == lists + 1)
        #expect(await repo.media.listedPrepares("a").isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
        peer.reopen("a"); peer.release("op"); _ = await unlock.value
    }

    @Test func refreshWithAStaleEpochMakesNoCall() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        let epoch = await repo.media.openAccount("a")
        await repo.media.closeAccount("a")
        await repo.media.refreshListed("a", epoch: epoch)
        #expect(methods(transport, "attachment.transfer.list").isEmpty)
        let next = await repo.media.openAccount("a")
        #expect(next != epoch)
        await repo.media.refreshListed("a", epoch: next)
        #expect(methods(transport, "attachment.transfer.list").count == 1)
    }

    @Test func unlockPassStopsWhenLockedMidway() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        _ = peer.transferPaused.withLock { $0.insert("p-op:0") }
        await repo.sealForLock(account: "a")
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.transfer.list"] = { entered.withLock { $0 = true }; held.wait() } }
        let sends = methods(transport, "conversation.send").count
        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        try await eventually { entered.withLock { $0 } }
        await repo.sealForLock(account: "a"); peer.close("a")
        held.signal()
        #expect(await unlock.value.isEmpty)
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(methods(transport, "conversation.send").count == sends)
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    @Test func closingOneAccountKeepsAnothersPauses() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        peer.rows.withLock { $0["pa"] = MediaPeer.Row(state: "uploading", generation: 2, account: "a"); $0["pb"] = MediaPeer.Row(state: "uploading", generation: 2, account: "b") }
        peer.transferPaused.withLock { $0 = ["pa", "pb"] }
        let engine = repo.media
        let a = await engine.openAccount("a"), b = await engine.openAccount("b")
        await engine.refreshListed("a", epoch: a); await engine.refreshListed("b", epoch: b)
        await engine.closeAccount("b")
        #expect(await engine.listedPrepares("a") == ["pa"])
        await engine.resumeListedPauses("a", prepares: ["pa"], epoch: a) { _ in false }
        #expect(methods(transport, "attachment.transfer.resume").map { $0.body["prepare_id"] } == [.string("pa")])
    }

    @Test func unlockPassRunsOncePerOpen() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first)
        await first.sealForLock(account: "a")
        _ = peer.transferPaused.withLock { $0.insert("p-op:0") }
        let lists = methods(transport, "attachment.transfer.list").count, sends = methods(transport, "conversation.send").count
        // The checks after the replay wait until the send ends (then they are cancelled).
        let second = repository(transport, keys: keys) { wait in if wait >= 1_000 { try await Task.sleep(for: .seconds(3_600)) } }
        async let one = second.resumeAfterUnlock(account: "a")
        async let two = second.resumeAfterUnlock(account: "a")
        _ = await (one, two)
        try await eventually { await second.outbox(account: "a", conversation: "c").isEmpty }
        #expect(methods(transport, "attachment.transfer.list").count - lists == 1)
        #expect(methods(transport, "attachment.transfer.resume").count == 1)
        #expect(methods(transport, "conversation.send").count - sends == 1)
    }

    @Test func removalCancelsImportsAndPreparesThenNothingIsRecreated() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        // A running upload.
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op") }
        try await eventually { peer.isParked("op") }
        peer.setStates(["p-op:0": "uploading"])
        // A running download, held in its status read.
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.import.status"] = { entered.withLock { $0 = true }; held.wait() } }
        let attachment = AttachmentRecord(id: "x#0", name: "", mime: "image/jpeg", messageID: "x", conversationID: "c", availableUntil: 4_000_000_000)
        let download = Task { await repo.download(account: "a", attachment: attachment) }
        try await eventually { entered.withLock { $0 } }
        let mediaRoot = MediaStore(base: root.appendingPathComponent("media")).accountRoot("a")
        let rootPresent = Mutex<[String: Bool]>([:])
        peer.hooks.withLock {
            $0["attachment.import.cancel"] = { rootPresent.withLock { $0["import"] = FileManager.default.fileExists(atPath: mediaRoot.path) } }
            $0["attachment.prepare.cancel"] = { rootPresent.withLock { $0["prepare"] = FileManager.default.fileExists(atPath: mediaRoot.path) } }
        }
        await repo.purgeMedia(account: "a")
        #expect(rootPresent.withLock { $0 } == ["import": true, "prepare": true])
        #expect(methods(transport, "attachment.import.cancel").map { $0.body["import_id"] } == [.string("i-import:" + MediaStore.hash("x") + ":0")])
        #expect(methods(transport, "attachment.prepare.cancel").map { $0.body["prepare_id"] } == [.string("p-op:0")])
        held.signal()
        // The download stops without a file.
        if case .ready = await download.value { Issue.record("A download that outlived the purge must not store its file") }
        _ = await send.value
        // The download finished after the purge: nothing was written, and nothing recreates the folders.
        #expect(!FileManager.default.fileExists(atPath: mediaRoot.path))
        #expect(await repo.mediaOutbox(account: "a") == nil)
        #expect(!FileManager.default.fileExists(atPath: mediaRoot.path))
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
    }

    @Test func userPauseIsNeverResumedAutomatically() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        _ = await repo.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await repo.sealForLock(account: "a")
        _ = await repo.resumeAfterUnlock(account: "a")
        await repo.transferChanged(.object(["direction": .string("upload"), "prepare_id": .string("p-op:0"), "generation": .number(2), "phase": .string("paused")]))
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        try await eventually { peer.isParked("op") }
        peer.release("op"); _ = await send.value
    }

    @Test(arguments: [false, true]) func systemPauseIsResumedOnTheSnapshot(_ refused: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        peer.refuseResume.withLock { $0 = refused }
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let items = [try await stage(repo, "f0"), try await stage(repo, "f1")]
        var progress = await repo.sendProgress(account: "a", conversation: "c").makeAsyncIterator()
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: items, operationID: "op") }
        while let update = await progress.next() { if !update.isEnd, case .uploading = update.progress { break } }
        await repo.transferChanged(.object(["direction": .string("upload"), "prepare_id": .string("p-op:0"), "generation": .number(2), "phase": .string("paused")]))
        #expect(methods(transport, "attachment.transfer.resume").map { $0.body["prepare_id"] } == [.string("p-op:0"), .string("p-op:1")])
        try await eventually { peer.isParked("op") }
        peer.release("op")
        // A refused resume (the core resumed it already) is silent: the send completes.
        _ = await send.value
        try await eventually { await row(repo) == nil }
        #expect(peer.deliveries.withLock { $0 }.count == 2)
    }

    /// Paused test time: the waits of the checks after a replay advance it (each paused second takes
    /// 50 ms of real time, so the send under test can reach its paused start meanwhile). A wait that
    /// would take it past `limit` blocks until it is cancelled, so nothing after that point can help
    /// the send along.
    private final class TestClock: Sendable {
        let now = Mutex(0)
        let limit: Int
        init(limit: Int) { self.limit = limit }
        @Sendable func pause(_ milliseconds: Int) async throws {
            if now.withLock({ $0 }) + milliseconds > limit { try await Task.sleep(for: .seconds(3_600)) }
            try await Task.sleep(for: .milliseconds(milliseconds / 20))
            now.withLock { $0 += milliseconds }
        }
    }

    /// A send the lock drained starts paused after the unlock and is released only by the client's
    /// `attachment.transfer.resume` (the test double never releases it on its own): it completes
    /// within 2 s of paused test time.
    @Test(arguments: [false, true]) func drainedReplayStartsPausedAndIsResumed(_ refused: Bool) async throws {
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let clock = TestClock(limit: 2_000)
        defer { peer.abandonPaused(); try? FileManager.default.removeItem(at: root) }
        let repo = repository(transport, pause: clock.pause)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.drain] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op")
        // Drained by the lock: waiting, never "Not sent".
        #expect(await row(repo)?.state == .queued)
        await repo.sealForLock(account: "a")
        peer.refuseResume.withLock { $0 = refused }
        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        await waitUntil { !peer.deliveries.withLock { $0 }.isEmpty }
        try #require(!peer.deliveries.withLock { $0 }.isEmpty, "The drained replay did not complete")
        try await eventually { await row(repo) == nil }
        #expect(clock.now.withLock { $0 } <= 2_000)
        #expect(!methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(peer.deliveries.withLock { $0 }.count == 2)
        _ = await unlock.value
    }

    /// The same drain with the client's resumes switched off: after 60 s of paused test time the send
    /// is still paused and the test double recorded no completion. This guards the test double itself.
    @Test func drainedReplayDoesNotCompleteWithoutAClientResume() async throws {
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let clock = TestClock(limit: 60_000)
        defer { peer.abandonPaused(); try? FileManager.default.removeItem(at: root) }
        let repo = repository(transport, pause: clock.pause)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.drain] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op")
        await repo.sealForLock(account: "a")
        await repo.media.setSystemResumes(false)
        let unlock = Task { await repo.resumeAfterUnlock(account: "a") }
        try await eventually { peer.pausedStarts.withLock { $0.contains("op") } }
        // Every check after the replay runs (1 + 3 + 8 + 20 s), then the clock is moved to 60 s.
        try await eventually { clock.now.withLock { $0 } >= 32_000 }
        clock.now.withLock { $0 = max($0, 60_000) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(peer.pausedStarts.withLock { $0.contains("op") })
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
        #expect(peer.journal.withLock { $0["op"]?.completed } == nil)
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        peer.abandonPaused()
        _ = await unlock.value
    }

    @Test func liveTwinWaitIsCappedAndStepsAside() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // Once the text is queued, a wait ends only after the text went: the text must go while the send
        // waits, and its place in the call order does not depend on how fast the replays run.
        let queued = Mutex(false), peer = MediaPeer(), transport = ProxyTransport(peer.handle)
        let repo = repository(transport) { _ in if queued.withLock({ $0 }) { await waitUntil { peer.texts.withLock { $0 }.contains("t") } } }
        try await waitingSend(peer, repo, twin: true)
        // The parked copy never ends: every replay is refused as a live twin.
        queued.withLock { $0 = true }
        _ = await repo.enqueue(account: "a", conversation: "c", text: "behind", operationID: "t")
        try await eventually { await row(repo)?.state == .failed(.typedRefusal(ChatMediaEngine.liveTwinGaveUp)) }
        // 1, 2, 3, 4 s, then 5 s waits up to five minutes in all: 62 waits, 63 replays.
        #expect(methods(transport, "conversation.send").filter { $0.body["prepares"] != nil }.count == 64)
        // The text behind it went at the first wait.
        let order = transport.calls.withLock { $0 }.filter { $0.method == "conversation.send" }.map { $0.operationID?.rawValue ?? "" }
        let text = try #require(order.firstIndex(of: "t"))
        #expect(text <= 3)
        #expect(peer.texts.withLock { $0 } == ["t"])
        // "Not sent" with Retry, never discarded locally.
        #expect(await row(repo)?.notSentAfterIssue == true)
    }

    @Test func resumeInFlightThenUserPauseIsPausedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first)
        await first.sealForLock(account: "a")
        _ = peer.transferPaused.withLock { $0.insert("p-op:0") }
        // The unlock pass resumes the listed pause; the user pauses while that resume is on its way.
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.transfer.resume"] = { entered.withLock { $0 = true }; held.wait() } }
        let second = repository(transport, keys: keys)
        let unlock = Task { await second.resumeAfterUnlock(account: "a") }
        try await eventually { entered.withLock { $0 } }
        _ = await second.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        held.signal()
        _ = await unlock.value
        let transfers = transport.calls.withLock { $0 }.map(\.method).filter { $0 == "attachment.transfer.pause" || $0 == "attachment.transfer.resume" }
        #expect(transfers == ["attachment.transfer.resume", "attachment.transfer.pause"])
        #expect(methods(transport, "conversation.send").count == 1)
        #expect(await row(second)?.paused == true)
    }

    // MARK: New keys, Cancel and stopped sends

    /// Operations the peer received a delivery of.
    private func deliveredOperations(_ peer: MediaPeer) -> Set<String> { Set(peer.deliveries.withLock { $0 }.map(\.operation)) }
    /// Every `attachment.prepare.begin` used the send's own key.
    private func onlyOldKeyPrepared(_ transport: ProxyTransport, _ operation: String = "op") -> Bool {
        methods(transport, "attachment.prepare.begin").allSatisfy { $0.body["operation_id"]?.string?.hasPrefix(operation + ":") == true }
    }
    /// A stopped send: its key, body and prepares kept, no Retry, Delete for everyone and Remove offered.
    private func expectStopped(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer) async throws {
        let entry = try #require(await row(repo))
        #expect(entry.stopped); #expect(!entry.deleting); #expect(!entry.deleteNotDone)
        #expect(entry.prepareIDs == ["p-op:0"]); #expect(entry.sendBody != nil)
        #expect(entry.removableLocally); #expect(entry.deletableWhileSending); #expect(!entry.cancellable)
        #expect(onlyOldKeyPrepared(transport))
        #expect(methods(transport, "conversation.send").allSatisfy { $0.operationID?.rawValue == "op" || $0.body["prepares"] == nil })
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }
    /// Rewrites the sealed entry of "op" as an older build left it (cancelled or failed after its
    /// request was sealed) and opens it in a new process.
    private func olderBuildEntry(_ peer: MediaPeer, _ transport: ProxyTransport, keys: MemoryVaultKeys, failure: String, twin: Bool = false, fencedProof: Bool = false) async throws -> NativeChatRepository {
        let first = repository(transport, keys: keys)
        try await waitingSend(peer, first, twin: twin)
        _ = await first.setOutboxPaused(account: "a", conversation: "c", operationID: "op", paused: true)
        await first.sealForLock(account: "a")
        let vault = ChatVault(base: root.appendingPathComponent("vault"), keys: keys, outbox: { MediaStore(base: root.appendingPathComponent("media")).outbox($0) })
        var snapshot = await vault.load("a")
        snapshot.outbox["c"] = snapshot.outbox["c"]?.map { var entry = $0; entry.failure = failure; entry.paused = nil; entry.fencedProof = fencedProof ? true : nil; return entry }
        try await vault.save("a", snapshot)
        let second = repository(transport, keys: keys)
        _ = await second.resumeAfterUnlock(account: "a")
        return second
    }

    @Test func cancelOfASealedQueuedEntryRunsTheFullProcedure() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: true)
        peer.setStates(["p-op:0": "uploading"])
        // The row offers no plain Cancel: its Cancel is the delete for everyone.
        let entry = try #require(await row(repo))
        #expect(!entry.cancellable); #expect(entry.cancelDeletesForEveryone); #expect(entry.deletableWhileSending)
        let before = transport.calls.withLock { $0 }.count
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .tooLate)
        #expect(transport.calls.withLock { $0 }.count == before)
        #expect(await row(repo)?.state == .queued)
        // After the confirm the procedure reaches core, never zero calls, and ends by the table.
        #expect(await confirmDelete(peer, repo))
        #expect(methods(transport, "attachment.prepare.status").count + methods(transport, "attachment.prepare.cancel").count >= 1)
        await expectNeverDelivered(repo, transport, peer)
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
    }

    /// The reviewer's first probe: the parked copy delivers after the person's Cancel. The Cancel is
    /// refused locally, no "Send again" under a new key exists, and one operation is delivered.
    @Test func cancelledThenSentAgainDeliversOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: true)
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .tooLate)
        peer.finishTwin("op")
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(deliveredOperations(peer) == ["op"])
        #expect(peer.deliveries.withLock { $0 }.count == 2)
        #expect(await row(repo) == nil)
        #expect(onlyOldKeyPrepared(transport))
    }

    @Test func replayPreparingOffersOnlyDeleteForEveryone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        // The replay holds in its preparation.
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.prepare.begin"] = { entered.withLock { $0 = true }; held.wait() } }
        let flush = Task { await repo.flushOutbox(account: "a", conversation: "c") }
        try await eventually { entered.withLock { $0 } }
        let entry = try #require(await row(repo))
        #expect(entry.state == .sending); #expect(!entry.cancellable); #expect(entry.cancelDeletesForEveryone)
        #expect(!(await repo.media.requestCancel("a", operationID: "op")))
        #expect(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .tooLate)
        peer.setStates(["p-op:0": "uploading"])
        #expect(await confirmDelete(peer, repo))
        held.signal()
        _ = await flush.value
        try await eventually { await row(repo) == nil }
        await expectNeverDelivered(repo, transport, peer)
    }

    @Test func sendAgainAfterAPossiblyIssuedAttemptKeepsTheOldKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c", twin: true)
        #expect(await row(repo)?.state == .cancelled)
        // The parked copy delivers just before the phone's cancel.
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { peer.finishTwin("op") } }
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        #expect(peer.state("p-op:0") == "cleaning")
        try await expectStopped(repo, transport, peer)
        #expect(deliveredOperations(peer) == ["op"])
        #expect(methods(transport, "conversation.send").filter { $0.body["prepares"] != nil }.count == 1)
    }

    @Test func sendAgainWithAFencedProofMintsANewKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c")
        peer.setStates(["p-op:0": "uploading"])
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        #expect(peer.state("p-op:0") == "fenced")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        let operations = deliveredOperations(peer)
        #expect(operations.count == 1); #expect(!operations.contains("op"))
        #expect(peer.deliveries.withLock { $0 }.count == 2)

        // A proof sealed with the entry (here by an earlier process): Send again mints the new key
        // without reading or cancelling again.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        try FileManager.default.removeItem(at: root)
        let proven = try await olderBuildEntry(other, second, keys: MemoryVaultKeys(), failure: "c", fencedProof: true)
        #expect(await row(proven)?.fencedProof == true)
        _ = await proven.retryOutbox(account: "a", conversation: "c", operationID: "op")
        try await eventually { await proven.outbox(account: "a", conversation: "c").isEmpty }
        #expect(methods(second, "attachment.prepare.status").isEmpty); #expect(methods(second, "attachment.prepare.cancel").isEmpty)
        #expect(!deliveredOperations(other).contains("op")); #expect(deliveredOperations(other).count == 1)
    }

    @Test func expiredOnAGrantedRowDoesNotReprepare() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        // The first attempt reaches one of two devices: rows `granted`, the journal pending.
        peer.steps.withLock { $0 = [.interrupt(1), .refuse("expired")] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "Caption", items: [file], operationID: "op")
        #expect(await row(repo)?.state == .queued)
        // The same-key replay is refused `expired`.
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(peer.state("p-op:0") == "cleaning")
        try await expectStopped(repo, transport, peer)
        #expect(deliveredOperations(peer) == ["op"]); #expect(peer.deliveries.withLock { $0 }.count == 1)
        #expect(methods(transport, "attachment.prepare.begin").count == 2)
    }

    @Test func expiredFromDrawStillReprepares() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        // Refused before commit: the core fenced the row.
        peer.sends.withLock { $0 = [{ peer.setStates(["p-op:0": "fenced"]); throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        // The `fenced` row is read and not cancelled again.
        #expect(methods(transport, "attachment.prepare.status").count == 1); #expect(methods(transport, "attachment.prepare.cancel").isEmpty)
        let operations = deliveredOperations(peer)
        #expect(operations.count == 1); #expect(!operations.contains("op")); #expect(peer.deliveries.withLock { $0 }.count == 2)
    }

    enum Trigger: String, CaseIterable, Sendable { case uploadRejected, expired, cancelledReplay, retryOfOlderNotSent, sendAgainOfOlderCancelled }
    static let triggers: [(Trigger, Bool)] = Trigger.allCases.flatMap { trigger in [false, true].map { (trigger, $0) } }

    @Test(arguments: triggers) func everyReprepareTriggerRunsK(_ trigger: Trigger, _ fenced: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo: NativeChatRepository
        switch trigger {
        case .uploadRejected, .expired, .cancelledReplay:
            repo = repository(transport, keys: keys)
            try await waitingSend(peer, repo)
            let code = switch trigger { case .uploadRejected: "upload_rejected"; case .expired: "expired"; default: "cancelled" }
            peer.setStates(["p-op:0": fenced ? "uploading" : "granted"])
            peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: code) }] }
            _ = await repo.flushOutbox(account: "a", conversation: "c")
        case .retryOfOlderNotSent, .sendAgainOfOlderCancelled:
            repo = try await olderBuildEntry(peer, transport, keys: keys, failure: trigger == .retryOfOlderNotSent ? "t:upload_rejected" : "c")
            peer.setStates(["p-op:0": fenced ? "uploading" : "granted"])
            _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        }
        #expect(methods(transport, "attachment.prepare.status").count >= 1)
        if !fenced {
            #expect(peer.state("p-op:0") == "cleaning")
            try await expectStopped(repo, transport, peer)
            return
        }
        #expect(peer.state("p-op:0") == "fenced")
        // A cancelled replay with the proof reads "Cancelled"; its "Send again" needs no new read.
        if trigger == .cancelledReplay {
            let entry = try #require(await row(repo))
            #expect(entry.state == .cancelled); #expect(entry.fencedProof)
            let statuses = methods(transport, "attachment.prepare.status").count
            _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
            #expect(methods(transport, "attachment.prepare.status").count == statuses)
        }
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        let operations = deliveredOperations(peer)
        #expect(operations.count == 1); #expect(!operations.contains("op"))
    }

    @Test func unknownCancelResultNeverMintsAKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c")
        peer.setStates(["p-op:0": "uploading"])
        peer.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "k")] }
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        // No new key, no row change, nothing prepared or sent.
        let entry = try #require(await row(repo))
        #expect(entry.state == .cancelled); #expect(!entry.fencedProof); #expect(entry.prepareIDs == ["p-op:0"])
        #expect(onlyOldKeyPrepared(transport))
        #expect(methods(transport, "attachment.prepare.begin").count == 1)
        #expect(methods(transport, "conversation.send").count == 1)
        // At the next open the rule runs again and decides.
        await repo.sealForLock(account: "a")
        _ = await repo.resumeAfterUnlock(account: "a")
        #expect(peer.state("p-op:0") == "fenced")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        let operations = deliveredOperations(peer)
        #expect(operations.count == 1); #expect(!operations.contains("op"))

        // The automatic path: a replay refused `expired` whose cancel is unknown keeps waiting under its key.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let repo2 = NativeChatRepository(client: RamfluxClient(transport: second), updates: NativeUpdateSource(client: RamfluxClient(transport: second)),
                                         mediaRoot: root.appendingPathComponent("media2"), pause: { _ in })
        try await waitingSend(other, repo2)
        other.setStates(["p-op:0": "granted"])
        other.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        other.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "k")] }
        _ = await repo2.flushOutbox(account: "a", conversation: "c")
        let waiting = try #require(await row(repo2))
        #expect(waiting.operationID == "op"); #expect(waiting.state == .queued); #expect(!waiting.stopped)
        #expect(onlyOldKeyPrepared(second))
    }

    // MARK: A new key against a delete for everyone (rules K0-2, K0-3)

    /// Holds the next `attachment.prepare.cancel` (the new-key rule's cancel) until `signal`.
    final class HeldCall: Sendable { let gate = DispatchSemaphore(value: 0); let entered = Mutex(false) }
    private func holdCancel(_ peer: MediaPeer) -> HeldCall {
        let held = HeldCall()
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { held.entered.withLock { $0 = true }; held.gate.wait() } }
        return held
    }
    /// Nothing was prepared, sent or delivered under any key but the send's own after the confirm.
    private func expectNoNewKey(_ repo: NativeChatRepository, _ transport: ProxyTransport, _ peer: MediaPeer) async throws {
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(peer.state("p-op:0") == "fenced")
        #expect(onlyOldKeyPrepared(transport))
        #expect(methods(transport, "conversation.send").allSatisfy { $0.operationID?.rawValue == "op" })
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.deliveries.withLock { $0 }.isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    enum Refusal: String, CaseIterable, Sendable { case expired, uploadRejected }
    static let refusals: [(Refusal, Bool)] = Refusal.allCases.flatMap { refusal in [false, true].map { (refusal, $0) } }

    /// The auditor's R67-1 probe: a replay is refused, and while the new-key rule's cancel is held the
    /// person confirms the delete for everyone (with or without its intent write held too). The delete
    /// waits for the lock and stores nothing meanwhile; the automatic mint waits for the delete and
    /// then finds the intent stored, so no key is minted and nothing is delivered after the confirm.
    @Test(arguments: refusals) func automaticMintNeverSendsAfterAConfirmedDelete(_ refusal: Refusal, _ holdWrite: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        let code = refusal == .expired ? "expired" : "upload_rejected"
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: code) }] }
        let held = holdCancel(peer)
        let flush = Task { await repo.flushOutbox(account: "a", conversation: "c") }
        try await eventually { held.entered.withLock { $0 } }
        let write = AsyncGate()
        if holdWrite { keys.holdNext.withLock { $0 = write } }
        let delete = Task { peer.deleteConfirmed.withLock { $0 = true }; return await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op") }
        // The delete waits for the rule's lock and stores nothing before it holds it.
        try await eventually { await repo.media.entryRunWaiting("a", operationID: "op") == 1 }
        #expect(await row(repo)?.deleting == false)
        held.gate.signal()
        if holdWrite {
            try await eventually { write.entered }
            // The mint waits for the delete's lock while the intent is being written: no new key yet.
            try await eventually {
                let minted = await repo.queue.entries("a", "c").map(\.operationID) != ["op"]
                let waiting = await repo.media.entryRunWaiting("a", operationID: "op"), writers = await repo.queue.writersWaiting("a")
                return minted || waiting == 1 || writers >= 1
            }
            #expect(await repo.media.entryRunWaiting("a", operationID: "op") == 1)
            #expect(await repo.queue.entries("a", "c").map(\.operationID) == ["op"])
            write.open()
        }
        #expect(await delete.value)
        _ = await flush.value
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        try await expectNoNewKey(repo, transport, peer)
    }

    enum ManualPath: String, CaseIterable, Sendable { case sendAgain, unlockPass }

    /// The same probe for "Send again" and for the unlock pass that runs an undecided "Send again"
    /// again: the mint takes the old key's lock and finds the delete's intent stored.
    @Test(arguments: ManualPath.allCases) func manualMintNeverSendsAfterAConfirmedDelete(_ path: ManualPath) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c")
        peer.setStates(["p-op:0": "uploading"])
        if path == .unlockPass {
            // The first cancel-then-read is undecided: the unlock pass runs it again.
            peer.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "k")] }
            _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
            #expect(await row(repo)?.state == .cancelled)
            await repo.sealForLock(account: "a")
        }
        let held = holdCancel(peer)
        let run = Task {
            if path == .sendAgain { _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op") } else { _ = await repo.resumeAfterUnlock(account: "a") }
        }
        try await eventually { held.entered.withLock { $0 } }
        let delete = Task { peer.deleteConfirmed.withLock { $0 = true }; return await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op") }
        try await eventually { await repo.media.entryRunWaiting("a", operationID: "op") == 1 }
        #expect(await row(repo)?.deleting == false)
        held.gate.signal()
        #expect(await delete.value)
        _ = await run.value
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        try await expectNoNewKey(repo, transport, peer)
    }

    /// "Send again" mints only holding the old key's lock: while another sequence of the send holds
    /// it, the entry keeps its key and nothing is prepared; the mint follows once the lock is free.
    @Test func sendAgainWaitsForTheEntryLockBeforeItMints() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c", fencedProof: true)
        await repo.media.beginEntryRun("a", operationID: "op")
        let done = Mutex(false)
        let retry = Task { _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op"); done.withLock { $0 = true } }
        try await eventually { await repo.media.entryRunWaiting("a", operationID: "op") == 1 || done.withLock { $0 } }
        #expect(await repo.outbox(account: "a", conversation: "c").map(\.operationID) == ["op"])
        #expect(await row(repo)?.state == .cancelled)
        #expect(methods(transport, "attachment.prepare.begin").count == 1)
        await repo.media.endEntryRun("a", operationID: "op")
        await retry.value
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(!deliveredOperations(peer).contains("op")); #expect(deliveredOperations(peer).count == 1)
    }

    enum NewKeyStage: String, CaseIterable, Sendable { case preparing, issued }

    /// Rule K0-3: the mint lands first, and a delete for everyone confirmed on the old key follows the
    /// send to its new key. A new key still preparing gets the local cancel (stored before the delete
    /// answers; nothing is sent); one already issued gets the delete for everyone. Never "delete
    /// failed", and nothing is delivered.
    @Test(arguments: NewKeyStage.allCases) func aDeleteAfterTheMintFollowsTheNewKey(_ stage: NewKeyStage) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        // A failure must report, never hang: the held prepare and any parked send are released on every exit.
        defer { held.signal() }
        // The new key's first prepare is held while it is still preparing.
        let transport = ProxyTransport { request in
            if stage == .preparing, request.method == "attachment.prepare.begin", request.body["operation_id"]?.string?.hasPrefix("op:") == false,
               entered.withLock({ seen in defer { seen = true }; return !seen }) { _ = held.wait(timeout: .now() + 20) }
            return try peer.handle(request)
        }
        let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        if stage == .issued { peer.steps.withLock { $0 = [.park] } }
        let flushed = Mutex(false)
        let flush = Task { let result = await repo.flushOutbox(account: "a", conversation: "c"); flushed.withLock { $0 = true }; return result }
        if stage == .preparing {
            try await eventually { entered.withLock { $0 } }
        } else {
            try await eventually { if let key = await repo.outbox(account: "a", conversation: "c").first?.operationID, key != "op" { peer.isParked(key) } else { false } }
        }
        let fresh = try #require(await repo.outbox(account: "a", conversation: "c").first?.operationID)
        defer { peer.release(fresh) }
        #expect(fresh != "op"); #expect(await repo.queue.mintedKey("a", operationID: "op") == fresh)
        peer.deleteConfirmed.withLock { $0 = true }
        // A delete that stops following the new key answers false; stop here instead of waiting on the parked send.
        try #require(await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        if stage == .preparing {
            // Stored as cancelled before the delete answered; the stopped send cancels what it began.
            #expect(await row(repo, fresh)?.state == .cancelled)
            held.signal()
            try await eventually { flushed.withLock { $0 } }
            _ = await flush.value
            let entry = try #require(await row(repo, fresh))
            #expect(entry.state == .cancelled); #expect(entry.sendAgainOffered); #expect(!entry.mayHaveBeenIssued)
            #expect(peer.state("p-\(fresh):0") == "fenced")
        } else {
            try await eventually { flushed.withLock { $0 } }
            _ = await flush.value
            try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
            #expect(peer.state("p-\(fresh):0") == "fenced")
        }
        #expect(methods(transport, "conversation.send").filter { $0.operationID?.rawValue == fresh }.count == (stage == .issued ? 1 : 0))
        #expect(peer.clientDeliveriesAfterDelete == 0); #expect(peer.deliveries.withLock { $0 }.isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    /// Rule K0-3 for the person's Cancel: a Cancel tapped on the old row while the new key is being
    /// minted (its first prepare held) is handed over to the new key. The answer is `.cancelled`, the
    /// new row is stored as cancelled, and nothing is sent, prepared again or delivered under it.
    @Test func aCancelOnTheOldKeyDuringTheMintFollowsTheNewKey() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer()
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        defer { held.signal() }
        let transport = ProxyTransport { request in
            if request.method == "attachment.prepare.begin", request.body["operation_id"]?.string?.hasPrefix("op:") == false,
               entered.withLock({ seen in defer { seen = true }; return !seen }) { _ = held.wait(timeout: .now() + 20) }
            return try peer.handle(request)
        }
        let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        let flushed = Mutex(false)
        let flush = Task { let result = await repo.flushOutbox(account: "a", conversation: "c"); flushed.withLock { $0 = true }; return result }
        try await eventually { entered.withLock { $0 } }
        let fresh = try #require(await repo.outbox(account: "a", conversation: "c").first?.operationID)
        #expect(fresh != "op"); #expect(await repo.queue.mintedKey("a", operationID: "op") == fresh)
        // The row the person taps still carries the old key.
        try #require(await repo.cancelOutbox(account: "a", conversation: "c", operationID: "op") == .cancelled)
        #expect(await row(repo, fresh)?.state == .cancelled)
        held.signal()
        try await eventually { flushed.withLock { $0 } }
        _ = await flush.value
        let entry = try #require(await row(repo, fresh))
        #expect(entry.state == .cancelled); #expect(!entry.mayHaveBeenIssued)
        #expect(peer.state("p-\(fresh):0") == "fenced")
        #expect(methods(transport, "conversation.send").filter { $0.operationID?.rawValue == fresh }.count == 0)
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    /// The new key cannot be stored (the vault refuses the write): nothing is minted, nothing is sent
    /// and the row reads "Not sent" with its old key. Retry, once writes work again, mints the new key
    /// and delivers exactly once under it, never under the old key.
    @Test func aFailedNewKeyWriteLeavesNotSentAndRetryDeliversOnceUnderANewKey() async throws {
        let vault = root.appendingPathComponent("vault")
        @Sendable func refuseWrites(_ refuse: Bool) {
            try? FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: refuse ? 0o500 : 0o700], ofItemAtPath: vault.path)
        }
        defer { refuseWrites(false); try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        // The new-key rule's cancel runs just before the mint: the vault refuses writes from there on.
        peer.hooks.withLock { $0["attachment.prepare.cancel"] = { refuseWrites(true) } }
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(peer.state("p-op:0") == "fenced")
        let entry = try #require(await row(repo))
        #expect(entry.state == .failed(.typedRefusal("expired"))); #expect(entry.fencedProof)
        #expect(await repo.outbox(account: "a", conversation: "c").map(\.operationID) == ["op"])
        #expect(onlyOldKeyPrepared(transport))
        // Only the send's own two calls (the first attempt and the refused replay), both under the old key.
        #expect(methods(transport, "conversation.send").allSatisfy { $0.operationID?.rawValue == "op" })
        #expect(peer.deliveries.withLock { $0 }.isEmpty)
        refuseWrites(false)
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        let operations = deliveredOperations(peer)
        #expect(operations.count == 1); #expect(!operations.contains("op"))
        #expect(peer.deliveries.withLock { $0 }.count == 2)
        #expect(peer.violations.withLock { $0 }.isEmpty)
    }

    /// The open chat hears of a confirmed delete only once its intent is stored, while the delete
    /// itself still runs: the row then reads "Deleting for everyone" from the stored entry.
    @Test func theChatHearsOfTheDeleteOnlyAfterItsIntentIsStored() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys(); let repo = repository(transport, keys: keys)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "uploading"])
        let updates = await repo.sendProgress(account: "a", conversation: "c")
        // The delete's first core call is held, so it is still running when the chat hears of it.
        let held = HeldCall()
        peer.hooks.withLock { $0["attachment.prepare.status"] = { held.entered.withLock { $0 = true }; held.gate.wait() } }
        let delete = Task { peer.deleteConfirmed.withLock { $0 = true }; return await repo.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op") }
        var heard: MediaSendProgress?
        for await update in updates where update.isEnd && update.operationID == "op" { heard = update; break }
        #expect(heard != nil)
        #expect(await row(repo)?.deletingNow == true)
        let vault = ChatVault(base: root.appendingPathComponent("vault"), keys: keys, outbox: { MediaStore(base: root.appendingPathComponent("media")).outbox($0) })
        #expect(await vault.load("a").outbox["c"]?.first?.deleting == true)
        try await eventually { held.entered.withLock { $0 } }
        held.gate.signal()
        #expect(await delete.value)
        try await eventually { await row(repo) == nil }
        #expect(peer.clientDeliveriesAfterDelete == 0)
    }

    @Test func stoppedRowOffersDeleteAndRemoveButNoRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        // An earlier copy completed as M; the replay is refused `expired` and the cancel leaves `cleaning`.
        peer.setStates(["p-op:0": "granted"]); peer.complete("op")
        peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        try await expectStopped(repo, transport, peer)
        // No Retry: nothing is sent again.
        let before = transport.calls.withLock { $0 }.count
        _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        #expect(transport.calls.withLock { $0 }.count == before)
        // Delete for everyone: `cleaning` is not cancelled again; the replay gives M, deleted for everyone.
        let cancels = methods(transport, "attachment.prepare.cancel").count
        #expect(await confirmDelete(peer, repo))
        #expect(methods(transport, "attachment.prepare.cancel").count == cancels)
        await expectDeleted(repo, transport, peer)
    }

    enum Situation: String, CaseIterable, Sendable { case confirmedDeleteUndecided, expiredStop, uploadRejectedStop, sendAgainStop, unknown }

    @Test(arguments: Situation.allCases) func stoppedVersusUndecidedRow(_ situation: Situation) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        var repo = repository(transport, keys: keys)
        switch situation {
        case .confirmedDeleteUndecided:
            try await waitingSend(peer, repo)
            peer.setStates(["p-op:0": "committed"])
            #expect(await confirmDelete(peer, repo))
        case .expiredStop, .uploadRejectedStop:
            try await waitingSend(peer, repo)
            peer.setStates(["p-op:0": "granted"])
            let code = situation == .expiredStop ? "expired" : "upload_rejected"
            peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: code) }] }
            _ = await repo.flushOutbox(account: "a", conversation: "c")
        case .sendAgainStop:
            repo = try await olderBuildEntry(peer, transport, keys: keys, failure: "c")
            peer.setStates(["p-op:0": "granted"])
            _ = await repo.retryOutbox(account: "a", conversation: "c", operationID: "op")
        case .unknown:
            try await waitingSend(peer, repo)
            peer.setStates(["p-op:0": "granted"])
            peer.sends.withLock { $0 = [{ throw CoreFailure(code: 1, effect: .none, typedName: "expired") }] }
            peer.cancelFailures.withLock { $0 = [CoreFailure(code: 30, effect: .unknown, operationID: "k")] }
            _ = await repo.flushOutbox(account: "a", conversation: "c")
        }
        let entry = try #require(await row(repo))
        switch situation {
        case .confirmedDeleteUndecided:
            #expect(entry.deleteMayHaveReached); #expect(!entry.stopped)
        case .expiredStop, .uploadRejectedStop, .sendAgainStop:
            #expect(entry.stopped); #expect(!entry.deleting); #expect(!entry.deleteNotDone)
        case .unknown:
            #expect(entry.state == .queued); #expect(!entry.stopped); #expect(!entry.deleting)
        }
        #expect(entry.operationID == "op")
    }

    @Test func removeOnAKnownIdRowIsScopeLocalAndGated() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // Not deleted for everyone with the message known.
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo)
        peer.setStates(["p-op:0": "admitted"]); peer.complete("op")
        peer.deleteFailures.withLock { $0 = [CoreFailure(code: 1, effect: .none, typedName: "not_authorized")] }
        #expect(await confirmDelete(peer, repo))
        #expect(await row(repo)?.deleteOutcome == .notDone)
        let deletes = methods(transport, "conversation.delete").count, cancels = methods(transport, "attachment.prepare.cancel").count
        #expect(await repo.removeOutboxLocally(account: "a", conversation: "c", operationID: "op"))
        let after = Array(methods(transport, "conversation.delete").dropFirst(deletes))
        #expect(after.count == 1); #expect(after.first?.body["scope"] == .string("local")); #expect(after.first?.operationID?.rawValue == "remove:op")
        #expect(methods(transport, "attachment.prepare.cancel").count == cancels)
        #expect(await row(repo) == nil)

        // A stopped send whose message became known, removed while a lock lands between the tap and the call.
        let other = MediaPeer(); let second = ProxyTransport(other.handle); let keys = MemoryVaultKeys()
        try FileManager.default.removeItem(at: root)
        let stopped = try await olderBuildEntry(other, second, keys: keys, failure: "t:" + OutboxEntry.sendStopped)
        await stopped.sealForLock(account: "a")
        let vault = ChatVault(base: root.appendingPathComponent("vault"), keys: keys, outbox: { MediaStore(base: root.appendingPathComponent("media")).outbox($0) })
        var snapshot = await vault.load("a")
        snapshot.outbox["c"] = snapshot.outbox["c"]?.map { var entry = $0; entry.deleteMessage = "m-op"; return entry }
        try await vault.save("a", snapshot)
        let known = repository(second, keys: keys)
        _ = await known.resumeAfterUnlock(account: "a")
        let entry = try #require(await row(known))
        #expect(entry.stopped); #expect(entry.deleteMessage == "m-op")
        let before = methods(second, "conversation.delete").count
        #expect(await known.removeOutboxLocally(account: "a", conversation: "c", operationID: "op") { await known.sealForLock(account: "a"); other.close("a") })
        #expect(methods(second, "conversation.delete").count == before)
        #expect(other.violations.withLock { $0 }.isEmpty)
        // The entry is erased; the hide is sent at the next open.
        other.reopen("a")
        _ = await known.resumeAfterUnlock(account: "a")
        #expect(await row(known) == nil)
        let hides = Array(methods(second, "conversation.delete").dropFirst(before))
        #expect(hides.count == 1); #expect(hides.first?.body["scope"] == .string("local")); #expect(hides.first?.operationID?.rawValue == "remove:op")
        #expect(methods(second, "conversation.delete").allSatisfy { $0.body["scope"] != .string("everyone") })
    }

    @Test func purgeCancelsWithStoredGenerations() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, items: 2)
        #expect(await row(repo)?.prepareGenerations == [2, 2])
        // The core moved the second prepare on: its stored generation is stale.
        peer.rows.withLock { $0["p-op:1"]?.generation = 5 }
        let statuses = methods(transport, "attachment.prepare.status").count
        await repo.purgeMedia(account: "a")
        #expect(methods(transport, "attachment.prepare.status").count == statuses)
        let cancels = methods(transport, "attachment.prepare.cancel")
        #expect(cancels.map { $0.body["prepare_id"] } == [.string("p-op:0"), .string("p-op:1")])
        #expect(cancels.map { $0.body["generation"] } == [.unsigned(2), .unsigned(2)])
        #expect(peer.state("p-op:0") == "fenced"); #expect(peer.state("p-op:1") == "accepted")
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
    }

    // MARK: Sealing

    /// Opens "a" with a send parked in its upload (`opa`) and "b", then returns the repository.
    private func twoAccounts(_ peer: MediaPeer, _ transport: ProxyTransport, keys: MemoryVaultKeys) async throws -> (NativeChatRepository, Task<RepositoryResult<[SendOutcome]>, Never>) {
        let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.park] }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "opa") }
        try await eventually { peer.isParked("opa") }
        _ = await repo.resumeAfterUnlock(account: "b")
        _ = await repo.enqueue(account: "b", conversation: "d", text: "hello", operationID: "tb")
        return (repo, send)
    }

    enum AppLock: String, CaseIterable, Sendable { case snapshot, lockNow }

    @Test(arguments: AppLock.allCases) func appLockSealsEveryOpenAccount(_ lock: AppLock) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let (repo, send) = try await twoAccounts(peer, transport, keys: keys)
        #expect(await repo.media.openAccounts() == ["a", "b"])
        // B is on screen when the app lock engages.
        switch lock {
        case .snapshot: await ChatLockFollow.follow(SessionSnapshot(phase: .ready, activeAccountID: "b", appLocked: true), chat: repo)
        case .lockNow: await ChatLifecycleQueue().seal(chat: repo).value
        }
        peer.close("a"); peer.close("b")
        #expect(await repo.media.openAccounts().isEmpty)
        #expect(await repo.queue.isSealed("a")); #expect(await repo.queue.isSealed("b"))
        #expect(await repo.queue.loadedAccounts().isEmpty)
        let uses = keys.uses("a")
        // A paused snapshot for A resumes nothing; nothing is read for A or B while locked.
        await repo.transferChanged(.object(["direction": .string("upload"), "prepare_id": .string("p-opa:0"), "generation": .number(2), "phase": .string("paused")]))
        #expect(await repo.outbox(account: "a", conversation: "c").isEmpty)
        _ = await repo.flushOutbox(account: "a", conversation: "c")
        #expect(keys.uses("a") == uses)
        #expect(methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
        // Unlocking B runs only B's unlock pass; A stays sealed.
        let lists = methods(transport, "attachment.transfer.list").count
        peer.reopen("b")
        _ = await repo.resumeAfterUnlock(account: "b")
        #expect(methods(transport, "attachment.transfer.list").dropFirst(lists).map { $0.accountID } == ["b"])
        #expect(await repo.media.openAccounts() == ["b"]); #expect(await repo.queue.isSealed("a"))
        #expect(keys.uses("a") == uses)
        #expect(peer.accountViolations.withLock { $0 }.isEmpty)
        peer.reopen("a"); peer.release("opa"); _ = await send.value
    }

    @Test func accountLockSealsOnlyThatAccount() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let (repo, send) = try await twoAccounts(peer, transport, keys: keys)
        let epochB = try #require(await repo.media.openEpoch("b"))
        await repo.sealForLock(account: "a"); peer.close("a")
        #expect(await repo.media.openEpoch("a") == nil)
        #expect(await repo.media.openEpoch("b") == epochB)
        #expect(await repo.queue.isSealed("a")); #expect(!(await repo.queue.isSealed("b")))
        // B's unlock pass does not run again, and its sends go on.
        let lists = methods(transport, "attachment.transfer.list").count
        _ = await repo.resumeAfterUnlock(account: "b")
        #expect(methods(transport, "attachment.transfer.list").count == lists)
        #expect(await repo.enqueue(account: "b", conversation: "d", text: "again", operationID: "tb2") == .success([SendOutcome(messageID: "m-tb2", state: .submitted)]))
        #expect(peer.accountViolations.withLock { $0 }.isEmpty)
        peer.reopen("a"); peer.release("opa"); _ = await send.value
    }

    @Test func latePrepareRecordAfterLockDoesNotReloadTheSealedStore() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        _ = await repo.resumeAfterUnlock(account: "a")
        // The last prepare call before the record is held (the test SDK accepts the bytes at begin).
        let held = DispatchSemaphore(value: 0), entered = Mutex(false)
        peer.hooks.withLock { $0["attachment.prepare.begin"] = { entered.withLock { $0 = true }; held.wait() } }
        let file = try await stage(repo, "f0")
        let send = Task { await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op") }
        try await eventually { entered.withLock { $0 } }
        await repo.sealForLock(account: "a"); peer.close("a")
        let uses = keys.uses("a")
        held.signal()
        _ = await send.value
        #expect(keys.uses("a") == uses)
        #expect(methods(transport, "conversation.send").isEmpty)
        #expect(peer.violations.withLock { $0 }.isEmpty)
        // After the unlock the send goes under the same key.
        peer.reopen("a")
        _ = await repo.resumeAfterUnlock(account: "a")
        try await eventually { await repo.outbox(account: "a", conversation: "c").isEmpty }
        #expect(methods(transport, "conversation.send").map { $0.operationID?.rawValue } == ["op"])
        #expect(onlyOldKeyPrepared(transport))

        // A delete stops the preparation while the account closes in the engine before its outbox is
        // sealed: the prepares it began are not recorded for the closed account.
        let other = MediaPeer(); let second = ProxyTransport(other.handle)
        let repo2 = NativeChatRepository(client: RamfluxClient(transport: second), updates: NativeUpdateSource(client: RamfluxClient(transport: second)),
                                         mediaRoot: root.appendingPathComponent("media2"), pause: { _ in })
        _ = await repo2.resumeAfterUnlock(account: "a")
        // The first item's prepare is begun; the second one's is held.
        let hold = DispatchSemaphore(value: 0), inside = Mutex(false)
        other.hooks.withLock { $0["attachment.prepare.begin"] = { other.hooks.withLock { $0["attachment.prepare.begin"] = { inside.withLock { $0 = true }; hold.wait() } } } }
        let outbox = try #require(await repo2.mediaOutbox(account: "a"))
        var items: [MediaUpload] = []
        for name in ["f", "g"] {
            let staged = outbox.appendingPathComponent(name); try Data(count: 10).write(to: staged)
            items.append(MediaUpload(file: staged, fileName: name + ".bin", mime: "application/octet-stream"))
        }
        let running = Task { [items] in await repo2.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: items, operationID: "op") }
        try await eventually { inside.withLock { $0 } }
        other.deleteConfirmed.withLock { $0 = true }
        #expect(await repo2.deleteSendingOutbox(account: "a", conversation: "c", operationID: "op"))
        await repo2.media.closeAccount("a")
        hold.signal()
        _ = await running.value
        #expect(await repo2.queue.entries("a", "c").first?.prepareIDs == [])
        #expect(methods(second, "conversation.send").isEmpty)
    }

    @Test func sealedStoreRefusesLoadOutsideUnlock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let keys = MemoryVaultKeys()
        let repo = repository(transport, keys: keys)
        try await waitingSend(peer, repo)
        await repo.sealForLock(account: "a")
        let uses = keys.uses("a")
        // The engine is bypassed: the outbox itself refuses and opens nothing.
        await #expect(throws: OutboxStoreRefusal.sealed) {
            try await repo.queue.recordPrepares("a", "c", operationID: "op", prepares: [(id: "p-x", generation: 9)], body: nil)
        }
        await #expect(throws: OutboxStoreRefusal.sealed) { try await repo.queue.updateGenerations("a", "c", operationID: "op", ["p-op:0": 7]) }
        #expect(await repo.queue.entries("a", "c").isEmpty)
        #expect(await repo.queue.loadedAccounts().isEmpty)
        #expect(keys.uses("a") == uses)
        // After the explicit open of the unlock pass the same writes succeed.
        await repo.queue.open("a")
        try await repo.queue.updateGenerations("a", "c", operationID: "op", ["p-op:0": 7])
        #expect(keys.uses("a") > uses)
        #expect(await repo.queue.entries("a", "c").first?.prepareGenerations == [7])
    }
}
}
