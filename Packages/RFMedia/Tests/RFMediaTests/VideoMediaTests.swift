// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import Foundation
import AVFoundation
import ImageIO
import CoreGraphics
import CoreVideo
import UniformTypeIdentifiers
@testable import RFMedia

@Suite struct VideoMediaTests {
    /// Synthesizes a real playable H.264 MP4 movie file via `AVAssetWriter` (no synthetic stubs).
    private func makeRealMP4(in folder: URL, name: String = "fixture.mp4") async throws -> URL {
        let tempMP4 = folder.appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try AVAssetWriter(outputURL: tempMP4, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        #expect(writer.canAdd(input))
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frameIndex in 0..<6 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
            #expect(status == kCVReturnSuccess)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, Int32(40 + frameIndex * 30), CVPixelBufferGetBytesPerRow(pixelBuffer) * 64)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: 10)
            #expect(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "AVAssetWriter failed: \(String(describing: writer.error))")

        let target = folder.appendingPathComponent(name)
        if target != tempMP4 {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: tempMP4, to: target)
        }
        return target
    }

    private func gif(frames: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil))
        for index in 0..<frames {
            let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: Double(index) / Double(frames), green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func animatedImagesPlayOnlyWithoutReduceMotionOrLowPower() throws {
        let animated = try gif(frames: 3), still = try gif(frames: 1)
        defer { try? FileManager.default.removeItem(at: animated); try? FileManager.default.removeItem(at: still) }
        #expect(MediaSniffer.format(of: animated) == .gif)
        #expect(AnimatedImage.shouldAnimate(file: animated, reduceMotion: false, lowPower: false))
        #expect(!AnimatedImage.shouldAnimate(file: animated, reduceMotion: true, lowPower: false))
        #expect(!AnimatedImage.shouldAnimate(file: animated, reduceMotion: false, lowPower: true))
        #expect(!AnimatedImage.shouldAnimate(file: still, reduceMotion: false, lowPower: false))
    }

    @Test func nonVideosAreRefusedForTranscodingAndHaveNoPoster() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appendingPathComponent("clip.mp4"); try Data("not a video".utf8).write(to: text)
        await #expect(throws: VideoMedia.Failure.notAVideo) { try await VideoMedia.transcode(source: text, into: folder) }
        #expect(await VideoMedia.poster(file: text, maxPixel: 100) == nil)
    }

    @Test func mediaSnifferRecognizesMP4AndQuickTimeBrandsAndRejectsCorruptOrAudio() {
        func ftyp(_ major: String, compatible: [String] = [], size: UInt32? = nil) -> Data {
            let boxSize = size ?? UInt32(16 + compatible.count * 4)
            var bytes: [UInt8] = [
                UInt8((boxSize >> 24) & 0xFF),
                UInt8((boxSize >> 16) & 0xFF),
                UInt8((boxSize >> 8) & 0xFF),
                UInt8(boxSize & 0xFF),
            ]
            bytes += Array("ftyp".utf8)
            bytes += Array(major.utf8)
            bytes += [0, 0, 0, 0]
            for brand in compatible { bytes += Array(brand.utf8) }
            return Data(bytes)
        }

        // Positive controls: phone-recorded MP4 / M4V / 3GP / QuickTime ftyp brands.
        for brand in ["isom", "iso2", "mp41", "mp42", "M4V ", "avc1", "hvc1", "3gp4", "3gp5", "3g2a"] {
            #expect(MediaSniffer.format(of: ftyp(brand)) == .mp4, "expected .mp4 for brand \(brand)")
        }
        #expect(MediaSniffer.format(of: ftyp("qt  ")) == .quicktime)
        // Compatible brand fallback for vendor major brands (e.g. camera XAVC).
        #expect(MediaSniffer.format(of: ftyp("XAVC", compatible: ["mp42", "isom"])) == .mp4)
        #expect(MediaSniffer.format(of: ftyp("CAEP", compatible: ["qt  "])) == .quicktime)

        // Negative controls: images, audio-only M4A, bogus brands, zero-size box, and non-video bytes.
        #expect(MediaSniffer.format(of: ftyp("heic")) == .heic)
        #expect(!MediaSniffer.format(of: ftyp("heic")).isVideo)
        #expect(MediaSniffer.format(of: ftyp("mif1", compatible: ["avif"])) == .avif)
        #expect(MediaSniffer.format(of: ftyp("M4A ", compatible: ["isom", "mp42"])) == .unknown)
        #expect(MediaSniffer.format(of: ftyp("XXXX")) == .unknown)
        #expect(MediaSniffer.format(of: ftyp("isom", size: 0)) == .unknown)
        #expect(MediaSniffer.format(of: Data("not a video".utf8)) == .unknown)
        #expect(MediaSniffer.format(of: Data("%PDF-1.4\n".utf8)) == .unknown)
    }

    @Test func extensionlessRealMP4PreparesPlayableURLDecodesPosterAndCleansUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rf-video-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Materialize a real H.264 MP4 under an extensionless MediaStore-style filename.
        let extensionless = try await makeRealMP4(in: folder, name: "9f86d081884c7d65-0")
        #expect(extensionless.pathExtension.isEmpty)
        #expect(MediaSniffer.format(of: extensionless) == .mp4)

        // Prepare produces a private .mp4 playback URL that AVURLAsset decodes with real tracks and duration.
        let prepared = try VideoPlaybackFile.prepare(source: extensionless)
        #expect(prepared.url.pathExtension == "mp4")
        #expect(prepared.url != extensionless)
        let tempDir = try #require(prepared.temporaryDirectory)
        #expect(FileManager.default.fileExists(atPath: prepared.url.path))

        let asset = AVURLAsset(url: prepared.url)
        let duration = try await asset.load(.duration).seconds
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        #expect(duration > 0)
        #expect(!videoTracks.isEmpty)

        // Poster & metadata extraction work directly on the extensionless cache file.
        let poster = try #require(await VideoMedia.poster(file: extensionless, maxPixel: 128))
        #expect(poster.image.width > 0 && poster.image.height > 0)
        #expect(poster.duration > 0)
        let meta = try #require(await MediaMetadataExtractor.video(file: extensionless))
        #expect(meta.width == 64 && meta.height == 64)
        #expect((meta.durationMs ?? 0) > 0)

        // Cleanup removes the temporary directory without touching the original extensionless cache file.
        prepared.cleanup()
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(FileManager.default.fileExists(atPath: extensionless.path))

        // Positive control: a file already ending in .mp4 reuses the original URL with no temp directory.
        let namedMP4 = try await makeRealMP4(in: folder, name: "already.mp4")
        let reused = try VideoPlaybackFile.prepare(source: namedMP4)
        #expect(reused.url == namedMP4)
        #expect(reused.temporaryDirectory == nil)
    }

    @Test func videoPlaybackFileRejectsCorruptEmptyImageAndMissingFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rf-video-neg-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let corruptText = folder.appendingPathComponent("clip.mp4")
        try Data("not a video at all".utf8).write(to: corruptText)
        #expect(throws: VideoMedia.Failure.notAVideo) {
            _ = try VideoPlaybackFile.prepare(source: corruptText, declaredMime: "video/mp4", declaredFileName: "clip.mp4")
        }

        let pdfAsVideo = folder.appendingPathComponent("doc-hash-0")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfAsVideo)
        #expect(throws: VideoMedia.Failure.notAVideo) {
            _ = try VideoPlaybackFile.prepare(source: pdfAsVideo, declaredMime: "video/mp4", declaredFileName: "fake.mp4")
        }

        let pngAsVideo = folder.appendingPathComponent("img-hash-0")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]).write(to: pngAsVideo)
        #expect(throws: VideoMedia.Failure.notAVideo) {
            _ = try VideoPlaybackFile.prepare(source: pngAsVideo, declaredMime: "video/mp4", declaredFileName: "fake.mp4")
        }

        let empty = folder.appendingPathComponent("empty-0")
        try Data().write(to: empty)
        #expect(throws: VideoMedia.Failure.notAVideo) {
            _ = try VideoPlaybackFile.prepare(source: empty, declaredMime: "video/mp4", declaredFileName: "empty.mp4")
        }

        let missing = folder.appendingPathComponent("does-not-exist")
        #expect(throws: VideoMedia.Failure.notAVideo) {
            _ = try VideoPlaybackFile.prepare(source: missing, declaredMime: "video/mp4", declaredFileName: "missing.mp4")
        }
    }
}
