// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import ImageIO
import CoreGraphics
import AVFoundation
import UniformTypeIdentifiers

/// What the sender attaches to an upload so the recipient can draw the bubble before downloading:
/// the pixel size that is sent, the duration of a video, whether an image is
/// animated, and a small JPEG preview. Everything is derived from the sender's own staged file on
/// this device; nothing here reads a received file.
public struct ExtractedMetadata: Sendable, Equatable, CustomStringConvertible {
    public struct Thumbnail: Sendable, Equatable {
        public let width: Int
        public let height: Int
        /// Baseline JPEG, at most `MediaMetadataExtractor.thumbnailBytes` bytes, no metadata.
        public let jpeg: Data
    }
    public var description: String { "ExtractedMetadata(<redacted>)" }
    public let width: Int?
    public let height: Int?
    public let durationMs: UInt64?
    public let animated: Bool?
    public let thumbnail: Thumbnail?
    public init(width: Int?, height: Int?, durationMs: UInt64? = nil, animated: Bool? = nil, thumbnail: Thumbnail? = nil) {
        self.width = width; self.height = height; self.durationMs = durationMs; self.animated = animated; self.thumbnail = thumbnail
    }
}

public enum MediaMetadataExtractor {
    /// Long edge of the preview the message carries.
    public static let thumbnailEdge = 320
    /// The SDK refuses a larger preview (`attachment.prepare.finish`).
    public static let thumbnailBytes = 16_384
    /// The video frame used for the poster: half a second in avoids a black first frame.
    public static let posterTime: Double = 0.5

    /// A still or animated image: the pixel size from the header and a preview of the first frame.
    public static func image(file: URL, animated: Bool) -> ExtractedMetadata? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let header = MediaSniffer.header(source) else { return nil }
        let frame = ImagePipeline.downsample(source, maxPixel: thumbnailEdge)
        return ExtractedMetadata(width: header.width, height: header.height, animated: animated, thumbnail: frame.flatMap(thumbnail))
    }

    /// A transcoded video: the displayed pixel size (track transform applied), the duration and a
    /// poster preview.
    public static func video(file: URL) async -> ExtractedMetadata? {
        guard let prepared = try? VideoPlaybackFile.prepare(source: file) else { return nil }
        defer { prepared.cleanup() }
        let asset = AVURLAsset(url: prepared.url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) else { return nil }
        let shown = natural.applying(transform)
        let width = Int(abs(shown.width).rounded()), height = Int(abs(shown.height).rounded())
        let poster = await VideoMedia.poster(file: prepared.url, maxPixel: thumbnailEdge, at: min(posterTime, duration / 2))
        return ExtractedMetadata(width: width > 0 ? width : nil, height: height > 0 ? height : nil, durationMs: UInt64((duration * 1_000).rounded()),
                                 thumbnail: poster.flatMap { thumbnail($0.image) })
    }

    /// A baseline JPEG of `image` with the long edge at most 320 px and at most 16,384 bytes:
    /// the quality steps down first, then the size. Nil when even the smallest step is too large.
    public static func thumbnail(_ image: CGImage) -> ExtractedMetadata.Thumbnail? {
        for edge in [thumbnailEdge, 240, 160, 96] {
            guard let scaled = redraw(image, maxEdge: edge) else { return nil }
            for quality in [0.7, 0.6, 0.5, 0.4, 0.3] {
                if let data = jpeg(scaled, quality: quality), data.count <= thumbnailBytes {
                    return ExtractedMetadata.Thumbnail(width: scaled.width, height: scaled.height, jpeg: data)
                }
            }
        }
        return nil
    }

    /// Draws into an opaque sRGB bitmap so the JPEG has three components and no alpha.
    private static func redraw(_ image: CGImage, maxEdge: Int) -> CGImage? {
        let long = max(image.width, image.height)
        guard long > 0 else { return nil }
        let scale = min(1, Double(maxEdge) / Double(long))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Pixels and quality only. ImageIO still writes small EXIF and IPTC segments of its own (pixel
    /// size, colour space); they are removed so the preview carries no metadata segment at all.
    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { return nil }
        return withoutMetadataSegments(data as Data)
    }

    /// Drops APP1-APP15 and comment segments before the first scan; everything else is copied as is.
    /// Nil for a stream that does not parse.
    static func withoutMetadataSegments(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var out: [UInt8] = [0xFF, 0xD8]
        var index = 2
        while index + 4 <= bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xDA { out.append(contentsOf: bytes[index...]); return Data(out) }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 2, index + 2 + length <= bytes.count else { return nil }
            if !((0xE1...0xEF).contains(marker) || marker == 0xFE) { out.append(contentsOf: bytes[index..<index + 2 + length]) }
            index += 2 + length
        }
        return nil
    }
}
