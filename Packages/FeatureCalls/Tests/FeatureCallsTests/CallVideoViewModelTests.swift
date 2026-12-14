// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import Testing
import AppData
@testable import FeatureCalls

private let videoCapabilities = CallMediaAvailability.available(
    CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true)
)

private actor VideoCallsFake: CallsRepository {
    nonisolated let media: CallMediaAvailability
    nonisolated let events = AsyncStream<CallMediaEvent>.makeStream()
    var rows: [CallRecord]
    var failSetVideo = false
    var failControlCamera = false
    var failAnswer = false
    private(set) var startCalls: [(String, Bool)] = []
    private(set) var signalAttempts: [CallSignalAttempt] = []
    private(set) var controls: [CallMediaControl] = []
    private(set) var setVideoCalls: [(String, Bool)] = []
    private(set) var callOrder: [String] = []
    private(set) var peerVideoChanges: [(String, Bool)] = []

    init(rows: [CallRecord], media: CallMediaAvailability = videoCapabilities) {
        self.rows = rows
        self.media = media
    }

    func setRows(_ rows: [CallRecord]) { self.rows = rows }
    func setFailures(setVideo: Bool = false, controlCamera: Bool = false, answer: Bool = false) {
        self.failSetVideo = setVideo; self.failControlCamera = controlCamera; self.failAnswer = answer
    }
    nonisolated func mediaAvailability() -> CallMediaAvailability { media }
    func history(account: String, cursor: String?) -> RepositoryResult<CallHistoryPage> {
        .success(CallHistoryPage(rows: rows, nextCursor: nil))
    }
    func pending(account: String) async -> CallSignalAttempt? { nil }
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        signalAttempts.append(attempt)
        if attempt.signal == .answer && failAnswer { return .failure(.offline) }
        let updated = CallRecord(
            id: attempt.expected.id,
            conversationID: attempt.expected.conversationID,
            peerID: attempt.expected.peerID,
            direction: attempt.expected.direction,
            phase: attempt.signal == .answer ? .active : .ended,
            sequence: attempt.expected.sequence + 1,
            createdAt: attempt.expected.createdAt,
            answeredAt: attempt.signal == .answer ? 1_800_000_005 : nil,
            videoNegotiated: attempt.expected.videoNegotiated,
            localVideoEnabled: attempt.video,
            peerVideoEnabled: attempt.expected.peerVideoEnabled
        )
        rows = [updated]
        return .success(updated)
    }
    func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> {
        await start(account: account, conversation: conversation, video: false)
    }
    func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord> {
        startCalls.append((conversation, video))
        let row = CallRecord(
            id: "out-v",
            conversationID: conversation,
            peerID: "peer",
            direction: .outgoing,
            phase: .outgoingRinging,
            sequence: 1,
            createdAt: 1_800_000_000,
            videoNegotiated: video
        )
        rows = [row]
        return .success(row)
    }
    func setVideo(account: String, callID: String, enabled: Bool) async -> RepositoryResult<Void> {
        setVideoCalls.append((callID, enabled))
        callOrder.append("setVideo:\(enabled)")
        return failSetVideo ? .failure(.offline) : .success(())
    }
    func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void> { .success(()) }
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
        controls.append(control)
        if case .camera(let enabled) = control {
            callOrder.append("controlCamera:\(enabled)")
            if enabled && failControlCamera { return .failure(.localFailure) }
        }
        return .success(())
    }
    func peerVideoChanged(callID: String, enabled: Bool) async {
        peerVideoChanges.append((callID, enabled))
    }
    nonisolated func mediaEvents() -> AsyncStream<CallMediaEvent> { events.stream }
    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
}

private struct GrantedMicFake: MicrophoneRepository {
    func status() async -> MicrophoneStatus { .granted }
}

@MainActor
private final class SelectivePermissionFake: CallPermissionRequesting {
    var grants: [DevicePermission: Bool]
    private(set) var asked: [DevicePermission] = []
    init(_ grants: [DevicePermission: Bool]) { self.grants = grants }
    func requestPermission(_ permission: DevicePermission, resolved: @escaping @MainActor (Bool) -> Void) {
        asked.append(permission)
        resolved(grants[permission] ?? false)
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CallVideoViewModelTests {
    @Test func peerVideoEnabledNeverActivatesLocalCamera() async {
        let activeWithPeerVideo = CallRecord(
            id: "c-peer-vid",
            conversationID: "thread",
            peerID: "peer",
            direction: .incoming,
            phase: .active,
            sequence: 5,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoNegotiated: true,
            localVideoEnabled: false,
            peerVideoEnabled: true
        )
        let fake = VideoCallsFake(rows: [activeWithPeerVideo])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-peer-vid")),
            emit: { _ in }
        )
        vm.send(.refresh)
        await vm.settle()
        for _ in 0..<20 { await Task.yield() }

        #expect(vm.state.remoteVideo == true)
        #expect(vm.state.camera == false)
        #expect(await fake.controls.isEmpty)
        #expect(await fake.setVideoCalls.isEmpty)
        vm.send(.disappeared)
    }

    @Test func startVideoDoesNotOpenCameraWhileRingingAndActivatesOnlyWhenActiveAndNegotiated() async {
        let fake = VideoCallsFake(rows: [])
        let perms = SelectivePermissionFake([.microphone: true, .camera: true])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .dial("thread"), preferVideo: true),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.startVideo)
        await vm.settle()
        #expect(perms.asked == [.microphone, .camera])
        #expect(await fake.startCalls.count == 1)
        #expect(await fake.startCalls.first?.1 == true)
        // Still ringing: camera MUST NOT be open yet.
        #expect(vm.state.camera == false)
        #expect(await fake.controls.isEmpty)

        // Call transitions to active + videoNegotiated -> local opt-in activates camera.
        await fake.setRows([
            CallRecord(
                id: "out-v",
                conversationID: "thread",
                peerID: "peer",
                direction: .outgoing,
                phase: .active,
                sequence: 2,
                createdAt: 1_800_000_000,
                answeredAt: 1_800_000_004,
                videoNegotiated: true
            )
        ])
        vm.send(.refresh)
        await vm.settle()
        for _ in 0..<50 where !vm.state.camera { await Task.yield() }

        #expect(vm.state.camera == true)
        #expect(await fake.controls == [.camera(true)])
        let lastSetVideo = await fake.setVideoCalls.last
        #expect(lastSetVideo?.0 == "out-v" && lastSetVideo?.1 == true)
        vm.send(.disappeared)
    }

    @Test func deniedCameraPermissionFallsBackToAudioOnlyWithNotice() async {
        let incomingVideo = CallRecord(
            id: "c-in",
            conversationID: "thread",
            peerID: "peer",
            direction: .incoming,
            phase: .incomingRinging,
            sequence: 3,
            createdAt: 1_800_000_000,
            videoNegotiated: true
        )
        let fake = VideoCallsFake(rows: [incomingVideo])
        let perms = SelectivePermissionFake([.microphone: true, .camera: false])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-in")),
            permissions: perms,
            emit: { _ in }
        )
        vm.send(.refresh)
        await vm.settle()

        vm.send(.answerVideo)
        await vm.settle()
        for _ in 0..<20 { await Task.yield() }

        #expect(vm.state.permissionNeeded == .camera)
        #expect(await fake.signalAttempts.last?.video == false)
        #expect(vm.state.camera == false)
        #expect(await fake.controls.isEmpty)
        vm.send(.disappeared)
    }

    @Test func outgoingVideoCallShowsVideoCallTitleWhileRinging() {
        let ringing = CallRecord(
            id: "c-out-v",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .outgoingRinging,
            sequence: 1,
            createdAt: 1_800_000_000,
            videoOffered: true,
            videoNegotiated: false
        )
        var state = CallsState(mode: .detail("c-out-v"))
        state.calls = [ringing]
        state.selected = ringing
        let screen = CallSessionScreen(state: state, row: ringing, onAction: { _ in }, facts: { EmptyView() })
        #expect(screen.headerTitleKey == "start.video")
    }

    @Test func cameraToggleOrderRollbackAndVoiceOnlyGate() async {
        // P1-2: .camera(true) calls setVideo(true) FIRST; failure prevents local capture.
        let activeVideo = CallRecord(
            id: "c-v",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 2,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoNegotiated: true
        )
        let fake = VideoCallsFake(rows: [activeVideo])
        let vm = CallsViewModel(repository: fake, microphone: GrantedMicFake(), account: "acc", state: CallsState(mode: .detail("c-v")), emit: { _ in })
        vm.send(.refresh); await vm.settle()

        // 1. setVideo(true) fails -> control(.camera(true)) must NOT be invoked.
        await fake.setFailures(setVideo: true)
        vm.send(.control(.camera(true)))
        for _ in 0..<40 where vm.state.failure == nil { await Task.yield() }
        #expect(vm.state.camera == false)
        #expect(await fake.callOrder == ["setVideo:true"])

        // 2. setVideo(true) succeeds, control(.camera(true)) fails -> rollback setVideo(false).
        await fake.setFailures(setVideo: false, controlCamera: true)
        vm.send(.control(.camera(true)))
        for _ in 0..<40 where (await fake.callOrder.count) < 4 { await Task.yield() }
        #expect(vm.state.camera == false)
        #expect(await fake.callOrder == ["setVideo:true", "setVideo:true", "controlCamera:true", "setVideo:false"])

        // 3. Normal enable then disable: enable is setVideo->control, disable is control->setVideo.
        await fake.setFailures(setVideo: false, controlCamera: false)
        vm.send(.control(.camera(true)))
        for _ in 0..<40 where !vm.state.camera { await Task.yield() }
        #expect(vm.state.camera == true)
        vm.send(.control(.camera(false)))
        for _ in 0..<40 where vm.state.camera { await Task.yield() }
        #expect(vm.state.camera == false)
        let tail = Array((await fake.callOrder).suffix(4))
        #expect(tail == ["setVideo:true", "controlCamera:true", "controlCamera:false", "setVideo:false"])

        // 4. Voice-only call rejects .camera(true).
        let voiceOnly = CallRecord(id: "c-voice", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 2, createdAt: 1_800_000_000, answeredAt: 1_800_000_002)
        let voiceFake = VideoCallsFake(rows: [voiceOnly])
        let voiceVM = CallsViewModel(repository: voiceFake, microphone: GrantedMicFake(), account: "acc", state: CallsState(mode: .detail("c-voice")), emit: { _ in })
        voiceVM.send(.refresh); await voiceVM.settle()
        voiceVM.send(.control(.camera(true)))
        for _ in 0..<20 { await Task.yield() }
        #expect(voiceVM.state.camera == false)
        #expect(await voiceFake.callOrder.isEmpty)

        // 5. peerVideoEnabled flipping true -> false notifies repository.peerVideoChanged(false).
        await fake.setRows([CallRecord(id: "c-v", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 3, createdAt: 1_800_000_000, answeredAt: 1_800_000_002, videoNegotiated: true, peerVideoEnabled: true)])
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.remoteVideo == true)
        await fake.setRows([CallRecord(id: "c-v", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 4, createdAt: 1_800_000_000, answeredAt: 1_800_000_002, videoNegotiated: true, peerVideoEnabled: false)])
        vm.send(.refresh); await vm.settle()
        for _ in 0..<40 where (await fake.peerVideoChanges.isEmpty) { await Task.yield() }
        #expect(vm.state.remoteVideo == false)
        let lastPeerVideo = await fake.peerVideoChanges.last
        #expect(lastPeerVideo?.0 == "c-v" && lastPeerVideo?.1 == false)

        vm.send(.disappeared)
        voiceVM.send(.disappeared)
    }

    @Test func failedAnswerVideoAndAudioOnlyAnswerClearLocalVideoOptIn() async {
        let incoming = CallRecord(id: "c-opt", conversationID: "thread", peerID: "peer", direction: .incoming, phase: .incomingRinging, sequence: 1, createdAt: 1_800_000_000, videoOffered: true, videoNegotiated: true)
        let fake = VideoCallsFake(rows: [incoming])
        await fake.setFailures(answer: true)
        let perms = SelectivePermissionFake([.microphone: true, .camera: true])
        let vm = CallsViewModel(repository: fake, microphone: GrantedMicFake(), account: "acc", state: CallsState(mode: .detail("c-opt")), permissions: perms, emit: { _ in })
        vm.send(.refresh); await vm.settle()

        // answerVideo fails -> must clear localVideoOptInCalls so subsequent audio-only answer does NOT open camera.
        vm.send(.answerVideo); await vm.settle()
        #expect(vm.state.failure == .offline)

        await fake.setFailures(answer: false)
        vm.send(.refresh); await vm.settle()
        vm.send(.answer); await vm.settle()
        for _ in 0..<20 { await Task.yield() }
        #expect(vm.state.camera == false)
        #expect(await fake.controls.isEmpty)
        vm.send(.disappeared)
    }
}
