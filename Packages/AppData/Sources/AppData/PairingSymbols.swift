// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC

/// The 64 short-authentication symbols of the SDK (`ramflux_crypto::custody::pairing::SAS_EMOJI`), in index
/// order. Both devices draw the same glyphs and 1–64 numbers for the seven indices of `device.pair.status`;
/// they are compared symbols, not copy, so they are not localised.
public enum PairingSymbols {
    public struct Entry: Equatable, Sendable {
        public let index: Int
        public let glyph: String
        public let name: String
        public var number: Int { index + 1 }
        public var numberText: String { String(number) }
        public var accessibilityLabel: String { "\(name), \(number)" }
        public init(index: Int, glyph: String, name: String) {
            self.index = index; self.glyph = glyph; self.name = name
        }
    }
    public static let table: [(glyph: String, name: String)] = [
        ("🐶", "Dog"), ("🐱", "Cat"), ("🦁", "Lion"), ("🐴", "Horse"),
        ("🦄", "Unicorn"), ("🐷", "Pig"), ("🐘", "Elephant"), ("🐰", "Rabbit"),
        ("🐼", "Panda"), ("🐓", "Rooster"), ("🐧", "Penguin"), ("🐢", "Turtle"),
        ("🐟", "Fish"), ("🐙", "Octopus"), ("🦋", "Butterfly"), ("🌷", "Flower"),
        ("🌳", "Tree"), ("🌵", "Cactus"), ("🍄", "Mushroom"), ("🌏", "Globe"),
        ("🌙", "Moon"), ("☁️", "Cloud"), ("🔥", "Fire"), ("🍌", "Banana"),
        ("🍎", "Apple"), ("🍓", "Strawberry"), ("🌽", "Corn"), ("🍕", "Pizza"),
        ("🎂", "Cake"), ("❤️", "Heart"), ("😀", "Smiley"), ("🤖", "Robot"),
        ("🎩", "Hat"), ("👓", "Glasses"), ("🔧", "Spanner"), ("🎅", "Santa"),
        ("👍", "Thumbs Up"), ("☂️", "Umbrella"), ("⌛", "Hourglass"), ("⏰", "Clock"),
        ("🎁", "Gift"), ("💡", "Light Bulb"), ("📕", "Book"), ("✏️", "Pencil"),
        ("📎", "Paperclip"), ("✂️", "Scissors"), ("🔒", "Lock"), ("🔑", "Key"),
        ("🔨", "Hammer"), ("☎️", "Telephone"), ("🏁", "Flag"), ("🚂", "Train"),
        ("🚲", "Bicycle"), ("✈️", "Aeroplane"), ("🚀", "Rocket"), ("🏆", "Trophy"),
        ("⚽", "Ball"), ("🎸", "Guitar"), ("🎺", "Trumpet"), ("🔔", "Bell"),
        ("⚓", "Anchor"), ("🎧", "Headphones"), ("📁", "Folder"), ("📌", "Pin"),
    ]
    public static var glyphs: [String] { table.map(\.glyph) }
    public static func glyph(_ index: Int) -> String? { table.indices.contains(index) ? table[index].glyph : nil }
    public static func entry(_ index: Int) -> Entry? {
        guard table.indices.contains(index) else { return nil }
        return Entry(index: index, glyph: table[index].glyph, name: table[index].name)
    }
}
