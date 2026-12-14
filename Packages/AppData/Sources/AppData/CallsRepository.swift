// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore

/// One page of call history, newest first. `call.list` is unpaged today (at most 128 rows), so
/// the first page has no cursor; callers still follow `nextCursor` until it is nil.
public struct CallHistoryPage: Equatable, Sendable {
    public let rows: [CallRecord]
    public let nextCursor: String?
    public init(rows: [CallRecord], nextCursor: String?) { self.rows = rows; self.nextCursor = nextCursor }
}

/// One-to-one calls through `call.*`, live state through the `call.changed` topic, and the media
/// engine boundary. Invite and answer are sent only while the engine is available.
public protocol CallsRepository: Sendable {
    func history(account: String, cursor: String?) async -> RepositoryResult<CallHistoryPage>
    func pending(account: String) async -> CallSignalAttempt?
    /// Decline, hang up or answer the exact call version the user saw. An uncertain attempt
    /// stays pending and may only be retried with its original operation id.
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord>
    /// `call.invite` for a direct conversation (voice or 1:1 video).
    func start(account: String, conversation: String) async -> RepositoryResult<CallRecord>
    func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord>
    /// `call.media.set_video` signaling for local camera toggle.
    func setVideo(account: String, callID: String, enabled: Bool) async -> RepositoryResult<Void>
    /// Media for an active call. The core keeps media keys inside the SDK engine over the C ABI, so
    /// this reports media as unavailable until a host engine is wired to the SDK's media control.
    func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void>
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void>
    func stopMedia(callID: String) async
    /// The system activated or deactivated the call audio session.
    func audioSession(active: Bool) async
    /// The OS reported a route change (for example, headphones connected or disconnected).
    func audioRouteChanged(_ route: CallAudioRoute) async
    /// Notifies the media engine when peer video signaling flips off so stale remote frames are flushed.
    func peerVideoChanged(callID: String, enabled: Bool) async
    func mediaEvents() -> AsyncStream<CallMediaEvent>
    @MainActor func attachVideo(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String)
    func observe(account: String) async -> RepositoryObservation
    func mediaAvailability() -> CallMediaAvailability
}

public extension CallsRepository {
    func audioUnavailable() -> AppFailure { mediaAvailability().failure ?? .unavailableResource("calls.audioUnavailable") }
    func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord> {
        await start(account: account, conversation: conversation)
    }
    func setVideo(account: String, callID: String, enabled: Bool) async -> RepositoryResult<Void> { .success(()) }
    func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void> { .failure(audioUnavailable()) }
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> { .failure(audioUnavailable()) }
    func stopMedia(callID: String) async {}
    func audioSession(active: Bool) async {}
    func audioRouteChanged(_ route: CallAudioRoute) async {}
    func peerVideoChanged(callID: String, enabled: Bool) async {}
    func mediaEvents() -> AsyncStream<CallMediaEvent> { AsyncStream { $0.finish() } }
    @MainActor func attachVideo(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) {}
    func mediaAvailability() -> CallMediaAvailability { RefusingCallMediaEngine().availability() }
}
