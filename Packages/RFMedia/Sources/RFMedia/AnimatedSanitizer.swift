// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation

/// Removes metadata chunks from an animated PNG or WebP without re-encoding it, like
/// `GIFSanitizer` does for GIF (media design 4.2). Only chunks that carry pixels, animation,
/// transparency or colour are kept, each copied byte for byte, so every frame is identical:
/// text, EXIF, XMP, time stamps and unknown chunks go. Anything after the last chunk is dropped.
/// A malformed or truncated file returns nil and is not sent as an animated image.
public enum AnimatedSanitizer {
    static let keptPNG: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "acTL", "fcTL", "fdAT", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "sBIT", "bKGD", "pHYs", "cICP"]
    static let keptWebP: Set<String> = ["VP8X", "ICCP", "ANIM", "ANMF", "ALPH", "VP8 ", "VP8L"]

    /// The sanitised bytes of an animated PNG or WebP; nil for anything else or a malformed file.
    public static func strip(_ data: Data) -> Data? {
        switch MediaSniffer.format(of: data) {
        case .png: png([UInt8](data))
        case .webp: webp([UInt8](data))
        default: nil
        }
    }

    private static func png(_ bytes: [UInt8]) -> Data? {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count >= 8, Array(bytes[0..<8]) == signature else { return nil }
        var out = signature
        var index = 8
        while index + 12 <= bytes.count {
            let length = Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let end = index + 12 + length
            guard length >= 0, end <= bytes.count else { return nil }
            let type = String(decoding: bytes[index + 4..<index + 8], as: UTF8.self)
            if keptPNG.contains(type) { out.append(contentsOf: bytes[index..<end]) }
            index = end
            if type == "IEND" { return Data(out) }
        }
        return nil
    }

    private static func webp(_ bytes: [UInt8]) -> Data? {
        guard bytes.count >= 12 else { return nil }
        var out: [UInt8] = Array(bytes[0..<12])
        var index = 12
        while index < bytes.count {
            guard index + 8 <= bytes.count else { return nil }
            let size = Int(bytes[index + 4]) | Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]) << 16 | Int(bytes[index + 7]) << 24
            let end = index + 8 + size + (size & 1)
            guard end <= bytes.count || (end == bytes.count + 1 && size & 1 == 1) else { return nil }
            let fourCC = String(decoding: bytes[index..<index + 4], as: UTF8.self)
            if keptWebP.contains(fourCC) {
                var chunk = Array(bytes[index..<min(end, bytes.count)])
                if chunk.count < end - index { chunk.append(0) }
                // VP8X flags: the EXIF (0x08) and XMP (0x04) bits announce chunks that are no longer there.
                if fourCC == "VP8X", chunk.count > 8 { chunk[8] &= ~UInt8(0x0C) }
                out.append(contentsOf: chunk)
            }
            index = end
        }
        let riff = out.count - 8
        guard riff > 4, riff <= Int(UInt32.max) else { return nil }
        out[4] = UInt8(riff & 0xFF); out[5] = UInt8(riff >> 8 & 0xFF); out[6] = UInt8(riff >> 16 & 0xFF); out[7] = UInt8(riff >> 24 & 0xFF)
        return Data(out)
    }
}
