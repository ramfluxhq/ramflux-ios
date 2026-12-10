// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Removes metadata blocks from a GIF without re-encoding it (media design 4.2): comment
/// extensions, plain-text extensions (free text drawn over the image), unknown extensions and every
/// application extension except looping (`NETSCAPE2.0`, `ANIMEXTS1.0`) are dropped, the ICC profile
/// extension included (its description is free text). XMP packets travel as application extensions
/// and go with them. Every frame, palette and graphic control block is copied byte for byte.
/// Anything after the trailer is dropped. A malformed or truncated file returns nil and is not
/// sent. `MediaSanitizer` runs the same rules file to file for large images.
public enum GIFSanitizer {
    public static func strip(_ data: Data) -> Data? {
        let output = DataOutput()
        return SanitizerWalk.gif(DataInput(data), output) ? Data(output.bytes) : nil
    }
}
