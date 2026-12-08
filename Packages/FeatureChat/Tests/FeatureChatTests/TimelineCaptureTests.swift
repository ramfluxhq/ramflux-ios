// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import Testing
import RFDesign
@testable import FeatureChat
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Renders the mixed-direction timeline across UI direction, width and text size. Images are
/// written only when CHAT_CAPTURE_DIR is set; the render itself always runs.
@Suite(.timeLimit(.minutes(2)))
@MainActor
struct TimelineCaptureTests {
    struct Variant: Sendable, CustomStringConvertible {
        var locale: String
        var direction: LayoutDirection
        var width: CGFloat
        var size: DynamicTypeSize
        var description: String {
            "chat-timeline-\(locale)-\(direction == .rightToLeft ? "rtl" : "ltr")-\(Int(width))-\(size == .large ? "large" : "ax3")"
        }
    }

    nonisolated static let variants: [Variant] = [("en", LayoutDirection.leftToRight), ("ar", .rightToLeft)].flatMap { locale, direction in
        [CGFloat(320), 393, 744].flatMap { width in
            [DynamicTypeSize.large, .accessibility3].map { Variant(locale: locale, direction: direction, width: width, size: $0) }
        }
    }

    @Test(arguments: variants)
    func captureMixedDirectionTimeline(_ variant: Variant) throws {
        let state = ChatPreviews.mixedDirection
        let rows = TimelineProjection.items(state.messages, calendar: Calendar(identifier: .gregorian), unreadAnchorID: state.unreadAnchorID)
        let view = VStack(spacing: 8) {
            ForEach(rows, id: \.id) { TimelineRow(item: $0, isGroup: state.isGroup, onAction: { _ in }) }
        }
        .padding(.vertical, 8)
        .frame(width: variant.width)
        .background(RFTheme.light.bg)
        .environment(\.rfTheme, .light)
        .environment(\.locale, Locale(identifier: variant.locale))
        .environment(\.layoutDirection, variant.direction)
        .environment(\.dynamicTypeSize, variant.size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true
        let data = try png(renderer)
        #expect(!data.isEmpty)
        guard let dir = ProcessInfo.processInfo.environment["CHAT_CAPTURE_DIR"], !dir.isEmpty else { return }
        let root = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: root.appendingPathComponent("\(variant).png"))
    }

    struct MediaVariant: Sendable, CustomStringConvertible {
        var locale: String
        var dark: Bool
        var direction: LayoutDirection = .leftToRight
        var width: CGFloat = 393
        var description: String { "chat-media-send-\(locale)-\(dark ? "dark" : "light")-\(direction == .rightToLeft ? "rtl" : "ltr")-\(Int(width))" }
    }
    nonisolated static let mediaVariants: [MediaVariant] = [
        MediaVariant(locale: "en", dark: false), MediaVariant(locale: "zh-CN", dark: false), MediaVariant(locale: "en", dark: true),
        MediaVariant(locale: "zh-CN", dark: true), MediaVariant(locale: "ar", dark: false, direction: .rightToLeft, width: 320),
    ]

    /// The media send states: sent photo and file bubbles, then the unadmitted sends (waiting,
    /// preparing with a percentage and cancel, uploading, refused, cancelled), and the viewer.
    @Test(arguments: mediaVariants)
    func captureMediaSendStates(_ variant: MediaVariant) throws {
        let state = ChatPreviews.mediaSend
        let theme: RFTheme = variant.dark ? .dark : .light
        let rows = TimelineProjection.items(state.messages, outbox: state.outbox, calendar: Calendar(identifier: .gregorian), unreadAnchorID: nil, media: state.media)
        let timeline = VStack(spacing: 8) {
            ForEach(rows, id: \.id) { TimelineRow(item: $0, isGroup: false, onAction: { _ in }) }
        }
        try capture(timeline.padding(.vertical, 8).frame(width: variant.width), name: "\(variant)", theme: theme, variant: variant)
        let viewer = MediaViewer(preview: MediaPreview(attachmentID: "s1#0", file: URL(fileURLWithPath: "/dev/null"), kind: .image), saved: nil, shareFile: nil, onAction: { _ in })
        try capture(viewer.frame(width: variant.width, height: 700), name: "\(variant)".replacingOccurrences(of: "media-send", with: "media-viewer"), theme: theme, variant: variant)
    }

    /// Media transfer states: a received video timed and boxed from the sender's metadata before
    /// download, then the unadmitted sends of the conversation.
    @Test(arguments: mediaVariants)
    func captureMediaTransferStates(_ variant: MediaVariant) throws {
        let state = ChatPreviews.mediaTransfer
        let theme: RFTheme = variant.dark ? .dark : .light
        let rows = TimelineProjection.items(state.messages, outbox: state.outbox, calendar: Calendar(identifier: .gregorian), unreadAnchorID: nil, media: state.media)
        let timeline = VStack(spacing: 8) {
            ForEach(rows, id: \.id) { TimelineRow(item: $0, isGroup: false, onAction: { _ in }) }
        }
        try capture(timeline.padding(.vertical, 8).frame(width: variant.width).environment(\.chatPeerName, state.displayTitle), name: "\(variant)".replacingOccurrences(of: "media-send", with: "media-transfer"), theme: theme, variant: variant)
        // Cancel of an uploading send asks first: it deletes the message for everyone.
        let confirmation = OutboxDeleteConfirmation(operationID: "s2", onAction: { _ in })
        try capture(confirmation.frame(width: variant.width, height: 360), name: "\(variant)".replacingOccurrences(of: "media-send", with: "media-delete-sending"), theme: theme, variant: variant)
    }

    private func capture(_ content: some View, name: String, theme: RFTheme, variant: MediaVariant) throws {
        let view = content
            .background(theme.bg)
            .environment(\.rfTheme, theme)
            .environment(\.colorScheme, variant.dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: variant.locale))
            .environment(\.layoutDirection, variant.direction)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true
        let data = try png(renderer)
        #expect(!data.isEmpty)
        guard let dir = ProcessInfo.processInfo.environment["CHAT_CAPTURE_DIR"], !dir.isEmpty else { return }
        let root = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: root.appendingPathComponent(name + ".png"))
    }

    private func png(_ renderer: ImageRenderer<some View>) throws -> Data {
        #if canImport(AppKit)
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { throw CaptureError() }
        return data
        #elseif canImport(UIKit)
        guard let data = renderer.uiImage?.pngData() else { throw CaptureError() }
        return data
        #endif
    }
}

private struct CaptureError: Error {}
