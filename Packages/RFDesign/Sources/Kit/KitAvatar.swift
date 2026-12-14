// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum KitAvatarKind { case person, agent, channel }

public struct KitAvatar: View {
    var label: String
    var size: CGFloat
    var kind: KitAvatarKind
    var icon: String
    var ring: Bool
    var imageData: Data?
    var tag: String?
    @Environment(\.rfTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var asyncDecoded: (key: String, image: KitPlatformImage)?

    public init(_ label: String, size: CGFloat, kind: KitAvatarKind, icon: String = "orbit", ring: Bool = false, imageData: Data? = nil, tag: String? = nil) {
        self.label = label
        self.size = size
        self.kind = kind
        self.icon = icon
        self.ring = ring
        self.imageData = imageData
        self.tag = tag
    }

    public var body: some View {
        let radius = kind == .agent ? kitAgentRadius(size) : size / 2
        let fill: Color = switch kind {
        case .person: theme.avatar_person
        case .agent: theme.agent_av
        case .channel: theme.surface
        }
        let shape = RoundedRectangle(cornerRadius: radius)
        let pixelSize = max(1, Int((size * max(1, displayScale)).rounded()))
        let cacheKey = imageData.flatMap { $0.isEmpty ? nil : KitAvatarCache.key(for: $0, pixelSize: pixelSize) }
        let cached = cacheKey.flatMap { KitAvatarCache.shared.cachedImage(forKey: $0) }
        let resolved: KitPlatformImage? = cached ?? (cacheKey != nil && asyncDecoded?.key == cacheKey ? asyncDecoded?.image : nil)
        ZStack {
            if let resolved {
                swiftUIImage(resolved)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
            } else {
                switch kind {
                case .person:
                    if label.isEmpty {
                        KitIcon(name: icon, size: kitAgentGlyph(size), tint: theme.secondary)
                    } else {
                        KitLabel(label, size: kitPersonInitial(size), weight: .semibold, color: theme.text, line: KitMetrics.lineTitle, scales: false)
                    }
                case .agent:
                    KitIcon(name: icon, size: kitAgentGlyph(size), tint: theme.on_agent_av)
                case .channel:
                    KitIcon(name: "hash", size: kitAgentGlyph(size), tint: theme.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .background(fill, in: shape)
        .overlay { if ring { shape.strokeBorder(theme.text, lineWidth: KitMetrics.emphasis) } }
        .clipShape(shape)
        .kitTag(tag)
        .task(id: cacheKey) {
            guard let cacheKey, let data = imageData, !data.isEmpty else {
                asyncDecoded = nil
                return
            }
            if KitAvatarCache.shared.cachedImage(forKey: cacheKey) != nil {
                return
            }
            if let image = await KitAvatarCache.shared.decodeImage(for: data, pixelSize: pixelSize) {
                asyncDecoded = (cacheKey, image)
            }
        }
    }

    private func swiftUIImage(_ image: KitPlatformImage) -> Image {
        #if canImport(UIKit)
        Image(uiImage: image)
        #elseif canImport(AppKit)
        Image(nsImage: image)
        #endif
    }
}
