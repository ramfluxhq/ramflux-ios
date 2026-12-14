// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Categorized offline Unicode emoji catalog (~250 common emojis across 6 categories) for the
/// composer Expression Tray and the expanded message reaction sheet.
public enum EmojiCatalog {
    public struct Category: Identifiable, Equatable, Sendable {
        public let id: String
        public let titleKey: String
        public let iconEmoji: String
        public let emojis: [String]
    }

    public static let categories: [Category] = [
        Category(
            id: "smileys",
            titleKey: "chat.emoji.category.smileys",
            iconEmoji: "😀",
            emojis: [
                "😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂",
                "🙂", "🙃", "🫠", "😉", "😊", "😇", "🥰", "😍",
                "🤩", "😘", "😗", "😚", "😙", "🥲", "😋", "😛",
                "😜", "🤪", "😝", "🤑", "🤗", "🤭", "🫢", "🫣",
                "🤫", "🤔", "🫡", "🤐", "🤨", "😐", "😑", "😶",
                "😏", "😒", "🙄", "😬", "😈", "🤥", "😌", "😔",
                "😪", "🤤", "😴", "😷", "🤒", "🤕", "🤢", "🤮",
                "🤧", "🥵", "🥶", "🥴", "😵", "🤯", "🤠", "🥳",
                "🥸", "😎", "🤓", "🧐", "😕", "🫤", "😟", "🙁",
                "😮", "😯", "😲", "😳", "🥺", "🥹", "😦", "😧",
                "😨", "😰", "😥", "😢", "😭", "😱", "😖", "😣",
                "😞", "😓", "😩", "😫", "🥱", "😤", "😡", "😠",
            ]
        ),
        Category(
            id: "gestures",
            titleKey: "chat.emoji.category.gestures",
            iconEmoji: "👋",
            emojis: [
                "👋", "🤚", "🖐️", "✋", "🖖", "🫱", "🫲", "👌",
                "🤌", "🤏", "✌️", "🤞", "🫰", "🤟", "🤘", "🤙",
                "👈", "👉", "👆", "👇", "☝️", "🫵", "👍", "👎",
                "✊", "👊", "🤛", "🤜", "👏", "🙌", "🫶", "👐",
                "🤲", "🤝", "🙏", "✍️", "💪", "👀", "🧠", "🫂",
                "🤷", "🤦", "🙋", "🙆", "🙅", "💁", "🙇", "🎉",
            ]
        ),
        Category(
            id: "hearts",
            titleKey: "chat.emoji.category.hearts",
            iconEmoji: "❤️",
            emojis: [
                "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
                "🤎", "💔", "❣️", "💕", "💞", "💓", "💗", "💖",
                "💘", "💝", "💯", "💢", "💥", "💫", "💦", "💨",
                "✨", "🔥", "⚡", "🌟", "⭐", "🌈", "☀️", "🌙",
                "✅", "❌", "⭕", "❓", "❗", "💡", "📌", "🔔",
            ]
        ),
        Category(
            id: "animals",
            titleKey: "chat.emoji.category.animals",
            iconEmoji: "🐶",
            emojis: [
                "🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼",
                "🐨", "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🙈",
                "🙉", "🙊", "🐔", "🐧", "🐦", "🦆", "🦉", "🐝",
                "🦋", "🐢", "🐙", "🐳", "🐬", "🦄", "🌸", "🌹",
                "🌻", "🍀", "🌿", "🌵", "🍁", "🌊", "❄️", "🌈",
            ]
        ),
        Category(
            id: "food",
            titleKey: "chat.emoji.category.food",
            iconEmoji: "☕",
            emojis: [
                "☕", "🍵", "🧋", "🍺", "🍻", "🥂", "🍷", "🍹",
                "🍎", "🍓", "🍑", "🍒", "🍉", "🍋", "🥑", "🌽",
                "🍕", "🍔", "🍟", "🌭", "🌮", "🌯", "🍜", "🍣",
                "🥟", "🍱", "🍚", "🍛", "🍝", "🥗", "🥪", "🍿",
                "🍩", "🍪", "🎂", "🍰", "🧁", "🍫", "🍦", "🍨",
            ]
        ),
        Category(
            id: "activities",
            titleKey: "chat.emoji.category.activities",
            iconEmoji: "🚀",
            emojis: [
                "🚀", "✈️", "🚗", "🚲", "⛵", "🏠", "💻", "📱",
                "📷", "🎧", "🎮", "🎵", "🎬", "📚", "📝", "📅",
                "⏰", "🔒", "🔑", "🛠️", "🎁", "🎈", "🎊", "🏆",
                "🥇", "⚽", "🏀", "🎾", "🎯", "🧩", "🎨", "🤖",
                "👻", "👽", "💀", "💩", "🤡", "🫶", "🫡", "🫠",
            ]
        ),
    ]

    public static let allEmojis: [String] = {
        var seen: Set<String> = []
        var result: [String] = []
        for category in categories {
            for emoji in category.emojis where seen.insert(emoji).inserted {
                result.append(emoji)
            }
        }
        return result
    }()
}

/// Persists up to 24 recently used Unicode emojis in local `UserDefaults`.
@MainActor
public final class EmojiRecentsStore {
    public static let maxItems = 24
    public static let defaultKey = "org.ramflux.chat.emoji.recents.v1"

    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = EmojiRecentsStore.defaultKey) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> [String] {
        guard let saved = defaults.stringArray(forKey: storageKey) else { return [] }
        return Array(saved.filter { !$0.isEmpty }.prefix(Self.maxItems))
    }

    @discardableResult
    public func record(_ emoji: String) -> [String] {
        guard !emoji.isEmpty else { return load() }
        var items = load()
        items.removeAll { $0 == emoji }
        items.insert(emoji, at: 0)
        if items.count > Self.maxItems { items = Array(items.prefix(Self.maxItems)) }
        defaults.set(items, forKey: storageKey)
        return items
    }
}
