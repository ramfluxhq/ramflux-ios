// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import Synchronization
@testable import RamfluxCore

/// The core's terminal subscription notice (`stream.lagged`, `terminal:true`, `reason:"app_locked"`).
@Suite(.timeLimit(.minutes(1)))
struct SubscriptionTerminationTests {
    static func terminal(lockedAccount: String?) -> JSONValue {
        var body: [String: JSONValue] = ["reason": .string("app_locked"), "terminal": .bool(true), "resubscribe": .bool(true), "last_delivered_seq": .null]
        if let lockedAccount { body["locked_account_id"] = .string(lockedAccount) }
        return .object(["kind": .string("event"), "sdk_api": .string("stream"), "method": .string("stream.lagged"), "ok": .bool(false), "seq": .null,
                        "account_id": .string("a"), "subscription_generation": .string("7"),
                        "error": .object(["code": .string("app_locked"), "reason_code": .string("app_locked")]), "body": .object(body)])
    }
    /// Hands out the given frames one poll each, then reports the queue closed once cancelled.
    private final class FrameQueue: EventQueue {
        let initialSnapshot: JSONValue = .object([:])
        private let frames: Mutex<[JSONValue]>
        private let cancelled = Mutex(false)
        let finished = Mutex(false)
        init(_ frames: [JSONValue]) { self.frames = Mutex(frames) }
        func poll() throws -> [JSONValue] {
            if cancelled.withLock({ $0 }) { throw BridgeError.closed }
            if let next = frames.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return [next] }
            usleep(5_000); return []
        }
        func cancel() { cancelled.withLock { $0 = true } }
        func finish() throws { finished.withLock { $0 = true } }
    }

    @Test func terminalNoticeIsReadWithAndWithoutLockedAccount() {
        let explicit = SubscriptionTerminated(frame: Self.terminal(lockedAccount: "b"))
        #expect(explicit == SubscriptionTerminated(reason: "app_locked", lockedAccountID: "b", accountID: "a"))
        #expect(explicit?.account == "b")
        let implicit = SubscriptionTerminated(frame: Self.terminal(lockedAccount: nil))
        #expect(implicit?.lockedAccountID == nil)
        #expect(implicit?.account == "a")
    }

    @Test func nonTerminalLagIsNotATermination() {
        let lag: JSONValue = .object(["kind": .string("event"), "method": .string("stream.lagged"), "body": .object(["last_delivered_seq": .number(4)])])
        #expect(SubscriptionTerminated(frame: lag) == nil)
        let otherReason: JSONValue = .object(["method": .string("stream.lagged"), "body": .object(["terminal": .bool(true), "reason": .string("overflow")])])
        #expect(SubscriptionTerminated(frame: otherReason) == nil)
        #expect(SubscriptionTerminated(frame: .object(["kind": .string("lagged")])) == nil)
    }

    @Test func terminalNoticeEndsTheStreamWithTheTermination() async throws {
        let delivered: JSONValue = .object(["kind": .string("event"), "method": .string("conversation.changed")])
        let queue = FrameQueue([delivered, Self.terminal(lockedAccount: "a"), delivered])
        let subscription = EventSubscription(queue: queue, capacity: 8)
        var iterator = subscription.stream.makeAsyncIterator()
        #expect(try await iterator.next() == delivered)
        await #expect(throws: SubscriptionTerminated(reason: "app_locked", lockedAccountID: "a", accountID: "a")) { try await iterator.next() }
        // The native subscription is finished; nothing after the notice is delivered.
        #expect(queue.finished.withLock { $0 })
        await subscription.stop()
    }

    @Test func nonTerminalLagEventIsStillDelivered() async throws {
        let lag: JSONValue = .object(["kind": .string("event"), "method": .string("stream.lagged"), "body": .object(["last_delivered_seq": .number(4)])])
        let queue = FrameQueue([lag])
        let subscription = EventSubscription(queue: queue, capacity: 8)
        var iterator = subscription.stream.makeAsyncIterator()
        #expect(try await iterator.next() == lag)
        await subscription.stop()
    }
}
