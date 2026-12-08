// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CRamflux

/// Real-time SPSC PCM bridge over C ABI v2 (`ramflux_v2_media_capture` / `ramflux_v2_media_render`).
///
/// Format: signed native-endian 16-bit mono, 48 kHz, 20 ms = 960 samples.
/// Native handles invoke the C functions directly with zero locks, zero heap allocations,
/// and zero logging on the audio thread.
public struct MediaPCMHandle: Sendable {
    public static let sampleRateHz = 48_000
    public static let frameSamples = 960
    public typealias CaptureHandler = @Sendable (UInt64, UInt64, UnsafePointer<Int16>, Int) -> Int32
    public typealias RenderHandler = @Sendable (UInt64, UInt64, UnsafeMutablePointer<Int16>, Int) -> Int32

    private let clientHandle: UInt64
    private let captureHandler: CaptureHandler?
    private let renderHandler: RenderHandler?

    /// Native C ABI handle bound to an open `ramflux_v2_client_open` handle.
    init(nativeClient: UInt64) {
        clientHandle = nativeClient
        captureHandler = nil
        renderHandler = nil
    }

    /// Testable handle backed by caller-supplied SPSC callbacks.
    public init(capture: @escaping CaptureHandler, render: @escaping RenderHandler) {
        clientHandle = 0
        captureHandler = capture
        renderHandler = render
    }

    /// Capture one 20 ms frame (960 Int16 mono samples at 48 kHz).
    /// Returns 0 on success, or SDK status code (1 shape/token/generation, 12 closed gate, 15 ring full, 26 closed).
    @inline(__always)
    public func capture(mediaToken: UInt64, ioGeneration: UInt64, pcm: UnsafePointer<Int16>, samples: Int = MediaPCMHandle.frameSamples) -> Int32 {
        if let captureHandler {
            return captureHandler(mediaToken, ioGeneration, pcm, samples)
        }
        return ramflux_v2_media_capture(clientHandle, mediaToken, ioGeneration, pcm, samples)
    }

    /// Render one 20 ms frame (960 Int16 mono samples at 48 kHz) into `pcm`.
    /// Underrun zero-fills `pcm` and returns 0.
    @inline(__always)
    public func render(mediaToken: UInt64, ioGeneration: UInt64, pcm: UnsafeMutablePointer<Int16>, samples: Int = MediaPCMHandle.frameSamples) -> Int32 {
        if let renderHandler {
            return renderHandler(mediaToken, ioGeneration, pcm, samples)
        }
        return ramflux_v2_media_render(clientHandle, mediaToken, ioGeneration, pcm, samples)
    }
}
