// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import ImageIO

/// Decides the renderer from the bytes, never from the declared type or file name. Only formats
/// the OS decoders handle are rendered inline; everything else is a file.
public enum MediaFormat: String, Sendable, Equatable {
    case jpeg, png, gif, webp, heic, avif, mp4, quicktime, unknown
    public var isImage: Bool { [.jpeg, .png, .gif, .webp, .heic, .avif].contains(self) }
    public var isVideo: Bool { self == .mp4 || self == .quicktime }
    public var videoFileExtension: String? {
        switch self {
        case .mp4: "mp4"
        case .quicktime: "mov"
        default: nil
        }
    }
}

public enum MediaSniffer {
    private static let heicBrands: Set<String> = ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1"]
    private static let avifBrands: Set<String> = ["avif", "avis"]
    private static let audioOnlyBrands: Set<String> = ["M4A ", "m4a ", "M4B ", "m4b ", "M4P ", "m4p ", "f4a ", "F4A ", "f4b ", "F4B "]
    private static let mp4VideoBrands: Set<String> = [
        "isom", "iso2", "iso3", "iso4", "iso5", "iso6",
        "mp41", "mp42", "M4V ", "m4v ", "M4VH", "M4VP",
        "avc1", "hvc1", "hev1", "mp71", "f4v ", "F4V ",
        "dash", "msdh", "msix", "nvr1", "kddi",
    ]
    private static let legacyQuickTimeAtoms: Set<String> = ["moov", "mdat", "wide", "free", "skip", "pnot"]

    private static func isMP4VideoBrand(_ brand: String) -> Bool {
        if mp4VideoBrands.contains(brand) { return true }
        let lowered = brand.lowercased()
        return lowered.hasPrefix("3gp") || lowered.hasPrefix("3g2") || lowered.hasPrefix("3gr") || lowered.hasPrefix("3gs") || lowered.hasPrefix("3ge")
    }

    private static func readHeader(of file: URL, count: Int = 64) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    /// The format from the first bytes of a file.
    public static func format(of header: Data) -> MediaFormat {
        let bytes = [UInt8](header.prefix(64))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool { bytes.count >= offset + prefix.count && Array(bytes[offset..<(offset + prefix.count)]) == prefix }
        if starts([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) { return .gif }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return .webp }
        if starts(Array("ftyp".utf8), at: 4), bytes.count >= 12 {
            let boxSize = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            guard boxSize == 1 || boxSize >= 12 else { return .unknown }
            let major = String(decoding: bytes[8..<12], as: UTF8.self)
            var compatible: [String] = []
            let limit = boxSize == 1 ? bytes.count : min(bytes.count, Int(min(boxSize, 64)))
            var offset = 16
            while offset + 4 <= limit {
                compatible.append(String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self))
                offset += 4
            }
            if avifBrands.contains(major) { return .avif }
            if heicBrands.contains(major) {
                if (major == "mif1" || major == "msf1"), compatible.contains(where: { avifBrands.contains($0) }) { return .avif }
                return .heic
            }
            if audioOnlyBrands.contains(major) { return .unknown }
            if major == "qt  " { return .quicktime }
            if isMP4VideoBrand(major) { return .mp4 }
            if compatible.contains("qt  ") { return .quicktime }
            if compatible.contains(where: isMP4VideoBrand) { return .mp4 }
            return .unknown
        }
        return .unknown
    }
    public static func format(of file: URL) -> MediaFormat {
        guard let data = readHeader(of: file, count: 64) else { return .unknown }
        return format(of: data)
    }

    /// Supplemental container magic check for alternate/legacy video containers not handled as MP4/QuickTime `ftyp`
    /// (legacy QuickTime top-level atoms, WebM/Matroska EBML, and RIFF AVI).
    public static func supplementalVideoExtension(of header: Data) -> String? {
        let bytes = [UInt8](header.prefix(64))
        if bytes.count >= 4, bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 { return "webm" }
        if bytes.count >= 12,
           Array(bytes[0..<4]) == Array("RIFF".utf8),
           Array(bytes[8..<12]) == Array("AVI ".utf8) { return "avi" }
        if bytes.count >= 8 {
            let boxSize = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            let atom = String(decoding: bytes[4..<8], as: UTF8.self)
            if (boxSize == 1 || boxSize >= 8), legacyQuickTimeAtoms.contains(atom) { return "mov" }
        }
        return nil
    }
    public static func supplementalVideoExtension(of file: URL) -> String? {
        guard let data = readHeader(of: file, count: 64) else { return nil }
        return supplementalVideoExtension(of: data)
    }

    /// True when a file header clearly identifies a non-video document (PDF, ZIP, HTML/XML, or plain text)
    /// so MIME/extension fallbacks fail closed instead of treating corrupt or document bytes as video.
    public static func isKnownNonVideoDocument(of header: Data) -> Bool {
        let bytes = [UInt8](header.prefix(64))
        guard !bytes.isEmpty else { return true }
        func starts(_ prefix: [UInt8]) -> Bool { bytes.count >= prefix.count && Array(bytes[0..<prefix.count]) == prefix }
        if starts(Array("%PDF-".utf8)) { return true }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return true }
        // Plain UTF-8 text without control/binary bytes is never a valid binary video stream.
        if let text = String(bytes: bytes, encoding: .utf8) {
            let isPrintableText = text.unicodeScalars.allSatisfy { scalar in
                scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar.value >= 0x20
            }
            if isPrintableText { return true }
        }
        return false
    }
    public static func isKnownNonVideoDocument(of file: URL) -> Bool {
        guard let data = readHeader(of: file, count: 64) else { return true }
        return isKnownNonVideoDocument(of: data)
    }
    /// Pixel size and frame count from the header, without decoding pixels.
    public static func header(of file: URL) -> (width: Int, height: Int, frames: Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return header(source)
    }
    static func header(_ source: CGImageSource) -> (width: Int, height: Int, frames: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height, CGImageSourceGetCount(source))
    }
}
