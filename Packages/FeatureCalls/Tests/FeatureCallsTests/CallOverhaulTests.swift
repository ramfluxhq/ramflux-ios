// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureCalls

private let overhaulVideoCaps = CallMediaAvailability.available(
    CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true)
)

private actor OverhaulCallsFake: CallsRepository {
    nonisolated let media: CallMediaAvailability
    nonisolated let events = AsyncStream<CallMediaEvent>.makeStream()
    var rows: [CallRecord]
    private(set) var startCalls: [(String, Bool)] = []
    private(set) var signalAttempts: [CallSignalAttempt] = []

    init(rows: [CallRecord] = [], media: CallMediaAvailability = overhaulVideoCaps) {
        self.rows = rows
        self.media = media
    }

    func setRows(_ rows: [CallRecord]) { self.rows = rows }
    nonisolated func mediaAvailability() -> CallMediaAvailability { media }
    func history(account: String, cursor: String?) async -> RepositoryResult<CallHistoryPage> {
        .success(CallHistoryPage(rows: rows, nextCursor: nil))
    }
    func pending(account: String) async -> CallSignalAttempt? { nil }
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        signalAttempts.append(attempt)
        let row = CallRecord(
            id: attempt.expected.id,
            conversationID: attempt.expected.conversationID,
            peerID: attempt.expected.peerID,
            direction: attempt.expected.direction,
            phase: .ended,
            endReason: "cancelled",
            sequence: attempt.expected.sequence + 1,
            createdAt: attempt.expected.createdAt
        )
        rows = [row]
        return .success(row)
    }
    func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> {
        await start(account: account, conversation: conversation, video: false)
    }
    func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord> {
        guard media.capabilities != nil else { return .failure(audioUnavailable()) }
        startCalls.append((conversation, video))
        let row = CallRecord(
            id: "out-\(startCalls.count)",
            conversationID: conversation,
            peerID: "peer-1",
            direction: .outgoing,
            phase: .outgoingRinging,
            sequence: 1,
            createdAt: 1_800_000_000,
            videoOffered: video,
            videoNegotiated: video
        )
        rows = [row]
        return .success(row)
    }
    func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void> { .success(()) }
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> { .success(()) }
    nonisolated func mediaEvents() -> AsyncStream<CallMediaEvent> { events.stream }
    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
}

private struct OverhaulMicFake: MicrophoneRepository {
    func status() async -> MicrophoneStatus { .granted }
}

@MainActor
private final class OverhaulPermissionFake: CallPermissionRequesting {
    var grant: Bool
    private(set) var asked: [DevicePermission] = []
    init(grant: Bool) { self.grant = grant }
    func requestPermission(_ permission: DevicePermission, resolved: @escaping @MainActor (Bool) -> Void) {
        asked.append(permission)
        resolved(grant)
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CallOverhaulTests {
    @Test func autoDialVoiceStartsImmediatelyOnFirstRefreshAndClearsFlag() async {
        let fake = OverhaulCallsFake()
        let perms = OverhaulPermissionFake(grant: true)
        let vm = CallsViewModel(
            repository: fake,
            microphone: OverhaulMicFake(),
            account: "acc",
            state: CallsState(mode: .dial("conv-1"), preferVideo: false, autoDial: true),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(vm.state.autoDial == false)
        #expect(perms.asked == [.microphone])
        let starts = await fake.startCalls
        #expect(starts.count == 1)
        #expect(starts.first?.0 == "conv-1" && starts.first?.1 == false)
        #expect(vm.state.mode == .detail("out-1"))
        #expect(vm.state.stage == .outgoing)

        // Subsequent refreshes must never trigger a duplicate invite.
        vm.send(.refresh)
        await vm.settle()
        #expect(await fake.startCalls.count == 1)
        vm.send(.disappeared)
    }

    @Test func autoDialVideoRequestsMicAndCameraAndInvitesVideo() async {
        let fake = OverhaulCallsFake()
        let perms = OverhaulPermissionFake(grant: true)
        let vm = CallsViewModel(
            repository: fake,
            microphone: OverhaulMicFake(),
            account: "acc",
            state: CallsState(mode: .dial("conv-v"), preferVideo: true, autoDial: true),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(perms.asked == [.microphone, .camera])
        let starts = await fake.startCalls
        #expect(starts.count == 1)
        #expect(starts.first?.0 == "conv-v" && starts.first?.1 == true)
        #expect(vm.state.mode == .detail("out-1"))
        vm.send(.disappeared)
    }

    @Test func autoDialSkipsInviteWhenLiveCallAlreadyExistsForConversation() async {
        let existing = CallRecord(
            id: "live-existing",
            conversationID: "conv-1",
            peerID: "peer-1",
            direction: .incoming,
            phase: .incomingRinging,
            sequence: 2,
            createdAt: 1_800_000_000
        )
        let fake = OverhaulCallsFake(rows: [existing])
        let perms = OverhaulPermissionFake(grant: true)
        let vm = CallsViewModel(
            repository: fake,
            microphone: OverhaulMicFake(),
            account: "acc",
            state: CallsState(mode: .dial("conv-1"), preferVideo: false, autoDial: true),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(vm.state.autoDial == false)
        #expect(vm.state.mode == .detail("live-existing"))
        #expect(await fake.startCalls.isEmpty)
        #expect(perms.asked.isEmpty)
        vm.send(.disappeared)
    }

    @Test func autoDialRefusingEngineSetsFailureWithoutAskingPermissions() async {
        let fake = OverhaulCallsFake(media: RefusingCallMediaEngine().availability())
        let perms = OverhaulPermissionFake(grant: true)
        let vm = CallsViewModel(
            repository: fake,
            microphone: OverhaulMicFake(),
            account: "acc",
            state: CallsState(mode: .dial("conv-1"), preferVideo: false, autoDial: true),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(vm.state.failure == fake.audioUnavailable())
        #expect(perms.asked.isEmpty)
        #expect(await fake.startCalls.isEmpty)
        vm.send(.disappeared)
    }

    @Test func retryCallFromFailedEndedCallRestartsInvite() async {
        let failed = CallRecord(
            id: "c-fail",
            conversationID: "conv-1",
            peerID: "peer-1",
            direction: .outgoing,
            phase: .ended,
            endReason: "failed",
            failureReason: .relayUnavailable,
            sequence: 3,
            createdAt: 1_800_000_000,
            endedAt: 1_800_000_010
        )
        let fake = OverhaulCallsFake(rows: [failed])
        let perms = OverhaulPermissionFake(grant: true)
        let vm = CallsViewModel(
            repository: fake,
            microphone: OverhaulMicFake(),
            account: "acc",
            state: CallsState(mode: .detail("c-fail")),
            permissions: perms,
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()
        #expect(vm.state.stage == .failed)

        vm.send(.retryCall)
        await vm.settle()

        #expect(await fake.startCalls.count == 1)
        #expect(vm.state.mode == .detail("out-1"))
        #expect(vm.state.stage == .outgoing)
        vm.send(.disappeared)
    }

    @Test func returnBarEligibilityFiltersIncomingAndEndedStages() {
        #expect(ActiveCallReturnBar.isEligible(stage: nil) == false)
        #expect(ActiveCallReturnBar.isEligible(stage: .incoming) == false)
        #expect(ActiveCallReturnBar.isEligible(stage: .ended) == false)
        #expect(ActiveCallReturnBar.isEligible(stage: .failed) == false)

        #expect(ActiveCallReturnBar.isEligible(stage: .outgoing) == true)
        #expect(ActiveCallReturnBar.isEligible(stage: .connecting) == true)
        #expect(ActiveCallReturnBar.isEligible(stage: .inCall) == true)
        #expect(ActiveCallReturnBar.isEligible(stage: .connectionLost) == true)
    }

    @Test func durationFormatterFormatsSecondsAndHours() {
        let en = Locale(identifier: "en_US_POSIX")
        #expect(CallDurationFormatter.elapsed(seconds: 0, locale: en) == "00:00")
        #expect(CallDurationFormatter.elapsed(seconds: 84, locale: en) == "01:24")
        #expect(CallDurationFormatter.elapsed(seconds: 3_725, locale: en) == "1:02:05")
    }

    @Test func overhaulLocalizationKeysResolveInAllSixBetaLocalesAndExpanded() {
        let keys = [
            "calls.e2ee.pill",
            "calls.e2ee.compact",
            "calls.minimize",
            "calls.close",
            "calls.retry",
            "calls.video.peerCameraOff",
            "calls.video.voiceOnlyHint",
            "calls.audioOutput",
            "calls.route.earpiece",
            "calls.route.bluetooth",
            "calls.route.headphones",
            "calls.control.video",
            "calls.control.end",
            "calls.action.decline",
            "calls.action.accept",
            "calls.action.acceptVideo",
            "calls.signal.good",
            "calls.signal.connecting",
            "calls.signal.reconnecting",
            "calls.pip.label",
        ]
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"].map(Locale.init(identifier:))
        for key in keys {
            for locale in locales {
                let value = FeatureCallsStrings.text(key, locale: locale)
                #expect(!value.isEmpty && value != key, "Missing translation for \(key) in \(locale.identifier)")
            }
            let en = FeatureCallsStrings.text(key, locale: Locale(identifier: "en"))
            let xa = FeatureCallsStrings.text(key, locale: Locale(identifier: "en-XA"))
            #expect(xa.count > en.count)
        }
        let endedEn = FeatureCallsStrings.format("calls.ended.duration", "02:18", locale: Locale(identifier: "en"))
        #expect(endedEn.contains("02:18"))
        let returnBarZh = FeatureCallsStrings.sentence("calls.returnBar.peerTime", [.untrusted("Alice"), .localized("01:24")], locale: Locale(identifier: "zh-CN"))
        #expect(returnBarZh.contains("Alice") && returnBarZh.contains("01:24"))
    }
}
