// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Removes metadata chunks from an animated PNG or WebP without re-encoding it, like
/// `GIFSanitizer` does for GIF. It is an allow-list: only chunks that carry pixels, animation,
/// transparency or colour space are kept, each copied byte for byte, so every frame is identical.
/// Text, EXIF, XMP, ICC profiles (their description is free text), time stamps and unknown chunks
/// go, also when they are nested inside a WebP animation frame. Anything after the last chunk is
/// dropped. A malformed or truncated file returns nil and is not sent. `MediaSanitizer` runs the
/// same rules file to file for large images.
public enum AnimatedSanitizer {
    /// The sanitised bytes of an animated PNG or WebP; nil for anything else or a malformed file.
    public static func strip(_ data: Data) -> Data? {
        let output = DataOutput()
        let clean: Bool = switch MediaSniffer.format(of: data) {
        case .png: SanitizerWalk.png(DataInput(data), output)
        case .webp: SanitizerWalk.webp(DataInput(data), output)
        default: false
        }
        return clean ? Data(output.bytes) : nil
    }
}
