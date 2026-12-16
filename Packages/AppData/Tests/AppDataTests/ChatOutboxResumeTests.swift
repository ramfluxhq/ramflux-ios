// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Synchronization
import Testing
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct ChatOutboxResumeTests {
    private func entry(_ id: String) -> OutboxEntry { OutboxEntry(operationID: id, text: "hello", created: 1, state: .queued) }

    /// A send that fails because the account or the SDK closed under it (a lock, the scene going to the
    /// background) stays queued for the flush after the next unlock.
    @Test func aSendInterruptedByALockOrAClosedSDKStaysQueued() async {
        for failure: AppFailure in [.locked, .sdkUnavailable] {
            let outbox = ChatOutbox()
            await outbox.enqueue("a", "c", entry: entry("op"))
            let admitted = await outbox.flush("a", "c") { _ in .failure(failure) }
            #expect(admitted.isEmpty)
            #expect(await outbox.entries("a", "c").map(\.state) == [.queued])
            #expect(await outbox.pendingConversations("a") == ["c"])
        }
    }

    /// A flush stuck on a send the closed SDK never answers does not block the flush after unlock.
    @Test func aSealReleasesAFlushStuckInFlight() async {
        let outbox = ChatOutbox()
        await outbox.enqueue("a", "c", entry: entry("op"))
        let gate = AsyncStream<Void>.makeStream()
        let stuck = Task { await outbox.flush("a", "c") { _ in for await _ in gate.stream {}; return .failure(.offline) } }
        var waited = 0
        while await outbox.entries("a", "c").first?.state != .sending && waited < 200 { try? await Task.sleep(for: .milliseconds(5)); waited += 1 }
        await outbox.seal("a")
        // Sealed: nothing is read or queued for the account until the unlock pass opens it.
        await outbox.enqueue("a", "c", entry: entry("refused"))
        #expect(await outbox.entries("a", "c").isEmpty)
        // After unlock (here without a vault, so the queue restarts empty) a new flush runs at once.
        await outbox.open("a")
        await outbox.enqueue("a", "c", entry: entry("next"))
        let resumed = await outbox.flush("a", "c") { entry in .success(SendOutcome(messageID: "m-" + entry.operationID, state: .submitted)) }
        #expect(resumed.map(\.messageID) == ["m-next"])
        gate.continuation.finish(); _ = await stuck.value
        #expect(await outbox.entries("a", "c").isEmpty)
    }

    @Test func queuedEntryAutoRetriesWithBoundedBackoffAndDelivers() async {
        let outbox = ChatOutbox()
        await outbox.setRetryDelays([.milliseconds(10), .milliseconds(20)])
        await outbox.enqueue("a", "c", entry: entry("op-auto"))
        let attempts = Mutex(0)
        let first = await outbox.flush("a", "c") { entry in
            let n = attempts.withLock { c -> Int in c += 1; return c }
            return n == 1 ? .failure(.outcomeUnknown) : .success(SendOutcome(messageID: "m-" + entry.operationID, state: .submitted))
        }
        #expect(first.isEmpty)
        #expect(await outbox.entries("a", "c").map(\.state) == [.queued])
        var waited = 0
        while !(await outbox.entries("a", "c").isEmpty) && waited < 200 {
            try? await Task.sleep(for: .milliseconds(5)); waited += 1
        }
        #expect(await outbox.entries("a", "c").isEmpty)
        #expect(attempts.withLock { $0 } == 2)
    }

    @Test func reconcileTextPrunesPendingAndFailedOutboxWhenDelayedServerCommitLands() async {
        let outbox = ChatOutbox()
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-pending", text: "delayed hello", created: 1_800_000_000, state: .queued))
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-failed", text: "failed hello", created: 1_800_000_005, state: .failed(.outcomeUnknown)))
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-still-waiting", text: "not yet", created: 1_800_000_010, state: .queued))

        let committed = [
            MessageRecord(id: "srv-1", sender: "me", kind: .text("delayed hello"), isOwn: true, timestamp: 1_800_000_057),
            MessageRecord(id: "srv-2", sender: "me", kind: .text("failed hello"), isOwn: true, timestamp: 1_800_000_060),
        ]
        let pruned = await outbox.reconcileText("a", "c", delivered: committed)
        #expect(Set(pruned) == Set(["op-pending", "op-failed"]))
        #expect(await outbox.entries("a", "c").map(\.operationID) == ["op-still-waiting"])
    }

    @Test func reconcileTextDoesNotPruneNewerIdenticalSendUsingPreExistingRow() async {
        let outbox = ChatOutbox()
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-second", text: "ok", created: 1_800_000_010, state: .queued))
        let existing = [MessageRecord(id: "srv-first", sender: "me", kind: .text("ok"), isOwn: true, timestamp: 1_800_000_005)]
        let pruned = await outbox.reconcileText("a", "c", delivered: existing, excludedByOperation: ["op-second": ["srv-first"]])
        #expect(pruned.isEmpty)
        #expect(await outbox.entries("a", "c").map(\.operationID) == ["op-second"])
    }

    @Test func reconcileTextMatchesOldestEligibleRowWhenDeliveredArrivesNewestFirst() async {
        let outbox = ChatOutbox()
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-1", text: "ok", created: 1_800_000_100, state: .sending, admittedPending: true))
        await outbox.enqueue("a", "c", entry: OutboxEntry(operationID: "op-2", text: "ok", created: 1_800_000_200, state: .sending, admittedPending: true))
        // `MessageWindowPage` / `TimelineWindow` pass records newest-first.
        let newestFirst = [
            MessageRecord(id: "srv-2", sender: "me", kind: .text("ok"), isOwn: true, timestamp: 1_800_000_201, order: MessageOrder(milliseconds: 1_800_000_201_000)),
            MessageRecord(id: "srv-1", sender: "me", kind: .text("ok"), isOwn: true, timestamp: 1_800_000_101, order: MessageOrder(milliseconds: 1_800_000_101_000)),
        ]
        let pruned = await outbox.reconcileText("a", "c", delivered: newestFirst)
        #expect(Set(pruned) == Set(["op-1", "op-2"]))
        #expect(await outbox.entries("a", "c").isEmpty)
    }

    @Test func messageOrderComparesNumericDeviceSequencesAccurately() {
        let seq9 = MessageOrder(milliseconds: 1_000, logical: 0, sequence: "9")
        let seq10 = MessageOrder(milliseconds: 1_000, logical: 0, sequence: "10")
        #expect(seq9 < seq10)
        let pad9 = MessageOrder(milliseconds: 1_000, logical: 0, sequence: "00000000000000000009")
        let pad10 = MessageOrder(milliseconds: 1_000, logical: 0, sequence: "00000000000000000010")
        #expect(pad9 < pad10)
    }
}
