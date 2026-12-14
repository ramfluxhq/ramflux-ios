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

/// The kind of compact payload encoded into the QR code on My Contact Card.
public enum ContactCardQrKind: Equatable, Sendable {
    case username
    case fullLink
    case principalID
}

/// The compact QR payload selected for an account's contact card.
public struct ContactCardQrPayload: Equatable, Sendable {
    public let value: String
    public let kind: ContactCardQrKind

    public init(value: String, kind: ContactCardQrKind) {
        self.value = value
        self.kind = kind
    }
}

/// Pure parser and validator for scanned contact QR payloads.
public enum ContactQrParser {
    /// Maximum accepted payload size in UTF-8 bytes (matches `NativeContactsRepository` card bound).
    public static let maxPayloadBytes = 64 * 1024
    /// Maximum accepted bare principal identifier size in UTF-8 bytes.
    public static let maxPrincipalBytes = 2048
    /// Maximum accepted username handle size in UTF-8 bytes (excluding leading `@`).
    public static let maxUsernameBytes = 256
    /// Maximum UTF-8 byte length for encoding a full `ramflux://contact/...` link directly in a QR code.
    public static let maxCompactLinkQrBytes = 1500
    /// Minimum and maximum suffix lengths for Core born-v3 `principal-...` identifiers.
    private static let minBornV3PrincipalSuffixLength = 8
    private static let maxBornV3PrincipalSuffixLength = 128

    /// Validates and normalizes a scanned QR string for contact addition.
    ///
    /// Accepts:
    /// - `ramflux://contact/...` contact card links
    /// - `ramflux-card:...` contact card text
    /// - `@username` handles
    /// - `principal-...` born-v3 principal IDs (`principal-` + 8..128 ASCII `[A-Za-z0-9_-]`)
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

        if trimmed.hasPrefix("principal-") {
            let suffix = trimmed.dropFirst("principal-".count)
            guard suffix.count >= minBornV3PrincipalSuffixLength,
                  suffix.count <= maxBornV3PrincipalSuffixLength else { return nil }
            return suffix.utf8.allSatisfy(isPrincipalTokenByte) ? trimmed : nil
        }

        if trimmed.hasPrefix("rfp1") {
            return trimmed.count >= 8 ? trimmed : nil
        }

        // Commitment / principal identifier tokens (e.g. 43-char base64url or 64-char hex).
        return trimmed.count >= 16 ? trimmed : nil
    }

    /// Extracts and validates `body.principal_id` from a `ramflux://contact/v3/...` link or
    /// `ramflux-card:v3:...` card text.
    public static func extractV3CardPrincipalID(_ cardOrLink: String) -> String? {
        guard let body = decodeV3CardBody(cardOrLink),
              let principalID = body["principal_id"] as? String else { return nil }
        return parse(principalID)
    }

    /// Extracts a non-empty `body.display_name` from a `ramflux://contact/v3/...` link or
    /// `ramflux-card:v3:...` card text.
    public static func extractV3CardDisplayName(_ cardOrLink: String) -> String? {
        guard let body = decodeV3CardBody(cardOrLink),
              let raw = body["display_name"] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Selects a compact, reliably scannable QR payload for My Contact Card.
    ///
    /// Priority:
    /// 1. Claimed `@username` (ultra-compact QR, works cross-node via directory)
    /// 2. Full `link` when <= 1,500 UTF-8 bytes (fits cleanly in a QR code)
    /// 3. Extracted `body.principal_id` from a large post-quantum v3 card (compact QR for same-node scan)
    /// 4. Fallback to `link`
    public static func selectMyCardQr(link: String, card: String, username: String?) -> ContactCardQrPayload {
        if let rawUsername = username {
            let trimmed = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let candidate = trimmed.hasPrefix("@") ? trimmed : "@" + trimmed
                if let normalized = parse(candidate) {
                    return ContactCardQrPayload(value: normalized, kind: .username)
                }
            }
        }

        if link.utf8.count <= maxCompactLinkQrBytes {
            return ContactCardQrPayload(value: link, kind: .fullLink)
        }

        if let principalID = extractV3CardPrincipalID(link) ?? extractV3CardPrincipalID(card) {
            return ContactCardQrPayload(value: principalID, kind: .principalID)
        }

        return ContactCardQrPayload(value: link, kind: .fullLink)
    }

    private static func decodeV3CardBody(_ cardOrLink: String) -> [String: Any]? {
        let trimmed = cardOrLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded: Substring
        if trimmed.hasPrefix("ramflux://contact/v3/") {
            encoded = trimmed.dropFirst("ramflux://contact/v3/".count)
        } else if trimmed.hasPrefix("ramflux-card:v3:") {
            encoded = trimmed.dropFirst("ramflux-card:v3:".count)
        } else {
            return nil
        }
        guard !encoded.isEmpty, encoded.utf8.count <= maxPayloadBytes else { return nil }
        guard let data = decodeBase64URL(encoded) else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["body"] as? [String: Any] else { return nil }
        return body
    }

    private static func decodeBase64URL(_ input: Substring) -> Data? {
        var standard = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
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
