// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RFLocalization

public enum KitBubbleKind { case own, incoming, file }

public struct KitBubble: View {
    var bodyText: String
    var kind: KitBubbleKind
    var time: String?
    var edited: String?
    var sender: String?
    var agentTag: String?
    var aiMarker: Bool
    var aiMarkerTag: String?
    var pending: Bool
    var read: Bool
    var sentOnly: Bool
    var failed: Bool
    var transient: Bool
    /// A deleted message: the tombstone keeps the bubble's place and shape on the quiet surface, with italic secondary text, no ticks.
    var deleted: Bool
    var fileName: String?
    var fileMeta: String?
    var fileIcon: String
    /// Replaces the file glyph in the tile (for example a progress ring while a file downloads).
    var fileLeading: AnyView?
    /// Actions under the file's meta line (Cancel, Retry, Download).
    var fileActions: AnyView?
    var maxWidth: CGFloat?
    var tag: String?
    @Environment(\.rfTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(
        _ bodyText: String,
        kind: KitBubbleKind = .own,
        time: String? = nil,
        edited: String? = nil,
        sender: String? = nil,
        agentTag: String? = nil,
        aiMarker: Bool = false,
        aiMarkerTag: String? = nil,
        pending: Bool = false,
        read: Bool = false,
        sentOnly: Bool = false,
        failed: Bool = false,
        transient: Bool = false,
        deleted: Bool = false,
        fileName: String? = nil,
        fileMeta: String? = nil,
        fileIcon: String = "file-text",
        fileLeading: AnyView? = nil,
        fileActions: AnyView? = nil,
        maxWidth: CGFloat? = nil,
        tag: String? = nil
    ) {
        self.bodyText = bodyText
        self.kind = kind
        self.time = time
        self.edited = edited
        self.sender = sender
        self.agentTag = agentTag
        self.aiMarker = aiMarker
        self.aiMarkerTag = aiMarkerTag
        self.pending = pending
        self.read = read
        self.sentOnly = sentOnly
        self.failed = failed
        self.transient = transient
        self.deleted = deleted
        self.fileName = fileName
        self.fileMeta = fileMeta
        self.fileIcon = fileIcon
        self.fileLeading = fileLeading
        self.fileActions = fileActions
        self.maxWidth = maxWidth
        self.tag = tag
    }

    public var body: some View {
        let own = kind == .own
        let fill = deleted ? Color.clear : (own ? theme.outgoing : theme.incoming)
        let ink = deleted ? theme.secondary : (own ? theme.outgoing_text : theme.text)
        let meta = deleted ? theme.secondary : (own ? theme.outgoing_meta : theme.incoming_meta)
        let shape = bubbleShape
        KitBubbleWidth(fixed: maxWidth, token: theme.mobile_bubble_max, fraction: KitMetrics.bubbleWidthFraction) {
            content(own: own, ink: ink, meta: meta)
                .padding(.horizontal, kind == .file ? KitMetrics.bubblePadV : KitMetrics.bubblePadH)
                .padding(.vertical, KitMetrics.bubblePadV)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(fill, in: shape)
        .overlay { if failed { shape.strokeBorder(theme.danger, lineWidth: KitMetrics.controlStroke) } else if deleted { shape.strokeBorder(theme.line, lineWidth: KitMetrics.hairline) } }
        .opacity(transient ? 0 : 1)
        .kitTag(tag)
    }

    private func content(own: Bool, ink: Color, meta: Color) -> some View {
        VStack(alignment: .leading, spacing: KitMetrics.bubbleGap) {
            if kind == .incoming && (!(sender ?? "").isEmpty || !(agentTag ?? "").isEmpty || aiMarker) {
                HStack(alignment: .center, spacing: KitMetrics.headerGap) {
                    if let sender, !sender.isEmpty {
                        KitLabel(RFUntrustedText(sender, kind: .identity).text, size: theme.size_secondary, weight: .semibold, color: theme.text, line: KitMetrics.lineSecondary)
                    }
                    if aiMarker {
                        KitAIMarker(tag: aiMarkerTag)
                            .fixedSize()
                    }
                    if let agentTag, !agentTag.isEmpty {
                        KitLabel(agentTag, size: theme.size_mobile_caption, weight: .semibold, color: theme.secondary, line: KitMetrics.lineTitle, role: .latin)
                            .padding(.horizontal, KitMetrics.chipPadH)
                            .frame(minHeight: KitMetrics.agentTag)
                            .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_chip))
                    }
                }
            }
            if kind == .file {
                fileRow(meta: meta)
            } else {
                // At accessibility text sizes or when rendering block Markdown (tables, fenced code,
                // headings, lists), the meta cluster moves under the content (trailing), so a narrow
                // bubble does not squeeze the message or block elements into a cramped column.
                let stackMeta = typeSize.isAccessibilitySize || (!deleted && KitMessageText.hasBlockMarkdown(bodyText))
                let layout = stackMeta
                    ? AnyLayout(VStackLayout(alignment: .trailing, spacing: KitMetrics.bubbleGap))
                    : AnyLayout(HStackLayout(alignment: .bottom, spacing: KitMetrics.headerGap))
                layout {
                    if deleted { Text(verbatim: bodyText).italic().rfFont(.size(theme.size_mobile_body)).foregroundStyle(ink) } else { KitMessageText(bodyText, color: ink) }
                    metaCluster(own: own, ink: ink, meta: meta)
                }
            }
        }
    }

    private func metaCluster(own: Bool, ink: Color, meta: Color) -> some View {
        KitReceiptMeta(edited: edited, time: time, pending: pending, own: own, deleted: deleted, read: read, sentOnly: sentOnly, ink: ink, meta: meta)
    }

    private var bubbleShape: UnevenRoundedRectangle {
        if kind == .file {
            return UnevenRoundedRectangle(
                topLeadingRadius: theme.radius_bubble_joined,
                bottomLeadingRadius: theme.radius_bubble,
                bottomTrailingRadius: theme.radius_bubble,
                topTrailingRadius: theme.radius_bubble
            )
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: theme.radius_bubble,
            bottomLeadingRadius: theme.radius_bubble,
            bottomTrailingRadius: theme.radius_bubble,
            topTrailingRadius: theme.radius_bubble
        )
    }

    /// The file card. At default sizes the glyph sits beside the name and the meta line. At the
    /// accessibility sizes it stacks above them, the name wraps (middle truncation only past
    /// three lines) and the state, the time and the actions each get their own wrapping line, so
    /// nothing is truncated away.
    private func fileRow(meta: Color) -> some View {
        let large = typeSize.isAccessibilitySize
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: KitMetrics.headerGap))
            : AnyLayout(HStackLayout(spacing: KitMetrics.headerGap))
        let tile = Group {
            if let fileLeading { fileLeading } else { KitIcon(name: fileIcon, size: KitMetrics.fileGlyph, tint: theme.text) }
        }
        .frame(width: KitMetrics.fileTile, height: KitMetrics.fileTile)
        .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_md))
        return layout {
            tile
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                KitFileName(fileName ?? "", wraps: large)
                let details = large
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: KitMetrics.labelGap))
                    : AnyLayout(HStackLayout(spacing: KitMetrics.headerGap))
                details {
                    if let fileMeta, !fileMeta.isEmpty {
                        KitLabel(fileMeta, size: theme.size_mobile_caption, weight: .regular, color: meta, line: KitMetrics.lineTitle, role: .latin, tracking: 1, lines: nil)
                    }
                    if let time, !time.isEmpty {
                        KitLabel(time, size: theme.size_mobile_caption, weight: .regular, color: meta, line: KitMetrics.lineTitle, role: .latin)
                    }
                }
                if let fileActions { fileActions }
            }
        }
    }
}

/// The time and delivery cluster of a message: edited mark, clock, then the pending clock or the
/// sent, delivered and read ticks. Text bubbles carry it inside the bubble; media tiles carry it on
/// their own line under the tile, in the same order.
public struct KitReceiptMeta: View {
    var edited: String?
    var time: String?
    var pending: Bool
    var own: Bool
    var deleted: Bool
    var read: Bool
    var sentOnly: Bool
    var ink: Color
    var meta: Color
    @Environment(\.rfTheme) private var theme

    public init(edited: String? = nil, time: String?, pending: Bool = false, own: Bool, deleted: Bool = false, read: Bool = false, sentOnly: Bool = false, ink: Color, meta: Color) {
        self.edited = edited; self.time = time; self.pending = pending; self.own = own; self.deleted = deleted
        self.read = read; self.sentOnly = sentOnly; self.ink = ink; self.meta = meta
    }

    public var body: some View {
        HStack(spacing: KitMetrics.replyRadius) {
            if let edited, !edited.isEmpty {
                KitLabel(edited, size: theme.size_mobile_caption, weight: .regular, color: meta, line: KitMetrics.lineTitle, role: .latin)
            }
            if let time, !time.isEmpty {
                KitLabel(time, size: theme.size_mobile_caption, weight: .regular, color: meta, line: KitMetrics.lineTitle, role: .latin)
            }
            if pending { KitIcon(name: "clock-3", size: KitMetrics.metaIcon, tint: meta) }
            // One check: sent, no device has confirmed delivery yet. Two checks: delivered; two
            // checks in the text colour: read on at least one device.
            if own && !deleted && !pending && (read || !(time ?? "").isEmpty) {
                KitIcon(name: sentOnly && !read ? "check" : "check-check", size: KitMetrics.metaIcon, tint: read ? ink : meta)
            }
        }
        .fixedSize()
        // The ticks and the clock are drawn as hidden icons; their meaning is the cluster's value.
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(receiptStatus))
    }

    /// What the ticks or the clock say, for assistive technology (empty when nothing is drawn).
    private var receiptStatus: String {
        if pending { return RFDesignStrings.text("kit.receipt.pending") }
        guard own, !deleted, read || !(time ?? "").isEmpty else { return "" }
        if read { return RFDesignStrings.text("kit.receipt.read") }
        return RFDesignStrings.text(sentOnly ? "kit.receipt.sent" : "kit.receipt.delivered")
    }
}
