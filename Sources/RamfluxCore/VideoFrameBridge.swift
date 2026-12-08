// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CRamflux

/// Bitflags for `RamfluxV2VideoFrame.flags` (C ABI v2).
public struct VideoFrameFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    /// Bit 0: Instantaneous Decoder Refresh keyframe.
    public static let idr = VideoFrameFlags(rawValue: 1 << 0)
    /// Bit 1: Carries in-band SPS/PPS parameter sets before the coded slice.
    public static let config = VideoFrameFlags(rawValue: 1 << 1)
    public static let knownMask: UInt16 = idr.rawValue | config.rawValue
}

/// Metadata for one H.264 AVCC access unit crossing C ABI v2.
public struct VideoFrameMetadata: Equatable, Sendable {
    public static let abiVersion: UInt32 = 1
    public static let maxAccessUnitBytes: Int = 48_000

    public var frameID: UInt64
    public var ptsUs: UInt64
    public var trackRevision: UInt32
    public var configRevision: UInt32
    /// Quarter turns clockwise: `0` = 0°, `1` = 90°, `2` = 180°, `3` = 270°.
    public var rotation: UInt16
    public var flags: VideoFrameFlags

    public init(
        frameID: UInt64,
        ptsUs: UInt64,
        trackRevision: UInt32 = 1,
        configRevision: UInt32 = 1,
        rotation: UInt16 = 0,
        flags: VideoFrameFlags = []
    ) {
        self.frameID = frameID
        self.ptsUs = ptsUs
        self.trackRevision = trackRevision
        self.configRevision = configRevision
        self.rotation = rotation
        self.flags = flags
    }

    public var isValid: Bool {
        rotation <= 3 && (flags.rawValue & ~VideoFrameFlags.knownMask) == 0
    }

    func toC() -> RamfluxV2VideoFrame {
        RamfluxV2VideoFrame(
            struct_size: UInt32(MemoryLayout<RamfluxV2VideoFrame>.size),
            version: Self.abiVersion,
            frame_id: frameID,
            pts_us: ptsUs,
            track_revision: trackRevision,
            config_revision: configRevision,
            rotation: rotation,
            flags: flags.rawValue,
            reserved: 0
        )
    }

    init?(fromC frame: RamfluxV2VideoFrame) {
        guard frame.struct_size == UInt32(MemoryLayout<RamfluxV2VideoFrame>.size),
              frame.version == Self.abiVersion,
              frame.reserved == 0,
              frame.rotation <= 3,
              (frame.flags & ~VideoFrameFlags.knownMask) == 0 else {
            return nil
        }
        self.frameID = frame.frame_id
        self.ptsUs = frame.pts_us
        self.trackRevision = frame.track_revision
        self.configRevision = frame.config_revision
        self.rotation = frame.rotation
        self.flags = VideoFrameFlags(rawValue: frame.flags)
    }
}

/// Redacted video engine status returned by `ramflux_v2_video_status`.
public struct VideoStreamStatus: Equatable, Sendable {
    public let videoTargetBps: UInt32
    public let keyframeRequestRevision: UInt32
    public let keyframeAckRevision: UInt32

    public init(videoTargetBps: UInt32, keyframeRequestRevision: UInt32, keyframeAckRevision: UInt32) {
        self.videoTargetBps = videoTargetBps
        self.keyframeRequestRevision = keyframeRequestRevision
        self.keyframeAckRevision = keyframeAckRevision
    }

    init?(fromC status: RamfluxV2VideoStatus) {
        guard status.struct_size == UInt32(MemoryLayout<RamfluxV2VideoStatus>.size) else {
            return nil
        }
        self.videoTargetBps = status.video_target_bps
        self.keyframeRequestRevision = status.keyframe_request_revision
        self.keyframeAckRevision = status.keyframe_ack_revision
    }
}

/// Typed result for C ABI v2 native video operations (`RamfluxV2VideoResult`, codes `0` and `32..39`)
/// alongside generic C ABI status codes (e.g. `1` invalid argument, `12` unauthorized).
public enum VideoAdmissionResult: Equatable, Sendable {
    /// `0` (`RAMFLUX_V2_VIDEO_RESULT_ADMITTED`): operation admitted; `take` may report an empty queue.
    case admitted
    /// `32` (`RAMFLUX_V2_VIDEO_RESULT_DROPPED`): bounded send queue full; request an IDR next.
    case dropped
    /// `33` (`RAMFLUX_V2_VIDEO_RESULT_KEYFRAME_NEEDED`): prediction frame requires SPS/PPS and an IDR first.
    case keyframeNeeded
    /// `34` (`RAMFLUX_V2_VIDEO_RESULT_TOO_FAST`): frame is closer than 25 ms to the last admitted input.
    case tooFast
    /// `35` (`RAMFLUX_V2_VIDEO_RESULT_INVALID_FRAME`): invalid AVCC, metadata, revision, or non-increasing identity/PTS.
    case invalidFrame
    /// `36` (`RAMFLUX_V2_VIDEO_RESULT_NOT_ENABLED`): owner has not enabled the requested video direction.
    case notEnabled
    /// `37` (`RAMFLUX_V2_VIDEO_RESULT_HANDLE_CLOSED`): media handle has been retired or superseded.
    case handleClosed
    /// `38` (`RAMFLUX_V2_VIDEO_RESULT_BUSY`): short control transition in progress; no frame was queued.
    case busy
    /// `39` (`RAMFLUX_V2_VIDEO_RESULT_BANDWIDTH_LIMITED`): AU exceeds available media budget; step down bitrate and request an IDR next.
    case bandwidthLimited
    /// Generic C ABI status code outside `RamfluxV2VideoResult` (e.g. `1` bad buffer, `12` unauthorized).
    case abiError(Int32)

    public init(rawCode: Int32) {
        switch rawCode {
        case 0: self = .admitted
        case 32: self = .dropped
        case 33: self = .keyframeNeeded
        case 34: self = .tooFast
        case 35: self = .invalidFrame
        case 36: self = .notEnabled
        case 37: self = .handleClosed
        case 38: self = .busy
        case 39: self = .bandwidthLimited
        default: self = .abiError(rawCode)
        }
    }

    public var rawCode: Int32 {
        switch self {
        case .admitted: 0
        case .dropped: 32
        case .keyframeNeeded: 33
        case .tooFast: 34
        case .invalidFrame: 35
        case .notEnabled: 36
        case .handleClosed: 37
        case .busy: 38
        case .bandwidthLimited: 39
        case .abiError(let code): code
        }
    }
}

/// Result of polling one decoded-ready H.264 AVCC access unit from `ramflux_v2_video_take`.
public enum VideoTakeResult: Equatable, Sendable {
    case empty
    case frame(VideoFrameMetadata, Data)
    case bufferTooSmall
    case refused(VideoAdmissionResult)
}

/// Result of polling `ramflux_v2_video_status`.
public enum VideoStatusResult: Equatable, Sendable {
    case status(VideoStreamStatus)
    case refused(VideoAdmissionResult)
}

/// Bounds-checked Swift bridge over C ABI v2 (`ramflux_v2_video_submit`, `ramflux_v2_video_take`,
/// `ramflux_v2_video_status`). Never logs H.264 access unit bytes.
public struct VideoBridgeHandle: Sendable {
    public static let maxAccessUnitBytes = VideoFrameMetadata.maxAccessUnitBytes

    public typealias SubmitHandler = @Sendable (_ account: String, _ callID: String, _ frame: VideoFrameMetadata, _ accessUnit: Data) -> VideoAdmissionResult
    public typealias TakeHandler = @Sendable (_ account: String, _ callID: String, _ capacity: Int) -> VideoTakeResult
    public typealias StatusHandler = @Sendable (_ account: String, _ callID: String) -> VideoStatusResult

    private let clientHandle: UInt64
    private let submitHandler: SubmitHandler?
    private let takeHandler: TakeHandler?
    private let statusHandler: StatusHandler?

    /// Native C ABI handle bound to an open `ramflux_v2_client_open` handle.
    init(nativeClient: UInt64) {
        clientHandle = nativeClient
        submitHandler = nil
        takeHandler = nil
        statusHandler = nil
    }

    /// Testable handle backed by caller-supplied callbacks.
    public init(
        submit: @escaping SubmitHandler,
        take: @escaping TakeHandler,
        status: @escaping StatusHandler
    ) {
        clientHandle = 0
        submitHandler = submit
        takeHandler = take
        statusHandler = status
    }

    /// Submits one H.264 AVCC access unit (4-byte big-endian length-prefixed NALUs, <= 48,000 bytes).
    /// Returns `.admitted` (`0`), a typed `RamfluxV2VideoResult` refusal (`32..39`), or `.abiError(code)`.
    public func submit(account: String, callID: String, frame: VideoFrameMetadata, accessUnit: Data) -> VideoAdmissionResult {
        guard !account.isEmpty,
              !callID.isEmpty,
              frame.isValid,
              !accessUnit.isEmpty,
              accessUnit.count <= Self.maxAccessUnitBytes else {
            return .abiError(1)
        }
        if let submitHandler {
            return submitHandler(account, callID, frame, accessUnit)
        }
        var cFrame = frame.toC()
        let accountBytes = Array(account.utf8)
        let callBytes = Array(callID.utf8)
        let code = accountBytes.withUnsafeBufferPointer { accPtr in
            callBytes.withUnsafeBufferPointer { callPtr in
                accessUnit.withUnsafeBytes { auRaw in
                    let auPtr = auRaw.bindMemory(to: UInt8.self).baseAddress
                    return ramflux_v2_video_submit(
                        clientHandle,
                        accPtr.baseAddress,
                        accPtr.count,
                        callPtr.baseAddress,
                        callPtr.count,
                        &cFrame,
                        auPtr,
                        auRaw.count
                    )
                }
            }
        }
        return VideoAdmissionResult(rawCode: code)
    }

    /// Copies one complete H.264 AVCC access unit out of the live engine.
    public func take(account: String, callID: String, capacity: Int = VideoBridgeHandle.maxAccessUnitBytes) -> VideoTakeResult {
        guard !account.isEmpty,
              !callID.isEmpty,
              capacity > 0,
              capacity <= Self.maxAccessUnitBytes else {
            return .refused(.abiError(1))
        }
        if let takeHandler {
            return takeHandler(account, callID, capacity)
        }
        var cFrame = RamfluxV2VideoFrame(
            struct_size: UInt32(MemoryLayout<RamfluxV2VideoFrame>.size),
            version: VideoFrameMetadata.abiVersion,
            frame_id: 0,
            pts_us: 0,
            track_revision: 0,
            config_revision: 0,
            rotation: 0,
            flags: 0,
            reserved: 0
        )
        var buffer = [UInt8](repeating: 0, count: capacity)
        var written: Int = 0
        let accountBytes = Array(account.utf8)
        let callBytes = Array(callID.utf8)
        let code = accountBytes.withUnsafeBufferPointer { accPtr in
            callBytes.withUnsafeBufferPointer { callPtr in
                buffer.withUnsafeMutableBufferPointer { bufPtr in
                    ramflux_v2_video_take(
                        clientHandle,
                        accPtr.baseAddress,
                        accPtr.count,
                        callPtr.baseAddress,
                        callPtr.count,
                        &cFrame,
                        bufPtr.baseAddress,
                        capacity,
                        &written
                    )
                }
            }
        }
        if code == 1 { return .bufferTooSmall }
        if code != 0 { return .refused(VideoAdmissionResult(rawCode: code)) }
        if written == 0 { return .empty }
        guard written <= capacity, let metadata = VideoFrameMetadata(fromC: cFrame) else {
            return .refused(.abiError(1))
        }
        return .frame(metadata, Data(buffer.prefix(written)))
    }

    /// Reads the redacted target bitrate and keyframe request/ack revisions.
    public func status(account: String, callID: String) -> VideoStatusResult {
        guard !account.isEmpty, !callID.isEmpty else {
            return .refused(.abiError(1))
        }
        if let statusHandler {
            return statusHandler(account, callID)
        }
        var cStatus = RamfluxV2VideoStatus(
            struct_size: UInt32(MemoryLayout<RamfluxV2VideoStatus>.size),
            video_target_bps: 0,
            keyframe_request_revision: 0,
            keyframe_ack_revision: 0
        )
        let accountBytes = Array(account.utf8)
        let callBytes = Array(callID.utf8)
        let code = accountBytes.withUnsafeBufferPointer { accPtr in
            callBytes.withUnsafeBufferPointer { callPtr in
                ramflux_v2_video_status(
                    clientHandle,
                    accPtr.baseAddress,
                    accPtr.count,
                    callPtr.baseAddress,
                    callPtr.count,
                    &cStatus
                )
            }
        }
        guard code == 0 else { return .refused(VideoAdmissionResult(rawCode: code)) }
        guard let parsed = VideoStreamStatus(fromC: cStatus) else { return .refused(.abiError(1)) }
        return .status(parsed)
    }
}
