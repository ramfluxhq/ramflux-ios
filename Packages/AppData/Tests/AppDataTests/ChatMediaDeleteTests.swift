// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Testing
import Foundation
import Synchronization
import RamfluxCore
@testable import AppData

/// Delete for everyone of an unfinished media send, and the lock gate of the media engine, against
/// `MediaPeer`, which keeps the state the core keeps.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ChatMediaDeleteTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-delete-\(UUID().uuidString)", isDirectory: true)

    private func repository(_ transport: ProxyTransport, keys: MemoryVaultKeys = MemoryVaultKeys(), pause: @escaping @Sendable (Int) async throws -> Void = { _ in }) -> NativeChatRepository {
        NativeChatRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)), mediaRoot: root.appendingPathComponent("media"),
                             vaultRoot: root.appendingPathComponent("vault"), vaultKeys: keys, pause: pause)
    }
    private func methods(_ transport: ProxyTransport, _ method: String) -> [CoreRequest] { transport.calls.withLock { $0 }.filter { $0.method == method } }
    private func eventually(_ condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !(await condition()), ContinuousClock.now < deadline { await Task.yield() }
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

        // The workaround for a refused upload: nothing `fenced` after the reads, so no new key; undecided.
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
        #expect(entry.operationID == "op"); #expect(entry.deleteMayHaveReached)

        // Retry of that undecided row reads again and still does not cancel.
        #expect(await repo2.retryOutbox(account: "a", conversation: "c", operationID: "op").isEmpty)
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
        #expect(ChatLockFollow.sealing(SessionSnapshot(phase: .ready, activeAccountID: "a"), unlocked: "a") == nil)
        // The timeout lock: the next snapshot says the app lock covers the account again.
        let account = try #require(ChatLockFollow.sealing(SessionSnapshot(phase: .ready, activeAccountID: "a", appLocked: true), unlocked: "a"))
        await repo.sealForLock(account: account)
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
            while !checks.withLock({ $0 }) { try Task.checkCancellation(); await Task.yield() }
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

    @Test(arguments: [false, true]) func drainedReplayStartsPausedAndIsResumed(_ refused: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        _ = await repo.resumeAfterUnlock(account: "a")
        peer.steps.withLock { $0 = [.drain] }
        let file = try await stage(repo, "f0")
        _ = await repo.enqueueMedia(account: "a", conversation: "c", groupID: nil, caption: "", items: [file], operationID: "op")
        // Drained by the lock: waiting, never "Not sent".
        #expect(await row(repo)?.state == .queued)
        await repo.sealForLock(account: "a")
        peer.refuseResume.withLock { $0 = refused }
        _ = await repo.resumeAfterUnlock(account: "a")
        try await eventually { await row(repo) == nil }
        #expect(!methods(transport, "attachment.transfer.resume").isEmpty)
        #expect(peer.deliveries.withLock { $0 }.count == 2)
    }

    @Test func liveTwinWaitIsCappedAndStepsAside() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = MediaPeer(); let transport = ProxyTransport(peer.handle); let repo = repository(transport)
        try await waitingSend(peer, repo, twin: true)
        // The parked copy never ends: every replay is refused as a live twin.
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
}
