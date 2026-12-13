// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A titled card grouping rows or controls on a single elevated surface (`theme.surface_white`)
/// with a subtle `theme.line` hairline border and `theme.radius_card` corner radius.
public struct KitSectionCard<Content: View>: View {
    var title: String?
    var footer: String?
    var tag: String?
    var content: Content
    @Environment(\.rfTheme) private var theme

    public init(
        _ title: String? = nil,
        footer: String? = nil,
        tag: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.tag = tag
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: theme.gap / 2) {
            if let title, !title.isEmpty {
                Text(title)
                    .rfFont(.caption)
                    .foregroundStyle(theme.secondary)
                    .padding(.horizontal, theme.gap)
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface_white)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
            .overlay {
                RoundedRectangle(cornerRadius: theme.radius_card)
                    .strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
            }
            if let footer, !footer.isEmpty {
                Text(footer)
                    .rfFont(.caption)
                    .foregroundStyle(theme.secondary)
                    .padding(.horizontal, theme.gap)
            }
        }
        .kitContainerTag(tag)
    }
}

/// A hairline-separated key/value metadata row inside a `KitSectionCard`, replacing raw `LabeledContent`.
public struct KitKeyValueRow: View {
    var title: String
    var value: String
    var icon: String?
    var mono: Bool
    var hairline: Bool
    var tag: String?
    @Environment(\.rfTheme) private var theme

    public init(
        _ title: String,
        value: String,
        icon: String? = nil,
        mono: Bool = false,
        hairline: Bool = true,
        tag: String? = nil
    ) {
        self.title = title
        self.value = value
        self.icon = icon
        self.mono = mono
        self.hairline = hairline
        self.tag = tag
    }

    public var body: some View {
        HStack(spacing: KitMetrics.rowGap) {
            if let icon {
                KitIcon(name: icon, size: KitMetrics.iconInfo, tint: theme.secondary)
            }
            KitLabel(title, size: theme.size_mobile_body, weight: .regular, color: theme.text, line: KitMetrics.lineBody, lines: 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if mono {
                KitIdentifierText(value, color: theme.secondary)
            } else {
                KitLabel(value, size: theme.size_body, weight: .regular, color: theme.secondary, line: KitMetrics.lineBody, lines: 2)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, KitMetrics.summaryGap)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
        .overlay(alignment: .bottom) {
            if hairline {
                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
            }
        }
        .accessibilityElement(children: .combine)
        .kitTag(tag)
    }
}

/// In-memory cache of local image bytes loaded off the main thread so SwiftUI views never call
/// synchronous `UIImage(contentsOfFile:)` inside `body`.
public final class KitLocalFileImageCache: @unchecked Sendable {
    public static let shared = KitLocalFileImageCache()
    private let cache = NSCache<NSString, NSData>()
    private init() { cache.countLimit = 128 }

    public func cachedData(for path: String) -> Data? {
        cache.object(forKey: path as NSString) as Data?
    }

    public func loadData(for path: String) async -> Data? {
        if let existing = cachedData(for: path) { return existing }
        let loaded: Data? = await Task.detached(priority: .utility) {
            try? Data(contentsOf: URL(fileURLWithPath: path))
        }.value
        if let loaded, !loaded.isEmpty {
            cache.setObject(loaded as NSData, forKey: path as NSString)
            return loaded
        }
        return nil
    }

    public func invalidate(path: String) {
        cache.removeObject(forKey: path as NSString)
    }
}

/// Renders an image from a local file path asynchronously off the main thread, showing `placeholder`
/// while loading or when the file is absent.
public struct KitLocalFileImage<Placeholder: View>: View {
    var path: String?
    var placeholder: Placeholder
    @State private var data: Data?

    public init(path: String?, @ViewBuilder placeholder: () -> Placeholder) {
        self.path = path
        self.placeholder = placeholder()
        _data = State(initialValue: path.flatMap { KitLocalFileImageCache.shared.cachedData(for: $0) })
    }

    public var body: some View {
        Group {
            if let image = decodedImage {
                image.resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: path) {
            guard let path, !path.isEmpty else { data = nil; return }
            data = await KitLocalFileImageCache.shared.loadData(for: path)
        }
    }

    private var decodedImage: Image? {
        guard let data, !data.isEmpty else { return nil }
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #elseif canImport(AppKit)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #else
        return nil
        #endif
    }
}
