// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RFLocalization

public enum KitRowTrailing { case chevron, check, none }

/// Native tactile press highlight for list rows, conversation rows, group rows, and hub cards.
/// Uses SwiftUI's native `ButtonStyle` so scroll gestures never conflict and finger-down gives
/// immediate tinted surface highlight + subtle spring press scale.
public struct KitRowPressStyle: ButtonStyle {
    public var cornerRadius: CGFloat
    public var enabled: Bool
    @Environment(\.rfTheme) private var theme
    @Environment(\.kitPreviewPressed) private var previewPressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(cornerRadius: CGFloat = 0, enabled: Bool = true) {
        self.cornerRadius = cornerRadius
        self.enabled = enabled
    }

    public func makeBody(configuration: Configuration) -> some View {
        let livePressed = enabled && configuration.isPressed
        let highlighted = enabled && (configuration.isPressed || previewPressed)
        configuration.label
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(theme.selected)
                        .overlay {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .fill(theme.primary.opacity(0.05))
                        }
                }
            }
            .scaleEffect(livePressed && !reduceMotion ? 0.985 : 1.0)
            .animation(reduceMotion ? .none : .spring(response: 0.22, dampingFraction: 0.8), value: livePressed)
    }
}

public struct KitIconTile: View {
    var icon: String
    var tag: String?
    @Environment(\.rfTheme) private var theme
    public init(icon: String, tag: String? = nil) { self.icon = icon; self.tag = tag }
    public var body: some View {
        KitIcon(name: icon, size: KitMetrics.tileGlyph, tint: theme.text)
            .frame(width: KitMetrics.tile, height: KitMetrics.tile)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_sm))
            .kitTag(tag)
    }
}

public struct KitInfoButton: View {
    var label: String
    var tag: String?
    var action: () -> Void
    @Environment(\.rfTheme) private var theme
    public init(label: String = "", tag: String? = nil, action: @escaping () -> Void) {
        self.label = label
        self.tag = tag
        self.action = action
    }
    public var body: some View {
        KitHit(enabled: true, label: label.isEmpty ? RFDesignStrings.text("kit.info") : label, hitTag: tag.map { $0 + "-hit" }, action: action) {
            KitIcon(name: "info", size: KitMetrics.iconInfo, tint: theme.secondary)
                .frame(width: KitMetrics.iconButton, height: KitMetrics.iconButton)
                .kitTag(tag)
        }
    }
}

public struct KitRow: View {
    var label: String
    var action: () -> Void
    var icon: String?
    var value: String?
    var tagLabel: String?
    var trailing: KitRowTrailing
    var enabled: Bool
    var aiMarker: Bool
    var tag: String?
    @Environment(\.rfTheme) private var theme

    public init(
        _ label: String,
        action: @escaping () -> Void = {},
        icon: String? = nil,
        value: String? = nil,
        tagLabel: String? = nil,
        trailing: KitRowTrailing = .chevron,
        enabled: Bool = true,
        aiMarker: Bool = false,
        tag: String? = nil
    ) {
        self.aiMarker = aiMarker
        self.label = label
        self.action = action
        self.icon = icon
        self.value = value
        self.tagLabel = tagLabel
        self.trailing = trailing
        self.enabled = enabled
        self.tag = tag
    }

    public var body: some View {
        // A row whose copy fits on one line per text keeps the 58 pt master and its 8 pt inset.
        // When the label or the value wraps, the design gives the row 16 pt above and below
        // the text: the M/Row instances with a two-line value are 92 pt with the text centred.
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                content(lines: 1).padding(.vertical, KitMetrics.rowPadV)
                content(lines: nil).padding(.vertical, KitMetrics.rowPadVWrapped)
            }
            .padding(.horizontal, KitMetrics.gutter)
            .frame(maxWidth: .infinity, minHeight: KitMetrics.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowPressStyle(cornerRadius: 0, enabled: enabled))
        .kitHairline(theme.line)
        .opacity(enabled ? 1 : KitMetrics.disabledAlpha)
        .disabled(!enabled)
        .kitTag(tag)
        .preference(key: KitHits.self, value: tag.map { [$0: enabled] } ?? [:])
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
        .accessibilityValue(aiMarker ? RFDesignStrings.text("kit.ai.marker.accessibility") : "")
    }

    private func content(lines: Int?) -> some View {
        HStack(spacing: KitMetrics.rowGap) {
            if let icon { KitIconTile(icon: icon) }
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                if aiMarker {
                    HStack(spacing: KitMetrics.bubbleGap) {
                        KitLabel(label, size: theme.size_mobile_body, weight: .regular, color: theme.text, line: KitMetrics.lineTitle, lines: lines)
                        KitAIMarker()
                    }
                } else {
                    KitLabel(label, size: theme.size_mobile_body, weight: .regular, color: theme.text, line: KitMetrics.lineTitle, lines: lines)
                }
                if let value, !value.isEmpty {
                    KitLabel(value, size: theme.size_secondary, weight: .regular, color: theme.secondary, line: KitMetrics.lineSecondary, lines: lines)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let tagLabel, !tagLabel.isEmpty {
                KitLabel(tagLabel, size: theme.size_meta, weight: .semibold, color: theme.warning, line: KitMetrics.lineTitle)
                    .padding(.horizontal, KitMetrics.tagPadH)
                    .padding(.vertical, KitMetrics.tagPadV)
                    .background(theme.warning_bg, in: RoundedRectangle(cornerRadius: theme.radius_chip))
            }
            switch trailing {
            case .chevron: KitIcon(name: "chevron-right", size: KitMetrics.chevron, tint: theme.control)
            case .check: KitIcon(name: "circle-check", size: KitMetrics.chevron, tint: theme.text)
            case .none: EmptyView()
            }
        }
    }
}

public struct KitConversationRow<Avatar: View>: View {
    var title: String
    var preview: String
    var time: String
    var action: () -> Void
    var sender: String?
    var muted: Bool
    var pinned: Bool
    var read: Bool
    var badge: String?
    var enabled: Bool
    var aiMarker: Bool
    var tag: String?
    var avatar: Avatar
    @Environment(\.rfTheme) private var theme

    public init(
        _ title: String,
        preview: String,
        time: String,
        sender: String? = nil,
        muted: Bool = false,
        pinned: Bool = false,
        read: Bool = false,
        badge: String? = nil,
        enabled: Bool = true,
        aiMarker: Bool = false,
        tag: String? = nil,
        action: @escaping () -> Void = {},
        @ViewBuilder avatar: () -> Avatar
    ) {
        self.aiMarker = aiMarker
        self.title = title
        self.preview = preview
        self.time = time
        self.sender = sender
        self.muted = muted
        self.pinned = pinned
        self.read = read
        self.badge = badge
        self.enabled = enabled
        self.tag = tag
        self.action = action
        self.avatar = avatar()
    }

    public var body: some View {
        let hasUnread = badge.map { !$0.isEmpty } ?? false
        Button(action: action) {
            HStack(spacing: KitMetrics.avatarGap) {
                avatar
                VStack(alignment: .leading, spacing: KitMetrics.summaryGap) {
                    HStack(spacing: KitMetrics.bubbleGap) {
                        KitLabel(RFUntrustedText(title, kind: .identity).text, size: theme.size_mobile_body, weight: .semibold, color: theme.text, line: KitMetrics.lineTitle)
                        if aiMarker { KitAIMarker(tag: tag.map { $0 + "-ai" }) }
                        if muted { KitIcon(name: "bell-off", size: KitMetrics.metaIcon, tint: theme.secondary) }
                        Spacer(minLength: KitMetrics.bubbleGap)
                        if !time.isEmpty {
                            KitLabel(time, size: theme.size_mobile_caption, weight: hasUnread ? .semibold : .regular, color: hasUnread ? theme.primary : theme.secondary, line: KitMetrics.lineTitle)
                        }
                    }
                    HStack(spacing: KitMetrics.bubbleGap) {
                        if read { KitIcon(name: "check-check", size: KitMetrics.metaIcon, tint: theme.secondary) }
                        if let sender, !sender.isEmpty {
                            KitLabel(RFUntrustedText(sender, kind: .identity).text, size: theme.size_body, weight: hasUnread ? .medium : .regular, color: theme.text, line: KitMetrics.lineBody)
                        }
                        KitLabel(RFUntrustedText(preview, kind: .messageBody).text, size: theme.size_body, weight: hasUnread ? .medium : .regular, color: hasUnread ? theme.text : theme.secondary, line: KitMetrics.lineBody)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let badge, !badge.isEmpty {
                            KitLabel(badge, size: theme.size_meta, weight: .semibold, color: theme.on_badge, line: KitMetrics.lineTitle)
                                .padding(.horizontal, KitMetrics.listBadgePad)
                                .frame(minHeight: KitMetrics.listBadge)
                                .background(theme.badge, in: Capsule())
                        }
                        if pinned { KitIcon(name: "pin", size: KitMetrics.metaIcon, tint: theme.secondary) }
                    }
                }
                .padding(.trailing, KitMetrics.gutter)
                .padding(.vertical, KitMetrics.rowPadV)
                .frame(maxWidth: .infinity, minHeight: KitMetrics.conversation, alignment: .center)
                .kitHairline(theme.line)
            }
            .padding(.leading, KitMetrics.gutter)
            .frame(maxWidth: .infinity, minHeight: KitMetrics.conversation)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowPressStyle(cornerRadius: 0, enabled: enabled))
        .opacity(enabled ? 1 : KitMetrics.disabledAlpha)
        .disabled(!enabled)
        .kitTag(tag)
    }
}
