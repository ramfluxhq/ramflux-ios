// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Reusable square-crop + static PNG downscaler for group and profile avatars.
/// Produces a static sRGB square PNG (`64..512 px`, `<= 40,960` bytes) with all EXIF/metadata stripped.
public enum AvatarImageEncoder {
    public static let maxBytes = 40_960
    public static let sideCandidates = [512, 384, 256, 192, 128, 96, 64]

    public static func encodeSquarePNG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let firstFrame = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = firstFrame.width, height = firstFrame.height
        guard width > 0, height > 0 else { return nil }
        let cropSide = min(width, height)
        let cropRect = CGRect(x: (width - cropSide) / 2, y: (height - cropSide) / 2, width: cropSide, height: cropSide)
        guard let cropped = firstFrame.cropping(to: cropRect) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for candidate in sideCandidates {
            let side = min(candidate, max(64, cropSide))
            guard let png = renderPNG(cropped, side: side, colorSpace: colorSpace) else { continue }
            if png.count <= maxBytes { return png }
        }
        return nil
    }

    private static func renderPNG(_ image: CGImage, side: Int, colorSpace: CGColorSpace) -> Data? {
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let scaled = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // Zero metadata properties: EXIF, GPS and camera tags are never written.
        CGImageDestinationAddImage(destination, scaled, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
