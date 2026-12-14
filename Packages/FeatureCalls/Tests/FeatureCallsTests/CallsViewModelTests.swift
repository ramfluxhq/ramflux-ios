// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureCalls

private let everything = CallMediaAvailability.available(CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true))

actor CallsFake: CallsRepository {
    let journal = RetainedMutation<CallSignalArguments, CallRecord>()
    let gate: MutationGate?
    nonisolated let media: CallMediaAvailability
    nonisolated let events = AsyncStream<CallMediaEvent>.makeStream()
    var rows = [CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .incoming, phase: .incomingRinging, sequence: 7, createdAt: 1_800_000_000)]
    var failConnectCount = 0
    let emitInitialInvalidation: Bool
    private(set) var attempts: [CallSignalAttempt] = []
    private(set) var invites: [String] = []
    private(set) var connected: [String] = []
    private(set) var controls: [CallMediaControl] = []
    init(gate: MutationGate? = nil, media: CallMediaAvailability = RefusingCallMediaEngine().availability(), emitInitialInvalidation: Bool = true) { self.gate = gate; self.media = media; self.emitInitialInvalidation = emitInitialInvalidation }
    func set(_ rows: [CallRecord]) { self.rows = rows }
    func setFailConnectCount(_ count: Int) { self.failConnectCount = count }
    nonisolated func mediaAvailability() -> CallMediaAvailability { media }
    func history(account: String, cursor: String?) -> RepositoryResult<CallHistoryPage> { .success(CallHistoryPage(rows: rows, nextCursor: nil)) }
    func pending(account: String) async -> CallSignalAttempt? {
        guard let snapshot = await journal.snapshot(scope: account), snapshot.unresolved else { return nil }
        return CallSignalAttempt(expected: snapshot.arguments.expected, signal: snapshot.arguments.signal, operationID: snapshot.operationID)
    }
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        await journal.run(scope: account, arguments: CallSignalArguments(expected: attempt.expected, signal: attempt.signal), operationID: attempt.operationID) { await self.perform(attempt) }
    }
    private func perform(_ attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        attempts.append(attempt)
        if let gate { await gate.wait(); return .failure(.outcomeUnknown) }
        let next = attempt.signal == .answer
            ? CallRecord(id: attempt.expected.id, conversationID: "thread", peerID: "peer", direction: .incoming, phase: .active, sequence: 8, createdAt: 1_800_000_000, answeredAt: 1_800_000_005)
            : CallRecord(id: attempt.expected.id, conversationID: "thread", peerID: "peer", direction: .incoming, phase: .ended, endReason: "declined", sequence: 8, createdAt: 1_800_000_000, endedAt: 1_800_000_010)
        rows = [next]; return .success(next)
    }
    func start(account: String, conversation: String) -> RepositoryResult<CallRecord> {
        guard media.capabilities != nil else { return .failure(audioUnavailable()) }
        invites.append(conversation)
        let row = CallRecord(id: "out", conversationID: conversation, peerID: "peer", direction: .outgoing, phase: .outgoingRinging, sequence: 1, createdAt: 1_800_000_000)
        rows = [row]; return .success(row)
    }
    func connectMedia(account: String, call: CallRecord) -> RepositoryResult<Void> {
        connected.append(call.id)
        if failConnectCount > 0 { failConnectCount -= 1; return .failure(.offline) }
        return .success(())
    }
    func control(_ control: CallMediaControl, callID: String) -> RepositoryResult<Void> { controls.append(control); return .success(()) }
    nonisolated func mediaEvents() -> AsyncStream<CallMediaEvent> { events.stream }
    func observe(account: String) -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if emitInitialInvalidation { pair.continuation.yield(.invalidated) }
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
}
private struct MicrophoneFake: MicrophoneRepository { var value: MicrophoneStatus = .denied; func status() async -> MicrophoneStatus { value } }
@MainActor final class PermissionFake: CallPermissionRequesting {
    var grant: Bool
    private(set) var asked: [DevicePermission] = []
    init(grant: Bool) { self.grant = grant }
    func requestPermission(_ permission: DevicePermission, resolved: @escaping @MainActor (Bool) -> Void) { asked.append(permission); resolved(grant) }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct CallsViewModelTests {
    @Test func onlyFreshKnownCallAndVersionMayDeclineAndOnlyRealResultEndsIt() async {
        let fake = CallsFake(), model = CallsViewModel(repository: CallsFake(), microphone: MicrophoneFake(), account: "a", emit: { _ in })
        model.send(.refresh); await model.settle(); model.send(.mode(.detail("missing"))); #expect(model.state.mode == .history)
        model.send(.disappeared)
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .detail("c")), emit: { _ in })
        vm.send(.refresh); await vm.settle(); #expect(vm.state.microphone == .denied); #expect(vm.state.canDecline); #expect(vm.state.stage == .incoming)
        vm.send(.signal(.decline, callID: "missing", sequence: 7)); vm.send(.signal(.decline, callID: "c", sequence: 6)); await vm.settle(); #expect(await fake.attempts.isEmpty)
        vm.send(.signal(.decline, callID: "c", sequence: 7)); #expect(vm.state.selected?.phase == .incomingRinging)
        await vm.settle(); #expect(vm.state.selected?.phase == .ended); #expect(await fake.attempts.count == 1)
        vm.send(.filter("other")); #expect(vm.state.visibleCalls.isEmpty); vm.send(.disappeared); #expect(vm.state.calls.isEmpty)
    }
    @Test func refusingEngineNeverInvitesAnswersOrAsksForPermissions() async {
        var events: [CallsEvent] = []
        let fake = CallsFake(), permissions = PermissionFake(grant: true)
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .dial("thread")), permissions: permissions, emit: { events.append($0) })
        #expect(!vm.state.canCall)
        vm.send(.start); await vm.settle(); #expect(vm.state.failure == fake.audioUnavailable()); #expect(vm.state.calls.isEmpty)
        vm.send(.refresh); await vm.settle(); vm.send(.mode(.detail("c"))); await vm.settle()
        #expect(vm.state.canDecline); #expect(!vm.state.canAnswer)
        vm.send(.answer); await vm.settle()
        #expect(vm.state.failure == fake.audioUnavailable()); #expect(vm.state.selected?.phase == .incomingRinging)
        vm.send(.control(.mute(true))); vm.send(.openSettings); #expect(events == [.openSystemSettings])
        #expect(await fake.attempts.isEmpty); #expect(await fake.invites.isEmpty); #expect(await fake.controls.isEmpty); #expect(permissions.asked.isEmpty)
        vm.send(.disappeared)
    }
    @Test func availableEngineAsksForTheMicrophoneBeforeInviting() async {
        let fake = CallsFake(media: everything), permissions = PermissionFake(grant: false)
        var events: [CallsEvent] = []
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .dial("thread")), permissions: permissions, emit: { events.append($0) })
        vm.send(.start); await vm.settle()
        #expect(permissions.asked == [.microphone]); #expect(vm.state.permissionNeeded == .microphone); #expect(await fake.invites.isEmpty); #expect(events.isEmpty)
        vm.send(.dismissPermission); #expect(vm.state.permissionNeeded == nil)
        permissions.grant = true; vm.send(.start); await vm.settle()
        #expect(await fake.invites == ["thread"]); #expect(vm.state.mode == .detail("out")); #expect(vm.state.stage == .outgoing)
        #expect(events.map { if case .outgoingStarted(let row) = $0 { row.id } else { "" } } == ["out"])
        // Remote peer answers: updating the row to active transitions the outgoing call into .inCall and connects media.
        await fake.set([CallRecord(id: "out", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 2, createdAt: 1_800_000_000, answeredAt: 1_800_000_005)])
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.selected?.phase == .active); #expect(vm.state.stage == .inCall); #expect(await fake.connected == ["out"])
        vm.send(.disappeared)
    }
    @Test func answerConnectsMediaOnceAndFollowsEngineState() async {
        let fake = CallsFake(media: everything), permissions = PermissionFake(grant: true)
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .detail("c")), permissions: permissions, emit: { _ in })
        vm.send(.refresh); await vm.settle(); #expect(vm.state.canAnswer)
        vm.send(.answer); await vm.settle()
        #expect((await fake.attempts).map(\.signal) == [.answer]); #expect(vm.state.selected?.phase == .active); #expect(vm.state.stage == .inCall)
        vm.send(.refresh); await vm.settle()
        #expect(await fake.connected == ["c"])
        fake.events.continuation.yield(.state(callID: "c", .reconnecting))
        for _ in 0..<50 where vm.state.stage != .connectionLost { await Task.yield() }
        #expect(vm.state.stage == .connectionLost)
        vm.send(.control(.mute(true))); vm.send(.control(.route(.speaker)))
        for _ in 0..<50 where !(vm.state.muted && vm.state.route == .speaker) { await Task.yield() }
        #expect(await fake.controls == [.mute(true), .route(.speaker)]); #expect(vm.state.muted); #expect(vm.state.route == .speaker)
        vm.send(.disappeared)
    }
    @Test func controlsAreGovernedByEngineCapabilities() async {
        let voiceOnly = CallMediaCapabilities(audio: true)
        #expect(CallsViewModel.allowed(.mute(true), voiceOnly)); #expect(!CallsViewModel.allowed(.route(.speaker), voiceOnly))
        #expect(!CallsViewModel.allowed(.camera(true), voiceOnly)); #expect(!CallsViewModel.allowed(.switchCamera, voiceOnly))
        let fake = CallsFake(media: .available(voiceOnly))
        await fake.set([CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 3, createdAt: 1_800_000_000)])
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .detail("c")), emit: { _ in })
        vm.send(.refresh); await vm.settle(); vm.send(.control(.camera(true))); vm.send(.control(.switchCamera)); await vm.settle()
        #expect(await fake.controls.isEmpty); vm.send(.disappeared)
    }
    @Test func systemSettingsFailureIsTyped() {
        let vm = CallsViewModel(repository: CallsFake(), microphone: MicrophoneFake(), account: "a", emit: { _ in })
        vm.send(.settingsResult(false)); #expect(vm.state.failure == .localFailure)
    }
    @Test func cancellationAndReplacementKeepOriginalSignalingKey() async {
        let gate = MutationGate(), fake = CallsFake(gate: gate); defer { gate.release() }
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(), account: "a", state: CallsState(mode: .detail("c")), emit: { _ in })
        vm.send(.refresh); await vm.settle(); vm.send(.signal(.hangup, callID: "c", sequence: 7))
        var entered = gate.entered.stream.makeAsyncIterator(); _ = await entered.next()
        vm.send(.disappeared); gate.release(); await vm.settle()
        let replacement = CallsCoordinator(repository: fake, microphone: MicrophoneFake(), account: "a")
        replacement.send(.refresh); await replacement.viewModel.settle()
        guard let pending = replacement.viewModel.state.pending else { Issue.record("Lost pending action"); return }
        replacement.send(.reconcile("wrong")); await replacement.viewModel.settle(); #expect(await fake.attempts.count == 1)
        replacement.send(.reconcile(pending.operationID)); await replacement.viewModel.settle()
        #expect(await fake.attempts.count == 2); #expect((await fake.attempts).allSatisfy { $0 == pending }); replacement.send(.disappeared)
    }
    @Test func backgroundRefreshesKeepFreshTrueAndCachePeerNamesAndAvatars() async {
        // P1-4: Once loaded, subsequent refreshes keep state.fresh == true and do not re-fetch cached names/avatars.
        actor CountingNames: CallPeerNames {
            private(set) var calls = 0
            func names(account: String, peers: [String]) async -> [String: String] {
                calls += 1
                return Dictionary(uniqueKeysWithValues: peers.map { ($0, "Alice") })
            }
        }
        actor CountingAvatars: AvatarRepository {
            private(set) var calls = 0
            func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord> {
                calls += 1
                return .success(ContactAvatarRecord(contact: contact, revision: AvatarRevision(writerEpoch: "1", seq: "1"), hasAvatar: true, availability: .ready, pngData: Data([0x89, 0x50])))
            }
            func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
        }
        let fake = CallsFake(media: everything)
        let names = CountingNames()
        let avatars = CountingAvatars()
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(value: .granted), avatars: avatars, account: "a", state: CallsState(mode: .detail("c")), peerNames: names, emit: { _ in })
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.fresh == true)
        #expect(vm.state.names["peer"] == "Alice")
        #expect(vm.state.avatars["peer"] == Data([0x89, 0x50]))
        #expect(await names.calls == 1)
        #expect(await avatars.calls == 1)

        // Second refresh: state.fresh stays true immediately and names/avatars stay cached.
        vm.send(.refresh)
        #expect(vm.state.fresh == true)
        await vm.settle()
        #expect(vm.state.fresh == true)
        #expect(await names.calls == 1)
        #expect(await avatars.calls == 1)
        vm.send(.disappeared)
    }
    @Test func connectMediaRetriesAfterFailureAndDialPromotesAnyLivePhase() async {
        // P1-6 & P1-7: failed connectMedia retries on next refresh; .dial promotes to .detail for active calls too.
        let fake = CallsFake(media: everything, emitInitialInvalidation: false)
        await fake.set([CallRecord(id: "live-1", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 3, createdAt: 1_800_000_000, answeredAt: 1_800_000_005)])
        await fake.setFailConnectCount(1)

        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(value: .granted), account: "a", state: CallsState(mode: .dial("thread")), emit: { _ in })
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.mode == .detail("live-1"))
        #expect(await fake.connected == ["live-1"])
        #expect(vm.state.failure == .offline)

        // Next refresh retries connectMedia because live-1 was removed from connectedCalls on failure.
        vm.send(.refresh); await vm.settle()
        #expect(await fake.connected == ["live-1", "live-1"])
        #expect(vm.state.failure == nil)
        vm.send(.disappeared)
    }
    @Test func mediaEventsSyncMuteRouteAndStageMappingHandlesDeviceUnavailableAndStarting() async {
        var events: [CallsEvent] = []
        let fake = CallsFake(media: everything)
        await fake.set([CallRecord(id: "c1", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 2, createdAt: 1_800_000_000)])
        let vm = CallsViewModel(repository: fake, microphone: MicrophoneFake(value: .granted), account: "a", state: CallsState(mode: .detail("c1")), emit: { events.append($0) })
        vm.send(.refresh); await vm.settle()

        // Active call with answeredAt == nil and no .connected event shows .connecting.
        #expect(vm.state.stage == .connecting)

        fake.events.continuation.yield(.state(callID: "c1", .starting))
        for _ in 0..<50 where vm.state.mediaState != .starting { await Task.yield() }
        #expect(vm.state.stage == .connecting)

        fake.events.continuation.yield(.state(callID: "c1", .connected))
        for _ in 0..<50 where vm.state.mediaState != .connected { await Task.yield() }
        #expect(vm.state.stage == .inCall)

        // .deviceUnavailable maps to .failed (not .connectionLost).
        fake.events.continuation.yield(.state(callID: "c1", .failed(.deviceUnavailable)))
        for _ in 0..<50 where vm.state.stage != .failed { await Task.yield() }
        #expect(vm.state.stage == .failed)

        // Remote/CallKit mute & OS route events sync into state.
        fake.events.continuation.yield(.muted(callID: "c1", true))
        fake.events.continuation.yield(.route(callID: "c1", .bluetooth))
        for _ in 0..<50 where !(vm.state.muted && vm.state.route == .bluetooth) { await Task.yield() }
        #expect(vm.state.muted == true)
        #expect(vm.state.route == .bluetooth)

        // In-app mute emits .muteChanged for CallKit sync.
        vm.send(.control(.mute(false)))
        for _ in 0..<50 where vm.state.muted != false { await Task.yield() }
        #expect(events.contains(.muteChanged(callID: "c1", muted: false)))

        // Switching to a new call resets muted/route/mediaState.
        await fake.set([CallRecord(id: "c2", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .outgoingRinging, sequence: 1, createdAt: 1_800_000_010)])
        vm.send(.refresh); await vm.settle()
        vm.send(.mode(.detail("c2"))); await vm.settle()
        #expect(vm.state.muted == false)
        #expect(vm.state.route == .receiver)

        // identity_change_pending is recognized in CallHistoryRow.knownReasons.
        #expect(CallHistoryRow.knownReasons.contains("identity_change_pending"))
        #expect(!FeatureCallsStrings.text("calls.identity_change_pending", locale: Locale(identifier: "en")).isEmpty)
        vm.send(.disappeared)
    }
}
