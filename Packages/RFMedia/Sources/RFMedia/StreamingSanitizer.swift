// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Sanitises a GIF, PNG or WebP file into another file without re-encoding it and without reading
/// it whole: chunk and block headers are read one at a time and kept payloads are copied in bounded
/// pieces, so a file of any size needs at most about a megabyte of memory. The rules are those of
/// `GIFSanitizer` and `AnimatedSanitizer`, which run the same walkers over a buffer.
public enum MediaSanitizer {
    /// Writes the sanitised copy of `source` to `target` (which must not exist). False, with no
    /// file left at `target`, for anything that is not a well-formed GIF, PNG or WebP.
    public static func strip(file source: URL, to target: URL) -> Bool {
        guard let input = FileInput(source) else { return false }
        guard FileManager.default.createFile(atPath: target.path, contents: nil), let output = FileOutput(target) else { return false }
        let format = MediaSniffer.format(of: source)
        let clean: Bool = switch format {
        case .gif: SanitizerWalk.gif(input, output)
        case .png: SanitizerWalk.png(input, output)
        case .webp: SanitizerWalk.webp(input, output)
        default: false
        }
        let closed = output.close()
        guard clean, closed else { try? FileManager.default.removeItem(at: target); return false }
        return true
    }
}

/// Sequential input: exact reads or nothing, and bounded copies.
protocol SanitizerInput: AnyObject {
    /// Exactly `count` bytes, or nil when the input ends first.
    func read(_ count: Int) -> [UInt8]?
}

/// Output that can patch a size field written earlier.
protocol SanitizerOutput: AnyObject {
    var count: Int64 { get }
    func write(_ bytes: [UInt8]) -> Bool
    func patch(_ bytes: [UInt8], at offset: Int64) -> Bool
}

extension SanitizerInput {
    /// Copies `count` bytes to `output`, or skips them when `output` is nil, in pieces of at most 1 MiB.
    func pass(_ count: Int64, to output: SanitizerOutput?) -> Bool {
        guard count >= 0 else { return false }
        var left = count
        while left > 0 {
            let piece = Int(min(left, 1_048_576))
            guard let bytes = read(piece) else { return false }
            if let output, !output.write(bytes) { return false }
            left -= Int64(piece)
        }
        return true
    }
}

final class DataInput: SanitizerInput {
    private let bytes: [UInt8]
    private var index = 0
    init(_ data: Data) { bytes = [UInt8](data) }
    func read(_ count: Int) -> [UInt8]? {
        guard count >= 0, count <= bytes.count - index else { return nil }
        defer { index += count }
        return Array(bytes[index..<index + count])
    }
}

final class DataOutput: SanitizerOutput {
    private(set) var bytes: [UInt8] = []
    var count: Int64 { Int64(bytes.count) }
    func write(_ more: [UInt8]) -> Bool { bytes.append(contentsOf: more); return true }
    func patch(_ more: [UInt8], at offset: Int64) -> Bool {
        guard offset >= 0, offset + Int64(more.count) <= count else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset) + more.count, with: more)
        return true
    }
}

final class FileInput: SanitizerInput {
    private let handle: FileHandle
    private var buffer: [UInt8] = []
    private var head = 0
    init?(_ url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        self.handle = handle
    }
    deinit { try? handle.close() }
    func read(_ count: Int) -> [UInt8]? {
        guard count >= 0 else { return nil }
        while buffer.count - head < count {
            if head > 0 { buffer.removeFirst(head); head = 0 }
            guard let more = try? handle.read(upToCount: max(65_536, count - buffer.count)), !more.isEmpty else { return nil }
            buffer.append(contentsOf: more)
        }
        defer { head += count }
        return Array(buffer[head..<head + count])
    }
}

final class FileOutput: SanitizerOutput {
    private let handle: FileHandle
    private(set) var count: Int64 = 0
    init?(_ url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
    }
    func write(_ bytes: [UInt8]) -> Bool {
        do { try handle.write(contentsOf: Data(bytes)); count += Int64(bytes.count); return true } catch { return false }
    }
    func patch(_ bytes: [UInt8], at offset: Int64) -> Bool {
        guard offset >= 0, offset + Int64(bytes.count) <= count else { return false }
        do {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data(bytes))
            _ = try handle.seekToEnd()
            return true
        } catch { return false }
    }
    func close() -> Bool {
        do { try handle.synchronize(); try handle.close(); return true } catch { try? handle.close(); return false }
    }
}

/// The allow-list walkers. Each keeps only what draws pixels or animation, copied byte for byte,
/// and fails on anything malformed or truncated.
enum SanitizerWalk {
    /// PNG chunks that carry pixels, animation, transparency or colour space. No ICC profile
    /// (`iCCP` carries a free-text description), no text, EXIF, time stamp or private chunk.
    static let keptPNG: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "acTL", "fcTL", "fdAT", "tRNS", "gAMA", "cHRM", "sRGB", "sBIT", "bKGD", "pHYs", "cICP"]
    /// Top-level WebP chunks; `ICCP`, `EXIF`, `XMP ` and unknown chunks go.
    static let keptWebP: Set<String> = ["VP8X", "ANIM", "ANMF", "ALPH", "VP8 ", "VP8L"]
    /// Chunks kept inside one animation frame (`ANMF`); anything else nested there goes.
    static let keptFrame: Set<String> = ["ALPH", "VP8 ", "VP8L"]
    /// GIF application extensions kept: looping only. The ICC profile extension carries free text.
    static let keptApplications: Set<String> = ["NETSCAPE2.0", "ANIMEXTS1.0"]
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func png(_ input: SanitizerInput, _ output: SanitizerOutput) -> Bool {
        guard let signature = input.read(8), signature == pngSignature, output.write(signature) else { return false }
        while let header = input.read(8) {
            let length = Int64(header[0]) << 24 | Int64(header[1]) << 16 | Int64(header[2]) << 8 | Int64(header[3])
            let type = header[4..<8]
            guard length <= 0x7FFF_FFFF, type.allSatisfy({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) else { return false }
            let name = String(decoding: type, as: UTF8.self)
            let keep = keptPNG.contains(name)
            if keep, !output.write(header) { return false }
            guard input.pass(length + 4, to: keep ? output : nil) else { return false }
            if name == "IEND" { return true }
        }
        return false
    }

    static func webp(_ input: SanitizerInput, _ output: SanitizerOutput) -> Bool {
        guard let head = input.read(12), head[0..<4].elementsEqual("RIFF".utf8), head[8..<12].elementsEqual("WEBP".utf8) else { return false }
        let riff = little(head, 4)
        guard riff >= 4, output.write(head) else { return false }
        var left = riff - 4
        while left > 0 {
            guard let chunk = next(input, &left) else { return false }
            switch chunk.name {
            case "VP8X":
                // Exactly its 10 bytes (flags, three reserved bytes, canvas size): nothing else rides along.
                guard chunk.size == 10, var payload = input.read(Int(chunk.size)), input.pass(chunk.pad, to: nil) else { return false }
                // Only the alpha (0x10) and animation (0x02) flags stay: the ICC (0x20), EXIF (0x08) and
                // XMP (0x04) flags announce chunks that are no longer there, and the reserved bits of the
                // first byte (0xC1) and the three reserved bytes after it must be zero, so they carry nothing.
                payload[0] &= 0x12
                for index in 1..<min(4, payload.count) { payload[index] = 0 }
                guard output.write(chunk.header), output.write(payload), output.write(chunk.size & 1 == 1 ? [0] : []) else { return false }
            case "ANMF":
                guard frame(input, output, chunk) else { return false }
            case let name where keptWebP.contains(name):
                guard output.write(chunk.header), input.pass(chunk.size, to: output), input.pass(chunk.pad, to: nil), output.write(chunk.size & 1 == 1 ? [0] : []) else { return false }
            default:
                guard input.pass(chunk.size + chunk.pad, to: nil) else { return false }
            }
        }
        let size = output.count - 8
        guard size > 4, size <= Int64(UInt32.max) else { return false }
        return output.patch(littleBytes(size), at: 4)
    }

    /// One animation frame: its 16-byte header, then only the allowed nested chunks; the frame's
    /// size is written again for what was kept.
    private static func frame(_ input: SanitizerInput, _ output: SanitizerOutput, _ chunk: (name: String, header: [UInt8], size: Int64, pad: Int64)) -> Bool {
        guard chunk.size >= 16, let frameHeader = input.read(16) else { return false }
        let start = output.count
        guard output.write(chunk.header), output.write(frameHeader) else { return false }
        var inner = chunk.size - 16
        while inner > 0 {
            guard let nested = next(input, &inner) else { return false }
            if keptFrame.contains(nested.name) {
                guard output.write(nested.header), input.pass(nested.size, to: output), input.pass(nested.pad, to: nil), output.write(nested.size & 1 == 1 ? [0] : []) else { return false }
            } else {
                guard input.pass(nested.size + nested.pad, to: nil) else { return false }
            }
        }
        guard input.pass(chunk.pad, to: nil) else { return false }
        return output.patch(littleBytes(output.count - start - 8), at: start + 4)
    }

    /// The next RIFF chunk header inside `left` bytes; `left` loses the whole chunk with its padding
    /// (the last chunk may omit its padding byte).
    private static func next(_ input: SanitizerInput, _ left: inout Int64) -> (name: String, header: [UInt8], size: Int64, pad: Int64)? {
        guard left >= 8, let header = input.read(8) else { return nil }
        let size = little(header, 4)
        guard header[0..<4].allSatisfy({ (0x20...0x7E).contains($0) }), size <= left - 8 else { return nil }
        let pad = min(size & 1, left - 8 - size)
        left -= 8 + size + pad
        return (String(decoding: header[0..<4], as: UTF8.self), header, size, pad)
    }

    static func gif(_ input: SanitizerInput, _ output: SanitizerOutput) -> Bool {
        guard let screen = input.read(13), screen.starts(with: Array("GIF87a".utf8)) || screen.starts(with: Array("GIF89a".utf8)), output.write(screen) else { return false }
        if screen[10] & 0x80 != 0, !input.pass(Int64(3 << (Int(screen[10] & 0x07) + 1)), to: output) { return false }
        while let introducer = input.read(1) {
            switch introducer[0] {
            case 0x3B:
                return output.write([0x3B])
            case 0x2C:
                guard let descriptor = input.read(9), output.write(introducer + descriptor) else { return false }
                if descriptor[8] & 0x80 != 0, !input.pass(Int64(3 << (Int(descriptor[8] & 0x07) + 1)), to: output) { return false }
                // LZW minimum code size, then the image data sub-blocks.
                guard input.pass(1, to: output), subBlocks(input, output) else { return false }
            case 0x21:
                guard let label = input.read(1), let length = input.read(1), let first = input.read(Int(length[0])) else { return false }
                // A first sub-block of length zero is already the terminator: nothing to keep.
                if length[0] == 0 { continue }
                guard let next = input.read(1) else { return false }
                // Kept only in their exact form, so no free data rides along: the graphic control
                // extension is its 4-byte block and the terminator; the looping extension is its
                // identifier, one 3-byte sub-block (id 1, loop count) and the terminator. Everything
                // else goes with all its sub-blocks, a plain-text extension (0x01) like a comment.
                var block = introducer + label + length + first + next
                var last = next[0], keep = false
                switch label[0] {
                case 0xF9:
                    keep = length[0] == 4 && last == 0
                case 0xFF where length[0] == 11 && keptApplications.contains(String(decoding: first, as: UTF8.self)) && last == 3:
                    guard let loop = input.read(3), let end = input.read(1) else { return false }
                    block += loop + end; last = end[0]
                    keep = loop[0] == 1 && last == 0
                default: break
                }
                if keep {
                    guard output.write(block) else { return false }
                    continue
                }
                if last == 0 { continue }
                guard input.pass(Int64(last), to: nil), subBlocks(input, nil) else { return false }
            default:
                return false
            }
        }
        return false
    }

    /// Copies (or skips) a sub-block chain through its zero-length terminator.
    private static func subBlocks(_ input: SanitizerInput, _ output: SanitizerOutput?) -> Bool {
        while let length = input.read(1) {
            if let output, !output.write(length) { return false }
            if length[0] == 0 { return true }
            guard input.pass(Int64(length[0]), to: output) else { return false }
        }
        return false
    }

    private static func little(_ bytes: [UInt8], _ at: Int) -> Int64 {
        Int64(bytes[at]) | Int64(bytes[at + 1]) << 8 | Int64(bytes[at + 2]) << 16 | Int64(bytes[at + 3]) << 24
    }
    private static func littleBytes(_ value: Int64) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
    }
}
