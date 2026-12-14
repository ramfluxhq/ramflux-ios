// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import RFDesign

@Suite struct KitAvatarCacheTests {
    private static func makePNG(width: Int = 64, height: Int = 64) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo)!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    @Test func cacheMissesBeforeAsyncDecodeHitsAfterAndPurgesCleanly() async {
        let cache = KitAvatarCache(countLimit: 16, totalCostLimit: 4 * 1_048_576)
        let png = Self.makePNG()

        // Synchronous lookup never decodes on the caller's thread.
        #expect(cache.cachedImage(for: png, pixelSize: 88) == nil)

        // Async decode populates the bounded cache.
        let decoded = await cache.decodeImage(for: png, pixelSize: 88)
        #expect(decoded != nil)

        // Subsequent lookup hits synchronously with the exact cached instance.
        let hit = cache.cachedImage(for: png, pixelSize: 88)
        #expect(hit === decoded)

        // Different pixel size is keyed separately.
        #expect(cache.cachedImage(for: png, pixelSize: 132) == nil)

        // Purge clears all cached entries.
        cache.purge()
        #expect(cache.cachedImage(for: png, pixelSize: 88) == nil)
    }
}
