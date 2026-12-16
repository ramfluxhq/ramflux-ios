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

        // 4. Video-offered call explicitly answered audio-only rejects .camera(true).
        let videoDeclined = CallRecord(
            id: "c-declined-vid",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 2,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoOffered: true,
            videoNegotiated: false
        )
        let declinedFake = VideoCallsFake(rows: [videoDeclined])
        let declinedVM = CallsViewModel(repository: declinedFake, microphone: GrantedMicFake(), account: "acc", state: CallsState(mode: .detail("c-declined-vid")), emit: { _ in })
        declinedVM.send(.refresh); await declinedVM.settle()
        #expect(declinedVM.state.canToggleVideo == false)
        declinedVM.send(.control(.camera(true)))
        for _ in 0..<20 { await Task.yield() }
        #expect(declinedVM.state.camera == false)
        #expect(await declinedFake.callOrder.isEmpty)

        // 5. peerVideoEnabled flipping true -> false notifies repository.peerVideoChanged(false).
        await fake.setRows([CallRecord(id: "c-v", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 3, createdAt: 1_800_000_000, answeredAt: 1_800_000_002, videoNegotiated: true, peerVideoEnabled: true)])
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.remoteVideo == true)
        await fake.setRows([CallRecord(id: "c-v", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 4, createdAt: 1_800_000_000, answeredAt: 1_800_000_002, videoNegotiated: true, peerVideoEnabled: false)])
        vm.send(.refresh); await vm.settle()
        for _ in 0..<40 where (await fake.peerVideoChanges.last?.1) != false { await Task.yield() }
        #expect(vm.state.remoteVideo == false)
        let lastPeerVideo = await fake.peerVideoChanges.last
        #expect(lastPeerVideo?.0 == "c-v" && lastPeerVideo?.1 == false)

        vm.send(.disappeared)
        declinedVM.send(.disappeared)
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

    @Test func activeVoiceInitiatedCallEnablesVideoToggleAndInvokesSetVideo() async {
        // Incoming and outgoing voice calls keep voice titles, disabled video toggle, and camera off while ringing/connecting.
        let incomingVoice = CallRecord(
            id: "c-in-voice",
            conversationID: "thread",
            peerID: "peer",
            direction: .incoming,
            phase: .incomingRinging,
            sequence: 1,
            createdAt: 1_800_000_000,
            videoOffered: false,
            videoNegotiated: false
        )
        var incomingState = CallsState(mode: .detail("c-in-voice"))
        incomingState.media = videoCapabilities
        incomingState.calls = [incomingVoice]
        incomingState.selected = incomingVoice
        let incomingScreen = CallSessionScreen(state: incomingState, row: incomingVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(incomingScreen.headerTitleKey == "stage.incoming")
        #expect(incomingScreen.isVideoToggleEnabled == false)
        #expect(incomingScreen.keepRemoteMounted == false)
        #expect(incomingState.canToggleVideo == false)

        let ringingVoice = CallRecord(
            id: "c-voice-up",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .outgoingRinging,
            sequence: 1,
            createdAt: 1_800_000_000,
            videoOffered: false,
            videoNegotiated: false
        )
        let fake = VideoCallsFake(rows: [ringingVoice])
        let perms = SelectivePermissionFake([.microphone: true, .camera: true])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-voice-up")),
            permissions: perms,
            emit: { _ in }
        )
        vm.send(.refresh)
        await vm.settle()
        let ringingScreen = CallSessionScreen(state: vm.state, row: ringingVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(ringingScreen.headerTitleKey == "dial")
        #expect(ringingScreen.isVideoToggleEnabled == false)
        #expect(vm.state.canToggleVideo == false)
        vm.send(.control(.camera(true)))
        for _ in 0..<20 { await Task.yield() }
        #expect(perms.asked.isEmpty)
        #expect(await fake.setVideoCalls.isEmpty)
        #expect(vm.state.camera == false)

        // Connecting state also keeps Video toggle disabled.
        let connectingVoice = CallRecord(
            id: "c-voice-up",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .connecting,
            sequence: 2,
            createdAt: 1_800_000_000,
            videoOffered: false,
            videoNegotiated: false
        )
        await fake.setRows([connectingVoice])
        vm.send(.refresh)
        await vm.settle()
        let connectingScreen = CallSessionScreen(state: vm.state, row: connectingVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(vm.state.stage == .connecting)
        #expect(vm.state.canToggleVideo == false)
        #expect(connectingScreen.isVideoToggleEnabled == false)
        vm.send(.control(.camera(true)))
        for _ in 0..<20 { await Task.yield() }
        #expect(await fake.setVideoCalls.isEmpty)

        // Once active (`inCall`), voice-initiated call unlocks Video toggle and invokes `setVideo(true)` -> local capture.
        let activeVoice = CallRecord(
            id: "c-voice-up",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 3,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_005,
            videoOffered: false,
            videoNegotiated: false
        )
        await fake.setRows([activeVoice])
        vm.send(.refresh)
        await vm.settle()
        let activeVoiceScreen = CallSessionScreen(state: vm.state, row: activeVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(vm.state.stage == .inCall)
        #expect(vm.state.canToggleVideo == true)
        #expect(activeVoiceScreen.isVideoToggleEnabled == true)
        #expect(activeVoiceScreen.keepRemoteMounted == true)
        #expect(activeVoiceScreen.hasActiveVideo == false)

        vm.send(.control(.camera(true)))
        for _ in 0..<40 where !vm.state.camera { await Task.yield() }
        #expect(perms.asked == [.camera])
        #expect(vm.state.camera == true)
        let setVideoCalls = await fake.setVideoCalls
        #expect(setVideoCalls.count == 1)
        #expect(setVideoCalls.first?.0 == "c-voice-up" && setVideoCalls.first?.1 == true)
        #expect(await fake.callOrder == ["setVideo:true", "controlCamera:true"])
        let upgradedScreen = CallSessionScreen(state: vm.state, row: activeVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(upgradedScreen.hasActiveVideo == true)
        vm.send(.disappeared)
    }

    @Test func videoOfferedCallAnsweredAudioOnlyKeepsVideoToggleDisabled() async {
        let declinedVideo = CallRecord(
            id: "c-vid-declined",
            conversationID: "thread",
            peerID: "peer",
            direction: .incoming,
            phase: .active,
            sequence: 4,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_003,
            videoOffered: true,
            videoNegotiated: false,
            localVideoEnabled: false,
            peerVideoEnabled: false
        )
        let fake = VideoCallsFake(rows: [declinedVideo])
        let perms = SelectivePermissionFake([.microphone: true, .camera: true])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-vid-declined")),
            permissions: perms,
            emit: { _ in }
        )
        vm.send(.refresh)
        await vm.settle()

        #expect(vm.state.stage == .inCall)
        #expect(vm.state.canToggleVideo == false)
        let screen = CallSessionScreen(state: vm.state, row: declinedVideo, onAction: { _ in }, facts: { EmptyView() })
        #expect(screen.isVideoToggleEnabled == false)
        #expect(screen.keepRemoteMounted == false)
        #expect(CallVideoPolicy.toggleHint(row: declinedVideo, capabilities: videoCapabilities.capabilities, copy: { $0 }) == "video.voiceOnlyHint")

        vm.send(.control(.camera(true)))
        for _ in 0..<20 { await Task.yield() }
        #expect(perms.asked.isEmpty)
        #expect(vm.state.camera == false)
        #expect(await fake.setVideoCalls.isEmpty)
        #expect(await fake.controls.isEmpty)
        vm.send(.disappeared)
    }

    @Test func activeVoiceCallPeerEnablesCameraActivatesRemoteVideoWithoutLocalCamera() async {
        let activeVoice = CallRecord(
            id: "c-voice-peer-vid",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 2,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoOffered: false,
            videoNegotiated: false,
            localVideoEnabled: false,
            peerVideoEnabled: false
        )
        let fake = VideoCallsFake(rows: [activeVoice])
        let vm = CallsViewModel(
            repository: fake,
            microphone: GrantedMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-voice-peer-vid")),
            emit: { _ in }
        )
        vm.send(.refresh)
        await vm.settle()
        #expect(vm.state.stage == .inCall)
        #expect(vm.state.remoteVideo == false)
        #expect(vm.state.camera == false)
        let voiceScreen = CallSessionScreen(state: vm.state, row: activeVoice, onAction: { _ in }, facts: { EmptyView() })
        #expect(voiceScreen.hasActiveVideo == false)
        #expect(voiceScreen.keepRemoteMounted == true)

        // Peer turns on camera mid-call on a voice-initiated call (`videoOffered == false`).
        let peerUpgraded = CallRecord(
            id: "c-voice-peer-vid",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 3,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoOffered: false,
            videoNegotiated: true,
            localVideoEnabled: false,
            peerVideoEnabled: true
        )
        await fake.setRows([peerUpgraded])
        vm.send(.refresh)
        await vm.settle()
        for _ in 0..<40 where (await fake.peerVideoChanges.last?.1) != true { await Task.yield() }

        #expect(vm.state.remoteVideo == true)
        #expect(vm.state.camera == false)
        #expect(await fake.setVideoCalls.isEmpty)
        #expect(await fake.controls.isEmpty)
        let enabledNotice = await fake.peerVideoChanges.last
        #expect(enabledNotice?.0 == "c-voice-peer-vid" && enabledNotice?.1 == true)

        let upgradedScreen = CallSessionScreen(state: vm.state, row: peerUpgraded, onAction: { _ in }, facts: { EmptyView() })
        #expect(upgradedScreen.hasActiveVideo == true)
        #expect(upgradedScreen.keepRemoteMounted == true)
        #expect(upgradedScreen.isVideoToggleEnabled == true)

        // An early media snapshot replay of `.remoteVideo(active: false)` must not clobber signaling remoteVideo.
        fake.events.continuation.yield(.remoteVideo(callID: "c-voice-peer-vid", active: false))
        for _ in 0..<20 { await Task.yield() }
        #expect(vm.state.remoteVideo == true)
        #expect(vm.state.camera == false)

        // Peer turns camera back off -> smoothly returns to voice layout and flushes remote renderer.
        let peerStopped = CallRecord(
            id: "c-voice-peer-vid",
            conversationID: "thread",
            peerID: "peer",
            direction: .outgoing,
            phase: .active,
            sequence: 4,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoOffered: false,
            videoNegotiated: true,
            localVideoEnabled: false,
            peerVideoEnabled: false
        )
        await fake.setRows([peerStopped])
        vm.send(.refresh)
        await vm.settle()
        for _ in 0..<40 where (await fake.peerVideoChanges.last?.1) != false { await Task.yield() }
        #expect(vm.state.remoteVideo == false)
        #expect(vm.state.camera == false)
        let returnedVoiceScreen = CallSessionScreen(state: vm.state, row: peerStopped, onAction: { _ in }, facts: { EmptyView() })
        #expect(returnedVoiceScreen.hasActiveVideo == false)
        vm.send(.disappeared)
    }
}
