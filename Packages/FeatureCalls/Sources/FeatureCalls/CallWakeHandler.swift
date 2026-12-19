// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Push

/// Handles a call wake that must ring (PushKit later, the debug injector now): reports a placeholder to the system
/// call UI at once, before any network or SDK work, and ends it as unanswered with a "Missed call" notification
/// when nothing connects within the timeout. The placeholder names no caller and cannot be answered while the
/// media engine refuses (docs/app-shell.md).
@MainActor public final class CallWakeHandler {
    public static let defaultTimeout: Duration = .seconds(45)
    private let bridge: CallSystemBridge
    private let timeout: Duration
    private let missed: @Sendable () async -> Void
    private var timer: Task<Void, Never>?
    public init(bridge: CallSystemBridge, timeout: Duration = CallWakeHandler.defaultTimeout, missed: @escaping @Sendable () async -> Void = { await MessageNotificationSlot.postMissedCall() }) {
        self.bridge = bridge; self.timeout = timeout; self.missed = missed
        bridge.onWakeDeclined = { [weak self] in PushLog.call.notice("push.call.declined"); self?.timer?.cancel(); self?.timer = nil }
        bridge.onWakeAdopted = { [weak self] in PushLog.call.notice("push.call.adopted"); self?.timer?.cancel(); self?.timer = nil }
    }
    /// Reports the placeholder. Returns whether the system UI accepted it.
    @discardableResult public func ring() async -> Bool {
        let call = CallSystemCall(uuid: UUID(), callID: "wake", handle: FeatureCallsStrings.text("calls.wake.caller"), video: false)
        // A refused report (Do Not Disturb, a block list, a system that cannot show the call) still ends as missed.
        let accepted = await bridge.reportWake(call)
        if accepted { PushLog.call.notice("push.call.reported") } else { PushLog.call.notice("push.call.refused") }
        armMissedTimer()
        return accepted
    }
    /// Synchronously reports a PushKit incoming call placeholder before `didReceiveIncomingPushWith`
    /// returns (required by iOS 13+ PushKit), then invokes `completion` once CallKit acknowledges it.
    public func ringSync(completion: @escaping @MainActor (Bool) -> Void) {
        let call = CallSystemCall(uuid: UUID(), callID: "wake", handle: FeatureCallsStrings.text("calls.wake.caller"), video: false)
        bridge.reportWakeSync(call) { [weak self] accepted in
            if accepted { PushLog.call.notice("push.call.reported") } else { PushLog.call.notice("push.call.refused") }
            self?.armMissedTimer()
            completion(accepted)
        }
    }
    /// Reports an ephemeral incoming call and immediately ends it for invalid/unknown VoIP pushes so
    /// iOS 13+ never terminates the app for violating PushKit's mandatory CallKit reporting rule.
    public func reportInvalidPushSync(completion: @escaping @MainActor () -> Void) {
        bridge.reportInvalidWakeAndEnd(handle: FeatureCallsStrings.text("calls.wake.caller"), completion: completion)
    }
    /// Cancels an active CallKit wake placeholder immediately (e.g., when session activation failed
    /// or the target account is app-locked and cannot adopt the incoming call).
    public func cancelPlaceholder(reason: CallSystemEndReason = .failed) {
        timer?.cancel()
        timer = nil
        bridge.endWake(reason: reason)
    }
    private func armMissedTimer() {
        timer?.cancel()
        timer = Task { [weak self, timeout, missed] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            self.bridge.endWake(reason: .unanswered)
            PushLog.call.notice("push.call.missed")
            await missed()
            self.timer = nil
        }
    }
}
