// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if canImport(PushKit) && os(iOS)
import Foundation
import PushKit
import Push

/// Owns the process-wide PushKit (`PKPushRegistry`) registration for VoIP incoming call wakes.
/// Delivers token updates to `ApnsVoipTokenSource.shared` and guarantees synchronous CallKit
/// reporting on the main actor inside `pushRegistry(_:didReceiveIncomingPushWith:for:completion:)`
/// so iOS 13+ PushKit requirements are always satisfied.
@MainActor final class VoipPushController: NSObject {
    private let registry: PKPushRegistry
    private let onIncomingPush: @MainActor (WakePayload, @escaping @MainActor () -> Void) -> Void

    init(onIncomingPush: @escaping @MainActor (WakePayload, @escaping @MainActor () -> Void) -> Void) {
        self.onIncomingPush = onIncomingPush
        self.registry = PKPushRegistry(queue: .main)
        super.init()
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        if let existing = registry.pushToken(for: .voIP), !existing.isEmpty {
            ApnsVoipTokenSource.shared.received(existing)
            PushLog.token.notice("push.voip_token.cached len=\(existing.count, privacy: .public)")
        }
    }
}

extension VoipPushController: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = pushCredentials.token
        ApnsVoipTokenSource.shared.received(token)
        PushLog.token.notice("push.voip_token.ok len=\(token.count, privacy: .public)")
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        ApnsVoipTokenSource.shared.invalidated()
        PushLog.token.notice("push.voip_token.invalidated")
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        guard type == .voIP else {
            completion()
            return
        }
        let parsed = WakePayload(userInfo: payload.dictionaryPayload)
        PushLog.call.notice("push.voip.received class=\(parsed.wakeClass.rawValue, privacy: .public)")
        let completionBox = VoipCompletionBox(completion)
        MainActor.assumeIsolated {
            onIncomingPush(parsed) {
                completionBox.invoke()
            }
        }
    }
}

/// Transfers PushKit's main-queue-delivered completion handler into `@MainActor` callbacks
/// without breaking Swift 6 region isolation, guaranteeing at-most-once invocation.
nonisolated private final class VoipCompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (() -> Void)?
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    func invoke() {
        lock.lock()
        let fn = handler
        handler = nil
        lock.unlock()
        fn?()
    }
}
#endif
