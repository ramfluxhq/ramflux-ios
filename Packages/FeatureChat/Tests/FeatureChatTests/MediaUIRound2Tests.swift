// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import RFDesign
@testable import AppData
@testable import FeatureChat

/// UI round 2 of the media review: the delete confirmations, the received-file states and the
/// label of a cancelled issued send.
@MainActor
struct MediaUIRound2Tests {
    private static let en = Locale(identifier: "en")
    private static let zh = Locale(identifier: "zh-CN")

    @Test func deleteConfirmationHasItsOwnTitleAndBodyPerScope() {
        let everyone = MessageDeleteConfirmation.copyKeys(for: .everyone)
        let mine = MessageDeleteConfirmation.copyKeys(for: .local)
        #expect(everyone.heading != mine.heading); #expect(everyone.fact != mine.fact); #expect(everyone.summary != mine.summary)
        for locale in [Self.en, Self.zh] {
            let titles = [everyone, mine].map { FeatureChatStrings.text($0.heading, locale: locale) }
            #expect(titles[0] != titles[1])
            for keys in [everyone.heading, everyone.fact, everyone.summary, mine.heading, mine.fact, mine.summary] { #expect(FeatureChatStrings.text(keys, locale: locale) != keys) }
        }
        #expect(FeatureChatStrings.text(everyone.heading, locale: Self.en) == "Delete for everyone?")
        #expect(FeatureChatStrings.text(everyone.heading, locale: Self.zh) == "要为所有人删除吗？")
        #expect(FeatureChatStrings.text(mine.heading, locale: Self.en) == "Delete from your own devices?")
        // A delete for everyone never carries the local-only title.
        #expect(everyone.heading != "chat.delete.mine.heading")
    }

    @Test func receivedFileStatesAreDistinct() {
        let states: [MediaTransferState] = [.idle, .downloading, .ready(URL(fileURLWithPath: "/dev/null")), .failed(.offline, retryable: true)]
        #expect(Set(states.map(MediaAttachmentView.fileGlyph)).count == 4, "every state has its own glyph (downloading also shows a spinner)")
        #expect(MediaAttachmentView.fileGlyph(.idle) == "download")
        #expect(MediaAttachmentView.fileGlyph(.ready(URL(fileURLWithPath: "/dev/null"))) == "file-check")
        #expect(MediaAttachmentView.fileAction(.idle)?.labelKey == "chat.media.download")
        #expect(MediaAttachmentView.fileAction(.downloading)?.cancels == true)
        #expect(MediaAttachmentView.fileAction(.failed(.offline, retryable: true))?.labelKey == "chat.outbox.retry")
        #expect(MediaAttachmentView.fileAction(.failed(.offline, retryable: false)) == nil)
        #expect(MediaAttachmentView.fileAction(.ready(URL(fileURLWithPath: "/dev/null")))?.labelKey == "chat.media.openFile")
        #expect(MediaAttachmentView.fileAction(.expired) == nil); #expect(MediaAttachmentView.fileAction(.removed) == nil)
        for locale in [Self.en, Self.zh] {
            for key in ["chat.media.download", "chat.outbox.cancel", "chat.outbox.retry", "chat.media.openFile"] { #expect(FeatureChatStrings.text(key, locale: locale) != key) }
        }
        #expect(FeatureChatStrings.text("chat.media.openFile", locale: Self.zh) == "打开")
    }

    @Test func notDownloadedFileShowsTypeAndSizeWithoutTheDownloadWord() {
        let file = AttachmentRecord(id: "f#0", name: "Quarterly report.pdf", mime: "application/pdf", messageID: "f", index: 0, size: 1_250_000)
        let unsized = AttachmentRecord(id: "f#1", name: "Quarterly report.pdf", mime: "application/pdf", messageID: "f", index: 1, size: nil)
        for locale in [Self.en, Self.zh] {
            let idle = ChatMediaText.fileMeta(file, state: .idle, locale: locale)
            #expect(idle.contains("PDF"))
            #expect(idle.contains("MB") || idle.contains("1.2"))
            #expect(ChatMediaText.fileMeta(unsized, state: .idle, locale: locale) == "PDF")
            for text in [idle, ChatMediaText.fileMeta(unsized, state: .idle, locale: locale)] {
                #expect(!text.contains(FeatureChatStrings.text("chat.media.download", locale: locale)))
            }
        }
    }

    @Test func issuedCancelledSendNeverReadsCancelled() {
        let upload = MediaUpload(file: URL(fileURLWithPath: "/dev/null"), fileName: "a.jpg", mime: "image/jpeg")
        let issued = OutboxEntry(operationID: "c", text: "", created: 1, state: .cancelled, media: [upload], prepareIDs: ["prepare-1"])
        let pending = OutboxEntry(operationID: "c", text: "", created: 1, state: .cancelled, media: [upload])
        #expect(issued.notSentAfterIssue)
        #expect(OutboxBubble.cancelledKey(issued) == "chat.media.sendStopped")
        #expect(OutboxBubble.cancelledKey(pending) == "chat.outbox.cancelled")
        for locale in [Self.en, Self.zh] {
            let cancelled = FeatureChatStrings.text("chat.outbox.cancelled", locale: locale)
            #expect(FeatureChatStrings.text(OutboxBubble.cancelledKey(issued), locale: locale) != cancelled)
        }
        #expect(FeatureChatStrings.text("chat.outbox.failed", locale: Self.en) == "Not sent")
    }

    @Test func mediaDraftTileClipsLandscapeImageStrictlyInsideGridPadding() throws {
        // Synthesize a wide 4:1 landscape bright-red image to prove aspect-fill never expands past the cell's leading edge.
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            Issue.record("failed to allocate CGContext"); return
        }
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        let redLandscape = try #require(ctx.makeImage())

        let theme = RFTheme.light
        let pad = theme.gap
        let view = LazyVGrid(columns: [GridItem(.adaptive(minimum: ChatMediaText.albumCell), spacing: theme.gap / 2)], spacing: theme.gap / 2) {
            MediaDraftTile(removeLabel: "Remove", onRemove: {}) {
                Image(decorative: redLandscape, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .padding(pad)
        .frame(width: 393, alignment: .topLeading)
        .background(Color.white)
        .environment(\.rfTheme, theme)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        renderer.isOpaque = true
        let rendered = try #require(renderer.cgImage)

        let width = rendered.width
        let height = rendered.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let readCtx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("failed to allocate readback CGContext"); return
        }
        readCtx.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))

        func isRed(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return rgba[offset] > 200 && rgba[offset + 1] < 60 && rgba[offset + 2] < 60
        }

        let padPx = Int(pad.rounded(.down))
        #expect(padPx >= 8)

        // Positive control: the interior center of the first grid cell contains the red landscape photo.
        let cellCenterX = padPx + 45
        let cellCenterY = padPx + 45
        #expect(isRed(cellCenterX, cellCenterY), "expected landscape photo to render inside its square grid cell")

        // Leading-edge clipping invariant: zero red pixels may bleed into the left padding gutter [0 ..< padPx].
        var leakedLeftPixels = 0
        for y in 0..<height {
            for x in 0..<padPx where isRed(x, y) {
                leakedLeftPixels += 1
            }
        }
        #expect(leakedLeftPixels == 0, "landscape thumbnail overflowed into leading padding (leaked \(leakedLeftPixels) px)")

        // Top-left rounded corner invariant: the exact outer corner pixel of the cell is clipped by radius_md.
        #expect(!isRed(padPx, padPx), "expected top-left corner of draft tile to stay rounded")

        // Negative control: an unbounded ZStack wrapping the same 4:1 aspect-fill image overflows into the leading gutter.
        let unbounded = LazyVGrid(columns: [GridItem(.adaptive(minimum: ChatMediaText.albumCell), spacing: theme.gap / 2)], spacing: theme.gap / 2) {
            ZStack(alignment: .topTrailing) {
                Image(decorative: redLandscape, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius_md))
        }
        .padding(pad)
        .frame(width: 393, alignment: .topLeading)
        .background(Color.white)
        .environment(\.rfTheme, theme)

        let badRenderer = ImageRenderer(content: unbounded)
        badRenderer.scale = 1
        badRenderer.isOpaque = true
        let badRendered = try #require(badRenderer.cgImage)
        var badRGBA = [UInt8](repeating: 0, count: badRendered.width * badRendered.height * 4)
        guard let badCtx = CGContext(
            data: &badRGBA,
            width: badRendered.width,
            height: badRendered.height,
            bitsPerComponent: 8,
            bytesPerRow: badRendered.width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("failed to allocate negative-control CGContext"); return
        }
        badCtx.draw(badRendered, in: CGRect(x: 0, y: 0, width: badRendered.width, height: badRendered.height))
        var unboundedLeakedLeft = 0
        for y in 0..<badRendered.height {
            for x in 0..<padPx {
                let offset = (y * badRendered.width + x) * 4
                if badRGBA[offset] > 200 && badRGBA[offset + 1] < 60 && badRGBA[offset + 2] < 60 {
                    unboundedLeakedLeft += 1
                }
            }
        }
        #expect(unboundedLeakedLeft > 0, "negative control expected unbounded aspect-fill ZStack to overflow leading padding")
    }

    @Test func quickLookSheetRendersThemedHeaderWithDoneButtonAndSanitizesTitle() throws {
        // Preferred attachment name overrides hashed/UUID temp filenames, falls back to lastPathComponent, and strips bidi overrides.
        let hashedURL = URL(fileURLWithPath: "/tmp/9f86d081884c7d65-0")
        let pdfURL = URL(fileURLWithPath: "/tmp/Quarterly report.pdf")
        #expect(QuickLookSheet.displayTitle(for: hashedURL, preferred: "Quarterly report.pdf") == "Quarterly report.pdf")
        #expect(QuickLookSheet.displayTitle(for: pdfURL, preferred: nil) == "Quarterly report.pdf")
        #expect(QuickLookSheet.displayTitle(for: pdfURL, preferred: "   ") == "Quarterly report.pdf")
        let sanitized = QuickLookSheet.displayTitle(for: pdfURL, preferred: "re\u{202E}fdp.exe")
        #expect(!sanitized.contains("\u{202E}"))
        #expect(sanitized == "refdp.exe")

        // Close/Done header button copy exists across all 6 shipped beta locales.
        for code in ["en", "zh-CN", "zh-Hant", "ja", "ko", "es"] {
            let localized = FeatureChatStrings.text("chat.details.close", locale: Locale(identifier: code))
            #expect(!localized.isEmpty && localized != "chat.details.close", "missing chat.details.close for \(code)")
        }

        // Render QuickLookSheet in both light and dark themes and verify themed background + visible top header.
        let cs = CGColorSpaceCreateDeviceRGB()
        func render(_ theme: RFTheme) throws -> ([UInt8], Int, Int) {
            let sheet = QuickLookSheet(file: pdfURL, title: "Quarterly report.pdf", onClose: {})
                .frame(width: 393, height: 320)
                .environment(\.rfTheme, theme)
                .environment(\.locale, Self.en)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 1
            renderer.isOpaque = true
            let cg = try #require(renderer.cgImage)
            var rgba = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            guard let ctx = CGContext(
                data: &rgba,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                Issue.record("failed to allocate readback CGContext")
                return ([], 0, 0)
            }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return (rgba, cg.width, cg.height)
        }

        for (name, theme, expectDarkBody) in [("light", RFDesign.light, false), ("dark", RFDesign.dark, true)] {
            let (rgba, width, height) = try render(theme)
            #expect(width == 393 && height == 320)

            // Sample body pixel below the 60 pt header bar to prove RFPage/theme.bg fills the sheet.
            let bodyOffset = (200 * width + 196) * 4
            let bgR = rgba[bodyOffset], bgG = rgba[bodyOffset + 1], bgB = rgba[bodyOffset + 2]
            if expectDarkBody {
                // Negative control against stark white flash in dark mode.
                #expect(bgR < 60 && bgG < 60 && bgB < 60, "expected dark theme.bg in QuickLookSheet body, got (\(bgR),\(bgG),\(bgB))")
            } else {
                #expect(bgR > 220 && bgG > 220 && bgB > 220, "expected light theme.bg in QuickLookSheet body, got (\(bgR),\(bgG),\(bgB))")
            }

            // Positive control: the top KitPageHeader strip (0..<60) renders visible title and trailing Done action pixels.
            var leadingInk = 0
            var trailingInk = 0
            let headerHeight = Int(KitMetrics.header)
            for y in 0..<headerHeight {
                for x in 0..<width {
                    let o = (y * width + x) * 4
                    let diff = abs(Int(rgba[o]) - Int(bgR)) + abs(Int(rgba[o + 1]) - Int(bgG)) + abs(Int(rgba[o + 2]) - Int(bgB))
                    if diff > 45 {
                        if x < width / 2 { leadingInk += 1 }
                        if x > (width * 2) / 3 { trailingInk += 1 }
                    }
                }
            }
            #expect(leadingInk > 40, "expected visible document title in \(name) QuickLookSheet header")
            #expect(trailingInk > 20, "expected visible trailing Done button in \(name) QuickLookSheet header")
        }
    }

    @Test func quickLookPreparedItemMaterializesSafeExtensionReusesActiveLeaseAndBlocksUnsafeNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ql-prepared-" + UUID().uuidString, isDirectory: true)
        let previewRoot = root.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pdfBytes = Data("%PDF-1.4\n%%EOF\n".utf8)
        let cachePDF = root.appendingPathComponent("9f86d081884c7d65-0")
        try pdfBytes.write(to: cachePDF)

        let prepared = QuickLookPreparedItem(previewRoot: previewRoot)
        let firstURL = prepared.url(for: cachePDF, mime: "application/pdf", fileName: "Quarterly report.pdf")
        let firstDir = try #require(prepared.currentTemporaryDirectory)
        #expect(firstURL.pathExtension == "pdf")
        #expect(try Data(contentsOf: firstURL) == pdfBytes)

        // Identical inputs reuse the live URL without deleting the active viewer file.
        let sameURL = prepared.url(for: cachePDF, mime: "application/pdf", fileName: "Quarterly report.pdf")
        #expect(sameURL == firstURL)
        #expect(FileManager.default.fileExists(atPath: firstURL.path))

        // Negative control: switching to an unsafe executable filename cleans up the old temp dir and never produces .sh/.command.
        let binSource = root.appendingPathComponent("deadbeef-0")
        try Data([0x01, 0x02, 0x03, 0x04]).write(to: binSource)
        let unsafeURL = prepared.url(for: binSource, mime: "application/octet-stream", fileName: "../../evil.sh")
        #expect(!FileManager.default.fileExists(atPath: firstDir.path))
        #expect(unsafeURL.pathExtension.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cachePDF.path))

        prepared.release()
        #expect(prepared.currentTemporaryDirectory == nil)
    }
}
