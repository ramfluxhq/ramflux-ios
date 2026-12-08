// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import Testing
import RFDesign
@testable import AppData
@testable import FeatureChat
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Fixture captures of every media contract state, for the UI review when a real run cannot reach
/// them: own sends (waiting to deleted for everyone), received media in every download state,
/// albums, video, the confirmation sheets, the send preview and the viewer. Each state renders in
/// en and zh-CN, light and dark, at the default and the largest accessibility text size. The render
/// always runs; PNGs and the index are written only when MEDIA_CAPTURE_DIR is set. The renderer
/// does not wait for image decoding, so photo tiles show their placeholder surface.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct MediaStateCaptureTests {
    enum Shape: Sendable { case timeline(ChatState), view(@MainActor @Sendable () -> AnyView, height: CGFloat) }
    struct Fixture: Sendable {
        let name: String
        let note: String
        let shape: Shape
    }
    struct Variant: Sendable, CustomStringConvertible {
        let locale: String
        let dark: Bool
        let large: Bool
        var description: String { "\(locale)--\(dark ? "dark" : "light")--\(large ? "ax5" : "default")" }
    }

    nonisolated static let variants: [Variant] = ["en", "zh-CN"].flatMap { locale in
        [false, true].flatMap { dark in [false, true].map { Variant(locale: locale, dark: dark, large: $0) } }
    }

    private static let day: Int64 = 1_767_258_000
    private static let stored = URL(fileURLWithPath: "/dev/null")
    private static let photoFile = MediaUpload(file: stored, fileName: "IMG_20260101_101600.jpg", mime: "image/jpeg")
    private static let clipFile = MediaUpload(file: stored, fileName: "VID_20260101_101700.mp4", mime: "video/mp4")
    private static let dataFile = MediaUpload(file: stored, fileName: "Survey data.zip", mime: "application/zip")

    private static func timeline(_ messages: [MessageRecord] = [], outbox: [OutboxEntry] = [], media: [String: MediaTransferState] = [:]) -> Shape {
        var state = ChatState(messages: messages)
        state.conversationID = "capture"; state.displayTitle = "Alex"
        state.outbox = outbox; state.media = media
        return .timeline(state)
    }
    private static func item(_ id: String, _ name: String, _ mime: String, size: Int64 = 2_400_000, ratio: (Int, Int) = (4, 3), duration: Int64? = nil) -> AttachmentRecord {
        AttachmentRecord(id: id, name: name, mime: mime, messageID: String(id.prefix { $0 != "#" }), index: Int(id.split(separator: "#").last ?? "0") ?? 0, size: size,
                         thumbnail: mime.hasPrefix("image/") ? AttachmentThumbnail(mime: "image/png", width: ratio.0, height: ratio.1, data: Data()) : nil,
                         width: ratio.0 * 100, height: ratio.1 * 100, durationMs: duration)
    }
    private static func message(_ id: String, own: Bool, text: String = "", at offset: Int64 = 0, delivery: MessageDelivery? = nil, _ attachments: [AttachmentRecord] = []) -> MessageRecord {
        MessageRecord(id: id, sender: own ? "" : "Alex", kind: .text(text), isOwn: own, timestamp: day + offset, delivery: own ? (delivery ?? .delivered) : nil, attachments: attachments)
    }
    private static func album(_ id: String, own: Bool, count: Int) -> MessageRecord {
        message(id, own: own, at: 60, (0..<count).map { item("\(id)#\($0)", "IMG_\($0).jpg", "image/jpeg") })
    }
    private static func states(_ prefix: String, _ count: Int, _ state: MediaTransferState) -> [String: MediaTransferState] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { ("\(prefix)#\($0)", state) })
    }
    private static func send(_ id: String, _ state: OutboxEntry.State, media: [MediaUpload], text: String = "", progress: OutboxEntry.Progress? = nil, paused: Bool = false,
                             issued: Bool = false, deleting: Bool = false, outcome: OutboxEntry.DeleteOutcome? = nil) -> OutboxEntry {
        OutboxEntry(operationID: id, text: text, created: day + 300, state: state, media: media, progress: progress, paused: paused, prepareIDs: issued ? ["prepare-1"] : [], deleting: deleting, deleteMessage: deleting ? "m" : nil, deleteOutcome: outcome)
    }
    /// Draft items need distinct files: the sheet identifies an item by its file.
    private static func draftItem(_ name: String, _ mime: String) -> MediaUpload {
        MediaUpload(file: URL(fileURLWithPath: "/dev/null/" + name), fileName: name, mime: mime)
    }
    private static func receivedPhoto(_ state: MediaTransferState) -> Shape {
        timeline([message("r1", own: false, at: 0, [item("r1#0", "IMG_20260101_101500.jpg", "image/jpeg")])], media: ["r1#0": state])
    }
    private static func receivedFile(_ state: MediaTransferState) -> Shape {
        timeline([message("r2", own: false, at: 0, [item("r2#0", "Quarterly report.pdf", "application/pdf", size: 1_250_000)])], media: ["r2#0": state])
    }
    private static func dialog<V: View>(_ height: CGFloat = 380, _ view: @escaping @MainActor @Sendable () -> V) -> Shape { .view({ AnyView(view()) }, height: height) }

    static let fixtures: [Fixture] = [
        Fixture(name: "own-photo-sent", note: "Own photo, settled: time and delivery tick on the line under the tile (P1-1).", shape: timeline([message("o1", own: true, delivery: .delivered, [item("o1#0", "IMG_1.jpg", "image/jpeg")])], media: ["o1#0": .ready(stored)])),
        Fixture(name: "own-photo-sent-only", note: "Own photo, settled, one tick (sent, not yet delivered).", shape: timeline([message("o1", own: true, delivery: .sent, [item("o1#0", "IMG_1.jpg", "image/jpeg")])], media: ["o1#0": .ready(stored)])),
        Fixture(name: "own-photo-caption", note: "Own photo with a caption: the caption bubble carries the time and ticks.", shape: timeline([message("o1", own: true, text: "Site photo", [item("o1#0", "IMG_1.jpg", "image/jpeg")])], media: ["o1#0": .ready(stored)])),
        Fixture(name: "own-album-sent", note: "Own album of 4, settled, with time and tick.", shape: timeline([album("al", own: true, count: 4)], media: states("al", 4, .ready(stored)))),
        Fixture(name: "own-mixed-run", note: "Consecutive own text, photo, file and text bubbles: one spacing for every kind (P2-4).", shape: timeline([
            message("m5", own: true, text: "See you soon", at: 300), message("m4", own: true, text: "Thanks", at: 240), message("m3", own: true, at: 180, [item("m3#0", "Quarterly report.pdf", "application/pdf", size: 1_250_000)]),
            message("m2", own: true, at: 120, [item("m2#0", "IMG_1.jpg", "image/jpeg")]), message("m1", own: true, text: "Here are the files", at: 60)],
            media: ["m2#0": .ready(stored), "m3#0": .ready(stored)])),
        Fixture(name: "send-waiting", note: "Waiting to send.", shape: timeline(outbox: [send("w", .queued, media: [photoFile])])),
        Fixture(name: "send-preparing", note: "Preparing at 42 %, with Cancel.", shape: timeline(outbox: [send("p", .sending, media: [photoFile, photoFile], text: "Site photos", progress: .preparing(0.42))])),
        Fixture(name: "send-sending-percent", note: "Sending 60 %, with Pause and Cancel.", shape: timeline(outbox: [send("s", .sending, media: [clipFile], progress: .uploading(0.6, tiles: [.init(fraction: 0.6)]), issued: true)])),
        Fixture(name: "send-paused", note: "Paused at 35 %, with Resume and Cancel.", shape: timeline(outbox: [send("s", .sending, media: [dataFile], progress: .uploading(0.35, tiles: [.init(fraction: 0.35, paused: true)]), paused: true, issued: true)])),
        Fixture(name: "send-album-sending", note: "Album sending: one item paused by the SDK, one at 60 %.", shape: timeline(outbox: [send("al", .sending, media: [photoFile, photoFile], text: "Site photos", progress: .uploading(0.45, tiles: [.init(fraction: 0.3, paused: true), .init(fraction: 0.6)]), issued: true)])),
        Fixture(name: "send-cancelled", note: "Cancelled, with Send again and Discard.", shape: timeline(outbox: [send("c", .cancelled, media: [dataFile])])),
        Fixture(name: "send-cancelled-issued", note: "Cancelled after the request may have been sent: Send again and Delete for everyone.", shape: timeline(outbox: [send("c", .cancelled, media: [dataFile], issued: true)])),
        Fixture(name: "send-not-sent-upgrade", note: "Not sent, reason: the contact must update the app.", shape: timeline(outbox: [send("f", .failed(.typedRefusal("peer_upgrade_required")), media: [photoFile])])),
        Fixture(name: "send-not-sent-recipient-limit", note: "Not sent, reason: too many recipient devices.", shape: timeline(outbox: [send("f", .failed(.typedRefusal("recipient_limit")), media: [photoFile])])),
        Fixture(name: "send-not-sent-too-many-items", note: "Not sent, reason: too many items.", shape: timeline(outbox: [send("f", .failed(.typedRefusal("manifest_too_large")), media: [photoFile])])),
        Fixture(name: "send-not-sent-quota", note: "Not sent, reason: the server is full.", shape: timeline(outbox: [send("f", .failed(.typedRefusal("quota_exceeded")), media: [photoFile])])),
        Fixture(name: "send-stopped", note: "Sending stopped: \"It may have reached the chat.\" with Delete for everyone and Remove from this phone.", shape: timeline(outbox: [send("x", .failed(.typedRefusal(OutboxEntry.sendStopped)), media: [photoFile], issued: true)])),
        Fixture(name: "delete-everyone-running", note: "Deleting for everyone.", shape: timeline(outbox: [send("d", .sending, media: [clipFile], issued: true, deleting: true)])),
        Fixture(name: "delete-not-done", note: "Not deleted for everyone, with Retry and Remove from this phone.", shape: timeline(outbox: [send("d", .failed(.typedRefusal(OutboxEntry.deleteFailed)), media: [dataFile], issued: true, deleting: true, outcome: .notDone)])),
        Fixture(name: "delete-may-have-reached", note: "Failed delete: \"It may have reached the chat.\"", shape: timeline(outbox: [send("d", .failed(.typedRefusal(OutboxEntry.deleteFailed)), media: [dataFile], issued: true, deleting: true, outcome: .undecided)])),
        Fixture(name: "received-photo-not-downloaded", note: "Received photo, not downloaded (size shown).", shape: receivedPhoto(.idle)),
        Fixture(name: "received-photo-downloading", note: "Received photo, downloading.", shape: receivedPhoto(.downloading)),
        Fixture(name: "received-photo-downloaded", note: "Received photo, downloaded, with time.", shape: receivedPhoto(.ready(stored))),
        Fixture(name: "received-photo-failed", note: "Received photo, download failed, tap to retry.", shape: receivedPhoto(.failed(.offline, retryable: true))),
        Fixture(name: "received-file-not-downloaded", note: "Received file, not downloaded.", shape: receivedFile(.idle)),
        Fixture(name: "received-file-downloading", note: "Received file, downloading.", shape: receivedFile(.downloading)),
        Fixture(name: "received-file-downloaded", note: "Received file, downloaded.", shape: receivedFile(.ready(stored))),
        Fixture(name: "received-file-failed", note: "Received file, download failed, retry.", shape: receivedFile(.failed(.offline, retryable: true))),
        Fixture(name: "received-album-4", note: "Received album of 4, downloaded.", shape: timeline([album("ra", own: false, count: 4)], media: states("ra", 4, .ready(stored)))),
        Fixture(name: "received-album-7", note: "Received album of 7: +4 cell.", shape: timeline([album("ra", own: false, count: 7)], media: states("ra", 7, .ready(stored)))),
        Fixture(name: "received-video-not-downloaded", note: "Received video, not downloaded: boxed and timed from the sender's metadata.", shape: timeline([message("v1", own: false, text: "Site walk", [item("v1#0", "VID_1.mp4", "video/mp4", size: 48_200_000, ratio: (16, 9), duration: 30_500)])], media: ["v1#0": .idle])),
        Fixture(name: "received-video-ready", note: "Received video, downloaded, with play mark and duration.", shape: timeline([message("v1", own: false, [item("v1#0", "VID_1.mp4", "video/mp4", size: 48_200_000, ratio: (16, 9), duration: 30_500)])], media: ["v1#0": .ready(stored)])),
        Fixture(name: "own-video-sent", note: "Own video, settled: play mark, duration, time and tick.", shape: timeline([message("ov", own: true, delivery: .delivered, [item("ov#0", "VID_1.mp4", "video/mp4", size: 48_200_000, ratio: (16, 9), duration: 30_500)])], media: ["ov#0": .ready(stored)])),
        Fixture(name: "own-gif-sent", note: "Own animated image, settled.", shape: timeline([message("og", own: true, delivery: .delivered, [item("og#0", "party.gif", "image/gif", size: 900_000)])], media: ["og#0": .ready(stored)])),
        Fixture(name: "own-album-2", note: "Own album of 2, settled.", shape: timeline([album("a2", own: true, count: 2)], media: states("a2", 2, .ready(stored)))),
        Fixture(name: "own-album-3", note: "Own album of 3, settled.", shape: timeline([album("a3", own: true, count: 3)], media: states("a3", 3, .ready(stored)))),
        Fixture(name: "own-file-sent", note: "Own file, settled.", shape: timeline([message("of", own: true, delivery: .delivered, [item("of#0", "Quarterly report.pdf", "application/pdf", size: 1_250_000)])], media: ["of#0": .ready(stored)])),
        Fixture(name: "send-video-sending", note: "Own video sending at 60 %, with Pause and Cancel.", shape: timeline(outbox: [send("sv", .sending, media: [clipFile], progress: .uploading(0.6, tiles: [.init(fraction: 0.6)]), issued: true)])),
        Fixture(name: "received-photo-expired", note: "Received photo, expired (D8).", shape: receivedPhoto(.expired)),
        Fixture(name: "received-photo-removed", note: "Received photo, removed by the sender (D9).", shape: receivedPhoto(.removed)),
        Fixture(name: "received-photo-not-on-device", note: "Received photo, this device holds no key (D10).", shape: receivedPhoto(.notAvailable)),
        Fixture(name: "received-file-expired", note: "Received file, expired (D8).", shape: receivedFile(.expired)),
        Fixture(name: "received-file-removed", note: "Received file, removed by the sender (D9).", shape: receivedFile(.removed)),
        Fixture(name: "received-file-not-on-device", note: "Received file, this device holds no key (D10).", shape: receivedFile(.notAvailable)),
        Fixture(name: "received-gif-not-downloaded", note: "Received animated image, not downloaded.", shape: timeline([message("rg", own: false, [item("rg#0", "party.gif", "image/gif", size: 900_000)])], media: ["rg#0": .idle])),
        Fixture(name: "received-video-expired", note: "Received video, expired (D8).", shape: timeline([message("v2", own: false, [item("v2#0", "VID_1.mp4", "video/mp4", size: 48_200_000, ratio: (16, 9), duration: 30_500)])], media: ["v2#0": .expired])),
        Fixture(name: "received-file-long-name", note: "Received file with a long name, download failed: the name wraps and the state stays visible at the largest text size.", shape: timeline([message("ln", own: false, [item("ln#0", "Quarterly financial report for the whole group, final version 2026.pdf", "application/pdf", size: 1_250_000)])], media: ["ln#0": .failed(.offline, retryable: true)])),
        Fixture(name: "send-cancelled-issued-label", note: "Issued send, cancelled by an older build: reads Sending stopped, never Cancelled (P2-4).", shape: timeline(outbox: [send("ci", .cancelled, media: [photoFile], issued: true)])),
        Fixture(name: "send-not-sent-issued", note: "Not sent after the request may have been issued: Retry and Delete for everyone are direct (P2-2).", shape: timeline(outbox: [send("ni", .failed(.typedRefusal("quota_exceeded")), media: [photoFile], issued: true)])),
        Fixture(name: "send-not-sent-text", note: "A text message that was not sent: Not sent, Retry, delete.", shape: timeline(outbox: [OutboxEntry(operationID: "nt", text: "I will send the notes this afternoon.", created: day + 300, state: .failed(.offline))])),
        Fixture(name: "dialog-cancel-send", note: "Cancel an uploading send: Delete for everyone? (Cancel send).", shape: dialog { OutboxDeleteConfirmation(operationID: "s", onAction: { _ in }) }),
        Fixture(name: "dialog-remove-from-phone", note: "Remove from this phone.", shape: dialog { OutboxRemoveConfirmation(operationID: "d", onAction: { _ in }) }),
        Fixture(name: "dialog-delete-for-everyone", note: "Delete a message for everyone.", shape: dialog { MessageDeleteConfirmation(pending: PendingMessageDelete(messageID: "m", scope: .everyone), onAction: { _ in }) }),
        Fixture(name: "dialog-delete-for-me", note: "Delete a message for me.", shape: dialog { MessageDeleteConfirmation(pending: PendingMessageDelete(messageID: "m", scope: .local), onAction: { _ in }) }),
        Fixture(name: "send-preview", note: "Send preview (G-1): four items (two photos, a video, a file) with remove buttons, caption, Cancel and Send.", shape: dialog(560) {
            MediaDraftSheet(draft: MediaDraft(operationID: "draft", items: [draftItem("a.jpg", "image/jpeg"), draftItem("b.jpg", "image/jpeg"), draftItem("c.mp4", "video/mp4"), draftItem("Survey data.zip", "application/zip")], caption: "Site photos"), onAction: { _ in })
        }),
        Fixture(name: "send-preview-single", note: "Send preview with one photo and no caption.", shape: dialog(480) {
            MediaDraftSheet(draft: MediaDraft(operationID: "draft", items: [draftItem("a.jpg", "image/jpeg")], caption: ""), onAction: { _ in })
        }),
        Fixture(name: "send-preview-album", note: "Send preview with an album of four photos.", shape: dialog(560) {
            MediaDraftSheet(draft: MediaDraft(operationID: "draft", items: (0..<4).map { draftItem("p\($0).jpg", "image/jpeg") }, caption: ""), onAction: { _ in })
        }),
        Fixture(name: "viewer", note: "Full-screen viewer: Done, Share, Save.", shape: .view({ AnyView(MediaViewer(preview: MediaPreview(attachmentID: "o1#0", file: stored, kind: .image), saved: nil, shareFile: nil, onAction: { _ in })) }, height: 700)),
    ]

    @Test(arguments: variants)
    func captureStates(_ variant: Variant) throws {
        let dir = ProcessInfo.processInfo.environment["MEDIA_CAPTURE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for fixture in Self.fixtures {
            let data = try render(fixture, variant)
            #expect(!data.isEmpty, "\(fixture.name) \(variant)")
            try dir.map { try data.write(to: $0.appendingPathComponent("\(fixture.name)--\(variant).png")) }
        }
    }

    @Test func writeIndex() throws {
        #expect(Set(Self.fixtures.map(\.name)).count == Self.fixtures.count)
        guard let path = ProcessInfo.processInfo.environment["MEDIA_CAPTURE_DIR"], !path.isEmpty else { return }
        var text = "# iOS media fixture captures\n\nFiles are `<state>--<locale>--<light|dark>--<default|ax5>.png` (393 pt wide, scale 2). Locales: en, zh-CN. `ax5` is the largest accessibility text size. Photo tiles show the placeholder surface because the capture does not wait for image decoding. On the iOS simulator each state is a real hosted window at the device\u{2019}s Dynamic Type sizes (`ax5` is accessibility 5); on macOS the offscreen renderer is used and ax5 does not scale.\n\n| State | What it shows |\n|---|---|\n"
        for fixture in Self.fixtures { text += "| `\(fixture.name)` | \(fixture.note) |\n" }
        text += "\nNot capturable as a static render: the open \"Send details\" menu (G-9: a system menu needs a UI-driven run) and the received waiting and paused download states (D2, D5), which have no view-model state on iOS. The confirmation Confirm button is disabled until the hold completes, as designed.\n"
        text += "\nVariants per state: \(Self.variants.map(\.description).joined(separator: ", ")).\n"
        try text.write(to: URL(fileURLWithPath: path).appendingPathComponent("index.md"), atomically: true, encoding: .utf8)
    }

    /// The labels assistive technology reads on the media tiles, the unadmitted-send rows and the viewer.
    @Test(arguments: ["en", "zh-CN"])
    func accessibilityLabels(_ identifier: String) throws {
        let locale = Locale(identifier: identifier)
        var lines: [String] = ["# Accessibility labels (\(identifier))", ""]
        func add(_ role: String, _ label: String) { lines.append("\(role): \(label)"); #expect(!label.isEmpty && !label.hasPrefix("chat.") && !label.hasPrefix("kit.")) }
        let photo = Self.item("a#0", "IMG_1.jpg", "image/jpeg")
        let file = Self.item("b#0", "Quarterly report.pdf", "application/pdf", size: 1_250_000)
        let video = Self.item("c#0", "VID_1.mp4", "video/mp4", size: 48_200_000, ratio: (16, 9), duration: 30_500)
        let ready = MediaTransferState.ready(Self.stored)
        let all: [(String, MediaTransferState)] = [("not downloaded", .idle), ("downloading", .downloading), ("downloaded", ready), ("failed", .failed(.offline, retryable: true)), ("expired", .expired), ("removed", .removed)]
        for (name, state) in all {
            add("photo tile, \(name) (button)", ChatMediaText.accessibility(photo, state: state, locale: locale))
            add("file bubble, \(name) (button)", ChatMediaText.accessibility(file, state: state, locale: locale))
        }
        add("video tile, downloaded (button)", ChatMediaText.accessibility(video, state: ready, locale: locale))
        // A video tile is announced as a video, never as a photo.
        #expect(ChatMediaText.accessibility(video, state: ready, locale: locale) != ChatMediaText.accessibility(photo, state: ready, locale: locale))
        add("download cancel action (downloading tile)", FeatureChatStrings.text("chat.media.cancelDownload", locale: locale))
        add("album more cell (button)", FeatureChatStrings.format("chat.album.more", 4, locale: locale))
        add("own unadmitted media tiles (2 items)", FeatureChatStrings.format("chat.outbox.media", 2, locale: locale))
        for key in ["chat.outbox.pending", "chat.outbox.sending", "chat.outbox.cancelled", "chat.outbox.deleting", "chat.outbox.paused", "chat.outbox.cancel", "chat.outbox.pause", "chat.outbox.resume", "chat.outbox.sendAgain", "chat.outbox.retry", "chat.outbox.discard", "chat.outbox.removeLocal", "chat.delete.everyone", "chat.outbox.details", "chat.media.deleteNotDone", "chat.media.deleteMayHaveReached", "chat.media.sendStopped"] {
            add("outbox row, \(key)", FeatureChatStrings.text(key, locale: locale))
        }
        add("outbox preparing percent", FeatureChatStrings.format("chat.outbox.preparingPercent", ChatMediaText.percent(0.42, locale: locale), locale: locale))
        add("outbox sending percent", FeatureChatStrings.format("chat.outbox.sendingPercent", ChatMediaText.percent(0.6, locale: locale), locale: locale))
        add("outbox paused percent", FeatureChatStrings.format("chat.outbox.pausedPercent", ChatMediaText.percent(0.35, locale: locale), locale: locale))
        add("receipt value, pending", RFDesignStrings.text("kit.receipt.pending", locale: locale))
        add("receipt value, sent", RFDesignStrings.text("kit.receipt.sent", locale: locale))
        add("receipt value, delivered", RFDesignStrings.text("kit.receipt.delivered", locale: locale))
        add("receipt value, read", RFDesignStrings.text("kit.receipt.read", locale: locale))
        add("composer attach button (+)", RFDesignStrings.text("kit.attach", locale: locale))
        add("composer send button", RFDesignStrings.text("kit.send", locale: locale))
        add("viewer close button", FeatureChatStrings.text("chat.details.close", locale: locale))
        add("viewer share button", FeatureChatStrings.text("chat.media.share", locale: locale))
        add("viewer save button", FeatureChatStrings.text("chat.media.save", locale: locale))
        add("viewer photo image", FeatureChatStrings.text("chat.media.photo", locale: locale))
        add("viewer video", FeatureChatStrings.text("chat.media.video", locale: locale))
        add("send preview remove item button", FeatureChatStrings.text("chat.draft.remove", locale: locale))
        guard let path = ProcessInfo.processInfo.environment["MEDIA_CAPTURE_DIR"], !path.isEmpty else { return }
        try (lines.joined(separator: "\n") + "\n").write(to: URL(fileURLWithPath: path).appendingPathComponent("accessibility-labels-\(identifier).txt"), atomically: true, encoding: .utf8)
    }

    private func render(_ fixture: Fixture, _ variant: Variant) throws -> Data {
        let theme: RFTheme = variant.dark ? .dark : .light
        let width: CGFloat = 393
        let content: AnyView
        switch fixture.shape {
        case .timeline(let state):
            let rows = TimelineProjection.items(state.messages, outbox: state.outbox, calendar: Calendar(identifier: .gregorian), unreadAnchorID: nil, media: state.media)
            // Rows follow each other with no spacing, as in the chat's table.
            content = AnyView(VStack(spacing: 0) { ForEach(rows, id: \.id) { TimelineRow(item: $0, isGroup: false, onAction: { _ in }) } }
                .padding(.vertical, 8).frame(width: width).environment(\.chatPeerName, state.displayTitle))
        case .view(let make, let height):
            content = AnyView(make().frame(width: width, height: height))
        }
        let view = content
            .background(theme.bg)
            .environment(\.rfTheme, theme)
            .environment(\.colorScheme, variant.dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: variant.locale))
            .environment(\.dynamicTypeSize, variant.large ? .accessibility5 : .large)
        #if canImport(AppKit)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { throw CaptureFailure() }
        return data
        #else
        // On the simulator the view is hosted in a real window, so Dynamic Type scaling, the system
        // controls (spinner, menu button, confirmation buttons) and the accessibility sizes are the
        // device's own; a window snapshot replaces the offscreen renderer.
        let controller = UIHostingController(rootView: view)
        controller.view.backgroundColor = UIColor(theme.bg)
        let probe = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 20_000))
        probe.rootViewController = controller
        probe.isHidden = false
        controller.view.frame = probe.bounds; controller.view.layoutIfNeeded()
        let fitted = controller.view.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let fittedHeight = max(controller.sizeThatFits(in: CGSize(width: width, height: 20_000)).height, fitted.height)
        probe.rootViewController = nil; probe.isHidden = true
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: max(1, ceil(fittedHeight)) + 16))
        window.overrideUserInterfaceStyle = variant.dark ? .dark : .light
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        // Same path as the app's screen snapshots (`SnapshotCapture`): the window's layer tree.
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in
            UIColor(theme.bg).setFill(); context.fill(window.bounds)
            window.layer.render(in: context.cgContext)
        }
        window.isHidden = true; window.rootViewController = nil
        guard let data = image.pngData() else { throw CaptureFailure() }
        return data
        #endif
    }
}

private struct CaptureFailure: Error {}
