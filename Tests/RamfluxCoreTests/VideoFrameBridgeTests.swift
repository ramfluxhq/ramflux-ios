// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import CRamflux
@testable import RamfluxCore

@Suite(.timeLimit(.minutes(1)))
struct VideoFrameBridgeTests {
    @Test func videoFrameMetadataValidatesStructSizeVersionReservedRotationAndFlags() {
        let valid = VideoFrameMetadata(
            frameID: 42,
            ptsUs: 1_234_567,
            trackRevision: 2,
            configRevision: 3,
            rotation: 3,
            flags: [.idr, .config]
        )
        #expect(valid.isValid)

        let cFrame = valid.toC()
        #expect(MemoryLayout<RamfluxV2VideoFrame>.size == 40)
        #expect(MemoryLayout<RamfluxV2VideoStatus>.size == 16)
        #expect(cFrame.struct_size == 40)
        #expect(cFrame.version == 1)
        #expect(cFrame.reserved == 0)
        #expect(cFrame.rotation == 3)
        #expect(cFrame.flags == 3)
        #expect(VideoFrameMetadata(fromC: cFrame) == valid)

        var badSize = cFrame; badSize.struct_size = 0
        #expect(VideoFrameMetadata(fromC: badSize) == nil)

        var badVersion = cFrame; badVersion.version = 2
        #expect(VideoFrameMetadata(fromC: badVersion) == nil)

        var badReserved = cFrame; badReserved.reserved = 1
        #expect(VideoFrameMetadata(fromC: badReserved) == nil)

        var badRotation = cFrame; badRotation.rotation = 4
        #expect(VideoFrameMetadata(fromC: badRotation) == nil)

        var badFlags = cFrame; badFlags.flags = 4
        #expect(VideoFrameMetadata(fromC: badFlags) == nil)
    }

    @Test func videoBridgeEnforcesAccessUnitBoundsAndCapacity() {
        let bridge = VideoBridgeHandle(
            submit: { _, _, frame, au in
                #expect(frame.isValid)
                #expect(au.count <= VideoBridgeHandle.maxAccessUnitBytes)
                return .admitted
            },
            take: { _, _, capacity in
                #expect(capacity <= VideoBridgeHandle.maxAccessUnitBytes)
                return .empty
            },
            status: { _, _ in
                .status(VideoStreamStatus(videoTargetBps: 500_000, keyframeRequestRevision: 2, keyframeAckRevision: 1))
            }
        )

        let validMeta = VideoFrameMetadata(frameID: 1, ptsUs: 1000, rotation: 1, flags: [.idr, .config])
        let maxAU = Data(repeating: 0x65, count: VideoBridgeHandle.maxAccessUnitBytes)
        let oversizedAU = Data(repeating: 0x65, count: VideoBridgeHandle.maxAccessUnitBytes + 1)

        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: maxAU) == .admitted)
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: oversizedAU) == .abiError(1))
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: Data()) == .abiError(1))
        #expect(bridge.submit(account: "", callID: "call-1", frame: validMeta, accessUnit: maxAU) == .abiError(1))
        #expect(bridge.submit(account: "acc", callID: "", frame: validMeta, accessUnit: maxAU) == .abiError(1))

        let badRotation = VideoFrameMetadata(frameID: 2, ptsUs: 2000, rotation: 4, flags: [.idr])
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: badRotation, accessUnit: maxAU) == .abiError(1))

        #expect(bridge.take(account: "acc", callID: "call-1", capacity: 0) == .refused(.abiError(1)))
        #expect(bridge.take(account: "acc", callID: "call-1", capacity: VideoBridgeHandle.maxAccessUnitBytes + 1) == .refused(.abiError(1)))
        #expect(bridge.take(account: "acc", callID: "call-1") == .empty)

        #expect(bridge.status(account: "", callID: "call-1") == .refused(.abiError(1)))
        #expect(bridge.status(account: "acc", callID: "call-1") == .status(VideoStreamStatus(videoTargetBps: 500_000, keyframeRequestRevision: 2, keyframeAckRevision: 1)))
    }

    @Test func videoAdmissionResultMapsAllFinalizedCAbiCodes() {
        let cases: [(Int32, VideoAdmissionResult)] = [
            (Int32(RAMFLUX_V2_VIDEO_RESULT_ADMITTED.rawValue), .admitted),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_DROPPED.rawValue), .dropped),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_KEYFRAME_NEEDED.rawValue), .keyframeNeeded),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_TOO_FAST.rawValue), .tooFast),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_INVALID_FRAME.rawValue), .invalidFrame),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_NOT_ENABLED.rawValue), .notEnabled),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_HANDLE_CLOSED.rawValue), .handleClosed),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_BUSY.rawValue), .busy),
            (Int32(RAMFLUX_V2_VIDEO_RESULT_BANDWIDTH_LIMITED.rawValue), .bandwidthLimited),
        ]
        let expectedRawCodes: [Int32] = [0, 32, 33, 34, 35, 36, 37, 38, 39]
        #expect(cases.map(\.0) == expectedRawCodes)

        for (raw, expected) in cases {
            let decoded = VideoAdmissionResult(rawCode: raw)
            #expect(decoded == expected)
            #expect(decoded.rawCode == raw)
        }

        #expect(VideoAdmissionResult(rawCode: 1) == .abiError(1))
        #expect(VideoAdmissionResult(rawCode: 12) == .abiError(12))
        #expect(VideoAdmissionResult.abiError(12).rawCode == 12)
    }
}
