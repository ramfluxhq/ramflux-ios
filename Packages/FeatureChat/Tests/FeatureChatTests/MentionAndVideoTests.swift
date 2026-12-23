// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import SwiftUI
import Testing
import RFDesign
import RFMedia
@testable import AppData
@testable import FeatureChat

@Suite(.timeLimit(.minutes(1))) @MainActor
struct MentionAndVideoTests {
    private let en = Locale(identifier: "en")

    private func makeRealMP4(in folder: URL, name: String) async throws -> URL {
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
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frameIndex in 0..<5 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            #expect(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer) == kCVReturnSuccess)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, Int32(50 + frameIndex * 30), CVPixelBufferGetBytesPerRow(pixelBuffer) * 64)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        let target = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tempMP4, to: target)
        return target
    }

    private func settle(_ model: ChatViewModel, until: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<250 where !until() { try await Task.sleep(for: .milliseconds(5)) }
        await model.settle()
    }

    // MARK: - Inline @ Mention Autocomplete Positive & Negative Controls

    @Test func activeTokenTriggersAtStartAfterWhitespaceAndNeverInsideEmails() throws {
        // Positive controls: index 0, after space, after newline, and second mention.
        let atStart = try #require(MlsMentionAutocomplete.activeToken(in: "@"))
        #expect(atStart.query == "")
        let atStartQuery = try #require(MlsMentionAutocomplete.activeToken(in: "@ali"))
        #expect(atStartQuery.query == "ali")
        #expect(String("@ali"[atStartQuery.range]) == "@ali")

        let afterSpace = try #require(MlsMentionAutocomplete.activeToken(in: "hello @bot"))
        #expect(afterSpace.query == "bot")
        #expect(String("hello @bot"[afterSpace.range]) == "@bot")

        let afterNewline = try #require(MlsMentionAutocomplete.activeToken(in: "line1\n@chen"))
        #expect(afterNewline.query == "chen")

        let secondMention = try #require(MlsMentionAutocomplete.activeToken(in: "@Alice @bo"))
        #expect(secondMention.query == "bo")
        #expect(String("@Alice @bo"[secondMention.range]) == "@bo")

        // Mid-string cursor editing.
        let midText = "Hi @bo please check"
        let midCursor = midText.index(midText.startIndex, offsetBy: 6) // right after "@bo"
        let midToken = try #require(MlsMentionAutocomplete.activeToken(in: midText, cursor: midCursor))
        #expect(midToken.query == "bo")
        #expect(String(midText[midToken.range]) == "@bo")

        // Negative controls: email addresses, double @@, trailing space/newline, deleted @, empty draft.
        #expect(MlsMentionAutocomplete.activeToken(in: "user@example.com") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "contact user@example.com") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "foo@") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "hello@@al") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "@al ") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "@al\n") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "hello ") == nil)
        #expect(MlsMentionAutocomplete.activeToken(in: "") == nil)
    }

    @Test func liveFilteringExcludesSelfMatchesDisplayHandleAndAnchorAndHidesWhenUnmatched() {
        let me = MlsMemberRow(anchor: "anchor-me", display: "Alice Self", isMe: true, handle: "alice_me")
        let alice = MlsMemberRow(anchor: "anchor-alice", display: "Alice", aiFlag: false, isMe: false, handle: "alice_dev")
        let bot = MlsMemberRow(anchor: "anchor-bot-42", display: "Helper Bot", aiFlag: true, isMe: false, handle: "helper_bot")
        let bob = MlsMemberRow(anchor: "anchor-bob", display: "Bob", aiFlag: false, isMe: false)
        let all = [me, alice, bot, bob]

        // Empty query shows all non-self candidates (humans and agents).
        let emptyQuery = MlsMentionAutocomplete.filter(all, query: "", locale: en)
        #expect(emptyQuery.map(\.anchor) == ["anchor-alice", "anchor-bot-42", "anchor-bob"])
        #expect(!emptyQuery.contains { $0.isMe })

        // Case-insensitive display name matching.
        #expect(MlsMentionAutocomplete.filter(all, query: "AL", locale: en).map(\.anchor) == ["anchor-alice"])
        #expect(MlsMentionAutocomplete.filter(all, query: "bot", locale: en).map(\.anchor) == ["anchor-bot-42"])

        // Secondary handle matching.
        #expect(MlsMentionAutocomplete.filter(all, query: "helper_", locale: en).map(\.anchor) == ["anchor-bot-42"])
        #expect(MlsMentionAutocomplete.filter(all, query: "alice_dev", locale: en).map(\.anchor) == ["anchor-alice"])

        // Anchor prefix fallback when query is non-empty.
        #expect(MlsMentionAutocomplete.filter(all, query: "anchor-bot", locale: en).map(\.anchor) == ["anchor-bot-42"])

        // Negative control: unmatched query returns empty (overlay hides cleanly).
        #expect(MlsMentionAutocomplete.filter(all, query: "zzz-no-match", locale: en).isEmpty)
        // Negative control: self is never returned even when query matches self's display name or handle.
        #expect(MlsMentionAutocomplete.filter([me], query: "alice", locale: en).isEmpty)
    }

    @Test func inlineSelectionReplacesOnlyActiveSpanAndTracksMentionsAccurately() {
        let first = MlsMentionAutocomplete.applySelection(in: "Hey @he", displayName: "Helper Bot")
        #expect(first.text == "Hey @Helper Bot ")
        #expect(first.insertedToken == "@Helper Bot")
        // Trailing space immediately dismisses active token.
        #expect(MlsMentionAutocomplete.activeToken(in: first.text) == nil)

        // Second mention in the same draft preserves the first mention untouched.
        let second = MlsMentionAutocomplete.applySelection(in: first.text + "and @al", displayName: "Alice")
        #expect(second.text == "Hey @Helper Bot and @Alice ")

        let recorded = ["anchor-bot": first.insertedToken, "anchor-alice": second.insertedToken, "anchor-al": "@Al"]
        // Only anchors whose full mention token still appears are emitted; "@Al" must NOT falsely match "@Alice".
        #expect(MlsMentionAutocomplete.resolvedMentions(in: second.text, recorded: recorded) == ["anchor-alice", "anchor-bot"])
        // Removing a mention from the draft drops its anchor.
        #expect(MlsMentionAutocomplete.resolvedMentions(in: "Hey @Helper Bot please check", recorded: recorded) == ["anchor-bot"])
        #expect(MlsMentionAutocomplete.resolvedMentions(in: "plain text", recorded: recorded).isEmpty)
    }

    @Test func modalMentionPickerAndStandaloneButtonAreGoneAndInlineOverlayIsBounded() throws {
        // Negative control: MlsChatState no longer has any modal mentionPicker boolean.
        let stateFields = Mirror(reflecting: MlsChatState()).children.compactMap(\.label)
        #expect(!stateFields.contains { $0.localizedCaseInsensitiveContains("mentionPicker") })

        // Negative control: MlsComposerArea with non-empty mentionCandidates draws zero redundant @ button ink.
        var mls = MlsChatState()
        mls.mentionCandidates = [
            MlsMemberRow(anchor: "anchor-a", display: "Alice", aiFlag: false),
            MlsMemberRow(anchor: "anchor-bot", display: "Helper Bot", aiFlag: true, handle: "helper_bot"),
        ]
        var state = ChatState(loading: false)
        state.mls = mls
        let composerArea = MlsComposerArea(state: state, mls: mls, onAction: { _ in }) {
            Color.clear.frame(height: 1)
        }
        .frame(width: 390, alignment: .topLeading)
        .background(Color.white)
        .environment(\.locale, en)
        let composerRenderer = ImageRenderer(content: composerArea)
        composerRenderer.scale = 1
        composerRenderer.isOpaque = true
        let composerCG = try #require(composerRenderer.cgImage)
        var rgba = [UInt8](repeating: 0, count: composerCG.width * composerCG.height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: &rgba, width: composerCG.width, height: composerCG.height,
            bitsPerComponent: 8, bytesPerRow: composerCG.width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(composerCG, in: CGRect(x: 0, y: 0, width: composerCG.width, height: composerCG.height))
        let inkPixels = stride(from: 0, to: rgba.count, by: 4).filter {
            rgba[$0] < 245 || rgba[$0 + 1] < 245 || rgba[$0 + 2] < 245
        }.count
        #expect(inkPixels == 0, "redundant @ button must not render inside MlsComposerArea")

        // Positive control: MlsMentionOverlay renders visible rows and stays bounded to <= 220 pt even with 12 members.
        let manyCandidates = (0..<12).map { index in
            MlsMemberRow(anchor: "anchor-\(index)", display: "Member \(index)", aiFlag: index == 0, handle: index == 0 ? "agent_zero" : nil)
        }
        let overlay = MlsMentionOverlay(candidates: manyCandidates, onSelect: { _ in })
            .frame(width: 360)
            .background(Color.white)
            .environment(\.rfTheme, .light)
            .environment(\.locale, en)
        let overlayRenderer = ImageRenderer(content: overlay)
        overlayRenderer.scale = 1
        overlayRenderer.isOpaque = true
        let overlayCG = try #require(overlayRenderer.cgImage)
        #expect(overlayCG.height <= Int(MlsMentionOverlay.maxHeight) + 2)
        #expect(overlayCG.height >= 180)
    }

    // MARK: - DM Video Auto-Open, previewKind & VideoViewerSession

    @Test func tappingUndownloadedDMVideoDownloadsAndAutoOpensPreviewWhileAutoDownloadAndCancelDoNot() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dm-video-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Extensionless local cache file containing a real MP4 (matching MediaStore storage).
        let cachedVideo = try await makeRealMP4(in: folder, name: "a1b2c3d4-0")
        let videoAttachment = AttachmentRecord(
            id: "v1#0",
            name: "clip.mp4",
            mime: "video/mp4",
            messageID: "v1",
            index: 0,
            size: 80_000_000, // over 50 MB Wi-Fi auto-download cap so it starts .idle
            availableUntil: 4_000_000_000
        )
        let message = MessageRecord(
            id: "v1",
            sender: "peer",
            kind: .text(""),
            isOwn: false,
            timestamp: 1,
            attachments: [videoAttachment],
            authorAnchor: "peer-anchor",
            order: MessageOrder(milliseconds: 1_000)
        )
        let fake = ChatFake(history: [message])
        await fake.setDownloadResult(.ready(cachedVideo))

        let model = ChatViewModel(repository: fake, account: "a", conversation: "c", network: { .wifi }, emit: { _ in })
        model.send(.appeared)
        try await settle(model) { model.state.media["v1#0"] == .idle }
        #expect(model.state.preview == nil)

        // Positive control: tapping an undownloaded video downloads and auto-opens MediaPreview(.video).
        model.send(.mediaTapped("v1#0"))
        try await settle(model) { model.state.preview != nil }
        let preview = try #require(model.state.preview)
        #expect(preview.attachmentID == "v1#0")
        #expect(preview.file == cachedVideo)
        #expect(preview.kind == .video)
        #expect(preview.isFullScreen)
        #expect(preview.mime == "video/mp4")
        #expect(preview.fileName == "clip.mp4")

        // Closing preview clears it cleanly.
        model.send(.closePreview)
        #expect(model.state.preview == nil)
        model.send(.disappeared)

        // Negative control: background auto-download of a small contact video does NOT unexpectedly open preview.
        let smallAttachment = AttachmentRecord(
            id: "v2#0",
            name: "small.mp4",
            mime: "video/mp4",
            messageID: "v2",
            index: 0,
            size: 500_000,
            availableUntil: 4_000_000_000
        )
        let smallMsg = MessageRecord(
            id: "v2",
            sender: "peer",
            kind: .text(""),
            isOwn: false,
            timestamp: 2,
            attachments: [smallAttachment],
            authorAnchor: "peer-anchor",
            order: MessageOrder(milliseconds: 2_000)
        )
        let autoFake = ChatFake(history: [smallMsg])
        await autoFake.setDownloadResult(.ready(cachedVideo))
        let autoModel = ChatViewModel(repository: autoFake, account: "a", conversation: "c", network: { .wifi }, emit: { _ in })
        autoModel.send(.appeared)
        try await settle(autoModel) { autoModel.state.media["v2#0"] == .ready(cachedVideo) }
        #expect(autoModel.state.preview == nil)
        autoModel.send(.disappeared)

        // Negative control: cancelling a tapped download clears pendingPreviewID so preview stays nil.
        let cancelFake = ChatFake(history: [message])
        await cancelFake.setDownloadResult(.ready(cachedVideo))
        let cancelModel = ChatViewModel(repository: cancelFake, account: "a", conversation: "c", network: { .wifi }, emit: { _ in })
        cancelModel.send(.appeared)
        try await settle(cancelModel) { cancelModel.state.media["v1#0"] == .idle }
        cancelModel.send(.mediaTapped("v1#0"))
        #expect(cancelModel.state.media["v1#0"] == .downloading)
        cancelModel.send(.cancelMedia("v1#0"))
        await cancelModel.settle()
        #expect(cancelModel.state.media["v1#0"] == .idle)
        #expect(cancelModel.state.preview == nil)
        cancelModel.send(.disappeared)
    }

    @Test func previewKindDetectsExtensionlessMP4AndFailsClosedOnCorruptBytes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("preview-kind-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let realMP4 = try await makeRealMP4(in: folder, name: "cache-no-ext")
        #expect(ChatViewModel.previewKind(realMP4) == .video)
        #expect(ChatViewModel.previewKind(realMP4, mime: "application/octet-stream", fileName: "attachment") == .video)

        // Binary payload with declared video MIME or video filename falls back safely to .video.
        let webmLike = folder.appendingPathComponent("cache-webm-0")
        try Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01]).write(to: webmLike)
        #expect(ChatViewModel.previewKind(webmLike, mime: "video/webm", fileName: "clip.webm") == .video)

        // Negative controls: plain text, PDF, and missing files never open as .video even with video/mp4 MIME.
        let corruptText = folder.appendingPathComponent("corrupt-0")
        try Data("not a video".utf8).write(to: corruptText)
        #expect(ChatViewModel.previewKind(corruptText, mime: "video/mp4", fileName: "clip.mp4") == .file)

        let pdfFile = folder.appendingPathComponent("doc-0")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfFile)
        #expect(ChatViewModel.previewKind(pdfFile, mime: "video/mp4", fileName: "doc.mp4") == .file)

        let missing = folder.appendingPathComponent("missing-0")
        #expect(ChatViewModel.previewKind(missing, mime: "video/mp4", fileName: "missing.mp4") == .file)

        // AttachmentRecord classifies generic octet-stream with video extension as .video (and non-video as .file).
        let genericMP4 = AttachmentRecord(id: "g#0", name: "recording.mov", mime: "application/octet-stream")
        let genericPDF = AttachmentRecord(id: "g#1", name: "report.pdf", mime: "application/octet-stream")
        #expect(genericMP4.kind == .video)
        #expect(genericPDF.kind == .file)
    }

    @Test func videoViewerSessionPlaysExtensionlessMP4FailsClosedOnCorruptBytesAndLocalizesError() async throws {
        // Verify playback error copy exists in all 6 shipped beta locales.
        for code in ["en", "zh-CN", "zh-Hant", "ja", "ko", "es"] {
            let copy = FeatureChatStrings.text("chat.media.videoPlaybackFailed", locale: Locale(identifier: code))
            #expect(!copy.isEmpty && copy != "chat.media.videoPlaybackFailed", "missing videoPlaybackFailed for \(code)")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-session-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Positive control: extensionless real MP4 loads, reaches .ready, starts playback, and cleans up on teardown.
        let realMP4 = try await makeRealMP4(in: folder, name: "cache-video-0")
        let session = VideoViewerSession()
        session.load(file: realMP4, mime: "video/mp4", fileName: "clip.mp4")
        for _ in 0..<250 where session.phase != .ready && session.phase != .failed {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.phase == .ready)
        #expect(session.player != nil)
        session.teardown()
        #expect(session.phase == .idle)
        #expect(session.player == nil)

        // Negative control 1: corrupt plain-text bytes fail immediately to .failed (never stuck on loading).
        let corruptText = folder.appendingPathComponent("bad-text-0")
        try Data("not a video".utf8).write(to: corruptText)
        session.load(file: corruptText, mime: "video/mp4", fileName: "bad.mp4")
        for _ in 0..<100 where session.phase != .failed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.phase == .failed)
        #expect(session.player == nil)
        session.teardown()

        // Negative control 2: truncated ftyp header with garbage body fails via AVPlayerItem.status == .failed.
        let brokenMP4 = folder.appendingPathComponent("broken-mp4-0")
        try Data([0, 0, 0, 0x18] + Array("ftypisom".utf8) + [0, 0, 0, 0, 0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01, 0x02, 0x03]).write(to: brokenMP4)
        session.load(file: brokenMP4, mime: "video/mp4", fileName: "broken.mp4")
        for _ in 0..<250 where session.phase != .failed {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.phase == .failed)
        session.teardown()
    }
}
