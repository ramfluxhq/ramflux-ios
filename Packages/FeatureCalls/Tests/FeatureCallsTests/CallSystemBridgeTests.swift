// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import AppData
@testable import FeatureCalls

@MainActor private final class ProviderFake: CallSystemProvider {
    var onAction: ((CallSystemAction) -> Bool)?
    var onAsyncAction: ((CallSystemAction) async -> Bool)?
    var accept = true
    var acceptOutgoing = true
    var autoTriggerAnswerCallbackOnRequestAnswer = true
    var autoTriggerMuteCallbackOnRequestMute = true
    private(set) var log: [String] = []
    private(set) var incomingCalls: [CallSystemCall] = []
    private(set) var updatedCalls: [CallSystemCall] = []
    private(set) var outgoingCalls: [CallSystemCall] = []
    private(set) var requestedAnswers: [UUID] = []
    private(set) var requestedMutes: [(UUID, Bool)] = []
    func reportIncoming(_ call: CallSystemCall) async -> Bool { incomingCalls.append(call); log.append("incoming:" + call.callID); return accept }
    func updateCall(_ call: CallSystemCall) { updatedCalls.append(call); log.append("update:" + call.callID) }
    func startOutgoing(_ call: CallSystemCall) async -> Bool { outgoingCalls.append(call); log.append("start:" + call.callID); return acceptOutgoing }
    func reportConnecting(_ uuid: UUID) { log.append("connecting") }
    func reportConnected(_ uuid: UUID) { log.append("connected") }
    func reportEnded(_ uuid: UUID, reason: CallSystemEndReason) { log.append("ended:\(reason)") }
    func requestAnswer(_ uuid: UUID) async -> Bool {
        requestedAnswers.append(uuid); log.append("requestAnswer")
        if autoTriggerAnswerCallbackOnRequestAnswer { _ = onAction?(.answer(uuid)) }
        return true
    }
    func requestEnd(_ uuid: UUID) async -> Bool { true }
    func requestMute(_ uuid: UUID, muted: Bool) async -> Bool {
        requestedMutes.append((uuid, muted)); log.append("requestMute:\(muted)")
        if autoTriggerMuteCallbackOnRequestMute { _ = onAction?(.mute(uuid, muted)) }
        return true
    }
}

private func call(_ id: String, _ phase: CallPhase, _ direction: CallDirection = .incoming, reason: String? = nil, seq: UInt64 = 1, videoOffered: Bool = false, videoNegotiated: Bool = false) -> CallRecord {
    CallRecord(id: id, conversationID: "thread", peerID: "peer", direction: direction, phase: phase, endReason: reason, sequence: seq, createdAt: 1_800_000_000, videoOffered: videoOffered, videoNegotiated: videoNegotiated)
}
private let voice = CallMediaAvailability.available(CallMediaCapabilities(audio: true))

@Suite @MainActor struct CallSystemBridgeTests {
    @Test func mappingReportsOnlyRealTransitions() {
        #expect(CallSystemMapping.effects(previous: nil, row: call("c", .incomingRinging), endedHere: false) == [.reportIncoming])
        #expect(CallSystemMapping.effects(previous: .incomingRinging, row: call("c", .incomingRinging), endedHere: false).isEmpty)
        #expect(CallSystemMapping.effects(previous: nil, row: call("c", .outgoingRinging, .outgoing), endedHere: false) == [.reportConnecting])
        #expect(CallSystemMapping.effects(previous: .outgoingRinging, row: call("c", .connecting, .outgoing), endedHere: false).isEmpty)
        #expect(CallSystemMapping.effects(previous: .connecting, row: call("c", .active, .outgoing), endedHere: false) == [.reportConnected])
        #expect(CallSystemMapping.effects(previous: .connecting, row: call("c", .active), endedHere: false).isEmpty)
        #expect(CallSystemMapping.effects(previous: nil, row: call("c", .ended, reason: "missed"), endedHere: false).isEmpty)
        #expect(CallSystemMapping.effects(previous: .active, row: call("c", .ended, reason: "completed"), endedHere: true).isEmpty)
        #expect(CallSystemMapping.effects(previous: .incomingRinging, row: call("c", .ended, reason: "missed"), endedHere: false) == [.reportEnded(.unanswered)])
        #expect(CallSystemMapping.reason(call("c", .ended, reason: "answered_elsewhere")) == .answeredElsewhere)
        #expect(CallSystemMapping.reason(call("c", .ended, reason: "declined")) == .declinedElsewhere)
        #expect(CallSystemMapping.reason(call("c", .ended, .outgoing, reason: "declined")) == .remoteEnded)
        #expect(CallSystemMapping.reason(call("c", .ended, reason: "failed")) == .failed)
        #expect(CallSystemMapping.reason(call("c", .ended, reason: "future_reason")) == .failed)
    }
    @Test func bridgeIsInertWhileTheEngineRefuses() async {
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { RefusingCallMediaEngine().availability() }, display: { $0.peerID })
        #expect(await bridge.update([call("c", .incomingRinging)]).isEmpty); #expect(provider.log.isEmpty)
        #expect(provider.onAction?(.answer(UUID())) == false)
    }
    @Test func bridgeFollowsAnIncomingCallAndTurnsSystemActionsIntoIntents() async {
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        var intents: [CallSystemIntent] = []
        bridge.onIntent = { intents.append($0) }
        await bridge.update([call("c", .incomingRinging)])
        guard let uuid = bridge.uuid(for: "c") else { Issue.record("Not reported"); return }
        #expect(provider.onAction?(.answer(uuid)) == true)
        #expect(provider.onAction?(.hold(uuid, true)) == false)
        #expect(provider.onAction?(.mute(uuid, true)) == true)
        #expect(provider.onAction?(.audioActivated) == true)
        await bridge.update([call("c", .active, seq: 2)])
        #expect(provider.onAction?(.end(uuid)) == true)
        await bridge.update([call("c", .ended, reason: "completed", seq: 3)])
        #expect(provider.log == ["incoming:c"])
        #expect(intents == [.answer(callID: "c"), .mute(callID: "c", true), .audio(active: true), .end(callID: "c")])
        #expect(bridge.uuid(for: "c") == nil)
    }
    @Test func refusedIncomingReportEndsTheCallAndOutgoingIsTracked() async {
        let provider = ProviderFake(); provider.accept = false
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        var intents: [CallSystemIntent] = []
        bridge.onIntent = { intents.append($0) }
        await bridge.update([call("c", .incomingRinging)])
        #expect(intents == [.end(callID: "c")])
        await bridge.outgoingStarted(call("o", .outgoingRinging, .outgoing))
        await bridge.update([call("o", .connecting, .outgoing, seq: 2)])
        await bridge.update([call("o", .active, .outgoing, seq: 3)])
        await bridge.update([call("o", .ended, .outgoing, reason: "declined", seq: 4)])
        #expect(provider.log == ["incoming:c", "start:o", "connecting", "connected", "ended:remoteEnded"])
    }
    @Test func audioRoutesAndInterruptionsMap() {
        #expect(CallAudioMapping.route(port: "Speaker") == .speaker)
        #expect(CallAudioMapping.route(port: "Receiver") == .receiver)
        #expect(CallAudioMapping.route(port: "BluetoothHFP") == .bluetooth)
        #expect(CallAudioMapping.route(port: "Headphones") == .wired)
        #expect(CallAudioMapping.interruption(type: 1, options: 0) == .interrupted)
        #expect(CallAudioMapping.interruption(type: 0, options: 1) == .interruptionEnded(resume: true))
        #expect(CallAudioMapping.interruption(type: 0, options: 0) == .interruptionEnded(resume: false))
        #expect(CallAudioMapping.interruption(type: 7, options: 0) == nil)
    }
    @Test func outgoingRaceCallsStartOutgoingOnceAndReportsConnectingOnRingingAndVideoOffered() async {
        // P0-1: bridge.update() arriving BEFORE outgoingStarted() must call startOutgoing once,
        // report connecting on outgoingRinging, pass videoOffered, and report connected on active.
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        let ringing = call("o1", .outgoingRinging, .outgoing, seq: 1, videoOffered: true, videoNegotiated: false)
        await bridge.update([ringing])
        await bridge.outgoingStarted(ringing)
        await bridge.update([call("o1", .active, .outgoing, seq: 2, videoOffered: true, videoNegotiated: true)])
        #expect(provider.outgoingCalls.count == 1)
        #expect(provider.outgoingCalls.first?.video == true)
        #expect(provider.log == ["start:o1", "connecting", "connected"])

        // If startOutgoing fails, uuids[row.id] must be cleaned up so a subsequent attempt isn't blocked.
        provider.acceptOutgoing = false
        await bridge.outgoingStarted(call("o2", .outgoingRinging, .outgoing, seq: 1))
        #expect(bridge.uuid(for: "o2") == nil)
    }
    @Test func inAppAnswerRequestsCallKitAnswerWithoutDuplicateCoreIntent() async {
        // P0-2: answering in-app transitions incomingRinging -> active without CallKit CXAnswerCallAction.
        // Bridge invokes requestAnswer(uuid) so CallKit activates AVAudioSession without emitting .answer to Core.
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        var intents: [CallSystemIntent] = []
        bridge.onIntent = { intents.append($0) }

        await bridge.update([call("in1", .incomingRinging, seq: 1)])
        guard let uuid = bridge.uuid(for: "in1") else { Issue.record("Missing UUID"); return }
        await bridge.update([call("in1", .active, seq: 2)])

        #expect(provider.requestedAnswers == [uuid])
        #expect(intents.isEmpty)
    }
    @Test func inAppMuteSyncsToCallKitWithoutLoopbackIntent() async {
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        var intents: [CallSystemIntent] = []
        bridge.onIntent = { intents.append($0) }

        await bridge.update([call("m1", .incomingRinging, seq: 1)])
        guard let uuid = bridge.uuid(for: "m1") else { Issue.record("Missing UUID"); return }
        await bridge.requestMute(callID: "m1", muted: true)
        #expect(provider.requestedMutes.count == 1 && provider.requestedMutes[0].0 == uuid && provider.requestedMutes[0].1 == true)
        #expect(intents.isEmpty)

        // System-initiated unmute still emits .mute intent.
        #expect(provider.onAction?(.mute(uuid, false)) == true)
        #expect(intents == [.mute(callID: "m1", false)])
    }
    @Test func wakePlaceholderUUIDIsAdoptedByRealIncomingCallAndCancelsTimer() async {
        // P1-5: active wake placeholder UUID is adopted via updateCall instead of failing reportIncoming.
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { "Alice (\($0.peerID))" })
        var intents: [CallSystemIntent] = []
        bridge.onIntent = { intents.append($0) }
        let missedPosted = Mutex(false)
        let wake = CallWakeHandler(bridge: bridge, timeout: .milliseconds(80), missed: { missedPosted.withLock { $0 = true } })
        #expect(await wake.ring())
        guard let wakeUUID = provider.incomingCalls.first?.uuid else { Issue.record("Missing wake UUID"); return }

        await bridge.update([call("real-in", .incomingRinging, seq: 1, videoOffered: true)])
        #expect(bridge.uuid(for: "real-in") == wakeUUID)
        #expect(provider.incomingCalls.count == 1)
        #expect(provider.updatedCalls.count == 1)
        #expect(provider.updatedCalls.first?.uuid == wakeUUID)
        #expect(provider.updatedCalls.first?.callID == "real-in")
        #expect(provider.updatedCalls.first?.video == true)
        #expect(intents.isEmpty)

        // Wait past the wake timeout: adoption cancelled the timer so missed-call never fires.
        try? await Task.sleep(for: .milliseconds(120))
        #expect(!missedPosted.withLock { $0 })
        #expect(!provider.log.contains("ended:unanswered"))
    }
    @Test func earlyCallKitAnswerOnWakePlaceholderWaitsForAdoptWakeAndAnswersRealCall() async {
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { "Alice (\($0.peerID))" })
        bridge.wakeAnswerTimeout = .seconds(5)
        var asyncIntents: [CallSystemIntent] = []
        bridge.onIntentAsync = { intent in
            asyncIntents.append(intent)
            return true
        }
        let wake = CallWakeHandler(bridge: bridge, timeout: .seconds(10))
        #expect(await wake.ring())
        guard let wakeUUID = provider.incomingCalls.first?.uuid else { Issue.record("Missing wake UUID"); return }

        // User taps Answer on CallKit BEFORE Core delivers the real incomingRinging row.
        let answerTask = Task { @MainActor in
            await provider.onAsyncAction?(.answer(wakeUUID)) ?? false
        }
        await Task.yield()
        #expect(asyncIntents.isEmpty)

        // Core delivers the real incomingRinging row -> bridge adopts wakeUUID and fulfills Answer!
        await bridge.update([call("real-early", .incomingRinging, seq: 1)])
        let fulfilled = await answerTask.value
        #expect(fulfilled == true)
        #expect(bridge.uuid(for: "real-early") == wakeUUID)
        #expect(asyncIntents == [.answer(callID: "real-early")])
    }
    @Test func earlyCallKitAnswerOnWakePlaceholderFailsCleanlyOnTimeout() async {
        let provider = ProviderFake()
        let bridge = CallSystemBridge(provider: provider, availability: { voice }, display: { $0.peerID })
        bridge.wakeAnswerTimeout = .milliseconds(40)
        var asyncIntents: [CallSystemIntent] = []
        bridge.onIntentAsync = { intent in asyncIntents.append(intent); return true }
        let wake = CallWakeHandler(bridge: bridge, timeout: .seconds(10))
        #expect(await wake.ring())
        guard let wakeUUID = provider.incomingCalls.first?.uuid else { Issue.record("Missing wake UUID"); return }

        let fulfilled = await provider.onAsyncAction?(.answer(wakeUUID)) ?? true
        #expect(fulfilled == false)
        #expect(asyncIntents.isEmpty)
        #expect(provider.log.contains("ended:failed"))
    }
    @Test func callSystemServiceHandlesAnswerFailureStopResetAndContactDisplayName() async {
        actor ServiceRepoFake: CallsRepository {
            var rows: [CallRecord]
            var failAnswer = true
            nonisolated func mediaAvailability() -> CallMediaAvailability { voice }
            init(rows: [CallRecord]) { self.rows = rows }
            func history(account: String, cursor: String?) -> RepositoryResult<CallHistoryPage> { .success(CallHistoryPage(rows: rows, nextCursor: nil)) }
            func pending(account: String) async -> CallSignalAttempt? { nil }
            func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
                if attempt.signal == .answer && failAnswer { return .failure(.offline) }
                return .success(CallRecord(id: attempt.expected.id, conversationID: "thread", peerID: attempt.expected.peerID, direction: attempt.expected.direction, phase: .ended, endReason: "declined", sequence: attempt.expected.sequence + 1, createdAt: 1_800_000_000))
            }
            func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> { .failure(.unsupported) }
            func observe(account: String) async -> RepositoryObservation {
                let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
                pair.continuation.yield(.invalidated)
                return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
            }
        }
        struct StaticPeerNames: CallPeerNames {
            func names(account: String, peers: [String]) async -> [String: String] { ["peer-1": "Alice"] }
        }
        let repo = ServiceRepoFake(rows: [CallRecord(id: "c-fail", conversationID: "thread", peerID: "peer-1", direction: .incoming, phase: .incomingRinging, sequence: 1, createdAt: 1_800_000_000)])
        let provider = ProviderFake()
        let service = CallSystemService(repository: repo, provider: provider, peerNames: StaticPeerNames())
        service.start(account: "a")
        for _ in 0..<50 where service.bridge.uuid(for: "c-fail") == nil { try? await Task.sleep(for: .milliseconds(5)) }

        // Contact display name was resolved for CallKit handle (P2-4).
        #expect(provider.incomingCalls.first?.handle == "Alice")
        guard let uuid = service.bridge.uuid(for: "c-fail") else { Issue.record("Incoming not reported"); return }

        // Answer failure settles false and reports call ended with .failed to CallKit (P0-3).
        let accepted = await provider.onAsyncAction?(.answer(uuid))
        #expect(accepted == false)
        #expect(provider.log.contains("ended:failed"))

        // Stop resets active CallKit calls (P2-1).
        await service.outgoingStarted(CallRecord(id: "out-stop", conversationID: "thread", peerID: "peer-1", direction: .outgoing, phase: .outgoingRinging, sequence: 1, createdAt: 1_800_000_000))
        #expect(service.bridge.uuid(for: "out-stop") != nil)
        service.stop()
        #expect(service.bridge.uuid(for: "out-stop") == nil)
        #expect(provider.log.filter { $0 == "ended:failed" }.count >= 2)
    }
}

/// Scale rule 10: a synthetic 50,000-row paged history source.
private actor LargeHistory: CallsRepository {
    let total: Int
    let page: Int
    private(set) var reads = 0
    init(total: Int, page: Int) { self.total = total; self.page = page }
    func history(account: String, cursor: String?) -> RepositoryResult<CallHistoryPage> {
        reads += 1
        let start = Int(cursor ?? "0") ?? 0, end = min(total, start + page)
        let rows = (start..<end).map { CallRecord(id: "call-\($0)", conversationID: "thread", peerID: "peer-\($0 % 997)", direction: $0.isMultiple(of: 2) ? .incoming : .outgoing, phase: .ended, endReason: "completed", sequence: UInt64($0), createdAt: 1_800_000_000 - Int64($0), answeredAt: 1_800_000_000 - Int64($0), endedAt: 1_800_000_060 - Int64($0)) }
        return .success(CallHistoryPage(rows: rows, nextCursor: end < total ? String(end) : nil))
    }
    func pending(account: String) async -> CallSignalAttempt? { nil }
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> { .failure(.unsupported) }
    func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> { .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
}
private struct Granted: MicrophoneRepository { func status() async -> MicrophoneStatus { .granted } }

@Suite(.timeLimit(.minutes(1))) @MainActor struct CallHistoryScaleTests {
    @Test func fiftyThousandRowsStayInABoundedWindow() async {
        let source = LargeHistory(total: 50_000, page: 128)
        let vm = CallsViewModel(repository: source, microphone: Granted(), account: "a", emit: { _ in })
        let clock = ContinuousClock(), started = clock.now
        vm.send(.refresh); await vm.settle()
        var pages = 1
        while vm.state.nextCursor != nil { vm.send(.loadMore); await vm.settle(); pages += 1 }
        let loaded = clock.now - started
        let filterStart = clock.now; vm.send(.filter("peer-5")); let filtered = clock.now - filterStart
        #expect(vm.state.calls.count == CallsState.window); #expect(Set(vm.state.calls.map(\.id)).count == CallsState.window)
        #expect(!vm.state.visibleCalls.isEmpty)
        print("CALL_HISTORY_SCALE rows=50000 page=128 pagesRead=\(pages) window=\(vm.state.calls.count) load=\(loaded) filter=\(filtered) visible=\(vm.state.visibleCalls.count)")
        vm.send(.disappeared)
    }
}
