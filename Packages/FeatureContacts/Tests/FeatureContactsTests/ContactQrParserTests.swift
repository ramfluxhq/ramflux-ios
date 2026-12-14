// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import FeatureContacts

struct ContactQrParserTests {
    @Test func acceptsValidContactCardLinksAndText() {
        let link = "ramflux://contact/v3/eyJ2IjozLCJwIjoiYWJjMTIzIn0"
        let text = "ramflux-card:v3:eyJ2IjozLCJwIjoiYWJjMTIzIn0"
        #expect(ContactQrParser.parse(link) == link)
        #expect(ContactQrParser.parse(text) == text)
        #expect(ContactQrParser.parse("  \n\t\(link)\r\n ") == link)
        #expect(ContactQrParser.parse("  \(text)  ") == text)
        #expect(ContactQrParser.parse("ramflux://contact/v1/legacy-payload") == "ramflux://contact/v1/legacy-payload")
    }

    @Test func acceptsValidUsernamesAndRejectsMalformedHandles() {
        #expect(ContactQrParser.parse("@alice") == "@alice")
        #expect(ContactQrParser.parse("  @alice_01\n") == "@alice_01")
        #expect(ContactQrParser.parse("@bob-dev") == "@bob-dev")
        #expect(ContactQrParser.parse("@jane.doe") == "@jane.doe")

        #expect(ContactQrParser.parse("@") == nil)
        #expect(ContactQrParser.parse("@___") == nil)
        #expect(ContactQrParser.parse("@...") == nil)
        #expect(ContactQrParser.parse("@alice/path") == nil)
        #expect(ContactQrParser.parse("@alice:8443") == nil)
        #expect(ContactQrParser.parse("@alice@example.com") == nil)
        #expect(ContactQrParser.parse("@alice bob") == nil)
        #expect(ContactQrParser.parse("@" + String(repeating: "a", count: 256)) != nil)
        #expect(ContactQrParser.parse("@" + String(repeating: "a", count: 257)) == nil)
    }

    @Test func acceptsValidPrincipalIdentifiersAndCommitments() {
        let rfp = "rfp1q9x2k7m3p8v5z0"
        let bornV3Principal = "principal-AbCdEf0123456789_-AbCdEf0123456789_-AbCdEf0"
        let base64UrlCommitment = "AbCdEf0123456789_-AbCdEf0123456789_-AbCdEf0"
        let hexCommitment = String(repeating: "a1", count: 32)
        #expect(ContactQrParser.parse(rfp) == rfp)
        #expect(ContactQrParser.parse("  \(rfp)\n") == rfp)
        #expect(ContactQrParser.parse(bornV3Principal) == bornV3Principal)
        #expect(ContactQrParser.parse("  \(bornV3Principal)\n") == bornV3Principal)
        #expect(ContactQrParser.parse("principal-" + String(repeating: "a", count: 8)) != nil)
        #expect(ContactQrParser.parse("principal-" + String(repeating: "a", count: 128)) != nil)
        #expect(ContactQrParser.parse("principal-" + String(repeating: "a", count: 7)) == nil)
        #expect(ContactQrParser.parse("principal-" + String(repeating: "a", count: 129)) == nil)
        #expect(ContactQrParser.parse(base64UrlCommitment) == base64UrlCommitment)
        #expect(ContactQrParser.parse(hexCommitment) == hexCommitment)
        #expect(ContactQrParser.parse("rfp1abcd") == "rfp1abcd")
    }

    @Test func rejectsEmptyUrlsSchemesWhitespaceAndOversizedPayloads() {
        let rejected = [
            "",
            "   \n\t  ",
            "ramflux://contact/",
            "ramflux-card:",
            "ramflux://group/abc123",
            "http://example.com",
            "https://ramflux.org/contact/v3/abc",
            "HTTPS://EXAMPLE.COM",
            "mailto:alice@example.com",
            "tel:+15551234567",
            "WIFI:T:WPA;S:MyNet;P:secret;;",
            "BEGIN:VCARD\nFN:Alice\nEND:VCARD",
            "javascript:alert(1)",
            "alice@example.com",
            "example.com",
            "hello",
            "12345",
            "rfp1abc",
            "rfp1abc def12345",
            "ramflux://contact/v3/abc def",
            "ramflux://contact/v3/abc\ndef",
            "ramflux://contact/v3/abc\u{0000}def",
        ]
        for sample in rejected {
            #expect(ContactQrParser.parse(sample) == nil, "Expected rejection for: \(sample)")
        }

        // Exact 64 KiB contact card boundary.
        let prefix = "ramflux://contact/v3/"
        let exactMaxCard = prefix + String(repeating: "a", count: ContactQrParser.maxPayloadBytes - prefix.utf8.count)
        #expect(ContactQrParser.parse(exactMaxCard) == exactMaxCard)
        #expect(ContactQrParser.parse(exactMaxCard + "a") == nil)

        // Exact 2048-byte bare principal boundary.
        let exactMaxPrincipal = "rfp1" + String(repeating: "x", count: ContactQrParser.maxPrincipalBytes - 4)
        #expect(ContactQrParser.parse(exactMaxPrincipal) == exactMaxPrincipal)
        #expect(ContactQrParser.parse(exactMaxPrincipal + "x") == nil)
    }

    @MainActor @Test func decodesGeneratedContactCardQrAndRejectsWebUrlQr() {
        let cardLink = "ramflux://contact/v3/sample-qr-roundtrip-payload-2026"
        let cardImage = renderPaddedQr(cardLink)
        #expect(ContactQrParser.decodeCGImage(cardImage) == .valid(cardLink))

        let webImage = renderPaddedQr("https://example.com/not-a-contact")
        #expect(ContactQrParser.decodeCGImage(webImage) == .invalidQr)

        let blankImage = renderSolidWhiteImage(width: 120, height: 120)
        #expect(ContactQrParser.decodeCGImage(blankImage) == .noQrFound)
        #expect(ContactQrParser.decodeImageData(Data()) == .noQrFound)
    }

    @MainActor @Test func selectMyCardQrExtractsBornV3PrincipalFrom12KBCardAndRoundTripsQr() throws {
        let principalID = "principal-AbCdEf0123456789_-AbCdEf0123456789_-AbCdEf0"
        let envelope: [String: Any] = [
            "body": [
                "version": 3,
                "principal_id": principalID,
                "display_name": "Alice PQ",
                "master_public_key": String(repeating: "K", count: 3600),
                "master_certificate": [
                    "signature": String(repeating: "S", count: 6200),
                ],
                "node_url": "https://node.ramflux.org",
            ],
            "signature": String(repeating: "Q", count: 4600),
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: envelope, options: [])
        let base64url = jsonData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let link = "ramflux://contact/v3/" + base64url
        let card = "ramflux-card:v3:" + base64url

        #expect(link.utf8.count > 12_000)
        // Raw 12 KB link exceeds ISO QR Version 40 physical capacity.
        #expect(MyContactCardView.qr(link) == nil)

        // Extracted display_name & principal_id work on both link and text forms.
        #expect(ContactQrParser.extractV3CardPrincipalID(link) == principalID)
        #expect(ContactQrParser.extractV3CardPrincipalID(card) == principalID)
        #expect(ContactQrParser.extractV3CardDisplayName(link) == "Alice PQ")
        #expect(ContactQrParser.extractV3CardDisplayName(card) == "Alice PQ")

        // Without username: selects compact principal_id and round-trips through QR generation + decode.
        let principalPayload = ContactQrParser.selectMyCardQr(link: link, card: card, username: nil)
        #expect(principalPayload == ContactCardQrPayload(value: principalID, kind: .principalID))
        let principalImage = renderPaddedQr(principalPayload.value)
        #expect(ContactQrParser.decodeCGImage(principalImage) == .valid(principalID))

        // With claimed username: username takes highest priority and round-trips through QR generation + decode.
        let usernamePayload = ContactQrParser.selectMyCardQr(link: link, card: card, username: "alice_pq")
        #expect(usernamePayload == ContactCardQrPayload(value: "@alice_pq", kind: .username))
        let usernameImage = renderPaddedQr(usernamePayload.value)
        #expect(ContactQrParser.decodeCGImage(usernameImage) == .valid("@alice_pq"))

        // Compact link (<= 1500 bytes) without username keeps full link.
        let compactLink = "ramflux://contact/v3/compact-payload-under-1500"
        let compactPayload = ContactQrParser.selectMyCardQr(link: compactLink, card: "ramflux-card:v3:compact-payload-under-1500", username: "   ")
        #expect(compactPayload == ContactCardQrPayload(value: compactLink, kind: .fullLink))
    }

    @Test func scannerStringsResolveAcrossAllSixBetaLocales() {
        let keys = [
            "contacts.add.scanQr",
            "contacts.myCard.copyCard",
            "contacts.myCard.shareCard",
            "contacts.myCard.scanToAdd",
            "contacts.myCard.qrCaption.username",
            "contacts.myCard.qrCaption.principal",
            "contacts.myCard.qrCaption.fullLink",
            "contacts.qr.title",
            "contacts.qr.close",
            "contacts.qr.torch",
            "contacts.qr.hint",
            "contacts.qr.choosePhoto",
            "contacts.qr.invalid",
            "contacts.qr.photoNoCode",
            "contacts.qr.permissionTitle",
            "contacts.qr.permissionMessage",
            "contacts.qr.allowCamera",
            "contacts.qr.deniedMessage",
            "contacts.qr.openSettings",
            "contacts.qr.cameraUnavailable",
        ]
        for localeID in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let locale = Locale(identifier: localeID)
            for key in keys {
                let value = FeatureContactsStrings.text(key, locale: locale)
                #expect(!value.isEmpty && value != key, "Missing \(key) for \(localeID)")
            }
        }
    }

    @MainActor private func renderPaddedQr(_ text: String) -> CGImage {
        let rawQr = MyContactCardView.qr(text)!
        let scale = 8
        let quiet = 32
        let width = rawQr.width * scale + quiet * 2
        let height = rawQr.height * scale + quiet * 2
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        context.draw(rawQr, in: CGRect(x: quiet, y: quiet, width: rawQr.width * scale, height: rawQr.height * scale))
        return context.makeImage()!
    }

    private func renderSolidWhiteImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
