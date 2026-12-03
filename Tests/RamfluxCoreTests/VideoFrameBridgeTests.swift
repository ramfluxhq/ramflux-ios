// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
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
                return 0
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

        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: maxAU) == 0)
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: oversizedAU) == 1)
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: validMeta, accessUnit: Data()) == 1)
        #expect(bridge.submit(account: "", callID: "call-1", frame: validMeta, accessUnit: maxAU) == 1)
        #expect(bridge.submit(account: "acc", callID: "", frame: validMeta, accessUnit: maxAU) == 1)

        let badRotation = VideoFrameMetadata(frameID: 2, ptsUs: 2000, rotation: 4, flags: [.idr])
        #expect(bridge.submit(account: "acc", callID: "call-1", frame: badRotation, accessUnit: maxAU) == 1)

        #expect(bridge.take(account: "acc", callID: "call-1", capacity: 0) == .error(1))
        #expect(bridge.take(account: "acc", callID: "call-1", capacity: VideoBridgeHandle.maxAccessUnitBytes + 1) == .error(1))
        #expect(bridge.take(account: "acc", callID: "call-1") == .empty)

        #expect(bridge.status(account: "", callID: "call-1") == .error(1))
        #expect(bridge.status(account: "acc", callID: "call-1") == .status(VideoStreamStatus(videoTargetBps: 500_000, keyframeRequestRevision: 2, keyframeAckRevision: 1)))
    }
}
