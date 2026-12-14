// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CryptoKit
import ImageIO
#if canImport(UIKit)
import UIKit
public typealias KitPlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias KitPlatformImage = NSImage
#endif

/// Bounded decoded-avatar cache keyed by content SHA-256 digest and target pixel size.
/// Avoids synchronous PNG/JPEG decoding on the main thread during SwiftUI `body` passes,
/// and purges automatically on iOS memory warnings and account lock/logout.
public final class KitAvatarCache: @unchecked Sendable {
    public static let shared = KitAvatarCache()
    private let cache: NSCache<NSString, KitPlatformImage>
    private var memoryWarningObserver: (any NSObjectProtocol)?

    public init(countLimit: Int = 256, totalCostLimit: Int = 16 * 1_048_576) {
        let cache = NSCache<NSString, KitPlatformImage>()
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        self.cache = cache
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak cache] _ in
            cache?.removeAllObjects()
        }
        #endif
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Deterministic cache key combining content digest and requested pixel size.
    public static func key(for data: Data, pixelSize: Int) -> String {
        let digest = SHA256.hash(data: data)
        var hex = String()
        hex.reserveCapacity(64)
        for byte in digest {
            let hi = byte >> 4
            let lo = byte & 0x0f
            hex.unicodeScalars.append(UnicodeScalar(hi < 10 ? 48 + hi : 87 + hi))
            hex.unicodeScalars.append(UnicodeScalar(lo < 10 ? 48 + lo : 87 + lo))
        }
        return hex + "|" + String(max(1, pixelSize))
    }

    /// O(1) synchronous lookup of an already decoded image. Never decodes bytes on the caller's thread.
    public func cachedImage(forKey key: String) -> KitPlatformImage? {
        cache.object(forKey: key as NSString)
    }

    public func cachedImage(for data: Data, pixelSize: Int) -> KitPlatformImage? {
        guard !data.isEmpty else { return nil }
        return cachedImage(forKey: Self.key(for: data, pixelSize: pixelSize))
    }

    /// Returns a cached image immediately, or decodes and downsamples off the main thread and caches it.
    public func decodeImage(for data: Data, pixelSize: Int) async -> KitPlatformImage? {
        guard !data.isEmpty else { return nil }
        let target = max(1, pixelSize)
        let cacheKey = Self.key(for: data, pixelSize: target)
        if let hit = cache.object(forKey: cacheKey as NSString) {
            return hit
        }
        let decoded = await Task.detached(priority: .userInitiated) { () -> (KitPlatformImage, Int)? in
            guard !Task.isCancelled else { return nil }
            return Self.decodeDownsampled(data: data, pixelSize: target)
        }.value
        guard let (image, cost) = decoded, !Task.isCancelled else { return nil }
        cache.setObject(image, forKey: cacheKey as NSString, cost: cost)
        return image
    }

    /// Drops every cached avatar image (memory warning, lock, logout).
    public func purge() {
        cache.removeAllObjects()
    }

    private static func decodeDownsampled(data: Data, pixelSize: Int) -> (KitPlatformImage, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, pixelSize),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        #if canImport(UIKit)
        return (UIImage(cgImage: cgImage), cost)
        #elseif canImport(AppKit)
        return (NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)), cost)
        #endif
    }
}
