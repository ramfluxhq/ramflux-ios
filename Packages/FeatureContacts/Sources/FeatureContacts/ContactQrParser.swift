// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreImage

/// Outcome of decoding a QR code from an image in the photo library.
public enum ContactQrPhotoResult: Equatable, Sendable {
    case valid(String)
    case invalidQr
    case noQrFound
}

/// Pure parser and validator for scanned contact QR payloads.
public enum ContactQrParser {
    /// Maximum accepted payload size in UTF-8 bytes (matches `NativeContactsRepository` card bound).
    public static let maxPayloadBytes = 64 * 1024
    /// Maximum accepted bare principal identifier size in UTF-8 bytes.
    public static let maxPrincipalBytes = 2048
    /// Maximum accepted username handle size in UTF-8 bytes (excluding leading `@`).
    public static let maxUsernameBytes = 256

    /// Validates and normalizes a scanned QR string for contact addition.
    ///
    /// Accepts:
    /// - `ramflux://contact/...` contact card links
    /// - `ramflux-card:...` contact card text
    /// - `@username` handles
    /// - `rfp1...` principal IDs and root commitment strings
    ///
    /// Rejects empty strings, whitespace/control-containing payloads, arbitrary URLs (`http://`,
    /// `https://`, etc.), unknown URI schemes, and payloads exceeding 64 KiB.
    public static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxPayloadBytes else { return nil }
        guard !containsDisallowedWhitespaceOrControl(trimmed) else { return nil }

        if trimmed.hasPrefix("ramflux://contact/") {
            let body = trimmed.dropFirst("ramflux://contact/".count)
            return body.isEmpty ? nil : trimmed
        }

        if trimmed.hasPrefix("ramflux-card:") {
            let body = trimmed.dropFirst("ramflux-card:".count)
            return body.isEmpty ? nil : trimmed
        }

        if trimmed.hasPrefix("@") {
            let handle = trimmed.dropFirst()
            guard !handle.isEmpty, handle.utf8.count <= maxUsernameBytes else { return nil }
            var hasAlphanumeric = false
            for byte in handle.utf8 {
                if isASCIIAlphanumeric(byte) {
                    hasAlphanumeric = true
                } else if byte == 0x5F || byte == 0x2D || byte == 0x2E { // _ - .
                    continue
                } else {
                    return nil
                }
            }
            return hasAlphanumeric ? trimmed : nil
        }

        // Reject any URI scheme or path/query/email syntax.
        if trimmed.contains(":") || trimmed.contains("/") || trimmed.contains("?") || trimmed.contains("#") || trimmed.contains("@") {
            return nil
        }

        guard trimmed.utf8.count <= maxPrincipalBytes else { return nil }
        guard trimmed.utf8.allSatisfy(isPrincipalTokenByte) else { return nil }

        if trimmed.hasPrefix("rfp1") {
            return trimmed.count >= 8 ? trimmed : nil
        }

        // Commitment / principal identifier tokens (e.g. 43-char base64url or 64-char hex).
        return trimmed.count >= 16 ? trimmed : nil
    }

    /// Decodes QR code strings from raw image bytes using CoreImage and validates them as contact payloads.
    public static func decodeImageData(_ data: Data) -> ContactQrPhotoResult {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) ?? CIImage(data: data) else {
            return .noQrFound
        }
        return decodeImage(image)
    }

    /// Decodes QR code strings from a `CGImage` using CoreImage and validates them as contact payloads.
    public static func decodeCGImage(_ cgImage: CGImage) -> ContactQrPhotoResult {
        decodeImage(CIImage(cgImage: cgImage))
    }

    private static func decodeImage(_ image: CIImage) -> ContactQrPhotoResult {
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: image) as? [CIQRCodeFeature] ?? []
        let payloads = features.compactMap(\.messageString).filter { !$0.isEmpty }
        guard !payloads.isEmpty else { return .noQrFound }
        for raw in payloads {
            if let parsed = parse(raw) {
                return .valid(parsed)
            }
        }
        return .invalidQr
    }

    private static func containsDisallowedWhitespaceOrControl(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isPrincipalTokenByte(_ byte: UInt8) -> Bool {
        isASCIIAlphanumeric(byte) || byte == 0x5F || byte == 0x2D // _ -
    }
}
