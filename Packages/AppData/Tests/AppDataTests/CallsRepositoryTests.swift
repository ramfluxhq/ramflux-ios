// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

/// Records what the repository hands to the engine.
final class FakeCallMediaEngine: CallMediaEngine {
    let available: Bool
    let started = Mutex<[String]>([])
    let controls = Mutex<[CallMediaControl]>([])
    init(available: Bool = true) { self.available = available }
    func availability() -> CallMediaAvailability { available ? .available(CallMediaCapabilities(audio: true, video: false, cameraSwitch: false, speakerRoute: true)) : .unavailable(.unsupported) }
    func open(account: String, call: CallRecord) async -> RepositoryResult<Void> {
        started.withLock { $0.append(call.id) }; return .success(())
    }
    func stop(callID: String) async {}
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> { controls.withLock { $0.append(control) }; return .success(()) }
    func audioSession(active: Bool) async {}
    func events() -> AsyncStream<CallMediaEvent> { AsyncStream { $0.finish() } }
    @MainActor func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) {}
}

final class FakeCallAudioDriver: CallAudioDriver {
    let startedCount = Mutex(0)
    let stoppedCount = Mutex(0)
    let appliedRoutes = Mutex<[CallAudioRoute]>([])
    let route = Mutex<CallAudioRoute>(.receiver)
    let vpEnabled: Bool
    init(vpEnabled: Bool = true) { self.vpEnabled = vpEnabled }
    func start(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus {
        startedCount.withLock { $0 += 1 }
        return CallAudioDriverStatus(running: true, voiceProcessingEnabled: vpEnabled)
    }
    func stop() { stoppedCount.withLock { $0 += 1 } }
    func currentRoute() -> CallAudioRoute { route.withLock { $0 } }
    func applyRoute(_ newRoute: CallAudioRoute) -> Bool {
        route.withLock { $0 = newRoute }
        appliedRoutes.withLock { $0.append(newRoute) }
        return true
    }
}

struct FakeMicrophoneRepository: MicrophoneRepository {
    let current: MicrophoneStatus
    func status() async -> MicrophoneStatus { current }
}

@Suite(.timeLimit(.minutes(1))) struct CallsRepositoryTests {
    private func row(phase: String = "incoming_ringing", seq: UInt64 = UInt64.max, peer: String = "peer", direction: String = "incoming") -> JSONValue {
        .object(["call_id": .string("c"), "conversation_id": .string("thread"), "peer_id": .string(peer), "direction": .string(direction), "state": .string(phase), "seq": .unsigned(seq), "media_generation": .unsigned(UInt64.max), "created_at": .number(1_800_000_000), "answered_at": .null, "ended_at": phase == "ended" ? .number(1_800_000_010) : .null, "end_reason": phase == "ended" ? .string("declined") : .null, "failure_reason": .string("daemon_restarted"), "peer_reason": .string("relay_unavailable")])
    }
    private func mediaViewJSON(callID: String = "c", seq: UInt64 = 5, token: UInt64 = 777, ioGen: UInt64 = 1, routeGen: UInt64 = 0, phase: String = "ready", authorized: Bool = true, gateReason: String? = nil, audioActive: Bool = false, muted: Bool = false, route: String = "receiver", aec: String = "enabled", permission: String = "granted") -> JSONValue {
        .object([
            "call_id": .string(callID),
            "call_seq": .string(String(seq)),
            "media_token": .string(String(token)),
            "io_generation": .string(String(ioGen)),
            "status_revision": .string("1"),
            "phase": .string(phase),
            "authorized": .bool(authorized),
            "gate_reason": gateReason.map(JSONValue.string) ?? .null,
            "audio_active": .bool(audioActive),
            "muted": .bool(muted),
            "route_generation": .string(String(routeGen)),
            "route": .string(route),
            "aec": .string(aec),
            "microphone_permission": .string(permission),
        ])
    }
    private func repository(_ fixture: ProxyTransport, engine: any CallMediaEngine = RefusingCallMediaEngine()) -> NativeCallsRepository {
        let client = RamfluxClient(transport: fixture); return NativeCallsRepository(client: client, updates: NativeUpdateSource(client: client), engine: engine)
    }
    /// `RepositoryResult<Void>` is not Equatable: compare its failure (nil on success).
    private func failure(_ result: RepositoryResult<Void>) -> AppFailure? { if case .failure(let value) = result { value } else { nil } }
    private func first(_ repo: NativeCallsRepository) async -> CallRecord? {
        guard case .success(let page) = await repo.history(account: "a", cursor: nil) else { return nil }; return page.rows.first
    }
    @Test func historyPreservesExactVersionsAndDistinctFailureOrigins() async {
        let fixture = ProxyTransport { _ in .object(["calls": .array([row(phase: "future_phase")])]) }
        let repo = repository(fixture)
        guard case .success(let page) = await repo.history(account: "a", cursor: nil), let call = page.rows.first else { Issue.record("Call list failed"); return }
        #expect(page.nextCursor == nil)
        #expect(call.sequence == UInt64.max); #expect(call.mediaGeneration == UInt64.max)
        #expect(call.phase == .unknown); #expect(!call.canHangup)
        #expect(call.failureReason == .daemonRestarted); #expect(call.peerReason == .relayUnavailable)
        #expect(await repo.history(account: "a", cursor: "next") == .failure(.invalidInput))
    }
    @Test func declineUsesRealSignalingMethodAndStableKeyWithoutMediaAccess() async {
        let fixture = ProxyTransport { request in
            switch request.method {
            case "call.list": return .object(["calls": .array([row()])])
            case "call.reject":
                #expect(request.body == .object(["call_id": .string("c")])); #expect(request.operationID?.rawValue == "original")
                return row(phase: "ended")
            default: Issue.record("Unexpected signaling/media operation"); return .null
            }
        }
        let repo = repository(fixture)
        guard let selected = await first(repo) else { Issue.record("No call"); return }
        guard case .success(let ended) = await repo.signal(account: "a", attempt: CallSignalAttempt(expected: selected, signal: .decline, operationID: "original")) else { Issue.record("Decline failed"); return }
        #expect(ended.phase == .ended); #expect(ended.endReason == "declined"); #expect(await repo.pending(account: "a") == nil)
        #expect(fixture.calls.withLock { $0.allSatisfy { ["call.list", "call.reject"].contains($0.method) } })
    }
    @Test func refusingEngineNeverInvitesAnswersOrReadsMedia() async {
        let fixture = ProxyTransport { request in
            guard request.method == "call.list" else { Issue.record("Media-dependent call sent: \(request.method)"); return .null }
            return .object(["calls": .array([row()])])
        }
        let repo = repository(fixture)
        guard let selected = await first(repo) else { Issue.record("No call"); return }
        #expect(repo.mediaAvailability().failure == repo.audioUnavailable())
        #expect(await repo.start(account: "a", conversation: "thread") == .failure(repo.audioUnavailable()))
        #expect(await repo.signal(account: "a", attempt: CallSignalAttempt(expected: selected, signal: .answer, operationID: "answer")) == .failure(repo.audioUnavailable()))
        let active = CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .incoming, phase: .active, sequence: 9, createdAt: 1_800_000_000)
        #expect(failure(await repo.connectMedia(account: "a", call: active)) == repo.audioUnavailable())
        #expect(await repo.pending(account: "a") == nil)
    }
    @Test func availableEngineInvitesWithConversationAndAnswersTheSeenVersion() async {
        let fixture = ProxyTransport { request in
            switch request.method {
            case "call.invite":
                #expect(request.body == .object(["conversation_id": .string("thread")])); #expect(request.operationID != nil)
                return row(phase: "outgoing_ringing", seq: 1, direction: "outgoing")
            case "call.list": return .object(["calls": .array([row(seq: 4)])])
            case "call.answer":
                #expect(request.body == .object(["call_id": .string("c")])); #expect(request.operationID?.rawValue == "answer-key")
                return row(phase: "connecting", seq: 5)
            default: Issue.record("Unexpected operation \(request.method)"); return .null
            }
        }
        let repo = repository(fixture, engine: FakeCallMediaEngine())
        guard case .success(let outgoing) = await repo.start(account: "a", conversation: "thread") else { Issue.record("Invite failed"); return }
        #expect(outgoing.phase == .outgoingRinging); #expect(outgoing.direction == .outgoing)
        #expect(await repo.start(account: "a", conversation: "") == .failure(.invalidInput))
        guard let incoming = await first(repo) else { Issue.record("No call"); return }
        guard case .success(let answered) = await repo.signal(account: "a", attempt: CallSignalAttempt(expected: incoming, signal: .answer, operationID: "answer-key")) else { Issue.record("Answer failed"); return }
        #expect(answered.phase == .connecting); #expect(await repo.pending(account: "a") == nil)
    }
    @Test func uncertainInviteIsNotRetriedAsANewInvite() async {
        let fixture = ProxyTransport { _ in .object([:]) }
        let repo = repository(fixture, engine: FakeCallMediaEngine())
        #expect(await repo.start(account: "a", conversation: "thread") == .failure(.outcomeUnknown))
        #expect(fixture.calls.withLock { $0.count == 1 })
    }
    @Test func liveStateSubscribesToTheSpecificCallTopic() async {
        let topics = Mutex<[String]>([])
        let fixture = ProxyTransport(onSubscribe: { filter in if case .array(let values)? = filter.body["topics"] { topics.withLock { $0 = values.compactMap(\.string) } }; throw BridgeError.invalidInput }) { _ in .null }
        let observation = await repository(fixture).observe(account: "a")
        for await _ in observation.stream { break }
        await observation.stop()
        #expect(topics.withLock { $0.contains("call.changed") && !$0.contains("*") })
    }
    @Test func staleSelectionNeverEndsAnotherPeerOrVersion() async {
        let fixture = ProxyTransport { _ in .object(["calls": .array([row(seq: 3)])]) }
        let actual = repository(fixture)
        let expected = CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .incoming, phase: .incomingRinging, sequence: 2, createdAt: 1_800_000_000)
        #expect(await actual.signal(account: "a", attempt: CallSignalAttempt(expected: expected, signal: .decline, operationID: "stale")) == .failure(.busy))
        #expect(fixture.calls.withLock { $0.allSatisfy { $0.method == "call.list" } })
    }
    @Test func malformedAcknowledgementRemainsUnknownAndTerminalReadResolvesWithoutNewMutation() async {
        let fixture = ProxyTransport { request in request.method == "call.list" ? .object(["calls": .array([row()])]) : .object([:]) }
        let repo = repository(fixture)
        guard let selected = await first(repo) else { Issue.record("No call"); return }
        let attempt = CallSignalAttempt(expected: selected, signal: .hangup, operationID: "retained")
        #expect(await repo.signal(account: "a", attempt: attempt) == .failure(.outcomeUnknown)); #expect(await repo.pending(account: "a") == attempt)
        let terminalFixture = ProxyTransport { _ in .object(["calls": .array([row(phase: "ended")])]) }
        let terminal = repository(terminalFixture)
        guard case .success(let ended) = await terminal.signal(account: "a", attempt: attempt) else { Issue.record("Terminal state not reconciled"); return }
        #expect(ended.phase == .ended); #expect(terminalFixture.calls.withLock { $0.count == 1 && $0.first?.method == "call.list" })
    }
    @Test func callMediaContractEncodesAllU64FieldsAsDecimalStrings() {
        let open = CallMediaContract.openBody(callID: "call-1", expectedSeq: 42)
        #expect(open["call_id"] == .string("call-1"))
        #expect(open["expected_seq"] == .string("42"))

        let route = CallMediaContract.audioRouteBody(
            mediaToken: 9_007_199_254_740_993,
            ioGeneration: 7,
            routeGeneration: 3,
            route: .speaker,
            aec: .enabled,
            microphonePermission: .granted
        )
        #expect(route["media_token"] == .string("9007199254740993"))
        #expect(route["io_generation"] == .string("7"))
        #expect(route["route_generation"] == .string("3"))
        #expect(route["route"] == .string("speaker"))
        #expect(route["aec"] == .string("enabled"))
        #expect(route["microphone_permission"] == .string("granted"))

        let active = CallMediaContract.audioActiveBody(mediaToken: 11, ioGeneration: 8, active: true)
        #expect(active["media_token"] == .string("11"))
        #expect(active["io_generation"] == .string("8"))
        #expect(active["active"] == .bool(true))

        let muted = CallMediaContract.mutedBody(mediaToken: 11, ioGeneration: 8, muted: true)
        #expect(muted["media_token"] == .string("11"))
        #expect(muted["io_generation"] == .string("8"))
        #expect(muted["muted"] == .bool(true))

        let close = CallMediaContract.tokenBody(mediaToken: 11)
        #expect(close["media_token"] == .string("11"))
    }
    @Test func callMediaViewParsesMRowAndRedactsMediaToken() throws {
        let view = try CallMediaView.parse(mediaViewJSON(token: 987654321, ioGen: 4, routeGen: 2, phase: "ready", authorized: true, audioActive: true, muted: true, route: "wired", aec: "bypassed", permission: "granted"))
        #expect(view.callID == "c")
        #expect(view.mediaToken == 987654321)
        #expect(view.ioGeneration == 4)
        #expect(view.routeGeneration == 2)
        #expect(view.mediaState == .connected)
        #expect(!view.description.contains("987654321"))
        #expect(!view.debugDescription.contains("987654321"))

        let reconnecting = try CallMediaView.parse(mediaViewJSON(phase: "ready", authorized: false, gateReason: "lease_unavailable"))
        #expect(reconnecting.mediaState == .reconnecting)

        let closed = try CallMediaView.parse(mediaViewJSON(phase: "closed"))
        #expect(closed.mediaState == .stopped)
    }
    @Test func nativeCallMediaEngineDrivesStrictLifecycleAndTracksIOGeneration() async {
        let ioGen = Mutex<UInt64>(1)
        let routeGen = Mutex<UInt64>(0)
        let fixture = ProxyTransport { request in
            switch request.method {
            case "call.media.open":
                #expect(request.body["call_id"] == .string("c"))
                #expect(request.body["expected_seq"] == .string("5"))
                return mediaViewJSON(seq: 5, token: 55, ioGen: 1, routeGen: 0)
            case "call.media.audio_route":
                #expect(request.body["media_token"] == .string("55"))
                let nextIo = ioGen.withLock { $0 += 1; return $0 }
                let nextRoute = routeGen.withLock { $0 += 1; return $0 }
                #expect(request.body["route_generation"] == .string(String(nextRoute)))
                return mediaViewJSON(seq: 5, token: 55, ioGen: nextIo, routeGen: nextRoute, route: request.body["route"]?.string ?? "receiver", aec: request.body["aec"]?.string ?? "enabled", permission: "granted")
            case "call.media.audio_active":
                let currentIo = ioGen.withLock { $0 }
                #expect(request.body["media_token"] == .string("55"))
                #expect(request.body["io_generation"] == .string(String(currentIo)))
                return mediaViewJSON(seq: 5, token: 55, ioGen: currentIo, routeGen: routeGen.withLock { $0 }, audioActive: request.body["active"]?.bool == true)
            case "call.media.set_muted":
                let currentIo = ioGen.withLock { $0 }
                #expect(request.body["media_token"] == .string("55"))
                #expect(request.body["io_generation"] == .string(String(currentIo)))
                return mediaViewJSON(seq: 5, token: 55, ioGen: currentIo, routeGen: routeGen.withLock { $0 }, audioActive: true, muted: request.body["muted"]?.bool == true)
            case "call.media.close":
                #expect(request.body["media_token"] == .string("55"))
                return .object(["media_token": .string("55"), "phase": .string("closed"), "drained": .bool(true)])
            default:
                Issue.record("Unexpected media method \(request.method)")
                return .null
            }
        }
        let client = RamfluxClient(transport: fixture)
        let updates = NativeUpdateSource(client: client)
        let driver = FakeCallAudioDriver(vpEnabled: true)
        let engine = NativeCallMediaEngine(client: client, updates: updates, microphone: FakeMicrophoneRepository(current: .granted), driver: driver)
        let repo = NativeCallsRepository(client: client, updates: updates, engine: engine)

        #expect(engine.availability() == .available(CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true)))

        let connecting = CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .connecting, sequence: 5, createdAt: 1_800_000_000)
        #expect(failure(await repo.connectMedia(account: "a", call: connecting)) == nil)
        #expect(engine.atomicFence.snapshot.mediaToken == 55)
        #expect(engine.atomicFence.snapshot.ioGeneration == 2)

        await repo.audioSession(active: true)
        #expect(engine.atomicFence.snapshot.active == true)

        #expect(failure(await repo.control(.mute(true), callID: "c")) == nil)
        #expect(failure(await repo.control(.route(.speaker), callID: "c")) == nil)
        #expect(engine.atomicFence.snapshot.ioGeneration == 3)
        #expect(driver.appliedRoutes.withLock { $0 } == [.speaker])

        await repo.stopMedia(callID: "c")
        #expect(engine.atomicFence.snapshot.active == false)
        #expect(engine.atomicFence.snapshot.mediaToken == 0)
        #expect(driver.stoppedCount.withLock { $0 } >= 1)
    }
    @Test func nativeCallMediaEngineArmsAudioOnceGatewayHoldClears() async {
        final class TestQueue: EventQueue {
            let initialSnapshot: JSONValue = .object([:])
            private let pending = Mutex<[[JSONValue]]>([])
            private let closed = Mutex(false)
            private let signal = DispatchSemaphore(value: 0)
            func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
            func poll() throws -> [JSONValue] {
                while true {
                    if closed.withLock({ $0 }) { throw BridgeError.closed }
                    if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
                    _ = signal.wait(timeout: .now() + 0.02)
                }
            }
            func cancel() { closed.withLock { $0 = true }; signal.signal() }
            func finish() throws {}
        }
        let queue = TestQueue()
        let activeCalls = Mutex<Int>(0)
        let fixture = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "call.media.open":
                return mediaViewJSON(seq: 5, token: 77, ioGen: 1, routeGen: 0, authorized: false, gateReason: "gateway_hold", audioActive: false)
            case "call.media.audio_route":
                return mediaViewJSON(seq: 5, token: 77, ioGen: 2, routeGen: 1, authorized: false, gateReason: "gateway_hold", audioActive: false)
            case "call.media.audio_active":
                activeCalls.withLock { $0 += 1 }
                return mediaViewJSON(seq: 5, token: 77, ioGen: 2, routeGen: 1, authorized: true, audioActive: true)
            case "call.media.close":
                return .object(["media_token": .string("77"), "phase": .string("closed"), "drained": .bool(true)])
            default:
                return .null
            }
        }
        let client = RamfluxClient(transport: fixture)
        let updates = NativeUpdateSource(client: client)
        let driver = FakeCallAudioDriver(vpEnabled: true)
        let engine = NativeCallMediaEngine(client: client, updates: updates, microphone: FakeMicrophoneRepository(current: .granted), driver: driver)
        let repo = NativeCallsRepository(client: client, updates: updates, engine: engine)
        let obs = await repo.observe(account: "a")
        defer { Task { await obs.stop() } }

        let activeRow = CallRecord(id: "c", conversationID: "thread", peerID: "peer", direction: .outgoing, phase: .active, sequence: 5, createdAt: 1_800_000_000)
        #expect(failure(await repo.connectMedia(account: "a", call: activeRow)) == nil)
        await repo.audioSession(active: true)
        #expect(activeCalls.withLock { $0 } == 0)

        queue.push([.object([
            "method": .string("call.media.changed"),
            "body": mediaViewJSON(seq: 5, token: 77, ioGen: 2, routeGen: 1, authorized: true, gateReason: nil, audioActive: false),
        ])])
        for _ in 0..<100 where activeCalls.withLock({ $0 }) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(activeCalls.withLock { $0 } == 1)
        await repo.stopMedia(callID: "c")
    }
    @Test func mediaPCMHandleRoutesCaptureAndRenderFrames() {
        let captured = Mutex<[Int16]>([])
        let handle = MediaPCMHandle(
            capture: { token, gen, ptr, count in
                #expect(token == 99)
                #expect(gen == 3)
                #expect(count == MediaPCMHandle.frameSamples)
                captured.withLock { $0 = Array(UnsafeBufferPointer(start: ptr, count: count)) }
                return 0
            },
            render: { token, gen, ptr, count in
                #expect(token == 99)
                #expect(gen == 3)
                for i in 0..<count { ptr[i] = Int16(i % 100) }
                return 0
            }
        )
        let input = [Int16](repeating: 1234, count: MediaPCMHandle.frameSamples)
        let captureCode = input.withUnsafeBufferPointer { buf in
            handle.capture(mediaToken: 99, ioGeneration: 3, pcm: buf.baseAddress!, samples: buf.count)
        }
        #expect(captureCode == 0)
        #expect(captured.withLock { $0.first == 1234 && $0.count == 960 })

        var output = [Int16](repeating: 0, count: MediaPCMHandle.frameSamples)
        let renderCode = output.withUnsafeMutableBufferPointer { buf in
            handle.render(mediaToken: 99, ioGeneration: 3, pcm: buf.baseAddress!, samples: buf.count)
        }
        #expect(renderCode == 0)
        #expect(output[0] == 0 && output[42] == 42)
    }
    @Test func endedSummaryRowsAndNestedVideoObjectParseCleanly() throws {
        let endedSummary: JSONValue = .object([
            "call_id": .string("c-ended"),
            "conversation_id": .string("dm:1"),
            "state": .string("ended"),
            "direction": .string("incoming"),
            "end_reason": .string("missed"),
            "created_at": .number(1_800_000_000),
            "ended_at": .number(1_800_000_030),
            "caller_principal_id": .string("peer-caller"),
            "callee_principal_id": .string("self-callee"),
        ])
        let summary = try NativeCallsRepository.record(endedSummary)
        #expect(summary.id == "c-ended")
        #expect(summary.phase == .ended)
        #expect(summary.peerID == "peer-caller")
        #expect(summary.sequence == 0)
        #expect(summary.mediaGeneration == 0)

        let incomingVideo: JSONValue = .object([
            "call_id": .string("c-vid"),
            "conversation_id": .string("dm:1"),
            "peer_id": .string("peer-caller"),
            "state": .string("incoming_ringing"),
            "direction": .string("incoming"),
            "seq": .number(2),
            "media_generation": .number(1),
            "created_at": .number(1_800_000_100),
            "video": .object([
                "offered": .bool(true),
                "negotiated": .bool(false),
                "local_enabled": .bool(false),
                "peer_enabled": .bool(true),
            ]),
        ])
        let vid = try NativeCallsRepository.record(incomingVideo)
        #expect(vid.videoNegotiated == true)
        #expect(vid.peerVideoEnabled == true)
        #expect(vid.localVideoEnabled == false)
    }
}
