// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization

/// Materializes a safe, extension-bearing local URL for `QLPreviewController` and `AVPlayer` when
/// originals are stored under extensionless content-addressed paths (`<sha256>-<index>`).
///
/// Security invariants:
/// - Only extensions from an explicit safe non-executable allowlist are ever materialized.
/// - Target paths always live directly inside a private `0700` temporary directory under a fixed
///   stem (`preview.<ext>` or `preview`), preventing any path traversal from untrusted filenames.
/// - Hardlinks (`linkItem`) avoid duplicating large files on the same volume, falling back to copy
///   only across filesystems; `cleanup()` removes only the temporary directory, never `source`.
public struct MediaPreviewFile: Sendable, Equatable {
    public enum Failure: Error, Sendable, Equatable {
        case missingFile
    }

    /// Strict lowercase ASCII alphanumeric allowlist of non-executable media and document extensions.
    public static let safeExtensions: Set<String> = [
        // Video
        "mp4", "mov", "m4v", "3gp", "3g2", "webm", "mkv", "avi",
        // Audio
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "caf", "aiff", "aif",
        // Images
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tiff", "tif", "ico",
        // Safe previewable documents & archives
        "pdf", "txt", "md", "csv", "tsv", "json", "rtf", "rtfd",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "pages", "numbers", "key", "odt", "ods", "odp",
        "epub", "ics", "vcf", "zip",
    ]

    private static let zipContainerExtensions: Set<String> = [
        "docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "pages", "numbers", "key", "zip",
    ]

    private static let audioOnlyMP4Brands: Set<String> = [
        "M4A ", "m4a ", "M4B ", "m4b ", "M4P ", "m4p ", "f4a ", "F4A ", "f4b ", "F4B ",
    ]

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

    /// Extracts a validated safe extension from the final basename of `name`, rejecting traversal
    /// segments, control/bidi characters, non-alphanumeric suffixes, and executable extensions.
    public static func safeExtension(fromFileName name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let cleaned = stripUnsafeScalars(name)
        let lastComponent = cleaned
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? ""
        guard !lastComponent.isEmpty, lastComponent != ".", lastComponent != ".." else { return nil }
        let ext = (lastComponent as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, isSafeExtension(ext) else { return nil }
        return ext
    }

    /// Validates that `ext` is purely lowercase ASCII alphanumeric and inside `safeExtensions`.
    public static func isSafeExtension(_ ext: String) -> Bool {
        guard !ext.isEmpty, ext.utf8.count <= 8 else { return false }
        let allAlphaNum = ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        return allAlphaNum && safeExtensions.contains(ext)
    }

    /// Maps an allowlisted MIME type to its canonical safe file extension.
    public static func extensionForMime(_ mime: String?) -> String? {
        guard let lowered = mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lowered.isEmpty else {
            return nil
        }
        let base = lowered.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? lowered
        switch base {
        // Video
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-m4v", "video/m4v": return "m4v"
        case "video/3gpp": return "3gp"
        case "video/3gpp2": return "3g2"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        case "video/x-msvideo", "video/avi": return "avi"
        // Audio
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "audio/aac", "audio/x-aac": return "aac"
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/x-caf", "audio/caf": return "caf"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        // Images
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "image/heif": return "heif"
        case "image/avif": return "avif"
        case "image/bmp": return "bmp"
        case "image/tiff": return "tiff"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ico"
        // Safe documents & archives
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        case "text/markdown", "text/x-markdown": return "md"
        case "text/csv": return "csv"
        case "text/tab-separated-values": return "tsv"
        case "application/json", "text/json": return "json"
        case "application/rtf", "text/rtf": return "rtf"
        case "application/msword": return "doc"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return "docx"
        case "application/vnd.ms-excel": return "xls"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return "xlsx"
        case "application/vnd.ms-powerpoint": return "ppt"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return "pptx"
        case "application/vnd.apple.pages": return "pages"
        case "application/vnd.apple.numbers": return "numbers"
        case "application/vnd.apple.keynote": return "key"
        case "application/vnd.oasis.opendocument.text": return "odt"
        case "application/vnd.oasis.opendocument.spreadsheet": return "ods"
        case "application/vnd.oasis.opendocument.presentation": return "odp"
        case "application/epub+zip": return "epub"
        case "text/calendar": return "ics"
        case "text/vcard", "text/x-vcard": return "vcf"
        case "application/zip", "application/x-zip-compressed": return "zip"
        default: return nil
        }
    }

    /// Sniffs a safe extension from header magic bytes (taking precedence over untrusted MIME/filenames).
    public static func sniffedExtension(of header: Data, declaredMime: String? = nil, declaredFileName: String? = nil) -> String? {
        let fileExt = safeExtension(fromFileName: declaredFileName)
        let mimeExt = extensionForMime(declaredMime)
        switch MediaSniffer.format(of: header) {
        case .jpeg: return fileExt == "jpeg" ? "jpeg" : "jpg"
        case .png: return "png"
        case .gif: return "gif"
        case .webp: return "webp"
        case .heic: return fileExt == "heif" || mimeExt == "heif" ? "heif" : "heic"
        case .avif: return "avif"
        case .quicktime: return "mov"
        case .mp4:
            if let fileExt, ["m4v", "3gp", "3g2"].contains(fileExt) { return fileExt }
            if let mimeExt, ["m4v", "3gp", "3g2"].contains(mimeExt) { return mimeExt }
            return "mp4"
        case .unknown:
            break
        }

        let bytes = [UInt8](header.prefix(64))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + prefix.count && Array(bytes[offset..<(offset + prefix.count)]) == prefix
        }
        if starts(Array("%PDF-".utf8)) { return "pdf" }
        // Audio containers & frames
        if starts(Array("ID3".utf8)) { return "mp3" }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xE6) == 0xE2 { return "mp3" }
        if starts(Array("ftyp".utf8), at: 4), bytes.count >= 12 {
            let major = String(decoding: bytes[8..<12], as: UTF8.self)
            if audioOnlyMP4Brands.contains(major) { return "m4a" }
        }
        if starts(Array("RIFF".utf8)), starts(Array("WAVE".utf8), at: 8) { return "wav" }
        if starts(Array("fLaC".utf8)) { return "flac" }
        if starts(Array("OggS".utf8)) {
            if fileExt == "opus" || mimeExt == "opus" { return "opus" }
            return "ogg"
        }
        if starts(Array("caff".utf8)) { return "caf" }
        if starts(Array("FORM".utf8)), starts(Array("AIFF".utf8), at: 8) { return "aiff" }
        // Supplemental video containers (EBML / AVI / legacy QuickTime atoms)
        if let supplemental = MediaSniffer.supplementalVideoExtension(of: header) {
            if supplemental == "webm", fileExt == "mkv" || mimeExt == "mkv" { return "mkv" }
            return supplemental
        }
        // ZIP-based containers (preserve OOXML/ODF/EPUB/iWork when declared)
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) {
            if let mimeExt, zipContainerExtensions.contains(mimeExt) { return mimeExt }
            if let fileExt, zipContainerExtensions.contains(fileExt) { return fileExt }
            return "zip"
        }
        return nil
    }

    /// Resolves a validated safe extension for an in-memory blob using magic bytes, MIME, and filename.
    public static func resolvedExtension(forData data: Data, declaredMime: String? = nil, declaredFileName: String? = nil) -> String? {
        if let sniffed = sniffedExtension(of: data, declaredMime: declaredMime, declaredFileName: declaredFileName) {
            return sniffed
        }
        if let mimeExt = extensionForMime(declaredMime) { return mimeExt }
        return safeExtension(fromFileName: declaredFileName)
    }

    /// Resolves a validated safe extension for a file on disk using magic bytes, MIME, filename, and source URL.
    public static func resolvedExtension(for source: URL, declaredMime: String? = nil, declaredFileName: String? = nil) -> String? {
        if let handle = try? FileHandle(forReadingFrom: source) {
            defer { try? handle.close() }
            if let header = try? handle.read(upToCount: 64), !header.isEmpty,
               let sniffed = sniffedExtension(of: header, declaredMime: declaredMime, declaredFileName: declaredFileName) {
                return sniffed
            }
        }
        if let mimeExt = extensionForMime(declaredMime) { return mimeExt }
        if let fileExt = safeExtension(fromFileName: declaredFileName) { return fileExt }
        return safeExtension(fromFileName: source.lastPathComponent)
    }

    /// Materializes a readable URL suitable for `QLPreviewController` / `AVPlayer`.
    /// - Reuses `source` directly when it already carries the matching safe extension (or when no safe
    ///   extension applies and `source` has no unsafe extension).
    /// - Otherwise creates a private `0700` directory under `previewRoot` (default `temporaryDirectory`)
    ///   and hardlinks (falling back to copying) `source` to `preview.<ext>` (or extensionless `preview`
    ///   if `source` carried an unsafe extension such as `.sh` or `.command`).
    public static func prepare(
        source: URL,
        declaredMime: String? = nil,
        declaredFileName: String? = nil,
        previewRoot: URL? = nil
    ) throws -> MediaPreviewFile {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw Failure.missingFile
        }
        let resolved = resolvedExtension(for: source, declaredMime: declaredMime, declaredFileName: declaredFileName)
        let sourceExt = source.pathExtension.lowercased()
        if let resolved {
            if sourceExt == resolved, isSafeExtension(sourceExt) {
                return MediaPreviewFile(url: source, temporaryDirectory: nil)
            }
        } else if sourceExt.isEmpty {
            return MediaPreviewFile(url: source, temporaryDirectory: nil)
        }

        let root = (previewRoot ?? FileManager.default.temporaryDirectory).standardizedFileURL
        let tempDir = root.appendingPathComponent("ramflux-media-preview-" + UUID().uuidString, isDirectory: true)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUnlessOpen, .posixPermissions: 0o700]
        #else
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #endif
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: attributes)
        let fileName = resolved.map { "preview.\($0)" } ?? "preview"
        let target = tempDir.appendingPathComponent(fileName, isDirectory: false)
        guard target.standardizedFileURL.deletingLastPathComponent() == tempDir.standardizedFileURL else {
            try? FileManager.default.removeItem(at: tempDir)
            throw Failure.missingFile
        }
        do {
            do {
                try FileManager.default.linkItem(at: source, to: target)
            } catch {
                try FileManager.default.copyItem(at: source, to: target)
            }
            return MediaPreviewFile(url: target, temporaryDirectory: tempDir)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    /// Produces a safe single-component filename (for local downloads or sharing) with zero traversal
    /// and zero executable extensions, appending `resolvedExtension` when missing or stripped.
    public static func safeFileName(rawName: String, resolvedExtension ext: String?, fallbackStem: String = "attachment") -> String {
        let cleaned = stripUnsafeScalars(rawName)
        var lastComponent = cleaned
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? ""
        lastComponent = lastComponent.replacingOccurrences(of: ":", with: "")
        while lastComponent.hasPrefix(".") { lastComponent.removeFirst() }
        if lastComponent.isEmpty || lastComponent == "." || lastComponent == ".." {
            lastComponent = fallbackStem
        }
        let rawExt = (lastComponent as NSString).pathExtension.lowercased()
        let stem: String
        let finalExt: String?
        if rawExt.isEmpty {
            stem = lastComponent
            finalExt = ext.flatMap { isSafeExtension($0) ? $0 : nil }
        } else if isSafeExtension(rawExt) {
            stem = (lastComponent as NSString).deletingPathExtension
            finalExt = rawExt
        } else {
            // Strip any non-allowlisted / executable extension (e.g. `.sh`, `.command`, `.exe`).
            stem = (lastComponent as NSString).deletingPathExtension
            finalExt = ext.flatMap { isSafeExtension($0) ? $0 : nil }
        }
        var safeStem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        while safeStem.hasPrefix(".") { safeStem.removeFirst() }
        if safeStem.isEmpty { safeStem = fallbackStem }
        let suffix = finalExt.map { "." + $0 } ?? ""
        let maxStemBytes = max(1, 200 - suffix.utf8.count)
        while safeStem.utf8.count > maxStemBytes, !safeStem.isEmpty { safeStem.removeLast() }
        if safeStem.isEmpty { safeStem = fallbackStem }
        return safeStem + suffix
    }

    private static func stripUnsafeScalars(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && !(0x202A...0x202E).contains(scalar.value)
                && !(0x2066...0x2069).contains(scalar.value)
                && scalar.value != 0x200E && scalar.value != 0x200F && scalar.value != 0x061C
        }))
    }
}

/// Thread-safe lease owning a `MediaPreviewFile` so active viewers keep their backing URL readable
/// while open and always delete any temporary link directory on replacement, teardown, or deinit.
public final class MediaPreviewLease: Sendable {
    private let current = Mutex<MediaPreviewFile?>(nil)

    public init() {}

    public var file: MediaPreviewFile? { current.withLock { $0 } }
    public var url: URL? { current.withLock { $0?.url } }

    public func replace(with next: MediaPreviewFile?) {
        let previous = current.withLock { slot -> MediaPreviewFile? in
            let old = slot
            slot = next
            return old
        }
        previous?.cleanup()
    }

    public func release() { replace(with: nil) }

    deinit { release() }
}
