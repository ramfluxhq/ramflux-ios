// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if os(iOS)
import Foundation
import CallKit
import Push
import AVFAudio

/// CallKit behind `CallSystemProvider`: one `CXProvider` and one `CXCallController` per
/// process. Calls are not added to the system Recents (the handle is an account identifier,
/// not a phone number), hold is unsupported and there is one call at a time.
@MainActor public final class CallKitProvider: NSObject, CallSystemProvider {
    public var onAction: ((CallSystemAction) -> Bool)?
    public var onAsyncAction: ((CallSystemAction) async -> Bool)?
    private let provider: CXProvider
    private let controller = CXCallController()
    public init(supportsVideo: Bool) {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = supportsVideo
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        provider = CXProvider(configuration: configuration)
        super.init()
        // A nil queue delivers delegate callbacks on the main queue.
        provider.setDelegate(self, queue: nil)
    }
    private func update(_ call: CallSystemCall) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: call.handle)
        update.localizedCallerName = call.handle
        update.hasVideo = call.video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }
    public func reportIncoming(_ call: CallSystemCall) async -> Bool {
        do { try await provider.reportNewIncomingCall(with: call.uuid, update: update(call)); return true }
        catch { let code = (error as NSError).code; PushLog.call.notice("push.call.report.error domain=\((error as NSError).domain, privacy: .public) code=\(code, privacy: .public)"); return false }
    }
    public func reportIncomingSync(_ call: CallSystemCall, completion: @escaping @MainActor (Bool) -> Void) {
        provider.reportNewIncomingCall(with: call.uuid, update: update(call)) { error in
            Task { @MainActor in
                if let error {
                    let ns = error as NSError
                    PushLog.call.notice("push.call.report.error domain=\(ns.domain, privacy: .public) code=\(ns.code, privacy: .public)")
                    completion(false)
                } else {
                    completion(true)
                }
            }
        }
    }
    public func updateCall(_ call: CallSystemCall) {
        provider.reportCall(with: call.uuid, updated: update(call))
    }
    public func startOutgoing(_ call: CallSystemCall) async -> Bool {
        let action = CXStartCallAction(call: call.uuid, handle: CXHandle(type: .generic, value: call.handle))
        action.isVideo = call.video
        do { try await controller.request(CXTransaction(action: action)) } catch { return false }
        provider.reportCall(with: call.uuid, updated: update(call)); return true
    }
    public func reportConnecting(_ uuid: UUID) { provider.reportOutgoingCall(with: uuid, startedConnectingAt: nil) }
    public func reportConnected(_ uuid: UUID) { provider.reportOutgoingCall(with: uuid, connectedAt: nil) }
    public func reportEnded(_ uuid: UUID, reason: CallSystemEndReason) {
        let mapped: CXCallEndedReason = switch reason {
        case .failed: .failed
        case .remoteEnded: .remoteEnded
        case .unanswered: .unanswered
        case .answeredElsewhere: .answeredElsewhere
        case .declinedElsewhere: .declinedElsewhere
        }
        provider.reportCall(with: uuid, endedAt: nil, reason: mapped)
    }
    public func requestAnswer(_ uuid: UUID) async -> Bool {
        do { try await controller.request(CXTransaction(action: CXAnswerCallAction(call: uuid))); return true } catch { return false }
    }
    public func requestEnd(_ uuid: UUID) async -> Bool {
        do { try await controller.request(CXTransaction(action: CXEndCallAction(call: uuid))); return true } catch { return false }
    }
    public func requestMute(_ uuid: UUID, muted: Bool) async -> Bool {
        do { try await controller.request(CXTransaction(action: CXSetMutedCallAction(call: uuid, muted: muted))); return true } catch { return false }
    }
    /// Delivers an action and fulfils or fails it with the bridge's answer.
    nonisolated fileprivate func settle(_ action: CXAction, _ value: CallSystemAction) {
        let accepted = MainActor.assumeIsolated { onAction?(value) == true }
        if accepted { action.fulfill() } else { action.fail() }
    }
    /// Awaits asynchronous signal settlement on the main actor before fulfilling or failing the CallKit action.
    nonisolated fileprivate func settleAsync(_ action: CXAction, _ value: CallSystemAction) {
        let box = MainActorCXActionBox(action: action)
        MainActor.assumeIsolated {
            if let asyncHandler = onAsyncAction {
                Task { @MainActor in
                    let accepted = await asyncHandler(value)
                    if accepted { box.action.fulfill() } else { box.action.fail() }
                }
            } else {
                let accepted = onAction?(value) == true
                if accepted { box.action.fulfill() } else { box.action.fail() }
            }
        }
    }
    fileprivate func deliver(_ value: CallSystemAction) { _ = onAction?(value) }
}

/// Transfers a main-queue-delivered `CXAction` into a `@MainActor` async task without breaking Swift 6 region isolation.
private struct MainActorCXActionBox: @unchecked Sendable {
    let action: CXAction
}

extension CallKitProvider: CXProviderDelegate {
    nonisolated public func providerDidReset(_ provider: CXProvider) { MainActor.assumeIsolated { deliver(.reset) } }
    nonisolated public func provider(_ provider: CXProvider, perform action: CXStartCallAction) { action.fulfill() }
    nonisolated public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) { settleAsync(action, .answer(action.callUUID)) }
    nonisolated public func provider(_ provider: CXProvider, perform action: CXEndCallAction) { settleAsync(action, .end(action.callUUID)) }
    nonisolated public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) { settle(action, .mute(action.callUUID, action.isMuted)) }
    nonisolated public func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) { settle(action, .hold(action.callUUID, action.isOnHold)) }
    nonisolated public func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) { MainActor.assumeIsolated { deliver(.audioActivated) } }
    nonisolated public func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) { MainActor.assumeIsolated { deliver(.audioDeactivated) } }
}
#endif
