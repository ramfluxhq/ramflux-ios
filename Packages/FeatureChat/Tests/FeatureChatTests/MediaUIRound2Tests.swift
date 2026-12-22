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
}
