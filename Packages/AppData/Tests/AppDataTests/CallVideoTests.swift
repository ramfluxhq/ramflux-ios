// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

final class FakeCallVideoDriver: CallVideoDriver {
    struct State {
        var captureStarted = 0
        var captureStopped = 0
        var remoteStopped = 0
        var remoteFlushed = 0
        var switches: [(CallCameraPosition, UInt32)] = []
        var bitrates: [UInt32] = []
        var keyframeRequests = 0
        var renderedFrames: [(VideoFrameMetadata, Data)] = []
        var onFrame: EncodedVideoFrameHandler?
    }
    let state = Mutex(State())

    func startCapture(
        position: CallCameraPosition,
        trackRevision: UInt32,
        configRevision: UInt32,
        targetBitrateBps: UInt32,
        onFrame: @escaping EncodedVideoFrameHandler
    ) -> Bool {
        state.withLock {
            $0.captureStarted += 1
            $0.onFrame = onFrame
        }
        return true
    }

    func stopCapture() {
        state.withLock {
            $0.captureStopped += 1
            $0.onFrame = nil
        }
    }

    func switchCamera(to position: CallCameraPosition, configRevision: UInt32) -> Bool {
        state.withLock { $0.switches.append((position, configRevision)) }
        return true
    }

    func setTargetBitrate(bps: UInt32) {
        state.withLock { $0.bitrates.append(bps) }
    }

    func requestKeyframe() {
        state.withLock { $0.keyframeRequests += 1 }
    }

    func renderRemoteFrame(metadata: VideoFrameMetadata, accessUnit: Data) {
        state.withLock { $0.renderedFrames.append((metadata, accessUnit)) }
    }

    func stopRemoteRenderer() {
        state.withLock { $0.remoteStopped += 1 }
    }

    func flushRemoteRenderer() {
        state.withLock { $0.remoteFlushed += 1 }
    }

    @MainActor func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot) {}
}

@Suite(.timeLimit(.minutes(1)))
struct CallVideoTests {
    @Test func avccFormatterAssemblesParameterSetsAndEnforces48KBCap() {
        let sps = Data([0x67, 0x42, 0x00, 0x1E])
        let pps = Data([0x68, 0xCE, 0x3C, 0x80])
        var slice = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])

        let assembled = AVCCFormatter.assembleAccessUnit(parameterSets: [sps, pps], avccPayload: slice)
        #expect(assembled != nil)
        let parsed = assembled.flatMap { AVCCFormatter.splitAccessUnit($0) }
        #expect(parsed?.sps == [sps])
        #expect(parsed?.pps == [pps])
        #expect(parsed?.slicesAVCC == slice)

        // Enforce 48,000 B cap strictly.
        let exactLimit = Data(repeating: 0x41, count: AVCCFormatter.maxAccessUnitBytes)
        #expect(AVCCFormatter.assembleAccessUnit(avccPayload: exactLimit)?.count == AVCCFormatter.maxAccessUnitBytes)

        let overLimit = Data(repeating: 0x41, count: AVCCFormatter.maxAccessUnitBytes + 1)
        #expect(AVCCFormatter.assembleAccessUnit(avccPayload: overLimit) == nil)
        #expect(AVCCFormatter.assembleAccessUnit(parameterSets: [sps], avccPayload: exactLimit) == nil)

        slice = Data()
        #expect(AVCCFormatter.assembleAccessUnit(avccPayload: slice) == nil)

        // PTS lower bound >= 25 ms, NO upper bound (e.g. 5 s gap is accepted without restart).
        #expect(AVCCFormatter.acceptsFrame(ptsUs: 100_000, lastSubmittedPtsUs: nil))
        #expect(!AVCCFormatter.acceptsFrame(ptsUs: 124_999, lastSubmittedPtsUs: 100_000))
        #expect(AVCCFormatter.acceptsFrame(ptsUs: 125_000, lastSubmittedPtsUs: 100_000))
        #expect(AVCCFormatter.acceptsFrame(ptsUs: 5_100_000, lastSubmittedPtsUs: 100_000))
    }

    @Test func callRecordParsesOptionalVideoFieldsAndDefaultsFalse() throws {
        let base: [String: JSONValue] = [
            "call_id": .string("c-1"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("incoming"),
            "state": .string("active"),
            "seq": .unsigned(3),
            "media_generation": .unsigned(1),
            "created_at": .number(1_800_000_000),
            "answered_at": .number(1_800_000_005),
            "ended_at": .null,
        ]
        let voiceOnly = try NativeCallsRepository.record(.object(base))
        #expect(!voiceOnly.videoNegotiated)
        #expect(!voiceOnly.localVideoEnabled)
        #expect(!voiceOnly.peerVideoEnabled)

        var withVideo = base
        withVideo["video_negotiated"] = .bool(true)
        withVideo["local_video_enabled"] = .bool(false)
        withVideo["peer_video_enabled"] = .bool(true)
        let videoRow = try NativeCallsRepository.record(.object(withVideo))
        #expect(videoRow.videoNegotiated)
        #expect(!videoRow.localVideoEnabled)
        #expect(videoRow.peerVideoEnabled)
    }

    @Test func inviteAnswerAndSetVideoUseContractSdkAPIAndSecretTransport() async {
        struct StrictCancellation: CancellationHandle { func cancel() {} }
        final class StrictContractTransport: CoreTransport {
            struct Recorded {
                let method: String
                let sdkAPI: String
                let path: String
                let body: JSONValue
            }
            let recorded = Mutex<[Recorded]>([])
            private let handler: @Sendable (CoreRequest) throws -> JSONValue
            init(_ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) { self.handler = handler }
            func newCancellation() throws -> any CancellationHandle { StrictCancellation() }
            private func validate(_ request: CoreRequest, path: String) throws -> SDKOperation {
                guard let op = SDKOperation(rawValue: request.method) else { throw BridgeError.invalidInput }
                #expect(request.sdkAPI == op.capability, "sdkAPI mismatch for \(request.method): got \(request.sdkAPI), expected \(op.capability)")
                recorded.withLock { $0.append(Recorded(method: request.method, sdkAPI: request.sdkAPI, path: path, body: request.body)) }
                return op
            }
            func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
                let op = try validate(request, path: "plain")
                guard !op.requiresSecureInput, !op.requiresSecureOutput else { throw BridgeError.invalidInput }
                return .object(["ok": .bool(true), "body": try handler(request)])
            }
            func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue {
                let op = try validate(request.request, path: "secret_in")
                guard !op.requiresSecureOutput else { throw BridgeError.invalidInput }
                return .object(["ok": .bool(true), "body": try handler(request.request)])
            }
            func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
                let op = try validate(request, path: "secret_out")
                guard !op.requiresSecureInput else { throw BridgeError.invalidInput }
                let frame: JSONValue = .object(["ok": .bool(true), "body": try handler(request)])
                let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": frame]))
                return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
            }
            func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
                let op = try validate(request.request, path: "secret_io")
                guard op.requiresSecureInput, op.requiresSecureOutput else { throw BridgeError.invalidInput }
                let frame: JSONValue = .object(["ok": .bool(true), "body": try handler(request.request)])
                let bytes = try JSONEncoder().encode(JSONValue.object(["code": .number(0), "response": frame]))
                return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
            }
            func start() throws {}
            func close() throws {}
            func resume() throws {}
            func resetEvents() throws {}
            func suspend() throws -> JSONValue { .object(["data_root_lock_released": .bool(true)]) }
            func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
        }

        // Every call.*, call.media.*, call.settings.*, call.transport.* operation in SDKOperation routes under capability "call".
        let callOperations = SDKOperation.allCases.filter { $0.rawValue.hasPrefix("call.") }
        #expect(callOperations.contains(.callMediaSetVideo))
        #expect(callOperations.allSatisfy { $0.capability == "call" })

        let rowJSON: JSONValue = .object([
            "call_id": .string("c-vid"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("incoming"),
            "state": .string("incoming_ringing"),
            "seq": .unsigned(2),
            "media_generation": .unsigned(1),
            "created_at": .number(1_800_000_000),
            "video_negotiated": .bool(true),
        ])
        let answeredJSON: JSONValue = .object([
            "call_id": .string("c-vid"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("incoming"),
            "state": .string("active"),
            "seq": .unsigned(3),
            "media_generation": .unsigned(1),
            "created_at": .number(1_800_000_000),
            "answered_at": .number(1_800_000_002),
            "video_negotiated": .bool(true),
            "local_video_enabled": .bool(true),
        ])
        let endedJSON: JSONValue = .object([
            "call_id": .string("c-vid"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("incoming"),
            "state": .string("ended"),
            "seq": .unsigned(4),
            "media_generation": .unsigned(1),
            "created_at": .number(1_800_000_000),
            "answered_at": .number(1_800_000_002),
            "ended_at": .number(1_800_000_010),
        ])
        let invitedJSON: JSONValue = .object([
            "call_id": .string("c-out"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("outgoing"),
            "state": .string("outgoing_ringing"),
            "seq": .unsigned(1),
            "media_generation": .unsigned(0),
            "created_at": .number(1_800_000_000),
            "video_negotiated": .bool(true),
        ])

        let currentListRow = Mutex<JSONValue>(rowJSON)
        let transport = StrictContractTransport { request in
            switch request.method {
            case "call.invite":
                #expect(request.body == .object(["conversation_id": .string("conv-1"), "video": .bool(true)]))
                return invitedJSON
            case "call.list":
                return .object(["calls": .array([currentListRow.withLock { $0 }])])
            case "call.answer":
                #expect(request.body == .object(["call_id": .string("c-vid"), "video": .bool(true)]))
                return answeredJSON
            case "call.hangup":
                #expect(request.body == .object(["call_id": .string("c-vid")]))
                return endedJSON
            case "call.reject":
                #expect(request.body == .object(["call_id": .string("c-vid")]))
                return endedJSON
            case "call.media.set_video":
                return answeredJSON
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeCallsRepository(client: client, updates: NativeUpdateSource(client: client), engine: FakeCallMediaEngine())

        guard case .success(let invited) = await repo.start(account: "acc", conversation: "conv-1", video: true) else {
            Issue.record("Video invite failed"); return
        }
        #expect(invited.videoNegotiated)

        let outgoingOfferedJSON: JSONValue = .object([
            "call_id": .string("c-ring"),
            "conversation_id": .string("conv-1"),
            "peer_id": .string("peer-1"),
            "direction": .string("outgoing"),
            "state": .string("outgoing_ringing"),
            "seq": .unsigned(1),
            "media_generation": .unsigned(0),
            "created_at": .number(1_800_000_000),
            "video": .object([
                "offered": .bool(true),
                "negotiated": .bool(false),
                "local_enabled": .bool(false),
                "peer_enabled": .bool(false),
            ]),
        ])
        guard let ringing = try? NativeCallsRepository.record(outgoingOfferedJSON) else {
            Issue.record("Failed to parse outgoing offered video call"); return
        }
        #expect(ringing.videoOffered == true)
        #expect(ringing.videoNegotiated == false)

        guard case .success(let page) = await repo.history(account: "acc", cursor: nil), let incoming = page.rows.first else {
            Issue.record("History failed"); return
        }
        guard case .success(let answered) = await repo.signal(account: "acc", attempt: CallSignalAttempt(expected: incoming, signal: .answer, operationID: "op-ans", video: true)) else {
            Issue.record("Video answer failed"); return
        }
        #expect(answered.phase == .active && answered.localVideoEnabled)

        guard case .success = await repo.setVideo(account: "acc", callID: "c-vid", enabled: true) else {
            Issue.record("setVideo(enabled: true) failed"); return
        }
        guard case .success = await repo.setVideo(account: "acc", callID: "c-vid", enabled: false) else {
            Issue.record("setVideo(enabled: false) failed"); return
        }

        currentListRow.withLock { $0 = answeredJSON }
        guard case .success(let hungUp) = await repo.signal(account: "acc", attempt: CallSignalAttempt(expected: answered, signal: .hangup, operationID: "op-end")) else {
            Issue.record("Hangup failed"); return
        }
        #expect(hungUp.phase == .ended)

        currentListRow.withLock { $0 = rowJSON }
        guard case .success(let declined) = await repo.signal(account: "acc", attempt: CallSignalAttempt(expected: incoming, signal: .decline, operationID: "op-dec")) else {
            Issue.record("Decline failed"); return
        }
        #expect(declined.phase == .ended)

        let setVideoCalls = transport.recorded.withLock { $0.filter { $0.method == "call.media.set_video" } }
        #expect(setVideoCalls.count == 2)
        #expect(setVideoCalls[0].sdkAPI == "call")
        #expect(setVideoCalls[0].path == "secret_io")
        #expect(setVideoCalls[0].body == .object(["call_id": .string("c-vid"), "enabled": .bool(true)]))
        #expect(setVideoCalls[1].sdkAPI == "call")
        #expect(setVideoCalls[1].path == "secret_io")
        #expect(setVideoCalls[1].body == .object(["call_id": .string("c-vid"), "enabled": .bool(false)]))
        #expect(transport.recorded.withLock { $0.allSatisfy { $0.sdkAPI == "call" } })

        // Verify setVideo surfaces transport/core failures instead of swallowing BridgeError.invalidInput.
        let invalidInputTransport = StrictContractTransport { _ in throw BridgeError.invalidInput }
        let invalidInputClient = RamfluxClient(transport: invalidInputTransport)
        let invalidInputRepo = NativeCallsRepository(client: invalidInputClient, updates: NativeUpdateSource(client: invalidInputClient), engine: FakeCallMediaEngine())
        if case .success = await invalidInputRepo.setVideo(account: "acc", callID: "c-vid", enabled: true) {
            Issue.record("setVideo must not swallow BridgeError.invalidInput")
        }

        let coreErrorTransport = StrictContractTransport { _ in
            throw CoreFailure(code: CoreErrorCode.invalidArgument.rawValue, effect: .none, reasonCode: "call_not_live")
        }
        let coreErrorClient = RamfluxClient(transport: coreErrorTransport)
        let coreErrorRepo = NativeCallsRepository(client: coreErrorClient, updates: NativeUpdateSource(client: coreErrorClient), engine: FakeCallMediaEngine())
        if case .success = await coreErrorRepo.setVideo(account: "acc", callID: "c-vid", enabled: true) {
            Issue.record("setVideo must propagate CoreFailure instead of returning success")
        }
    }

    @Test func videoEngineAdaptsBitrateHandlesKeyframeRequestsAndNeverAutoOpensLocalCamera() async {
        let driver = FakeCallVideoDriver()
        let statusRevision = Mutex<UInt32>(0)
        let targetBps = Mutex<UInt32>(600_000)
        let queuedRemote = Mutex<[(VideoFrameMetadata, Data)]>([])
        let submitted = Mutex<[(VideoFrameMetadata, Data)]>([])
        let remoteChanges = Mutex<[(String, Bool)]>([])

        let bridge = VideoBridgeHandle(
            submit: { _, _, frame, au in
                submitted.withLock { $0.append((frame, au)) }
                return .admitted
            },
            take: { _, _, _ in
                queuedRemote.withLock { queue in
                    guard !queue.isEmpty else { return .empty }
                    let first = queue.removeFirst()
                    return .frame(first.0, first.1)
                }
            },
            status: { _, _ in
                let rev = statusRevision.withLock { $0 }
                let bps = targetBps.withLock { $0 }
                return .status(VideoStreamStatus(videoTargetBps: bps, keyframeRequestRevision: rev, keyframeAckRevision: 0))
            }
        )

        let engine = CallVideoEngine(
            driver: driver,
            bridgeProvider: { bridge },
            onRemoteVideoChange: { callID, active in
                remoteChanges.withLock { $0.append((callID, active)) }
            }
        )

        await engine.bind(account: "acc", callID: "call-1")
        // Iron rule: binding + receiving remote frames NEVER activates local camera.
        let remoteMeta = VideoFrameMetadata(frameID: 1, ptsUs: 1000, rotation: 1, flags: [.idr, .config])
        let remoteAU = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])
        queuedRemote.withLock { $0.append((remoteMeta, remoteAU)) }

        #expect(await engine.pollReceiveOnce())
        #expect(await !engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.captureStarted } == 0)
        #expect(driver.state.withLock { $0.renderedFrames.count } == 1)
        #expect(remoteChanges.withLock { $0.last?.0 == "call-1" && $0.last?.1 == true })

        // Explicit local user action enables camera.
        #expect(await engine.setLocalCamera(enabled: true))
        #expect(await engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.captureStarted } == 1)

        // Status poll adapts bitrate and forces keyframe when keyframe_request_revision advances.
        targetBps.withLock { $0 = 350_000 }
        statusRevision.withLock { $0 = 1 }
        await engine.pollStatusOnce()
        #expect(driver.state.withLock { $0.bitrates } == [350_000])
        #expect(driver.state.withLock { $0.keyframeRequests } == 1)

        // Polling again with same revision does not re-trigger keyframe.
        await engine.pollStatusOnce()
        #expect(driver.state.withLock { $0.keyframeRequests } == 1)

        // Camera switch bumps configRevision and forces keyframe.
        let beforeConfig = await engine.currentConfigRevision
        #expect(await engine.switchCamera())
        #expect(await engine.currentConfigRevision == beforeConfig + 1)
        #expect(await engine.currentCameraPosition == .back)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)

        // Clear remote video when peer turns camera off: flushes display layer and notifies false (P1-3).
        await engine.clearRemoteVideo()
        #expect(driver.state.withLock { $0.remoteFlushed } == 1)
        #expect(remoteChanges.withLock { $0.last?.0 == "call-1" && $0.last?.1 == false })

        // Teardown immediately stops capture & remote renderer.
        await engine.stop()
        #expect(await !engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.captureStopped } >= 1)
        #expect(driver.state.withLock { $0.remoteStopped } >= 1)
    }

    @Test func videoEngineHandlesAllFinalizedVideoResultCodesCleanly() async {
        let driver = FakeCallVideoDriver()
        let nextSubmitResult = Mutex<VideoAdmissionResult>(.admitted)
        let submitCalls = Mutex<Int>(0)

        let bridge = VideoBridgeHandle(
            submit: { _, _, _, _ in
                submitCalls.withLock { $0 += 1 }
                return nextSubmitResult.withLock { $0 }
            },
            take: { _, _, _ in .empty },
            status: { _, _ in .status(VideoStreamStatus(videoTargetBps: 600_000, keyframeRequestRevision: 0, keyframeAckRevision: 0)) }
        )

        let engine = CallVideoEngine(driver: driver, bridgeProvider: { bridge })
        await engine.bind(account: "acc", callID: "call-codes")
        #expect(await engine.setLocalCamera(enabled: true))
        guard let emitFrame = driver.state.withLock({ $0.onFrame }) else {
            Issue.record("Capture callback was not registered"); return
        }

        let sampleAU = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])
        let baselineStops = driver.state.withLock { $0.captureStopped }
        var pts: UInt64 = 100_000
        func sendFrame(id: UInt64, result: VideoAdmissionResult) {
            nextSubmitResult.withLock { $0 = result }
            pts += 40_000
            emitFrame(VideoFrameMetadata(frameID: id, ptsUs: pts, flags: [.idr, .config]), sampleAU)
        }

        // 0: admitted
        sendFrame(id: 1, result: .admitted)
        #expect(driver.state.withLock { $0.keyframeRequests } == 0)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isLocalCameraEnabled)

        // 32: dropped -> request next IDR cleanly, do NOT tear down
        sendFrame(id: 2, result: .dropped)
        #expect(driver.state.withLock { $0.keyframeRequests } == 1)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 33: keyframeNeeded -> force next IDR cleanly
        sendFrame(id: 3, result: .keyframeNeeded)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 34: tooFast -> skip cleanly, no IDR, no teardown
        sendFrame(id: 4, result: .tooFast)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 35: invalidFrame -> log redacted metadata, skip cleanly, no IDR, no teardown
        sendFrame(id: 5, result: .invalidFrame)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 36: notEnabled -> no-op / pause submit, no IDR, no teardown
        sendFrame(id: 6, result: .notEnabled)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 38: busy -> skip cleanly, retry next frame
        sendFrame(id: 7, result: .busy)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        sendFrame(id: 8, result: .admitted)
        #expect(driver.state.withLock { $0.keyframeRequests } == 2)

        // 39: bandwidthLimited -> step down bitrate + force next IDR cleanly
        sendFrame(id: 9, result: .bandwidthLimited)
        #expect(driver.state.withLock { $0.bitrates } == [450_000])
        #expect(driver.state.withLock { $0.keyframeRequests } == 3)
        #expect(await engine.currentTargetBitrateBps == 450_000)
        #expect(driver.state.withLock { $0.captureStopped } == baselineStops)
        #expect(await engine.isBound)

        // 37: handleClosed -> stop video pump cleanly without crashing
        let callsBeforeClose = submitCalls.withLock { $0 }
        sendFrame(id: 10, result: .handleClosed)
        #expect(driver.state.withLock { $0.captureStopped } > baselineStops)
        // Subsequent frames on the retired callback are ignored immediately.
        sendFrame(id: 11, result: .admitted)
        #expect(submitCalls.withLock { $0 } == callsBeforeClose + 1)

        // Wait briefly for the detached actor stop() to finish cleanly.
        for _ in 0..<20 where await engine.isBound {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await !engine.isBound)
        #expect(await !engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.remoteStopped } >= 1)
    }

    @Test func videoEngineStopsPumpCleanlyOnHandleClosedFromTakeAndStatus() async {
        // Case 1: handleClosed from take()
        let driver1 = FakeCallVideoDriver()
        let bridge1 = VideoBridgeHandle(
            submit: { _, _, _, _ in .admitted },
            take: { _, _, _ in .refused(.handleClosed) },
            status: { _, _ in .status(VideoStreamStatus(videoTargetBps: 600_000, keyframeRequestRevision: 0, keyframeAckRevision: 0)) }
        )
        let engine1 = CallVideoEngine(driver: driver1, bridgeProvider: { bridge1 })
        await engine1.bind(account: "acc", callID: "call-take-closed")
        #expect(await !engine1.pollReceiveOnce())
        #expect(await !engine1.isBound)
        #expect(driver1.state.withLock { $0.remoteStopped } >= 1)

        // Case 2: handleClosed from status()
        let driver2 = FakeCallVideoDriver()
        let bridge2 = VideoBridgeHandle(
            submit: { _, _, _, _ in .admitted },
            take: { _, _, _ in .empty },
            status: { _, _ in .refused(.handleClosed) }
        )
        let engine2 = CallVideoEngine(driver: driver2, bridgeProvider: { bridge2 })
        await engine2.bind(account: "acc", callID: "call-status-closed")
        await engine2.pollStatusOnce()
        #expect(await !engine2.isBound)
        #expect(driver2.state.withLock { $0.remoteStopped } >= 1)
    }

    @Test func voiceInitiatedCallPollsRemoteVideoAfterMidCallUpgradeWithoutOpeningLocalCamera() async {
        let driver = FakeCallVideoDriver()
        let videoEnabled = Mutex<Bool>(false)
        let queuedRemote = Mutex<[(VideoFrameMetadata, Data)]>([])
        let remoteChanges = Mutex<[(String, Bool)]>([])

        let bridge = VideoBridgeHandle(
            submit: { _, _, _, _ in .admitted },
            take: { _, _, _ in
                guard videoEnabled.withLock({ $0 }) else {
                    return .refused(.notEnabled)
                }
                return queuedRemote.withLock { queue in
                    guard !queue.isEmpty else { return .empty }
                    let first = queue.removeFirst()
                    return .frame(first.0, first.1)
                }
            },
            status: { _, _ in
                guard videoEnabled.withLock({ $0 }) else {
                    return .refused(.notEnabled)
                }
                return .status(VideoStreamStatus(videoTargetBps: 600_000, keyframeRequestRevision: 0, keyframeAckRevision: 0))
            }
        )

        let engine = CallVideoEngine(
            driver: driver,
            bridgeProvider: { bridge },
            onRemoteVideoChange: { callID, active in
                remoteChanges.withLock { $0.append((callID, active)) }
            }
        )

        // Voice-initiated call binds immediately; `.notEnabled` refusals keep polling alive without tearing down.
        await engine.bind(account: "acc", callID: "call-voice-upgrade")
        #expect(await !engine.pollReceiveOnce())
        await engine.pollStatusOnce()
        #expect(await engine.isBound)
        #expect(await !engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.captureStarted } == 0)

        // Peer upgrades to video mid-call (`videoOffered == false`, `videoNegotiated == true`, `peerVideoEnabled == true`).
        let remoteMeta = VideoFrameMetadata(frameID: 1, ptsUs: 33_333, rotation: 0, flags: [.idr, .config])
        let remoteAU = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])
        videoEnabled.withLock { $0 = true }
        queuedRemote.withLock { $0.append((remoteMeta, remoteAU)) }

        #expect(await engine.pollReceiveOnce())
        #expect(driver.state.withLock { $0.renderedFrames.count } == 1)
        #expect(remoteChanges.withLock { $0.last?.0 == "call-voice-upgrade" && $0.last?.1 == true })
        #expect(await !engine.isLocalCameraEnabled)
        #expect(driver.state.withLock { $0.captureStarted } == 0)

        await engine.stop()
    }

    @Test func nativeCallMediaEnginePeerVideoEnabledRebindsVideoPollingWithoutLocalCamera() async {
        let mediaJSON: @Sendable (UInt64) -> JSONValue = { ioGen in
            .object([
                "call_id": .string("c-voice-rebind"),
                "call_seq": .string("2"),
                "media_token": .string("77"),
                "io_generation": .string(String(ioGen)),
                "status_revision": .string(String(ioGen)),
                "phase": .string("ready"),
                "authorized": .bool(true),
                "gate_reason": .null,
                "audio_active": .bool(false),
                "muted": .bool(false),
                "route_generation": .string("1"),
                "route": .string("receiver"),
                "aec": .string("enabled"),
                "microphone_permission": .string("granted"),
            ])
        }
        let transport = ProxyTransport { request in
            switch request.method {
            case "call.media.open": return mediaJSON(1)
            case "call.media.audio_route": return mediaJSON(2)
            case "call.media.close": return .object(["media_token": .string("77"), "phase": .string("closed"), "drained": .bool(true)])
            default: return .null
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let videoDriver = FakeCallVideoDriver()
        let engine = NativeCallMediaEngine(
            client: client,
            updates: updates,
            microphone: FakeMicrophoneRepository(current: .granted),
            driver: UnavailableCallAudioDriver(),
            videoDriver: videoDriver
        )
        let voiceCall = CallRecord(
            id: "c-voice-rebind",
            conversationID: "dm-1",
            peerID: "peer-1",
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
        guard case .success = await engine.open(account: "acc", call: voiceCall) else {
            Issue.record("open failed"); return
        }
        #expect(await engine.video.isBound)
        // Even if the video pump was transiently stopped (e.g. handle rotation), peerVideoChanged(true) re-binds without enabling local camera.
        await engine.video.stop()
        #expect(await !engine.video.isBound)
        await engine.peerVideoChanged(callID: "c-voice-rebind", enabled: true)
        #expect(await engine.video.isBound)
        #expect(await !engine.video.isLocalCameraEnabled)
        #expect(videoDriver.state.withLock { $0.captureStarted } == 0)

        await engine.stop(callID: "c-voice-rebind")
    }
}
