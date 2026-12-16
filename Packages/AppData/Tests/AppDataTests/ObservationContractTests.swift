// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData
private final class EventTrace: Sendable {
    let values = Mutex<[String]>([])
    func append(_ value: String) { values.withLock { $0.append(value) } }
    func snapshot() -> [String] { values.withLock { $0 } }
}
private final class RecordingQueue: EventQueue {
    let initialSnapshot: JSONValue = .object([:])
    let wake = DispatchSemaphore(value: 0), finishRelease = DispatchSemaphore(value: 0)
    let finishStarted = AsyncStream<Void>.makeStream()
    let trace: EventTrace
    let account: String
    let blockFinish: Bool
    init(account: String, trace: EventTrace, blockFinish: Bool) { self.account = account; self.trace = trace; self.blockFinish = blockFinish }
    func poll() throws -> [JSONValue] { _ = wake.wait(timeout: .now() + 5); throw BridgeError.closed }
    func cancel() { wake.signal() }
    func finish() throws {
        trace.append("finish-start:" + account); finishStarted.continuation.yield(())
        if blockFinish { guard finishRelease.wait(timeout: .now() + 5) == .success else { throw AppFailure.failed } }
        trace.append("finish-end:" + account); finishStarted.continuation.finish()
    }
}
/// A queue the test feeds: each `push` releases one poll with the given frames.
private final class ScriptedQueue: EventQueue {
    let initialSnapshot: JSONValue = .object([:])
    private let pending = Mutex<[[JSONValue]]>([])
    private let closed = Mutex(false)
    private let signal = DispatchSemaphore(value: 0)
    let finished = Mutex(false)
    func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
    func poll() throws -> [JSONValue] {
        while true {
            if closed.withLock({ $0 }) { throw BridgeError.closed }
            if nativelyClosed() { throw CoreFailure(code: CoreErrorCode.closed.rawValue, effect: .none) }
            if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
            _ = signal.wait(timeout: .now() + 0.05)
        }
    }
    func cancel() { closed.withLock { $0 = true }; signal.signal() }
    func finish() throws { finished.withLock { $0 = true } }
    /// The SDK closes the subscription by itself (no stop was asked): the next poll fails with `closed` (26).
    func closeNatively() { push([]); nativeClose.withLock { $0 = true }; signal.signal() }
    private let nativeClose = Mutex(false)
    fileprivate func nativelyClosed() -> Bool { nativeClose.withLock { $0 } }
}
private final class QueueFactory: Sendable {
    let queues = Mutex<[ScriptedQueue]>([])
    func make() -> ScriptedQueue { let queue = ScriptedQueue(); queues.withLock { $0.append(queue) }; return queue }
    var count: Int { queues.withLock { $0.count } }
    var last: ScriptedQueue? { queues.withLock { $0.last } }
}
private let changed: JSONValue = .object(["kind": .string("event"), "topic": .string("conversation.changed")])
private func waitFor(_ condition: @Sendable () -> Bool) async {
    await waitUntil(condition)
}
@Suite(.timeLimit(.minutes(1))) struct ObservationContractTests {
    @Test func backupJobScopeOpensAnAttendedDaemonSubscriptionAndEndsAccountObservers() async {
        let factory = QueueFactory(), filters = Mutex<[SubscriptionFilter]>([])
        let transport = ProxyTransport(onSubscribe: { filter in filters.withLock { $0.append(filter) }; return factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let account = await source.observe(account: "A")
        var accountUpdates = account.stream.makeAsyncIterator(); _ = await accountUpdates.next()
        let jobs = await source.observeBackupJobs()
        var updates = jobs.stream.makeAsyncIterator()
        #expect(await updates.next() == .invalidated)
        #expect(await accountUpdates.next() == nil)
        let opened = filters.withLock { $0.last }
        #expect(opened?.accountID == nil)
        #expect(opened?.body["topics"] == .array([.string("account.backup.job.changed")]))
        #expect(opened?.body["attended_frontend"] == .bool(true))
        factory.last?.push([.object(["kind": .string("event"), "topic": .string("account.backup.job.changed")])])
        #expect(await updates.next() == .invalidated)
        await jobs.stop()
        #expect(await source.observerCount == 0)
    }
    @Test func observersShareOneNativeSubscriptionAndTheLastStopEndsIt() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let first = await source.observe(account: "A"), second = await source.observe(account: "A")
        var a = first.stream.makeAsyncIterator(), b = second.stream.makeAsyncIterator()
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        #expect(factory.count == 1); #expect(await source.observerCount == 2)
        factory.last?.push([changed])
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        await first.stop()
        #expect(await source.observerCount == 1); #expect(factory.last?.finished.withLock { $0 } == false)
        factory.last?.push([changed]); #expect(await b.next() == .invalidated)
        await second.stop()
        #expect(await source.observerCount == 0); #expect(factory.last?.finished.withLock { $0 } == true)
        #expect(factory.count == 1)
    }
    @Test func sessionAndAppLockFramesReachObserversAsInvalidations() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator(); _ = await updates.next()
        let session: JSONValue = .object(["kind": .string("event"), "method": .string("account.session.changed"), "account_id": .string("A"),
            "body": .object(["local_account_id": .string("A"), "state": .string("locked"), "reason": .string("lock"), "generation": .number(2)])])
        factory.last?.push([session])
        #expect(await updates.next() == .invalidated)
        let lock: JSONValue = .object(["kind": .string("event"), "method": .string("account.app_lock.changed"), "subscription_generation": .string("0"),
            "account_id": .string("A"), "body": .object(["engaged": .bool(true)])])
        factory.last?.push([lock])
        #expect(await updates.next() == .invalidated)
        await observation.stop()
    }
    @Test func transientFramesReachOnlyObserversThatAskAndNeverInvalidate() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let chat = await source.observe(account: "A", transientFrames: true), list = await source.observe(account: "A")
        #expect(list.transient == nil)
        var updates = chat.stream.makeAsyncIterator(), other = list.stream.makeAsyncIterator()
        guard var frames = chat.transient?.makeAsyncIterator() else { Issue.record("no transient stream"); return }
        _ = await updates.next(); _ = await other.next()
        let typing: JSONValue = .object(["kind": .string("event"), "topic": .string("message.transient"), "body": .object(["typing": .bool(true)])])
        factory.last?.push([typing])
        let frame = await frames.next()
        #expect(frame?.topic == "message.transient")
        #expect(frame.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0.body) } == .object(["typing": .bool(true)]))
        factory.last?.push([changed])
        // The next update after the transient frame is the durable change, not an invalidation for the frame.
        #expect(await updates.next() == .invalidated); #expect(await other.next() == .invalidated)
        await chat.stop(); await list.stop()
        #expect(await frames.next() == nil)
    }
    @Test func chatTransientAdapterYieldsTransientBodiesAndLeavesTheFanOutWhenStopped() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let adapter = UpdateSourceChatTransients(updates: source)
        let bodies = await adapter.transients(account: "A")
        #expect(await source.observerCount == 1)
        let typing: JSONValue = .object(["identity": .object(["conversationId": .string("dm:x")]), "content": .object(["typing": .object(["active": .bool(true)])])])
        factory.last?.push([changed, .object(["kind": .string("event"), "topic": .string("message.transient"), "body": typing])])
        let reader = Task { var iterator = bodies.makeAsyncIterator(); return await iterator.next() }
        #expect(await reader.value == typing)
        let consumer = Task { for await _ in bodies {} }
        consumer.cancel(); await consumer.value
        await waitFor { factory.last?.finished.withLock { $0 } == true }
        #expect(factory.last?.finished.withLock { $0 } == true)
        #expect(await source.observerCount == 0)
    }
    @Test func lagResubscribesAutomaticallyAndKeepsEveryObserverLive() async {
        let factory = QueueFactory(), resets = Mutex(0)
        let transport = ProxyTransport(onReset: { resets.withLock { $0 += 1 } }, onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let first = await source.observe(account: "A"), second = await source.observe(account: "A")
        var a = first.stream.makeAsyncIterator(), b = second.stream.makeAsyncIterator()
        _ = await a.next(); _ = await b.next()
        factory.last?.push([.object(["kind": .string("lagged")])])
        await waitFor { factory.count == 2 }
        #expect(factory.count == 2); #expect(resets.withLock { $0 } == 2)
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        factory.last?.push([changed])
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        #expect(await source.observerCount == 2)
        await first.stop(); await second.stop()
    }
    @Test func aSubscriptionTheSDKClosedReopensFromTheHeadAndEveryObserverReloads() async {
        let factory = QueueFactory(), resets = Mutex(0)
        let transport = ProxyTransport(onReset: { resets.withLock { $0 += 1 } }, onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let first = await source.observe(account: "A"), second = await source.observe(account: "A")
        var a = first.stream.makeAsyncIterator(), b = second.stream.makeAsyncIterator()
        _ = await a.next(); _ = await b.next()
        let started = ContinuousClock.now
        // "local bus closed" with no lag notice before it: not terminal, and not the app lock.
        factory.last?.closeNatively()
        await waitFor { factory.count == 2 }
        #expect(factory.count == 2); #expect(resets.withLock { $0 } == 2)
        // The first reopen waits the first backoff step.
        #expect(ContinuousClock.now - started >= NativeUpdateSource.closeBackoff(attempt: 1))
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        factory.last?.push([changed])
        #expect(await a.next() == .invalidated); #expect(await b.next() == .invalidated)
        #expect(await source.observerCount == 2)
        await first.stop(); await second.stop()
    }
    @Test func theCloseBackoffIsBoundedAndTheEndingsAreToldApart() {
        #expect((1...10).map { NativeUpdateSource.closeBackoff(attempt: $0) } == [250, 500, 1_000, 2_000, 4_000, 8_000, 15_000, 30_000, 30_000, 30_000].map { Duration.milliseconds($0) })
        #expect(NativeUpdateSource.ending(nil) == .closed)
        #expect(NativeUpdateSource.ending(BridgeError.closed) == .closed)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.closed.rawValue)) == .closed)
        #expect(NativeUpdateSource.ending(BridgeError.resyncRequired) == .resync)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.resyncRequired.rawValue)) == .resync)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.suspended.rawValue)) == .closed)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.accountBusy.rawValue)) == .closed)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.rateLimited.rawValue)) == .closed)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.transportUnavailable.rawValue)) == .closed)
        #expect(NativeUpdateSource.ending(CoreFailure(code: CoreErrorCode.timeout.rawValue)) == .failed)
    }

    @Test func transientSuspendedFailureOnOpenPreservesObserversAndRecoversOnResume() async {
        let factory = QueueFactory()
        let failFirst = Mutex(true)
        let transport = ProxyTransport(onSubscribe: { _ in
            let shouldFail = failFirst.withLock { flag -> Bool in
                guard flag else { return false }
                flag = false
                return true
            }
            if shouldFail { throw CoreFailure(code: CoreErrorCode.suspended.rawValue, effect: .none) }
            return factory.make()
        }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport), backoff: { _ in .seconds(30) })
        let obs = await source.observe(account: "A")
        var iter = obs.stream.makeAsyncIterator()

        // First open failed with `.suspended` (30): observer must stay registered (not wiped)
        // and reconnect immediately once foreground resume / networkRecovered fires.
        #expect(await source.observerCount == 1)
        #expect(factory.count == 0)

        await source.resumeAfterBackground()
        await waitFor { factory.count == 1 }
        #expect(await iter.next() == .invalidated)
        factory.last?.push([changed])
        #expect(await iter.next() == .invalidated)
        await obs.stop()
    }
    @Test func aBacklogOverflowLagNoticeReopensLikeALag() async {
        let factory = QueueFactory(), resets = Mutex(0)
        let transport = ProxyTransport(onReset: { resets.withLock { $0 += 1 } }, onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator(); _ = await updates.next()
        factory.last?.push([.object(["kind": .string("event"), "method": .string("stream.lagged"), "body": .object(["reason": .string("backlog_overflow")])])])
        await waitFor { factory.count == 2 }
        #expect(factory.count == 2); #expect(resets.withLock { $0 } == 2)
        #expect(await updates.next() == .invalidated)
        #expect(await source.observerCount == 1)
        await observation.stop()
    }
    @Test func theResubscribeBackoffReopensACloseAndABacklogOverflowButNeverATerminalAppLockedClose() async {
        let factory = QueueFactory(), resets = Mutex(0)
        let transport = ProxyTransport(onReset: { resets.withLock { $0 += 1 } }, onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        var closes = await source.terminations().makeAsyncIterator()
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator(); _ = await updates.next()
        // A backlog_overflow lag notice and an SDK close both reopen from the head.
        factory.last?.push([.object(["kind": .string("event"), "method": .string("stream.lagged"), "body": .object(["reason": .string("backlog_overflow")])])])
        await waitFor { factory.count == 2 }
        #expect(factory.count == 2); #expect(await updates.next() == .invalidated)
        factory.last?.closeNatively()
        await waitFor { factory.count == 3 }
        #expect(factory.count == 3); #expect(await updates.next() == .invalidated)
        // The terminal app_locked close is not a resubscribe signal: it is reported, the observer is kept, and no backoff
        // step reopens it.
        let locked: JSONValue = .object(["kind": .string("event"), "method": .string("stream.lagged"), "account_id": .string("A"),
            "body": .object(["terminal": .bool(true), "reason": .string("app_locked")])])
        #expect(!StreamLag.resubscribes(locked))
        factory.last?.push([locked])
        #expect(await closes.next() == "A")
        #expect(await source.isTerminated)
        try? await Task.sleep(for: NativeUpdateSource.closeBackoff(attempt: 2) + .milliseconds(300))
        #expect(factory.count == 3); #expect(resets.withLock { $0 } == 3)
        #expect(await source.observerCount == 1)
        // Only the unlock of A opens a fresh subscription.
        await source.unlocked(account: "A")
        #expect(factory.count == 4); #expect(await !source.isTerminated)
        #expect(await updates.next() == .invalidated)
        await observation.stop()
    }
    @Test func repeatedResyncUsesNonFatalCappedBackoffAndRecoversOnNetworkReset() async {
        let factory = QueueFactory()
        let attempts = Mutex<[Int]>([])
        let failCount = Mutex(8)
        let transport = ProxyTransport(onSubscribe: { _ in
            let queue = factory.make()
            let shouldLag = failCount.withLock { left -> Bool in
                guard left > 0 else { return false }
                left -= 1
                return true
            }
            if shouldLag { queue.push([.object(["kind": .string("lagged")])]) }
            return queue
        }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport), backoff: { attempt in
            attempts.withLock { $0.append(attempt) }
            return .milliseconds(5)
        })
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator()
        #expect(await updates.next() == .invalidated)

        // Survives 8 consecutive resyncs (past the old fatal limit of 4) without failing observers.
        await waitFor { factory.count == 9 }
        #expect(await source.observerCount == 1)
        #expect(attempts.withLock { $0 } == Array(1...8))

        // After recovery, normal events still deliver.
        factory.last?.push([changed])
        #expect(await updates.next() == .invalidated)

        // Network recovery cancels a long backoff sleep and reconnects immediately.
        let slowFactory = QueueFactory()
        let slowTransport = ProxyTransport(onSubscribe: { _ in slowFactory.make() }) { _ in .object([:]) }
        let slowSource = NativeUpdateSource(client: RamfluxClient(transport: slowTransport), backoff: { _ in .seconds(30) })
        let slowObs = await slowSource.observe(account: "A")
        var slowIter = slowObs.stream.makeAsyncIterator()
        #expect(await slowIter.next() == .invalidated)
        slowFactory.last?.closeNatively()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(slowFactory.count == 1)
        await slowSource.networkRecovered()
        await waitFor { slowFactory.count == 2 }
        #expect(await slowIter.next() == .invalidated)

        await observation.stop()
        await slowObs.stop()
    }

    @Test func topicScopedRoutingIsolatesMessagesCallsAndConversationsWhileResyncWakesAll() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))

        let callsObs = await source.observe(account: "A", filter: ObservationFilter(domains: [.calls, .account]))
        let convsObs = await source.observe(account: "A", filter: ObservationFilter(domains: [.conversations, .messages, .contacts, .mlsGroups, .avatars, .account]))
        let chatAObs = await source.observe(account: "A", filter: ObservationFilter(domains: [.messages, .conversations, .account], conversationID: "chat-A"))
        let chatBObs = await source.observe(account: "A", filter: ObservationFilter(domains: [.messages, .conversations, .account], conversationID: "chat-B"))

        let callHits = Mutex(0), convHits = Mutex(0), chatAHits = Mutex(0), chatBHits = Mutex(0)
        let t1 = Task { for await u in callsObs.stream where u == .invalidated { callHits.withLock { $0 += 1 } } }
        let t2 = Task { for await u in convsObs.stream where u == .invalidated { convHits.withLock { $0 += 1 } } }
        let t3 = Task { for await u in chatAObs.stream where u == .invalidated { chatAHits.withLock { $0 += 1 } } }
        let t4 = Task { for await u in chatBObs.stream where u == .invalidated { chatBHits.withLock { $0 += 1 } } }
        defer { [t1, t2, t3, t4].forEach { $0.cancel() } }

        // Initial open wakes everyone once.
        await waitFor {
            callHits.withLock { $0 } == 1 && convHits.withLock { $0 } == 1
                && chatAHits.withLock { $0 } == 1 && chatBHits.withLock { $0 } == 1
        }

        // 1. Incoming message in chat-A wakes Conversations and chat-A ONLY (NOT calls, NOT chat-B).
        factory.last?.push([.object([
            "kind": .string("event"),
            "method": .string("message.received"),
            "body": .object(["conversation_id": .string("chat-A")]),
        ])])
        await waitFor { convHits.withLock { $0 } == 2 && chatAHits.withLock { $0 } == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(callHits.withLock { $0 } == 1)
        #expect(chatBHits.withLock { $0 } == 1)

        // 2. call.changed wakes Calls ONLY (NOT Conversations, NOT chat-A, NOT chat-B).
        factory.last?.push([.object([
            "kind": .string("event"),
            "method": .string("call.changed"),
            "body": .object(["call_id": .string("c1")]),
        ])])
        await waitFor { callHits.withLock { $0 } == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(convHits.withLock { $0 } == 2)
        #expect(chatAHits.withLock { $0 } == 2)
        #expect(chatBHits.withLock { $0 } == 1)

        // 3. Resync wakes ALL observers.
        factory.last?.push([.object(["kind": .string("lagged")])])
        await waitFor {
            callHits.withLock { $0 } == 3 && convHits.withLock { $0 } == 3
                && chatAHits.withLock { $0 } == 3 && chatBHits.withLock { $0 } == 2
        }

        await callsObs.stop(); await convsObs.stop(); await chatAObs.stop(); await chatBObs.stop()
    }
    @Test func cancelledConsumerIsRemovedWithoutStop() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let consumer = Task { let observation = await source.observe(account: "A"); for await _ in observation.stream {} }
        await waitFor { factory.count == 1 }
        consumer.cancel(); await consumer.value
        await waitUntil { await source.observerCount == 0 }
        #expect(await source.observerCount == 0)
        await waitFor { factory.last?.finished.withLock { $0 } == true }
        #expect(factory.last?.finished.withLock { $0 } == true)
    }
    @Test func accountReplacementJoinsOldNativeStopBeforeResetAndSubscribe() async {
        let trace = EventTrace()
        let first = RecordingQueue(account: "A", trace: trace, blockFinish: true), second = RecordingQueue(account: "B", trace: trace, blockFinish: false)
        defer { first.finishRelease.signal(); first.cancel(); second.cancel() }
        let transport = ProxyTransport(onReset: { trace.append("reset") }, onSubscribe: { filter in
            trace.append("subscribe:" + (filter.accountID ?? "nil"))
            return filter.accountID == "A" ? first : second
        }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let old = await source.observe(account: "A"); var initial = old.stream.makeAsyncIterator()
        #expect(await initial.next() == .invalidated)
        let replacement = Task { await source.observe(account: "B") }
        var finishing = first.finishStarted.stream.makeAsyncIterator(); _ = await finishing.next()
        #expect(trace.snapshot() == ["reset", "subscribe:A", "finish-start:A"])
        first.finishRelease.signal(); let new = await replacement.value
        var next = new.stream.makeAsyncIterator(); #expect(await next.next() == .invalidated)
        #expect(Array(trace.snapshot().prefix(6)) == ["reset", "subscribe:A", "finish-start:A", "finish-end:A", "reset", "subscribe:B"])
        await new.stop()
    }
    // MARK: terminal close (`stream.lagged`, `terminal:true`, `reason:"app_locked"`)
    private static func terminal(account: String, locked: String?) -> JSONValue {
        var body: [String: JSONValue] = ["reason": .string("app_locked"), "terminal": .bool(true), "resubscribe": .bool(true), "last_delivered_seq": .null]
        if let locked { body["locked_account_id"] = .string(locked) }
        return .object(["kind": .string("event"), "sdk_api": .string("stream"), "method": .string("stream.lagged"), "ok": .bool(false), "seq": .null,
                        "account_id": .string(account), "error": .object(["code": .string("app_locked")]), "body": .object(body)])
    }
    @Test(arguments: [Optional("A"), nil])
    func terminalCloseHoldsTheScopeClosedUntilTheAccountIsUnlocked(locked: String?) async {
        let factory = QueueFactory(), resets = Mutex(0)
        let transport = ProxyTransport(onReset: { resets.withLock { $0 += 1 } }, onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        var closes = await source.terminations().makeAsyncIterator()
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator()
        #expect(await updates.next() == .invalidated)
        factory.last?.push([Self.terminal(account: "A", locked: locked)])
        // The lock is reported for A (named, or the subscription's own account), and the subscription is marked terminated.
        #expect(await closes.next() == "A")
        #expect(await source.isTerminated)
        await waitFor { factory.last?.finished.withLock { $0 } == true }
        // No automatic resubscription, and the observer is kept (no failure is broadcast).
        try? await Task.sleep(for: .milliseconds(100))
        #expect(factory.count == 1); #expect(resets.withLock { $0 } == 1)
        #expect(await source.observerCount == 1)
        // A background round trip and an unlock of another account leave it closed.
        await source.suspendForBackground(); await source.resumeAfterBackground()
        await source.unlocked(account: "B")
        #expect(factory.count == 1); #expect(await source.isTerminated)
        // The unlock of A opens a fresh subscription (reset first, nothing carried over) and tells the observer to reload.
        await source.unlocked(account: "A")
        #expect(factory.count == 2); #expect(resets.withLock { $0 } == 2)
        #expect(await !source.isTerminated)
        #expect(await updates.next() == .invalidated)
        factory.last?.push([changed])
        #expect(await updates.next() == .invalidated)
        await observation.stop()
    }
    @Test func terminalCloseOfOneAccountLeavesAnotherAccountsSubscriptionOpen() async {
        let factory = QueueFactory(), filters = Mutex<[String?]>([])
        let transport = ProxyTransport(onSubscribe: { filter in filters.withLock { $0.append(filter.accountID) }; return factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        var closes = await source.terminations().makeAsyncIterator()
        let first = await source.observe(account: "A")
        var a = first.stream.makeAsyncIterator(); _ = await a.next()
        factory.last?.push([Self.terminal(account: "A", locked: "A")])
        #expect(await closes.next() == "A")
        // Switching to B opens B's subscription at once: only A's scope waits for A's unlock.
        let second = await source.observe(account: "B")
        var b = second.stream.makeAsyncIterator()
        #expect(await b.next() == .invalidated)
        #expect(filters.withLock { $0 } == ["A", "B"])
        factory.last?.push([changed])
        #expect(await b.next() == .invalidated)
        // Back on A while A is still locked: nothing opens until A is unlocked.
        await second.stop()
        let again = await source.observe(account: "A")
        #expect(factory.count == 2)
        await source.unlocked(account: "A")
        #expect(factory.count == 3); #expect(filters.withLock { $0 } == ["A", "B", "A"])
        await again.stop(); await first.stop()
    }
    @Test func nonTerminalLagEventKeepsTheOldBehaviour() async {
        let factory = QueueFactory()
        let transport = ProxyTransport(onSubscribe: { _ in factory.make() }) { _ in .object([:]) }
        let source = NativeUpdateSource(client: RamfluxClient(transport: transport))
        let observation = await source.observe(account: "A")
        var updates = observation.stream.makeAsyncIterator(); _ = await updates.next()
        // A `stream.lagged` event without `terminal:true` is an ordinary event: observers reload, the subscription stays.
        factory.last?.push([.object(["kind": .string("event"), "method": .string("stream.lagged"), "body": .object(["last_delivered_seq": .number(3)])])])
        #expect(await updates.next() == .invalidated)
        #expect(factory.count == 1); #expect(await !source.isTerminated)
        // The bridge's lag kind still resubscribes automatically.
        factory.last?.push([.object(["kind": .string("lagged")])])
        await waitFor { factory.count == 2 }
        #expect(factory.count == 2); #expect(await !source.isTerminated)
        await observation.stop()
    }
}
