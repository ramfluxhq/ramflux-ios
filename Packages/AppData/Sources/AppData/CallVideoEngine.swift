// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import os
import Synchronization
import RamfluxCore
#if canImport(AVFoundation) && canImport(VideoToolbox) && os(iOS)
@preconcurrency import AVFoundation
@preconcurrency import VideoToolbox
import CoreMedia
import CoreVideo
import UIKit
#endif

/// Pure-Swift H.264 AVCC (4-byte big-endian length-prefixed NALU) assembly and parsing helpers.
/// Enforces the C ABI v2 48,000-byte access unit ceiling and never logs H.264 bytes.
public enum AVCCFormatter {
    public static let maxAccessUnitBytes = VideoBridgeHandle.maxAccessUnitBytes
    /// Minimum PTS spacing between submitted frames (25 ms lower bound; no upper bound).
    public static let minFrameIntervalUs: UInt64 = 25_000

    /// Enforces the >= 25 ms PTS lower bound without imposing any upper bound.
    public static func acceptsFrame(ptsUs: UInt64, lastSubmittedPtsUs: UInt64?) -> Bool {
        guard let last = lastSubmittedPtsUs else { return true }
        return ptsUs >= last && (ptsUs - last) >= minFrameIntervalUs
    }

    /// Wraps raw NALU payloads as 4-byte big-endian length-prefixed AVCC bytes.
    /// When `prependParameterSets` is non-empty (on `IDR | CONFIG` keyframes), SPS/PPS NALUs
    /// are prepended before the coded slice NALUs. Returns `nil` if empty or > 48,000 bytes.
    public static func assembleAccessUnit(parameterSets: [Data] = [], avccPayload: Data) -> Data? {
        guard !avccPayload.isEmpty else { return nil }
        var totalBytes = avccPayload.count
        for ps in parameterSets {
            guard !ps.isEmpty else { return nil }
            totalBytes += 4 + ps.count
            if totalBytes > maxAccessUnitBytes { return nil }
        }
        guard totalBytes <= maxAccessUnitBytes else { return nil }
        var out = Data()
        out.reserveCapacity(totalBytes)
        for ps in parameterSets {
            var length = UInt32(ps.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(ps)
        }
        out.append(avccPayload)
        return out
    }

    /// Extracts SPS (NAL type 7), PPS (NAL type 8), and remaining length-prefixed slice NALUs
    /// from an AVCC access unit. Returns `nil` if the AVCC framing is malformed.
    public static func splitAccessUnit(_ accessUnit: Data) -> (sps: [Data], pps: [Data], slicesAVCC: Data)? {
        guard !accessUnit.isEmpty, accessUnit.count <= maxAccessUnitBytes else { return nil }
        var sps: [Data] = []
        var pps: [Data] = []
        var slices = Data()
        slices.reserveCapacity(accessUnit.count)

        let bytes = Array(accessUnit)
        var offset = 0
        let count = bytes.count
        while offset < count {
            guard count - offset >= 4 else { return nil }
            let length = (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
            offset += 4
            guard length > 0, count - offset >= length else { return nil }
            let nalu = Data(bytes[offset..<(offset + length)])
            let nalType = nalu[0] & 0x1F
            switch nalType {
            case 7:
                sps.append(nalu)
            case 8:
                pps.append(nalu)
            default:
                var bigEndianLength = UInt32(length).bigEndian
                withUnsafeBytes(of: &bigEndianLength) { slices.append(contentsOf: $0) }
                slices.append(nalu)
            }
            offset += length
        }
        return (sps, pps, slices)
    }
}

/// Camera facing direction for local video capture.
public enum CallCameraPosition: Equatable, Sendable {
    case front, back
    public var toggled: CallCameraPosition { self == .front ? .back : .front }
}

/// Callback invoked by `CallVideoDriver` when a local H.264 AVCC access unit is encoded.
public typealias EncodedVideoFrameHandler = @Sendable (_ metadata: VideoFrameMetadata, _ accessUnit: Data) -> Void

/// Platform video capture, hardware H.264 encode/decode, and surface rendering boundary.
/// Injectable for unit tests on macOS; implemented by `IOSCallVideoDriver` on iOS.
public protocol CallVideoDriver: Sendable {
    /// Starts local camera capture and H.264 Baseline/Constrained-Baseline AVCC encoding.
    /// Must be called ONLY after explicit local user action.
    func startCapture(
        position: CallCameraPosition,
        trackRevision: UInt32,
        configRevision: UInt32,
        targetBitrateBps: UInt32,
        onFrame: @escaping EncodedVideoFrameHandler
    ) -> Bool
    /// Immediately stops camera capture and tears down the hardware encoder.
    func stopCapture()
    /// Switches camera facing (front/back), bumps `configRevision`, updates rotation, and forces IDR+CONFIG.
    func switchCamera(to position: CallCameraPosition, configRevision: UInt32) -> Bool
    /// Adapts hardware encoder average bitrate (`video_target_bps`).
    func setTargetBitrate(bps: UInt32)
    /// Forces the next encoded frame to be an `IDR | CONFIG` keyframe carrying SPS/PPS.
    func requestKeyframe()
    /// Decodes and renders one incoming H.264 AVCC access unit onto the attached remote surface.
    func renderRemoteFrame(metadata: VideoFrameMetadata, accessUnit: Data)
    /// Tears down remote decoder and flushes the remote display layer.
    func stopRemoteRenderer()
    /// Flushes the remote display layer and resets decoder format state without detaching the layer.
    func flushRemoteRenderer()
    /// Attaches or detaches a local preview or remote video surface.
    @MainActor func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot)
}

public extension CallVideoDriver {
    func flushRemoteRenderer() { stopRemoteRenderer() }
}

#if canImport(AVFoundation) && canImport(VideoToolbox) && os(iOS)
/// Hardware iOS video driver using `AVCaptureSession`, `VTCompressionSession` (H.264
/// Constrained Baseline AVCC <= 48,000 B), and `AVSampleBufferDisplayLayer` for remote playback.
/// Never logs raw H.264 access units or camera frames.
public final class IOSCallVideoDriver: NSObject, CallVideoDriver, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private static let captureQueueName = "org.ramflux.call.video.capture"
    private let lock = NSLock()
    private let captureQueue = DispatchQueue(label: IOSCallVideoDriver.captureQueueName, qos: .userInteractive)

    private var captureSession: AVCaptureSession?
    private var compressionSession: VTCompressionSession?
    private var currentPosition: CallCameraPosition = .front
    private var frameCounter: UInt64 = 0
    private var trackRevision: UInt32 = 1
    private var configRevision: UInt32 = 1
    private var rotation: UInt16 = 0
    private var targetBitrateBps: UInt32 = 600_000
    private var forceNextKeyframe = true
    private var lastCapturedPtsUs: UInt64?
    private var onFrame: EncodedVideoFrameHandler?

    private weak var localSurfaceView: UIView?
    private var previewLayer: AVCaptureVideoPreviewLayer?

    private weak var remoteSurfaceView: UIView?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var remoteFormatDescription: CMVideoFormatDescription?
    @MainActor private var lastRemoteRotation: UInt16 = 0

    public override init() {
        super.init()
    }

    public func startCapture(
        position: CallCameraPosition,
        trackRevision: UInt32,
        configRevision: UInt32,
        targetBitrateBps: UInt32,
        onFrame: @escaping EncodedVideoFrameHandler
    ) -> Bool {
        lock.lock()
        let alreadyRunning = captureSession != nil
        self.currentPosition = position
        self.trackRevision = trackRevision
        self.configRevision = configRevision
        self.targetBitrateBps = targetBitrateBps > 0 ? targetBitrateBps : 600_000
        self.forceNextKeyframe = true
        self.onFrame = onFrame
        lock.unlock()

        if alreadyRunning {
            return true
        }

        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .vga640x480

        guard let device = Self.cameraDevice(for: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: captureQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        session.commitConfiguration()

        guard let encoder = createEncoder(width: 480, height: 640, bitrateBps: targetBitrateBps) else {
            return false
        }

        lock.lock()
        self.captureSession = session
        self.compressionSession = encoder
        self.rotation = 0
        lock.unlock()

        captureQueue.async { [weak session] in
            session?.startRunning()
        }
        DispatchQueue.main.async { [weak self] in
            self?.installPreviewLayer(for: session)
        }
        return true
    }

    public func stopCapture() {
        lock.lock()
        let session = captureSession
        let encoder = compressionSession
        captureSession = nil
        compressionSession = nil
        onFrame = nil
        forceNextKeyframe = true
        lastCapturedPtsUs = nil
        lock.unlock()

        if session != nil || encoder != nil {
            captureQueue.async {
                if let session, session.isRunning { session.stopRunning() }
                if let encoder {
                    VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
                    VTCompressionSessionInvalidate(encoder)
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.previewLayer?.removeFromSuperlayer()
            self?.previewLayer = nil
        }
    }

    public func switchCamera(to position: CallCameraPosition, configRevision: UInt32) -> Bool {
        lock.lock()
        guard let session = captureSession else {
            lock.unlock()
            return false
        }
        self.currentPosition = position
        self.configRevision = configRevision
        self.forceNextKeyframe = true
        self.rotation = 0
        lock.unlock()

        guard let device = Self.cameraDevice(for: position),
              let newInput = try? AVCaptureDeviceInput(device: device) else {
            return false
        }
        captureQueue.async {
            session.beginConfiguration()
            let existingInputs = session.inputs
            for existing in existingInputs {
                session.removeInput(existing)
            }
            if session.canAddInput(newInput) {
                session.addInput(newInput)
            } else {
                for existing in existingInputs where session.canAddInput(existing) {
                    session.addInput(existing)
                }
            }
            if let output = session.outputs.first as? AVCaptureVideoDataOutput,
               let connection = output.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            session.commitConfiguration()
            DispatchQueue.main.async { [weak self] in
                guard let connection = self?.previewLayer?.connection, connection.isVideoMirroringSupported else { return }
                connection.automaticallyAdjustsVideoMirroring = true
            }
        }
        return true
    }

    public func setTargetBitrate(bps: UInt32) {
        let clamped = max(120_000, min(bps, 2_000_000))
        lock.lock()
        targetBitrateBps = clamped
        let encoder = compressionSession
        lock.unlock()
        guard let encoder else { return }
        Self.applyBitrate(clamped, to: encoder)
    }

    public func requestKeyframe() {
        lock.lock()
        forceNextKeyframe = true
        lock.unlock()
    }

    public func renderRemoteFrame(metadata: VideoFrameMetadata, accessUnit: Data) {
        guard let parts = AVCCFormatter.splitAccessUnit(accessUnit) else { return }
        if !parts.sps.isEmpty && !parts.pps.isEmpty {
            if let desc = Self.makeFormatDescription(sps: parts.sps, pps: parts.pps) {
                lock.lock()
                remoteFormatDescription = desc
                lock.unlock()
            }
        }
        guard !parts.slicesAVCC.isEmpty else { return }
        lock.lock()
        let formatDesc = remoteFormatDescription
        lock.unlock()
        guard let formatDesc else { return }

        guard let sampleBuffer = Self.makeSampleBuffer(avccSlices: parts.slicesAVCC, formatDescription: formatDesc, ptsUs: metadata.ptsUs) else {
            return
        }
        let rotation = metadata.rotation
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.displayLayer == nil, let view = self.remoteSurfaceView {
                self.installRemoteDisplayLayer(on: view)
            }
            guard let layer = self.displayLayer else { return }
            if layer.status == .failed {
                layer.flush()
            }
            if self.lastRemoteRotation != rotation {
                self.lastRemoteRotation = rotation
                let angle = CGFloat(rotation % 4) * (.pi / 2)
                layer.setAffineTransform(CGAffineTransform(rotationAngle: angle))
                if let host = self.remoteSurfaceView {
                    host.setNeedsLayout()
                    host.layoutIfNeeded()
                }
            }
            layer.enqueue(sampleBuffer)
        }
    }

    public func flushRemoteRenderer() {
        lock.lock()
        remoteFormatDescription = nil
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.displayLayer?.flushAndRemoveImage()
        }
    }

    public func stopRemoteRenderer() {
        lock.lock()
        remoteFormatDescription = nil
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.lastRemoteRotation = 0
            self?.displayLayer?.flushAndRemoveImage()
            self?.displayLayer?.removeFromSuperlayer()
            self?.displayLayer = nil
        }
    }

    @MainActor public func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot) {
        let view = surface as? UIView
        switch slot {
        case .local:
            localSurfaceView = view
            previewLayer?.removeFromSuperlayer()
            previewLayer = nil
            lock.lock()
            let session = captureSession
            lock.unlock()
            if let session, let view {
                installPreviewLayer(for: session, on: view)
            }
        case .remote:
            remoteSurfaceView = view
            displayLayer?.removeFromSuperlayer()
            displayLayer = nil
            lastRemoteRotation = 0
            if let view {
                installRemoteDisplayLayer(on: view)
            }
        }
    }

    @MainActor private func installRemoteDisplayLayer(on view: UIView) {
        displayLayer?.removeFromSuperlayer()
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        layer.bounds = view.bounds
        layer.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.layer.addSublayer(layer)
        view.setNeedsLayout()
        displayLayer = layer
    }

    @MainActor private func installPreviewLayer(for session: AVCaptureSession, on targetView: UIView? = nil) {
        guard let view = targetView ?? localSurfaceView else { return }
        previewLayer?.removeFromSuperlayer()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = true
        }
        layer.bounds = view.bounds
        layer.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.layer.addSublayer(layer)
        view.setNeedsLayout()
        previewLayer = layer
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsSeconds = CMTimeGetSeconds(pts)
        let ptsUs: UInt64 = ptsSeconds.isFinite && ptsSeconds >= 0 ? UInt64(ptsSeconds * 1_000_000) : 0

        lock.lock()
        guard AVCCFormatter.acceptsFrame(ptsUs: ptsUs, lastSubmittedPtsUs: lastCapturedPtsUs) else {
            lock.unlock()
            return
        }
        lastCapturedPtsUs = ptsUs
        let encoder = compressionSession
        let forceKey = forceNextKeyframe
        forceNextKeyframe = false
        lock.unlock()

        guard let encoder else { return }
        var properties: [CFString: Any]?
        if forceKey {
            properties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true]
        }
        VTCompressionSessionEncodeFrame(
            encoder,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: properties as CFDictionary?,
            infoFlagsOut: nil
        ) { [weak self] status, _, encodedBuffer in
            guard status == noErr, let encodedBuffer, let self else { return }
            self.handleEncodedSample(encodedBuffer)
        }
    }

    private func stepDownBitrateAndForceKeyframe() {
        lock.lock()
        let lowered = max(120_000, targetBitrateBps / 2)
        targetBitrateBps = lowered
        forceNextKeyframe = true
        let encoder = compressionSession
        lock.unlock()
        if let encoder {
            Self.applyBitrate(lowered, to: encoder)
        }
    }

    private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let totalLength = CMBlockBufferGetDataLength(dataBuffer)
        guard totalLength > 0 else { return }
        guard totalLength <= AVCCFormatter.maxAccessUnitBytes else {
            stepDownBitrateAndForceKeyframe()
            return
        }
        var avccPayload = Data(count: totalLength)
        let copyStatus = avccPayload.withUnsafeMutableBytes { raw -> OSStatus in
            guard let dest = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: totalLength, destination: dest)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyframe = !notSync

        var parameterSets: [Data] = []
        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            parameterSets = Self.extractParameterSets(from: formatDesc)
        }

        guard let accessUnit = AVCCFormatter.assembleAccessUnit(parameterSets: parameterSets, avccPayload: avccPayload) else {
            // Frame exceeded 48,000 B cap; request a fresh keyframe at a conservative bitrate.
            stepDownBitrateAndForceKeyframe()
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsSeconds = CMTimeGetSeconds(pts)
        let ptsUs: UInt64 = ptsSeconds.isFinite && ptsSeconds >= 0 ? UInt64(ptsSeconds * 1_000_000) : 0

        lock.lock()
        frameCounter &+= 1
        let frameID = frameCounter
        let trackRev = trackRevision
        let configRev = configRevision
        let rot = rotation
        let handler = onFrame
        lock.unlock()

        let flags: VideoFrameFlags = isKeyframe ? [.idr, .config] : []
        let metadata = VideoFrameMetadata(
            frameID: frameID,
            ptsUs: ptsUs,
            trackRevision: trackRev,
            configRevision: configRev,
            rotation: rot,
            flags: flags
        )
        handler?(metadata, accessUnit)
    }

    private func createEncoder(width: Int32, height: Int32, bitrateBps: UInt32) -> VTCompressionSession? {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let encoder = session else { return nil }
        let clamped = max(120_000, min(bitrateBps, 2_000_000))
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 60))
        Self.applyBitrate(clamped, to: encoder)
        VTCompressionSessionPrepareToEncodeFrames(encoder)
        return encoder
    }

    private static func applyBitrate(_ bps: UInt32, to encoder: VTCompressionSession) {
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bps))
        let maxBytesPerSecond = max(15_000, (bps / 8) * 3 / 2)
        let limits: [NSNumber] = [NSNumber(value: maxBytesPerSecond), NSNumber(value: 1.0)]
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    private static func cameraDevice(for position: CallCameraPosition) -> AVCaptureDevice? {
        let avPosition: AVCaptureDevice.Position = position == .front ? .front : .back
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: avPosition)
    }

    private static func extractParameterSets(from formatDescription: CMFormatDescription) -> [Data] {
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        ) == noErr, count > 0 else {
            return []
        }
        var sets: [Data] = []
        sets.reserveCapacity(count)
        for index in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDescription,
                parameterSetIndex: index,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr, size > 0 {
                sets.append(Data(bytes: ptr, count: size))
            }
        }
        return sets
    }

    private static func makeFormatDescription(sps: [Data], pps: [Data]) -> CMVideoFormatDescription? {
        let all = sps + pps
        guard !all.isEmpty else { return nil }
        var desc: CMVideoFormatDescription?
        let sizes = all.map(\.count)
        let status: OSStatus = all.withUnsafeBytesOfElements { pointers in
            pointers.withUnsafeBufferPointer { ptrBuf in
                sizes.withUnsafeBufferPointer { sizeBuf in
                    guard let basePtr = ptrBuf.baseAddress, let baseSize = sizeBuf.baseAddress else { return kCMFormatDescriptionError_InvalidParameter }
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: all.count,
                        parameterSetPointers: basePtr,
                        parameterSetSizes: baseSize,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        return status == noErr ? desc : nil
    }

    private static func makeSampleBuffer(avccSlices: Data, formatDescription: CMVideoFormatDescription, ptsUs: UInt64) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let length = avccSlices.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else {
            return nil
        }
        let copyStatus = avccSlices.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: length)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(clamping: ptsUs), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else {
            return nil
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }

    deinit {
        stopCapture()
        stopRemoteRenderer()
    }
}

private extension Array where Element == Data {
    func withUnsafeBytesOfElements<R>(_ body: ([UnsafePointer<UInt8>]) -> R) -> R {
        var pointers: [UnsafePointer<UInt8>] = []
        pointers.reserveCapacity(count)
        func recurse(_ index: Int) -> R {
            if index == count {
                return body(pointers)
            }
            return self[index].withUnsafeBytes { raw in
                guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else {
                    return body([])
                }
                pointers.append(ptr)
                return recurse(index + 1)
            }
        }
        return recurse(0)
    }
}
#else
/// Non-iOS fallback driver for macOS SwiftPM tests (never touches hardware camera or VideoToolbox).
public struct UnavailableCallVideoDriver: CallVideoDriver {
    public init() {}
    public func startCapture(
        position: CallCameraPosition,
        trackRevision: UInt32,
        configRevision: UInt32,
        targetBitrateBps: UInt32,
        onFrame: @escaping EncodedVideoFrameHandler
    ) -> Bool { true }
    public func stopCapture() {}
    public func switchCamera(to position: CallCameraPosition, configRevision: UInt32) -> Bool { true }
    public func setTargetBitrate(bps: UInt32) {}
    public func requestKeyframe() {}
    public func renderRemoteFrame(metadata: VideoFrameMetadata, accessUnit: Data) {}
    public func stopRemoteRenderer() {}
    public func flushRemoteRenderer() {}
    @MainActor public func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot) {}
}
#endif

/// Actor-isolated 1:1 video call coordinator over C ABI v2 (`VideoBridgeHandle`) and `CallVideoDriver`.
///
/// Iron security rule: local camera capture is started ONLY by explicit `setLocalCamera(enabled: true)`.
/// Remote frames (`pollReceiveOnce`) and peer status NEVER activate the local camera.
public actor CallVideoEngine {
    public static let minTargetBitrateBps: UInt32 = 120_000
    public static let maxTargetBitrateBps: UInt32 = 2_000_000
    public static let defaultTargetBitrateBps: UInt32 = 600_000

    private static let logger = Logger(subsystem: "org.ramflux.ios", category: "call.video")

    private final class BitrateBox: Sendable {
        let state: Mutex<UInt32>
        init(_ initial: UInt32) { self.state = Mutex(initial) }
        func get() -> UInt32 { state.withLock { $0 } }
        func set(_ value: UInt32) { state.withLock { $0 = value } }
        func updateIfChanged(_ value: UInt32) -> Bool {
            state.withLock { current in
                guard current != value else { return false }
                current = value
                return true
            }
        }
        func stepDown(min minBps: UInt32) -> UInt32 {
            state.withLock { current in
                let next = max(minBps, (current * 3) / 4)
                current = next
                return next
            }
        }
    }

    private let driver: any CallVideoDriver
    private let bridgeProvider: @Sendable () -> VideoBridgeHandle?
    private let onRemoteVideoChange: @Sendable (_ callID: String, _ active: Bool) -> Void
    private let targetBitrateBps = BitrateBox(CallVideoEngine.defaultTargetBitrateBps)

    private var activeAccount: String?
    private var activeCallID: String?
    private var localCameraEnabled = false
    private var cameraPosition: CallCameraPosition = .front
    private var trackRevision: UInt32 = 0
    private var configRevision: UInt32 = 0
    private var lastHandledKeyframeRequest: UInt32 = 0
    private var remoteVideoActive = false

    private var statusPollTask: Task<Void, Never>?
    private var receivePollTask: Task<Void, Never>?

    public init(
        driver: (any CallVideoDriver)? = nil,
        bridgeProvider: @escaping @Sendable () -> VideoBridgeHandle?,
        onRemoteVideoChange: @escaping @Sendable (_ callID: String, _ active: Bool) -> Void = { _, _ in }
    ) {
        #if canImport(AVFoundation) && canImport(VideoToolbox) && os(iOS)
        self.driver = driver ?? IOSCallVideoDriver()
        #else
        self.driver = driver ?? UnavailableCallVideoDriver()
        #endif
        self.bridgeProvider = bridgeProvider
        self.onRemoteVideoChange = onRemoteVideoChange
    }

    public var isLocalCameraEnabled: Bool { localCameraEnabled }
    public var currentCameraPosition: CallCameraPosition { cameraPosition }
    public var currentConfigRevision: UInt32 { configRevision }
    public var currentTrackRevision: UInt32 { trackRevision }
    public var currentTargetBitrateBps: UInt32 { targetBitrateBps.get() }
    public var isBound: Bool { activeAccount != nil && activeCallID != nil }

    /// Binds the video engine to a live call and starts the receive & status poll loops.
    /// Does NOT start the local camera (iron security rule).
    public func bind(account: String, callID: String) {
        if activeAccount == account, activeCallID == callID { return }
        stop()
        activeAccount = account
        activeCallID = callID
        lastHandledKeyframeRequest = 0
        remoteVideoActive = false
        startLoops()
    }

    /// Immediately stops local camera, encoder, remote decoder, and polling loops.
    public func stop() {
        statusPollTask?.cancel()
        statusPollTask = nil
        receivePollTask?.cancel()
        receivePollTask = nil

        let previousCallID = activeCallID
        let wasRemoteActive = remoteVideoActive

        localCameraEnabled = false
        remoteVideoActive = false
        activeAccount = nil
        activeCallID = nil
        lastHandledKeyframeRequest = 0
        targetBitrateBps.set(Self.defaultTargetBitrateBps)

        driver.stopCapture()
        driver.stopRemoteRenderer()

        if let previousCallID, wasRemoteActive {
            onRemoteVideoChange(previousCallID, false)
        }
    }

    /// Clears active remote video state and flushes stale frames when peer disables video.
    public func clearRemoteVideo() {
        let callID = activeCallID
        let wasActive = remoteVideoActive
        remoteVideoActive = false
        driver.flushRemoteRenderer()
        if let callID, wasActive {
            onRemoteVideoChange(callID, false)
        }
    }

    /// Explicitly enables or disables the local camera.
    /// Must only be invoked in response to explicit local user action.
    public func setLocalCamera(enabled: Bool) -> Bool {
        guard let account = activeAccount, let callID = activeCallID else {
            if !enabled {
                localCameraEnabled = false
                driver.stopCapture()
            }
            return !enabled
        }
        if !enabled {
            localCameraEnabled = false
            driver.stopCapture()
            return true
        }
        if localCameraEnabled { return true }

        trackRevision &+= 1
        configRevision &+= 1
        let bridgeProvider = self.bridgeProvider
        let driver = self.driver
        let bitrateState = self.targetBitrateBps
        let lastPts = Mutex<UInt64?>(nil)
        let pumpStopped = Mutex<Bool>(false)
        let initialBitrate = bitrateState.get()
        let started = driver.startCapture(
            position: cameraPosition,
            trackRevision: trackRevision,
            configRevision: configRevision,
            targetBitrateBps: initialBitrate
        ) { [weak self] metadata, accessUnit in
            guard !pumpStopped.withLock({ $0 }),
                  accessUnit.count <= VideoBridgeHandle.maxAccessUnitBytes,
                  let bridge = bridgeProvider() else {
                return
            }
            let allowed = lastPts.withLock { previous -> Bool in
                AVCCFormatter.acceptsFrame(ptsUs: metadata.ptsUs, lastSubmittedPtsUs: previous)
            }
            guard allowed else { return }
            let result = bridge.submit(account: account, callID: callID, frame: metadata, accessUnit: accessUnit)
            switch result {
            case .admitted:
                // 0: frame admitted into live video engine.
                lastPts.withLock { $0 = metadata.ptsUs }
            case .dropped:
                // 32: bounded send queue full -> request next IDR cleanly, do NOT tear down call.
                driver.requestKeyframe()
            case .keyframeNeeded:
                // 33: prediction frame requires SPS/PPS + IDR -> force next IDR cleanly.
                driver.requestKeyframe()
            case .tooFast:
                // 34: < 25 ms spacing -> drop/skip cleanly, do NOT tear down call.
                break
            case .invalidFrame:
                // 35: log redacted metadata (never AU bytes), skip cleanly.
                Self.logger.warning(
                    "video.submit invalidFrame frame_id=\(metadata.frameID, privacy: .public) pts_us=\(metadata.ptsUs, privacy: .public) track_rev=\(metadata.trackRevision, privacy: .public) config_rev=\(metadata.configRevision, privacy: .public) rotation=\(metadata.rotation, privacy: .public) flags=\(metadata.flags.rawValue, privacy: .public) bytes=\(accessUnit.count, privacy: .public)"
                )
            case .notEnabled:
                // 36: direction not enabled -> no-op / pause submit cleanly.
                break
            case .handleClosed:
                // 37: media handle retired or superseded -> stop video pump cleanly without crashing.
                let shouldStop = pumpStopped.withLock { stopped -> Bool in
                    if stopped { return false }
                    stopped = true
                    return true
                }
                if shouldStop {
                    driver.stopCapture()
                    Task { [weak self] in
                        await self?.stop()
                    }
                }
            case .busy:
                // 38: short control transition in progress -> skip cleanly, retry next frame.
                break
            case .bandwidthLimited:
                // 39: AU exceeds available budget -> step down bitrate + force next IDR cleanly.
                let stepped = bitrateState.stepDown(min: Self.minTargetBitrateBps)
                driver.setTargetBitrate(bps: stepped)
                driver.requestKeyframe()
            case .abiError(let code):
                Self.logger.warning("video.submit abiError code=\(code, privacy: .public) bytes=\(accessUnit.count, privacy: .public)")
            }
        }
        localCameraEnabled = started
        return started
    }

    /// Switches between front and back cameras while local camera is active.
    /// Bumps `configRevision` and forces an immediate `IDR | CONFIG` keyframe.
    public func switchCamera() -> Bool {
        guard localCameraEnabled else { return false }
        let nextPosition = cameraPosition.toggled
        let nextConfig = configRevision &+ 1
        guard driver.switchCamera(to: nextPosition, configRevision: nextConfig) else {
            return false
        }
        cameraPosition = nextPosition
        configRevision = nextConfig
        driver.requestKeyframe()
        return true
    }

    /// Attaches or detaches a local/remote rendering surface on the main actor.
    @MainActor public func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot) {
        driver.attach(surface, slot: slot)
    }

    /// Single deterministic status poll step (used by the ~150 ms loop and unit tests).
    public func pollStatusOnce() {
        guard let account = activeAccount,
              let callID = activeCallID,
              let bridge = bridgeProvider() else {
            return
        }
        switch bridge.status(account: account, callID: callID) {
        case .status(let status):
            if status.videoTargetBps > 0 {
                let clamped = max(Self.minTargetBitrateBps, min(status.videoTargetBps, Self.maxTargetBitrateBps))
                if targetBitrateBps.updateIfChanged(clamped), localCameraEnabled {
                    driver.setTargetBitrate(bps: clamped)
                }
            }
            if status.keyframeRequestRevision > lastHandledKeyframeRequest {
                lastHandledKeyframeRequest = status.keyframeRequestRevision
                if localCameraEnabled {
                    driver.requestKeyframe()
                }
            }
        case .refused(.handleClosed):
            stop()
        case .refused:
            return
        }
    }

    /// Single deterministic receive step (used by the receive loop and unit tests).
    /// Returns `true` when a frame was dequeued and rendered.
    @discardableResult
    public func pollReceiveOnce() -> Bool {
        guard let account = activeAccount,
              let callID = activeCallID,
              let bridge = bridgeProvider() else {
            return false
        }
        switch bridge.take(account: account, callID: callID, capacity: VideoBridgeHandle.maxAccessUnitBytes) {
        case .frame(let metadata, let accessUnit):
            if !remoteVideoActive {
                remoteVideoActive = true
                onRemoteVideoChange(callID, true)
            }
            driver.renderRemoteFrame(metadata: metadata, accessUnit: accessUnit)
            return true
        case .refused(.handleClosed):
            stop()
            return false
        case .empty, .bufferTooSmall, .refused:
            return false
        }
    }

    private func startLoops() {
        statusPollTask?.cancel()
        statusPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.pollStatusOnce()
                try? await Task.sleep(for: .milliseconds(150))
            }
        }

        receivePollTask?.cancel()
        receivePollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let hadFrame = await self.pollReceiveOnce()
                if !hadFrame {
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        }
    }
}
