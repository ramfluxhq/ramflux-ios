// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RFDesign
import RFLocalization

/// Bottom Expression Tray toggled from the chat composer's Smile button (`STICKER-MEDIA-SPEC-01`).
/// Provides offline Stickers (pack strip + 4-column grid, single tap sends immediately) and
/// categorized Unicode Emoji (tap inserts into draft).
struct ExpressionTrayView: View {
    enum Tab: Int, CaseIterable {
        case stickers = 0
        case emoji = 1
    }

    static let trayHeight: CGFloat = 290

    let stickersEnabled: Bool
    let onSelectSticker: (String, String) -> Void
    let onSelectEmoji: (String) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @State private var activeTab: Tab = .stickers
    @State private var selectedPackID: String = ""
    @State private var selectedEmojiCategoryID: String = EmojiCatalog.categories.first?.id ?? "smileys"
    @State private var recentStickers: [StickerRef] = []
    @State private var recentEmojis: [String] = []

    private let catalog = StickerCatalog.shared
    private let stickerRecents = StickerRecentsStore()
    private let emojiRecents = EmojiRecentsStore()

    private static let recentsSectionID = "__recents__"

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().overlay(theme.line)
            switch activeTab {
            case .stickers:
                stickersTab
            case .emoji:
                emojiTab
            }
        }
        .frame(height: Self.trayHeight)
        .frame(maxWidth: .infinity)
        .background(theme.nav)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-expression-tray")
        .onAppear {
            loadRecents()
            if selectedPackID.isEmpty {
                selectedPackID = catalog.packs.first?.id ?? Self.recentsSectionID
            }
        }
    }

    private func loadRecents() {
        recentStickers = stickerRecents.load(validatingAgainst: catalog)
        recentEmojis = emojiRecents.load()
    }

    private var tabBar: some View {
        HStack(spacing: theme.gap) {
            tabButton(tab: .stickers, titleKey: "chat.expression.stickers", tag: "expression-tab-stickers")
            tabButton(tab: .emoji, titleKey: "chat.expression.emoji", tag: "expression-tab-emoji")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, 6)
    }

    private func tabButton(tab: Tab, titleKey: String, tag: String) -> some View {
        let selected = activeTab == tab
        return Button {
            activeTab = tab
        } label: {
            Text(FeatureChatStrings.text(titleKey, locale: locale))
                .rfFont(.caption, weight: selected ? .semibold : .medium)
                .foregroundStyle(selected ? theme.on_accent : theme.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? theme.accent : theme.surface, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(tag)
    }

    // MARK: Stickers Tab

    private var stickersTab: some View {
        VStack(spacing: 0) {
            packStrip
            Divider().overlay(theme.line.opacity(0.6))
            stickerGrid
        }
    }

    private var packStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !recentStickers.isEmpty {
                    packPill(
                        id: Self.recentsSectionID,
                        name: FeatureChatStrings.text("chat.expression.recents", locale: locale),
                        iconURL: nil,
                        isRecents: true
                    )
                }
                ForEach(catalog.packs) { pack in
                    packPill(
                        id: pack.id,
                        name: pack.localizedName(for: locale),
                        iconURL: pack.iconSticker.flatMap { catalog.thumbURL(for: $0) },
                        isRecents: false
                    )
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, 6)
        }
    }

    private func packPill(id: String, name: String, iconURL: URL?, isRecents: Bool) -> some View {
        let selected = selectedPackID == id
        return Button {
            selectedPackID = id
        } label: {
            HStack(spacing: 6) {
                if isRecents {
                    KitIcon(name: "clock-3", size: 16, tint: selected ? theme.accent : theme.secondary)
                } else if let iconURL {
                    PipelineImage(source: .file(iconURL), maxPixel: 64, contentMode: .fit)
                        .frame(width: 20, height: 20)
                }
                Text(name)
                    .rfFont(.caption, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? theme.text : theme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? theme.surface_white : theme.surface, in: Capsule())
            .overlay {
                Capsule().strokeBorder(selected ? theme.accent : Color.clear, lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sticker-pack-" + id)
    }

    private var activeStickers: [(packID: String, item: StickerItem)] {
        if selectedPackID == Self.recentsSectionID {
            return recentStickers.compactMap { ref in
                catalog.sticker(packID: ref.packID, stickerID: ref.stickerID).map { (ref.packID, $0) }
            }
        }
        guard let pack = catalog.pack(id: selectedPackID) ?? catalog.packs.first else { return [] }
        return pack.stickers.map { (pack.id, $0) }
    }

    private var stickerGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(activeStickers, id: \.item.file) { entry in
                    stickerCell(packID: entry.packID, item: entry.item)
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, 10)
        }
        .opacity(stickersEnabled ? 1 : KitMetrics.disabledAlpha)
    }

    private func stickerCell(packID: String, item: StickerItem) -> some View {
        Button {
            guard stickersEnabled else { return }
            recentStickers = stickerRecents.record(packID: packID, stickerID: item.id, catalog: catalog)
            onSelectSticker(packID, item.id)
        } label: {
            Group {
                if let url = catalog.thumbURL(for: item) ?? catalog.mainURL(for: item) {
                    PipelineImage(source: .file(url), maxPixel: 192, contentMode: .fit)
                } else {
                    Text(verbatim: item.emoji).font(.system(size: 36))
                }
            }
            .frame(width: 68, height: 68)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!stickersEnabled)
        .accessibilityLabel(Text(item.localizedLabel(for: locale)))
        .accessibilityIdentifier("sticker-cell-\(packID)-\(item.id)")
    }

    // MARK: Emoji Tab

    private var emojiTab: some View {
        VStack(spacing: 0) {
            emojiCategoryStrip
            Divider().overlay(theme.line.opacity(0.6))
            emojiGrid
        }
    }

    private var emojiCategoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if !recentEmojis.isEmpty {
                    let selected = selectedEmojiCategoryID == Self.recentsSectionID
                    Button {
                        selectedEmojiCategoryID = Self.recentsSectionID
                    } label: {
                        KitIcon(name: "clock-3", size: 18, tint: selected ? theme.accent : theme.secondary)
                            .frame(width: 34, height: 30)
                            .background(selected ? theme.surface_white : Color.clear, in: RoundedRectangle(cornerRadius: theme.radius_sm))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(FeatureChatStrings.text("chat.expression.recents", locale: locale)))
                    .accessibilityIdentifier("emoji-category-recents")
                }
                ForEach(EmojiCatalog.categories) { category in
                    let selected = selectedEmojiCategoryID == category.id
                    Button {
                        selectedEmojiCategoryID = category.id
                    } label: {
                        Text(verbatim: category.iconEmoji)
                            .font(.system(size: 18))
                            .frame(width: 34, height: 30)
                            .background(selected ? theme.surface_white : Color.clear, in: RoundedRectangle(cornerRadius: theme.radius_sm))
                            .overlay {
                                RoundedRectangle(cornerRadius: theme.radius_sm)
                                    .strokeBorder(selected ? theme.accent : Color.clear, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(FeatureChatStrings.text(category.titleKey, locale: locale)))
                    .accessibilityIdentifier("emoji-category-" + category.id)
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, 6)
        }
    }

    private var activeEmojis: [String] {
        if selectedEmojiCategoryID == Self.recentsSectionID, !recentEmojis.isEmpty {
            return recentEmojis
        }
        return EmojiCatalog.categories.first { $0.id == selectedEmojiCategoryID }?.emojis
            ?? EmojiCatalog.categories.first?.emojis
            ?? []
    }

    private var emojiGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 8)
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(activeEmojis, id: \.self) { emoji in
                    Button {
                        recentEmojis = emojiRecents.record(emoji)
                        onSelectEmoji(emoji)
                    } label: {
                        Text(verbatim: emoji)
                            .font(.system(size: 28))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: emoji))
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, 8)
        }
    }
}
