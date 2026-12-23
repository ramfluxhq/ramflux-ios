// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AVFoundation
import CoreGraphics

/// A local video file URL guaranteed to carry a recognized video extension for `AVURLAsset` / `AVPlayer`
/// (which reject extensionless cache files on iOS). Call `cleanup()` on viewer dismiss or teardown.
public struct VideoPlaybackFile: Sendable, Equatable {
    public static let recognizedExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "3g2", "webm", "mkv"]
    public let url: URL
    public let temporaryDirectory: URL?

    public init(url: URL, temporaryDirectory: URL? = nil) {
        self.url = url
        self.temporaryDirectory = temporaryDirectory
    }

    public func cleanup() {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    /// Resolves a safe video path extension from file magic bytes first, then declared MIME/filename.
    /// Returns `nil` for non-video images, known document/text bytes, or unrecognized non-video files.
    public static func resolvedExtension(for source: URL, declaredMime: String? = nil, declaredFileName: String? = nil) -> String? {
        let sniffed = MediaSniffer.format(of: source)
        if sniffed.isImage { return nil }
        let fileExt = Self.normalizedExtension(declaredFileName) ?? Self.normalizedExtension(source.lastPathComponent)
        switch sniffed {
        case .quicktime:
            return "mov"
        case .mp4:
            if fileExt == "m4v" { return "m4v" }
            if fileExt == "3gp" || fileExt == "3g2" { return fileExt }
            return "mp4"
        case .unknown:
            guard !MediaSniffer.isKnownNonVideoDocument(of: source) else { return nil }
            if let supplemental = MediaSniffer.supplementalVideoExtension(of: source) {
                if let fileExt, recognizedExtensions.contains(fileExt) { return fileExt }
                return supplemental
            }
            if let mimeExt = Self.extensionForMime(declaredMime) { return mimeExt }
            if let fileExt, recognizedExtensions.contains(fileExt) { return fileExt }
            return nil
        default:
            return nil
        }
    }

    /// Materializes a playable local URL carrying a valid video extension.
    /// Reuses `source` directly when it already carries the matching extension; otherwise creates a
    /// private temporary directory (`0700`) and hardlinks (falling back to copying) `source` into it.
    public static func prepare(source: URL, declaredMime: String? = nil, declaredFileName: String? = nil) throws -> VideoPlaybackFile {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw VideoMedia.Failure.notAVideo
        }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw VideoMedia.Failure.notAVideo }
        guard let ext = resolvedExtension(for: source, declaredMime: declaredMime, declaredFileName: declaredFileName) else {
            throw VideoMedia.Failure.notAVideo
        }
        if source.pathExtension.lowercased() == ext {
            return VideoPlaybackFile(url: source, temporaryDirectory: nil)
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ramflux-video-play-" + UUID().uuidString, isDirectory: true)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUnlessOpen, .posixPermissions: 0o700]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #endif
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: attributes)
        let target = tempDir.appendingPathComponent("clip").appendingPathExtension(ext)
        do {
            do {
                try FileManager.default.linkItem(at: source, to: target)
            } catch {
                try FileManager.default.copyItem(at: source, to: target)
            }
            return VideoPlaybackFile(url: target, temporaryDirectory: tempDir)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    public static func extensionForMime(_ mime: String?) -> String? {
        guard let lowered = mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lowered.isEmpty else { return nil }
        let base = lowered.split(separator: ";", maxSplits: 1).first.map(String.init) ?? lowered
        switch base {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-m4v", "video/m4v": return "m4v"
        case "video/3gpp": return "3gp"
        case "video/3gpp2": return "3g2"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        default: return base.hasPrefix("video/") ? "mp4" : nil
        }
    }

    private static func normalizedExtension(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}

/// Video for chat (media design 4.3, owner decision O6): sent videos are transcoded on the device
/// to H.264/AAC MP4 with the long edge at most 1,280 px, at most 10 minutes and 200 MB, with no
/// metadata. Received videos are played only after the full download (no streaming); the poster
/// is derived on this device after download, and the duration too when the message carries none.
public enum VideoMedia {
    public static let maxDuration: Double = 600
    public static let maxBytes: Int64 = 200 * 1_048_576
    public enum Failure: Error, Sendable, Equatable { case notAVideo, tooLong, tooLarge, exportFailed }
    public struct Result: Sendable, Equatable {
        public let file: URL
        public let fileName: String
        public let mime: String
        public let duration: Double
    }

    public static func transcode(source: URL, into directory: URL, now: Date = Date()) async throws -> Result {
        let prepared = try VideoPlaybackFile.prepare(source: source, declaredFileName: source.lastPathComponent)
        defer { prepared.cleanup() }
        let asset = AVURLAsset(url: prepared.url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { throw Failure.notAVideo }
        guard duration <= maxDuration else { throw Failure.tooLong }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { throw Failure.exportFailed }
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        export.metadata = []
        export.metadataItemFilter = .forSharing()
        export.shouldOptimizeForNetworkUse = true
        do { try await export.export(to: file, as: .mp4) } catch { try? FileManager.default.removeItem(at: file); throw Failure.exportFailed }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size > 0 else { try? FileManager.default.removeItem(at: file); throw Failure.exportFailed }
        guard size <= maxBytes else { try? FileManager.default.removeItem(at: file); throw Failure.tooLarge }
        return Result(file: file, fileName: ImageNormalizer.name(now, ext: "mp4").replacingOccurrences(of: "IMG_", with: "VID_"), mime: "video/mp4", duration: duration)
    }

    /// A frame (orientation applied; the first one by default) and the duration of a stored video,
    /// off the main thread.
    public static func poster(file: URL, maxPixel: Int, at seconds: Double = 0) async -> (image: CGImage, duration: Double)? {
        guard MediaSniffer.format(of: file).isVideo || MediaSniffer.supplementalVideoExtension(of: file) != nil else { return nil }
        guard let prepared = try? VideoPlaybackFile.prepare(source: file) else { return nil }
        defer { prepared.cleanup() }
        let asset = AVURLAsset(url: prepared.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let image = try? await generator.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image, let duration = try? await asset.load(.duration).seconds, duration.isFinite else { return nil }
        return (image, duration)
    }
}

/// Animated images (GIF, APNG; animated WebP where ImageIO decodes it) play only when allowed:
/// never with Reduce Motion or Low Power Mode, and only under the frame budget.
public enum AnimatedImage {
    public static let frameBudget = 200_000_000
    public static func shouldAnimate(file: URL, reduceMotion: Bool, lowPower: Bool) -> Bool {
        guard !reduceMotion, !lowPower, let header = MediaSniffer.header(of: file), header.frames > 1 else { return false }
        return header.frames * header.width * header.height <= frameBudget
    }
}
