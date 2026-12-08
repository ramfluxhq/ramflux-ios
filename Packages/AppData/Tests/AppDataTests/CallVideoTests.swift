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

    @Test func inviteAnswerAndForwardCompatibleSetVideoWireExpectedBodies() async {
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

        let transport = ProxyTransport { request in
            switch request.method {
            case "call.invite":
                #expect(request.body == .object(["conversation_id": .string("conv-1"), "video": .bool(true)]))
                return invitedJSON
            case "call.list":
                return .object(["calls": .array([rowJSON])])
            case "call.answer":
                #expect(request.body == .object(["call_id": .string("c-vid"), "video": .bool(true)]))
                return answeredJSON
            case "call.media.set_video":
                #expect(request.body == .object(["call_id": .string("c-vid"), "enabled": .bool(true)]))
                throw CoreFailure(code: CoreErrorCode.unsupportedVersion.rawValue, effect: .none, reasonCode: "method_not_found")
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

        // Tolerates unsupported / method_not_found cleanly until Core VIDEO-1TO1-02 pin bump.
        if case .failure(let failure) = await repo.setVideo(account: "acc", callID: "c-vid", enabled: true) {
            Issue.record("setVideo should tolerate method_not_found, got \(failure)")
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
}
