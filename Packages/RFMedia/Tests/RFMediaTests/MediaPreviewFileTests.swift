// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import RFMedia

@Suite struct MediaPreviewFileTests {
    @Test func extensionlessCacheFilesMaterializeSafeExtensionsWithExactBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-preview-pos-" + UUID().uuidString, isDirectory: true)
        let previewRoot = root.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Positive control 1: extensionless PDF (<sha256>-0) with application/pdf produces readable .pdf with exact bytes.
        let pdfSource = root.appendingPathComponent("9f86d081884c7d65-0")
        let pdfBytes = Data("%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n".utf8)
        try pdfBytes.write(to: pdfSource)
        let preparedPDF = try MediaPreviewFile.prepare(source: pdfSource, declaredMime: "application/pdf", declaredFileName: "Quarterly report.pdf", previewRoot: previewRoot)
        defer { preparedPDF.cleanup() }
        #expect(preparedPDF.url.pathExtension == "pdf")
        #expect(preparedPDF.url != pdfSource)
        #expect(preparedPDF.temporaryDirectory != nil)
        #expect(try Data(contentsOf: preparedPDF.url) == pdfBytes)

        // Positive control 2: extensionless MP4 (<sha256>-0) with video/mp4 produces readable .mp4 with exact bytes.
        let mp4Source = root.appendingPathComponent("aabbccddeeff0011-0")
        let mp4Bytes = Data([0x00, 0x00, 0x00, 0x18] + Array("ftypisom".utf8) + [0, 0, 0, 0] + Array("isommp42".utf8))
        try mp4Bytes.write(to: mp4Source)
        let preparedMP4 = try MediaPreviewFile.prepare(source: mp4Source, declaredMime: "video/mp4", declaredFileName: nil, previewRoot: previewRoot)
        defer { preparedMP4.cleanup() }
        #expect(preparedMP4.url.pathExtension == "mp4")
        #expect(try Data(contentsOf: preparedMP4.url) == mp4Bytes)

        // Positive control 3: extensionless audio (audio/mpeg and audio/mp4) & PNG materialize .mp3, .m4a, .png.
        let mp3Source = root.appendingPathComponent("1122334455667788-0")
        let mp3Bytes = Data(Array("ID3".utf8) + [0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        try mp3Bytes.write(to: mp3Source)
        let preparedMP3 = try MediaPreviewFile.prepare(source: mp3Source, declaredMime: "audio/mpeg", declaredFileName: "voice.mp3", previewRoot: previewRoot)
        defer { preparedMP3.cleanup() }
        #expect(preparedMP3.url.pathExtension == "mp3")
        #expect(try Data(contentsOf: preparedMP3.url) == mp3Bytes)

        let m4aSource = root.appendingPathComponent("8877665544332211-0")
        let m4aBytes = Data([0x00, 0x00, 0x00, 0x14] + Array("ftypM4A ".utf8) + [0, 0, 0, 0] + Array("M4A ".utf8))
        try m4aBytes.write(to: m4aSource)
        let preparedM4A = try MediaPreviewFile.prepare(source: m4aSource, declaredMime: "audio/mp4", declaredFileName: nil, previewRoot: previewRoot)
        defer { preparedM4A.cleanup() }
        #expect(preparedM4A.url.pathExtension == "m4a")
        #expect(try Data(contentsOf: preparedM4A.url) == m4aBytes)

        let pngSource = root.appendingPathComponent("deadbeefcafebabe-0")
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        try pngBytes.write(to: pngSource)
        let preparedPNG = try MediaPreviewFile.prepare(source: pngSource, declaredMime: "image/png", declaredFileName: nil, previewRoot: previewRoot)
        defer { preparedPNG.cleanup() }
        #expect(preparedPNG.url.pathExtension == "png")
        #expect(try Data(contentsOf: preparedPNG.url) == pngBytes)

        // Positive control 4: already-extensioned safe file reuses the original URL without a temp directory.
        let safeNamed = root.appendingPathComponent("existing.pdf")
        try pdfBytes.write(to: safeNamed)
        let reused = try MediaPreviewFile.prepare(source: safeNamed, declaredMime: "application/pdf", declaredFileName: "existing.pdf", previewRoot: previewRoot)
        #expect(reused.url == safeNamed)
        #expect(reused.temporaryDirectory == nil)

        // Cleanup removes only the temporary preview directory, never the original cache file.
        let tempDir = try #require(preparedPDF.temporaryDirectory)
        preparedPDF.cleanup()
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(FileManager.default.fileExists(atPath: pdfSource.path))
    }

    @Test func maliciousFilenamesNeverEscapePreviewRootOrProduceExecutableExtensions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-preview-neg-" + UUID().uuidString, isDirectory: true)
        let previewRoot = root.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let unknownBytes = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let cacheSource = root.appendingPathComponent("0123456789abcdef-0")
        try unknownBytes.write(to: cacheSource)

        let maliciousNames = [
            "../../evil.sh",
            "foo/bar.command",
            "../../../tmp/payload.exe",
            "run.mobileconfig",
            "sub\\dir\\exploit.bat",
            "bad.js",
            "index.html",
            "re\u{202E}fdp.sh",
        ]
        for name in maliciousNames {
            #expect(MediaPreviewFile.safeExtension(fromFileName: name) == nil, "unsafe extension accepted for \(name)")
            let prepared = try MediaPreviewFile.prepare(source: cacheSource, declaredMime: "application/octet-stream", declaredFileName: name, previewRoot: previewRoot)
            defer { prepared.cleanup() }
            #expect(prepared.url.pathExtension.isEmpty, "executable extension produced for \(name): \(prepared.url.pathExtension)")
            let safeDownload = MediaPreviewFile.safeFileName(rawName: name, resolvedExtension: nil)
            #expect(!safeDownload.contains("/") && !safeDownload.contains("\\") && !safeDownload.contains(".."))
            #expect((safeDownload as NSString).pathExtension.isEmpty, "unsafe download extension kept for \(name): \(safeDownload)")
        }

        // Negative control 2: PDF magic bytes with malicious traversal filename still stay inside previewRoot as .pdf.
        let pdfBytes = Data("%PDF-1.7\n%%EOF\n".utf8)
        let pdfCache = root.appendingPathComponent("fedcba9876543210-0")
        try pdfBytes.write(to: pdfCache)
        let confined = try MediaPreviewFile.prepare(source: pdfCache, declaredMime: "application/octet-stream", declaredFileName: "../../evil.sh", previewRoot: previewRoot)
        defer { confined.cleanup() }
        #expect(confined.url.pathExtension == "pdf")
        #expect(confined.url.standardizedFileURL.path.hasPrefix(previewRoot.standardizedFileURL.path + "/"))
        #expect(try Data(contentsOf: confined.url) == pdfBytes)

        // Negative control 3: source file on disk carrying an executable extension (.sh / .command) is stripped to extensionless inside previewRoot.
        for badExt in ["sh", "command"] {
            let badSource = root.appendingPathComponent("script.\(badExt)")
            try Data("#!/bin/sh\necho hi\n".utf8).write(to: badSource)
            let stripped = try MediaPreviewFile.prepare(source: badSource, declaredMime: nil, declaredFileName: "foo/bar.\(badExt)", previewRoot: previewRoot)
            defer { stripped.cleanup() }
            #expect(stripped.url.pathExtension.isEmpty)
            #expect(stripped.url.standardizedFileURL.path.hasPrefix(previewRoot.standardizedFileURL.path + "/"))
            #expect(stripped.temporaryDirectory != nil)
        }
    }

    @Test func mediaPreviewLeasePreservesActiveFileUntilReleaseOrReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rf-preview-lease-" + UUID().uuidString, isDirectory: true)
        let previewRoot = root.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pdfSource = root.appendingPathComponent("lease-0")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfSource)
        let first = try MediaPreviewFile.prepare(source: pdfSource, declaredMime: "application/pdf", previewRoot: previewRoot)
        let firstDir = try #require(first.temporaryDirectory)

        let lease = MediaPreviewLease()
        lease.replace(with: first)
        #expect(lease.url == first.url)
        #expect(FileManager.default.fileExists(atPath: first.url.path))

        lease.release()
        #expect(lease.url == nil)
        #expect(!FileManager.default.fileExists(atPath: firstDir.path))
        #expect(FileManager.default.fileExists(atPath: pdfSource.path))
    }
}
