// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import CRamflux
import Darwin
#if DEBUG
import os
private let eventTrace = Logger(subsystem: "org.ramflux.ios", category: "events")
#endif

final class NativeEventQueue: EventQueue {
    /// Adaptive idle poll backoff in microseconds (1ms -> 5ms -> 20ms -> 50ms), resetting
    /// immediately to 1ms whenever an event arrives.
    static let idlePollBackoffMicroseconds: [useconds_t] = [1_000, 5_000, 20_000, 50_000]
    let initialSnapshot: JSONValue
    private let cancelled = Mutex(false)
    private let idleStep = Mutex(0)
    private let core: NativeCore
    private let operation: NativeOperation
    private let identity: EventIdentity
    init(core: NativeCore, operation: NativeOperation, snapshot: JSONValue, identity: EventIdentity) {
        self.core = core; self.operation = operation; initialSnapshot = snapshot; self.identity = identity
    }
    func poll() throws -> [JSONValue] {
        if cancelled.withLock({ $0 }) { throw CancellationError() }
        var events: UnsafeMutablePointer<RamfluxBuffer>?
        let code = ramflux_v2_event_poll(operation.client, &events)
        if code == 0 || code == 27 {
            idleStep.withLock { $0 = 0 }
            let frame = try JSONValue.decode(NativeBuffers.take(events))
            #if DEBUG
            // Method and match flags only, never the body (see EventDiagnostics in AppData).
            let method = frame["method"]?.string ?? "?"
            eventTrace.notice("native event method=\(method, privacy: .public) status=\(code) generation_match=\(frame["subscription_generation"] == .string(String(self.identity.generation))) connection_frame=\(EventIdentity.connectionMethods.contains(method)) account_present=\(frame["account_id"]?.string != nil) accepted=\(self.identity.accepts(frame))")
            #endif
            guard identity.accepts(frame) else { return [] }
            if code == 27 { throw BridgeError.resyncRequired }
            return [frame]
        }
        if let events { rf_buffer_wipe_free(events) }
        if code == 24 {
            let delay = idleStep.withLock { step -> useconds_t in
                let delay = Self.idlePollBackoffMicroseconds[min(step, Self.idlePollBackoffMicroseconds.count - 1)]
                if step + 1 < Self.idlePollBackoffMicroseconds.count { step += 1 }
                return delay
            }
            usleep(delay)
            return []
        }
        if code == 27 { throw BridgeError.resyncRequired }
        throw CoreFailure(code: code, effect: .unknown)
    }
    func cancel() {
        cancelled.withLock { cancelled in
            guard !cancelled else { return }
            cancelled = true
            operation.finish()
        }
    }
    func finish() throws {
        cancel()
        var releaseFailure: (any Error)?
        for attempt in 0..<3 {
            let code = operation.finish()
            if code == 0 {
                try core.finishSubscription(client: operation.client)
                return
            }
            if code == 15, attempt < 2 {
                usleep(20_000)
                continue
            }
            releaseFailure = CoreFailure(code: code, effect: .none)
            break
        }
        // Always release the single-subscription guard even when operation cleanup failed
        // (e.g. client suspended or closed), so a later resume can open a fresh subscription.
        do { try core.finishSubscription(client: operation.client) }
        catch { if releaseFailure == nil { releaseFailure = error } }
        if let releaseFailure { throw releaseFailure }
    }
    deinit { cancel() }
}
