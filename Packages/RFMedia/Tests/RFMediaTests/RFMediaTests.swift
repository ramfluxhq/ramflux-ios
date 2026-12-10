// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@testable import RFMedia

private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rf-media-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
/// A JPEG with GPS, EXIF and TIFF metadata and a non-default orientation.
private func photo(width: Int, height: Int, in folder: URL) throws -> URL {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let url = folder.appendingPathComponent("source.jpg")
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLongitude: 121.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitudeRef: "E"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret place"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Phone"],
    ]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url
}

@Suite struct RFMediaTests {
    @Test func normalisedPhotosLoseAllMetadataApplyOrientationAndRespectTheEdgeCap() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo(width: 3_000, height: 2_000, in: folder)
        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(source as CFURL, nil)), 0, nil) as? [CFString: Any]
        #expect(sourceProperties?[kCGImagePropertyGPSDictionary] != nil)
        let result = try ImageNormalizer.normalize(source: source, into: folder, now: Date(timeIntervalSince1970: 0))
        #expect(result.mime == "image/jpeg"); #expect(result.fileName.hasPrefix("IMG_")); #expect(result.fileName.hasSuffix(".jpg"))
        #expect(!result.file.lastPathComponent.contains("source"))
        // Orientation 6 rotates the landscape source into portrait pixels.
        #expect(result.width == 1_707); #expect(result.height == 2_560)
        let output = try #require(CGImageSourceCreateWithURL(result.file as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
        #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        let bytes = try Data(contentsOf: result.file)
        #expect(bytes.range(of: Data("secret place".utf8)) == nil); #expect(bytes.range(of: Data("GPS".utf8)) == nil)
    }

    @Test func finishMetadataCarriesTheSentSizeAndABoundedJPEGPreviewWithoutMetadata() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo(width: 3_000, height: 2_000, in: folder)
        let result = try ImageNormalizer.normalize(source: source, into: folder)
        let metadata = try #require(MediaMetadataExtractor.image(file: result.file, animated: false))
        #expect(metadata.width == result.width); #expect(metadata.height == result.height); #expect(metadata.animated == false); #expect(metadata.durationMs == nil)
        let thumbnail = try #require(metadata.thumbnail)
        #expect(max(thumbnail.width, thumbnail.height) == 320); #expect(thumbnail.jpeg.count <= 16_384)
        // Baseline JPEG that ends at its EOI marker and carries no EXIF/XMP segment (APP1).
        #expect(thumbnail.jpeg.prefix(2) == Data([0xFF, 0xD8])); #expect(thumbnail.jpeg.suffix(2) == Data([0xFF, 0xD9]))
        #expect(thumbnail.jpeg.range(of: Data([0xFF, 0xE1])) == nil); #expect(thumbnail.jpeg.range(of: Data("GPS".utf8)) == nil)
        let decoded = try #require(CGImageSourceCreateWithData(thumbnail.jpeg as CFData, nil).flatMap { MediaSniffer.header($0) })
        #expect(decoded.width == thumbnail.width); #expect(decoded.height == thumbnail.height)
    }

    @Test func animatedPNGAndWebPLoseTextAndEXIFChunksButKeepTheirFrames() throws {
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let length = UInt32(data.count)
            return [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)] + Array(type.utf8) + data + [0, 0, 0, 0]
        }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let header = chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0]), animation = chunk("acTL", [0, 0, 0, 2, 0, 0, 0, 0])
        let pixels = chunk("IDAT", [1, 2, 3]), end = chunk("IEND", [])
        let png = signature + header + chunk("tEXt", Array("Comment\0secret".utf8)) + animation + chunk("eXIf", Array("gps!".utf8)) + pixels + end + Array("junk".utf8)
        #expect(AnimatedSanitizer.strip(Data(png)) == Data(signature + header + animation + pixels + end))
        func riff(_ chunks: [UInt8]) -> [UInt8] {
            let size = UInt32(chunks.count + 4)
            return Array("RIFF".utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + Array("WEBP".utf8) + chunks
        }
        func webChunk(_ fourCC: String, _ data: [UInt8]) -> [UInt8] {
            let size = UInt32(data.count)
            return Array(fourCC.utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + data + (data.count % 2 == 1 ? [0] : [])
        }
        let flags: UInt8 = 0x02 | 0x04 | 0x08 | 0x20
        let extended = webChunk("VP8X", [flags, 0, 0, 0, 0, 0, 0, 0, 0, 0]), anim = webChunk("ANIM", [0, 0, 0, 0, 0, 0])
        let frameHeader = [UInt8](repeating: 0, count: 16), pixels8 = webChunk("VP8L", [0x2F, 1, 2])
        // A nested unknown chunk inside the frame goes; the frame's size is written again.
        let frame = webChunk("ANMF", frameHeader + webChunk("ZZZZ", Array("hidden".utf8)) + pixels8)
        let webp = riff(extended + webChunk("ICCP", Array("profile by someone".utf8)) + anim + webChunk("EXIF", Array("gps!".utf8)) + frame + webChunk("XMP ", Array("xmp".utf8)))
        let cleaned = try #require(AnimatedSanitizer.strip(Data(webp)))
        #expect(cleaned == Data(riff(webChunk("VP8X", [0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + anim + webChunk("ANMF", frameHeader + pixels8))))
        for secret in ["gps!", "hidden", "profile by someone", "xmp"] { #expect(cleaned.range(of: Data(secret.utf8)) == nil) }
        #expect(AnimatedSanitizer.strip(Data(png.prefix(30))) == nil); #expect(AnimatedSanitizer.strip(Data("GIF89a".utf8)) == nil)
        // Truncated WebP, a frame shorter than its header, an over-long PNG length: refused.
        #expect(AnimatedSanitizer.strip(Data(webp.dropLast(5))) == nil)
        #expect(AnimatedSanitizer.strip(Data(riff(extended + webChunk("ANMF", [1, 2, 3])))) == nil)
        #expect(AnimatedSanitizer.strip(Data(signature + [0x7F, 0xFF, 0xFF, 0xF0] + Array("IDAT".utf8) + [1, 2, 3])) == nil)
        // The PNG ICC profile goes too.
        #expect(AnimatedSanitizer.strip(Data(signature + header + chunk("iCCP", Array("Profile\0\0x".utf8)) + animation + pixels + end)) == Data(signature + header + animation + pixels + end))
    }

    @Test func gifKeepsFramesAndLoopingButDropsCommentsXMPAndTheColourProfile() throws {
        func application(_ id: String, _ payload: [UInt8]) -> [UInt8] { [0x21, 0xFF, 11] + Array(id.utf8) + [UInt8(payload.count)] + payload + [0] }
        let screen = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0] + [0, 0, 0, 255, 255, 255]
        let loop = application("NETSCAPE2.0", [1, 0, 0]), control: [UInt8] = [0x21, 0xF9, 4, 0, 10, 0, 0, 0]
        let image: [UInt8] = [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0]
        let gif = screen + loop + application("ICCRGBG1012", Array("by someone".utf8)) + [0x21, 0xFE, 6] + Array("secret".utf8) + [0] + application("XMP DataXMP", Array("xmp".utf8)) + control + image + [0x3B] + Array("tail".utf8)
        #expect(GIFSanitizer.strip(Data(gif)) == Data(screen + loop + control + image + [0x3B]))
        #expect(GIFSanitizer.strip(Data(gif.prefix(gif.count - 10))) == nil)
    }

    @Test func gifPlainTextExtensionsAreDroppedInBufferAndFileWalks() throws {
        let screen = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0] + [0, 0, 0, 255, 255, 255]
        let control: [UInt8] = [0x21, 0xF9, 4, 0, 10, 0, 0, 0]
        let image: [UInt8] = [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0]
        // Plain-text extension: a 12-byte grid header, then the text in sub-blocks.
        let plainText: [UInt8] = [0x21, 0x01, 12, 0, 0, 0, 0, 1, 0, 1, 0, 8, 8, 1, 0] + [9] + Array("by alice!".utf8) + [0]
        let gif = screen + plainText + control + image + [0x3B]
        let expected = Data(screen + control + image + [0x3B])
        #expect(GIFSanitizer.strip(Data(gif)) == expected)
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("in.gif"), target = folder.appendingPathComponent("out.gif")
        try Data(gif).write(to: source)
        #expect(MediaSanitizer.strip(file: source, to: target))
        #expect(try Data(contentsOf: target) == expected)
    }

    @Test func gifControlAndLoopingExtensionsAreKeptOnlyInTheirExactForm() throws {
        let screen = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0] + [0, 0, 0, 255, 255, 255]
        let control: [UInt8] = [0x21, 0xF9, 4, 0, 10, 0, 0, 0], loop: [UInt8] = [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0]
        let image: [UInt8] = [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0]
        let marker = Array("smuggled-16bytes".utf8)
        // Free data after an exact block, in a longer block, or in a second sub-block: each block goes.
        let crafted: [[UInt8]] = [
            [0x21, 0xF9, 4, 0, 10, 0, 0, 16] + marker + [0],
            [0x21, 0xF9, 20, 0, 10, 0, 0] + marker + [0],
            [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 16] + marker + [0],
            [0x21, 0xFF, 11] + Array("ANIMEXTS1.0".utf8) + [16] + marker + [0],
            [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 2, 0, 0, 0],
        ]
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        for (index, block) in crafted.enumerated() {
            let gif = screen + loop + block + control + image + [0x3B]
            let expected = Data(screen + loop + control + image + [0x3B])
            #expect(GIFSanitizer.strip(Data(gif)) == expected, "block \(index)")
            let source = folder.appendingPathComponent("in\(index).gif"), target = folder.appendingPathComponent("out\(index).gif")
            try Data(gif).write(to: source)
            #expect(MediaSanitizer.strip(file: source, to: target))
            #expect(try Data(contentsOf: target) == expected, "block \(index)")
        }
        // The exact forms stay byte for byte.
        let clean = screen + loop + control + image + [0x3B]
        #expect(GIFSanitizer.strip(Data(clean)) == Data(clean))
    }

    @Test func webpExtendedHeaderMustBeExactlyTenBytes() throws {
        func webChunk(_ fourCC: String, _ data: [UInt8]) -> [UInt8] {
            let size = UInt32(data.count)
            return Array(fourCC.utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + data + (data.count % 2 == 1 ? [0] : [])
        }
        func riff(_ chunks: [UInt8]) -> [UInt8] {
            let size = UInt32(chunks.count + 4)
            return Array("RIFF".utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + Array("WEBP".utf8) + chunks
        }
        let pixels = webChunk("VP8L", [0x2F, 1, 2])
        // A longer header would carry bytes past the canvas size: the file is refused.
        let long = riff(webChunk("VP8X", [0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0] + Array("smuggled-16bytes".utf8)) + pixels)
        #expect(AnimatedSanitizer.strip(Data(long)) == nil)
        #expect(AnimatedSanitizer.strip(Data(riff(webChunk("VP8X", [0x02, 0, 0, 0, 0, 0]) + pixels))) == nil)
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("in.webp"), target = folder.appendingPathComponent("out.webp")
        try Data(long).write(to: source)
        #expect(!MediaSanitizer.strip(file: source, to: target))
        #expect(AnimatedSanitizer.strip(Data(riff(webChunk("VP8X", [0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + pixels))) != nil)
    }

    @Test func webpExtendedHeaderKeepsOnlyAlphaAndAnimationFlags() throws {
        func webChunk(_ fourCC: String, _ data: [UInt8]) -> [UInt8] {
            let size = UInt32(data.count)
            return Array(fourCC.utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + data + (data.count % 2 == 1 ? [0] : [])
        }
        func riff(_ chunks: [UInt8]) -> [UInt8] {
            let size = UInt32(chunks.count + 4)
            return Array("RIFF".utf8) + [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)] + Array("WEBP".utf8) + chunks
        }
        let pixels = webChunk("VP8L", [0x2F, 1, 2])
        // Every flag bit set, and the three reserved bytes used to carry data.
        let dirty = riff(webChunk("VP8X", [0xFF, 0xAB, 0xCD, 0xEF, 0, 0, 0, 0, 0, 0]) + pixels)
        let clean = Data(riff(webChunk("VP8X", [0x12, 0, 0, 0, 0, 0, 0, 0, 0, 0]) + pixels))
        #expect(AnimatedSanitizer.strip(Data(dirty)) == clean)
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("in.webp"), target = folder.appendingPathComponent("out.webp")
        try Data(dirty).write(to: source)
        #expect(MediaSanitizer.strip(file: source, to: target))
        #expect(try Data(contentsOf: target) == clean)
    }

    @Test func largeFilesAreSanitisedFileToFileWithTheSameResult() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let length = UInt32(data.count)
            return [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)] + Array(type.utf8) + data + [0, 0, 0, 0]
        }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        // Over 15 MB: several frames of 3 MiB, with GPS text between them.
        var png = signature + chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0]) + chunk("acTL", [0, 0, 0, 6, 0, 0, 0, 0])
        for index in 0..<6 { png += chunk("fdAT", [UInt8](repeating: UInt8(index), count: 3 * 1_048_576)) + chunk("tEXt", Array("GPS\0 31.2 121.5".utf8)) }
        png += chunk("IEND", [])
        let source = folder.appendingPathComponent("big.png"); try Data(png).write(to: source)
        let target = folder.appendingPathComponent("clean.png")
        #expect(MediaSanitizer.strip(file: source, to: target))
        let cleaned = try Data(contentsOf: target)
        #expect(cleaned == AnimatedSanitizer.strip(Data(png))); #expect(cleaned.count > 15 * 1_048_576)
        #expect(cleaned.range(of: Data("31.2 121.5".utf8)) == nil)
        // A file that does not parse leaves nothing behind.
        let broken = folder.appendingPathComponent("broken.png"); try Data(png.prefix(4_000_000)).write(to: broken)
        let none = folder.appendingPathComponent("none.png")
        #expect(!MediaSanitizer.strip(file: broken, to: none)); #expect(!FileManager.default.fileExists(atPath: none.path))
    }

    @Test func nonImagesAreRefusedByTheirBytesNotTheirName() throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appendingPathComponent("picture.jpg"); try Data("not an image".utf8).write(to: fake)
        #expect(throws: ImageNormalizer.Failure.notAnImage) { try ImageNormalizer.normalize(source: fake, into: folder) }
        #expect(MediaSniffer.format(of: fake) == .unknown)
        #expect(MediaSniffer.format(of: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) == .png)
        #expect(MediaSniffer.format(of: Data("GIF89a".utf8)) == .gif)
        #expect(MediaSniffer.format(of: Data("RIFF\0\0\0\0WEBP".utf8)) == .webp)
        #expect(MediaSniffer.format(of: Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))) == .heic)
        #expect(MediaSniffer.format(of: Data([0, 0, 0, 0x18] + Array("ftypisom".utf8))) == .mp4)
    }

    @Test func pipelineDownsamplesOffTheMainThreadAndCachesByCost() async throws {
        let folder = try directory(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try photo(width: 1_200, height: 800, in: folder)
        let pipeline = ImagePipeline(memoryBudget: 8 * 1_048_576)
        let image = try #require(await pipeline.image(file: source, maxPixel: 300))
        #expect(max(image.width, image.height) == 300)
        let again = await pipeline.image(file: source, maxPixel: 300)
        #expect(again === image)
        let text = folder.appendingPathComponent("t.png"); try Data("plain".utf8).write(to: text)
        #expect(await pipeline.image(file: text, maxPixel: 300) == nil)
        pipeline.purge()
        #expect(await pipeline.image(file: source, maxPixel: 300) !== image)
    }
}
