// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// The reactions offered in the message action bar (MOB-B03) and the expanded reaction picker.
/// The SDK accepts any single grapheme of at most 64 UTF-8 bytes without whitespace or controls.
public enum ChatReactionPalette {
    static let tokens = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    static let extended: [String] = {
        var seen: Set<String> = []
        var result: [String] = []
        for token in tokens + ["🎉", "👀", "🔥", "👏", "✅", "🤔"] + EmojiCatalog.allEmojis {
            if seen.insert(token).inserted { result.append(token) }
        }
        return result
    }()
    public static func accepts(_ token: String) -> Bool {
        guard (1...64).contains(token.utf8.count), token.count == 1 else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            !scalar.properties.isWhitespace && !CharacterSet.controlCharacters.contains(scalar)
        }
    }
}
