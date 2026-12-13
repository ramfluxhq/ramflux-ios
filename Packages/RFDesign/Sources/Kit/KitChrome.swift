// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import CoreGraphics
import RFLocalization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct KitHeaderMenuItem {
    public var icon: String?
    public var label: String
    public var destructive: Bool
    public var tag: String?
    public var action: () -> Void
    public init(_ label: String, icon: String? = nil, destructive: Bool = false, tag: String? = nil, action: @escaping () -> Void) {
        self.label = label
        self.icon = icon
        self.destructive = destructive
        self.tag = tag
        self.action = action
    }
}

public struct KitHeaderAction {
    public var icon: String
    public var label: String
    public var tag: String?
    public var action: () -> Void
    public var menuItems: [KitHeaderMenuItem]?
    public init(icon: String, label: String? = nil, tag: String? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label ?? icon
        self.tag = tag
        self.action = action
        self.menuItems = nil
    }
    public static func menu(icon: String, label: String, tag: String? = nil, items: [KitHeaderMenuItem]) -> KitHeaderAction {
        var entry = KitHeaderAction(icon: icon, label: label, tag: tag, action: {})
        entry.menuItems = items
        return entry
    }
}

private enum KitMenuIconCache {
    @MainActor private static var images: [String: Image] = [:]

    @MainActor static func image(named name: String, size: CGFloat = 18) -> Image? {
        let key = "\(name)@\(Int(size))"
        if let cached = images[key] { return cached }
        guard let paths = KitIconPaths.glyphs[name] else { return nil }
        let scale: CGFloat = 2
        let pixels = Int((size * scale).rounded())
        guard let ctx = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(pixels))
        ctx.scaleBy(x: scale, y: -scale)
        let factor = size / 24
        ctx.setLineWidth(2 * factor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for ops in paths {
            let cgPath = kitPath(ops).applying(CGAffineTransform(scaleX: factor, y: factor)).cgPath
            ctx.addPath(cgPath)
            ctx.strokePath()
        }
        guard let cgImage = ctx.makeImage() else { return nil }
        #if canImport(UIKit)
        let uiImage = UIImage(cgImage: cgImage, scale: scale, orientation: .up).withRenderingMode(.alwaysTemplate)
        let swiftUI = Image(uiImage: uiImage)
        #elseif canImport(AppKit)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
        nsImage.isTemplate = true
        let swiftUI = Image(nsImage: nsImage)
        #else
        let swiftUI = Image(decorative: cgImage, scale: scale)
        #endif
        images[key] = swiftUI
        return swiftUI
    }
}

public struct KitTab {
    public var icon: String
    public var label: String
    public var latin: Bool
    public var badge: String?
    public var hitTag: String?
    public init(icon: String, label: String, latin: Bool = false, badge: String? = nil, hitTag: String? = nil) {
        self.icon = icon
        self.label = label
        self.latin = latin
        self.badge = badge
        self.hitTag = hitTag
    }
}

public struct KitStatusBar: View {
    var time: String
    var tag: String?
    @Environment(\.rfTheme) private var theme
    public init(time: String, tag: String? = nil) { self.time = time; self.tag = tag }
    public var body: some View {
        HStack {
            KitLabel(time, size: theme.size_body, weight: .semibold, color: theme.text, line: KitMetrics.lineBody, role: .latin, scales: false)
            Spacer(minLength: KitMetrics.statusGap)
            HStack(spacing: KitMetrics.statusGap) {
                KitIcon(name: "signal", size: KitMetrics.statusIcon, tint: theme.text)
                KitIcon(name: "wifi", size: KitMetrics.statusIcon, tint: theme.text)
                KitIcon(name: "battery-full", size: KitMetrics.statusBattery, tint: theme.text)
            }
        }
        .padding(.horizontal, KitMetrics.statusPad)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.statusBar)
        .background(theme.bg)
        .kitTag(tag)
    }
}

public struct KitHomeIndicator: View {
    var tag: String?
    @Environment(\.rfTheme) private var theme
    public init(tag: String? = nil) { self.tag = tag }
    public var body: some View {
        Capsule()
            .fill(theme.text)
            .frame(width: KitMetrics.homeWidth, height: KitMetrics.homeHeight)
            .kitTag(tag)
    }
}

public struct KitPageHeader: View {
    var title: String
    var large: Bool
    var subtitle: String?
    var onBack: (() -> Void)?
    var onInfo: (() -> Void)?
    var actionLabel: String?
    var onAction: (() -> Void)?
    var actions: [KitHeaderAction]
    var latin: Bool
    var tag: String?
    @Environment(\.rfTheme) private var theme

    public init(
        _ title: String,
        large: Bool = false,
        subtitle: String? = nil,
        onBack: (() -> Void)? = nil,
        onInfo: (() -> Void)? = nil,
        actionLabel: String? = nil,
        onAction: (() -> Void)? = nil,
        actions: [KitHeaderAction] = [],
        latin: Bool = false,
        tag: String? = nil
    ) {
        self.title = title
        self.large = large
        self.subtitle = subtitle
        self.onBack = onBack
        self.onInfo = onInfo
        self.actionLabel = actionLabel
        self.onAction = onAction
        self.actions = actions
        self.latin = latin
        self.tag = tag
    }

    public var body: some View {
        HStack(spacing: KitMetrics.headerGap) {
            if !large, let onBack {
                KitIconHit(icon: "chevron-left", size: KitMetrics.iconBack, tint: theme.text, label: RFDesignStrings.text("kit.back"), tag: tag.map { $0 + "-back" }, action: onBack)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !title.isEmpty {
                    KitLabel(
                        title,
                        size: large ? theme.size_mobile_large_title : theme.size_title,
                        weight: large ? .bold : .semibold,
                        color: theme.text,
                        line: large ? KitMetrics.lineTight : KitMetrics.lineTitle,
                        role: latin ? .latin : .ui,
                        lines: 2
                    )
                }
                if large, let subtitle, !subtitle.isEmpty {
                    KitLabel(subtitle, size: theme.size_meta, weight: .regular, color: theme.secondary, line: KitMetrics.lineTitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !large, let onInfo {
                KitIconHit(icon: "info", size: KitMetrics.iconInfo, tint: theme.secondary, label: RFDesignStrings.text("kit.info"), tag: tag.map { $0 + "-info" }, action: onInfo)
            }
            if !large, let actionLabel, let onAction {
                KitHit(enabled: true, label: actionLabel, hitTag: tag.map { $0 + "-action" }, action: onAction) {
                    KitLabel(actionLabel, size: theme.size_body, weight: .semibold, color: theme.text, line: KitMetrics.lineBody)
                        .padding(.horizontal, KitMetrics.headerGap)
                        .frame(minHeight: KitMetrics.hit)
                }
            }
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                if let menuItems = action.menuItems {
                    Menu {
                        ForEach(Array(menuItems.enumerated()), id: \.offset) { _, item in
                            Button(role: item.destructive ? .destructive : nil, action: item.action) {
                                if let icon = item.icon, let glyph = KitMenuIconCache.image(named: icon) {
                                    Label { Text(item.label) } icon: { glyph }
                                } else {
                                    Text(item.label)
                                }
                            }
                            .accessibilityIdentifier(item.tag ?? "")
                        }
                    } label: {
                        KitIcon(name: action.icon, size: KitMetrics.iconAction, tint: theme.text)
                            .frame(width: KitMetrics.hit, height: KitMetrics.hit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.label)
                    .kitTag(action.tag)
                } else {
                    KitIconHit(icon: action.icon, size: KitMetrics.iconAction, tint: theme.text, label: action.label, tag: action.tag, action: action.action)
                }
            }
        }
        .padding(.leading, KitMetrics.gutter)
        .padding(.trailing, large ? KitMetrics.headerGap : KitMetrics.gutter)
        .padding(.vertical, KitMetrics.summaryGap)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.header)
        .background(theme.bg)
        .kitHairline(theme.line)
        .kitContainerTag(tag)
    }
}

public struct KitChatHeader<Avatar: View>: View {
    var title: String
    var subtitle: String?
    var onBack: () -> Void
    var onCall: (() -> Void)?
    var onVideoCall: (() -> Void)?
    var onMore: (() -> Void)?
    var moreLabel: String?
    var moreTag: String?
    var aiMarker: Bool
    var tag: String?
    var avatar: Avatar
    @Environment(\.rfTheme) private var theme

    public init(
        _ title: String,
        subtitle: String?,
        onBack: @escaping () -> Void,
        onCall: (() -> Void)? = nil,
        onVideoCall: (() -> Void)? = nil,
        onMore: (() -> Void)? = nil,
        moreLabel: String? = nil,
        moreTag: String? = nil,
        aiMarker: Bool = false,
        tag: String? = nil,
        @ViewBuilder avatar: () -> Avatar
    ) {
        self.aiMarker = aiMarker
        self.title = title
        self.subtitle = subtitle
        self.onBack = onBack
        self.onCall = onCall
        self.onVideoCall = onVideoCall
        self.onMore = onMore
        self.moreLabel = moreLabel
        self.moreTag = moreTag
        self.tag = tag
        self.avatar = avatar()
    }

    public var body: some View {
        HStack(spacing: KitMetrics.headerGap) {
            KitIconHit(icon: "chevron-left", size: KitMetrics.iconBack, tint: theme.text, label: RFDesignStrings.text("kit.back"), tag: tag.map { $0 + "-back" }, action: onBack)
            avatar
            VStack(alignment: .leading, spacing: 0) {
                if aiMarker {
                    HStack(spacing: KitMetrics.bubbleGap) {
                        KitLabel(RFUntrustedText(title, kind: .identity).text, size: theme.size_mobile_body, weight: .semibold, color: theme.text, line: KitMetrics.lineTitle)
                        KitAIMarker(tag: tag.map { $0 + "-ai" })
                    }
                } else {
                    KitLabel(RFUntrustedText(title, kind: .identity).text, size: theme.size_mobile_body, weight: .semibold, color: theme.text, line: KitMetrics.lineTitle)
                }
                if let subtitle, !subtitle.isEmpty {
                    KitLabel(subtitle, size: theme.size_meta, weight: .regular, color: theme.secondary, line: KitMetrics.lineTitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onCall { KitIconHit(icon: "phone", size: KitMetrics.iconBack, tint: theme.text, label: RFDesignStrings.text("kit.call"), action: onCall) }
            if let onVideoCall { KitIconHit(icon: "video", size: KitMetrics.iconBack, tint: theme.text, label: RFDesignStrings.text("kit.videoCall"), tag: tag.map { $0 + "-video-call" }, action: onVideoCall) }
            if let onMore { KitIconHit(icon: "ellipsis", size: KitMetrics.iconBack, tint: theme.text, label: moreLabel ?? RFDesignStrings.text("kit.more"), tag: moreTag, action: onMore) }
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, KitMetrics.headerPadV)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.header)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                theme.bg.opacity(0.84)
            }
        }
        .kitHairline(theme.line)
        .kitContainerTag(tag)
    }
}

public struct KitTabBar: View {
    var tabs: [KitTab]
    var selected: Int
    var onSelect: (Int) -> Void
    var tag: String?
    @Environment(\.rfTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var activeTabPill
    @State private var pressedIndex: Int?

    public init(tabs: [KitTab], selected: Int, onSelect: @escaping (Int) -> Void, tag: String? = nil) {
        self.tabs = tabs
        self.selected = selected
        self.onSelect = onSelect
        self.tag = tag
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                let on = index == selected
                let pressing = pressedIndex == index
                let tint = on ? theme.primary : theme.secondary.opacity(0.78)
                KitHit(
                    enabled: true,
                    label: tab.label,
                    hitTag: tab.hitTag ?? tag.map { "\($0)-\(index)" },
                    selected: on,
                    onPress: { down in
                        if down { pressedIndex = index }
                        else if pressedIndex == index { pressedIndex = nil }
                    },
                    action: { onSelect(index) }
                ) {
                    VStack(spacing: KitMetrics.tabGap) {
                        ZStack(alignment: .topTrailing) {
                            KitIcon(name: tab.icon, size: KitMetrics.tabIcon, tint: tint)
                            if let badge = tab.badge {
                                KitLabel(badge, size: theme.size_mobile_caption, weight: .semibold, color: theme.on_badge, line: KitMetrics.lineTitle)
                                    .padding(.horizontal, KitMetrics.tabBadgePad)
                                    .frame(minWidth: KitMetrics.tabBadgeMin, minHeight: KitMetrics.tabBadge)
                                    .background(theme.badge, in: Capsule())
                                    .alignmentGuide(.trailing) { $0[.trailing] - KitMetrics.badgeX }
                                    .alignmentGuide(.top) { $0[.top] - KitMetrics.badgeY }
                            }
                        }
                        .frame(width: KitMetrics.tabIcon, height: KitMetrics.tabIcon)
                        KitLabel(
                            tab.label,
                            size: theme.size_mobile_caption,
                            weight: on ? .semibold : .medium,
                            color: tint,
                            line: KitMetrics.lineTitle,
                            role: tab.latin ? .latin : .ui
                        )
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: KitMetrics.tab)
                    .background {
                        if on {
                            Capsule()
                                .fill(theme.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                                .overlay {
                                    Capsule().strokeBorder(theme.primary.opacity(colorScheme == .dark ? 0.22 : 0.15), lineWidth: 0.75)
                                }
                                .matchedGeometryEffect(id: "kit-tab-active-pill", in: activeTabPill)
                        } else if pressing {
                            Capsule()
                                .fill(theme.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                        }
                    }
                    .scaleEffect(pressing && !reduceMotion ? 0.94 : 1.0)
                    .animation(reduceMotion ? .none : .spring(response: 0.22, dampingFraction: 0.78), value: pressing)
                }
                .frame(maxWidth: .infinity, minHeight: KitMetrics.tab)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, KitMetrics.tabPadTop)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.tabBar)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule().fill(theme.surface_white.opacity(colorScheme == .dark ? 0.18 : 0.34))
                }
        }
        .overlay {
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.45), theme.line.opacity(0.6)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        }
        .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 6)
        .animation(reduceMotion ? .none : .spring(response: 0.32, dampingFraction: 0.78), value: selected)
        .kitContainerTag(tag)
    }
}
