// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite struct StickerGuardTests {
    private func validAttachment(
        name: String = "rf-sticker-fluent3d-rofl.webp",
        mime: String? = "image/webp",
        width: Int? = 256,
        height: Int? = 256,
        size: Int64? = 7242
    ) -> AttachmentRecord {
        AttachmentRecord(
            id: "m1#0",
            name: name,
            mime: mime,
            messageID: "m1",
            conversationID: "c1",
            index: 0,
            size: size,
            width: width,
            height: height,
            animated: false
        )
    }

    private func message(
        text: String = "",
        attachments: [AttachmentRecord]? = nil,
        kind: MessageRecord.Kind? = nil
    ) -> MessageRecord {
        MessageRecord(
            id: "m1",
            sender: "peer",
            kind: kind ?? .text(text),
            isOwn: false,
            attachments: attachments ?? [validAttachment()]
        )
    }

    @Test func acceptsValidWebPAndPNGStickers() {
        #expect(message().isStickerMessage)
        #expect(message(text: "   \n\t ").isStickerMessage)
        #expect(message(attachments: [validAttachment(name: "rf-sticker-fluent3d-heart-eyes.webp")]).isStickerMessage)
        #expect(message(attachments: [validAttachment(name: "rf-sticker-blobs-ok-hand.png", mime: "image/png", width: 512, height: 256, size: 524_288)]).isStickerMessage)
        #expect(message(attachments: [validAttachment(name: "rf-sticker-blobs-happy.webp", width: 256, height: 512, size: 1)]).isStickerMessage)
    }

    @Test func rejectsTextCaptionMultipleAttachmentsOrDeletedMessages() {
        #expect(!message(text: "hello").isStickerMessage)
        #expect(!message(attachments: []).isStickerMessage)
        #expect(!message(attachments: [validAttachment(), validAttachment()]).isStickerMessage)
        #expect(!message(kind: .deleted).isStickerMessage)
        #expect(!message(kind: .callHistory).isStickerMessage)
    }

    @Test func rejectsOversizedDimensionAspectRatioAndByteViolations() {
        // Oversized bytes (> 512 KiB) or missing/zero size
        #expect(!message(attachments: [validAttachment(size: 524_289)]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(size: nil)]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(size: 0)]).isStickerMessage)

        // Missing or oversized dimensions (> 1024)
        #expect(!message(attachments: [validAttachment(width: nil, height: nil)]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(width: 1025, height: 1024)]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(width: 256, height: 1025)]).isStickerMessage)

        // Extreme aspect ratios (< 0.5 or > 2.0)
        #expect(!message(attachments: [validAttachment(width: 600, height: 200)]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(width: 200, height: 600)]).isStickerMessage)
    }

    @Test func rejectsWrongMimeAndInvalidFilenames() {
        #expect(!message(attachments: [validAttachment(mime: "image/jpeg")]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(mime: "image/gif")]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(mime: "application/octet-stream")]).isStickerMessage)
        #expect(!message(attachments: [validAttachment(mime: nil)]).isStickerMessage)

        let badNames = [
            "photo.webp",
            "rf-sticker-onlyone.webp",
            "rf-sticker-Fluent3D-rofl.webp",
            "rf-sticker-fluent3d-rofl.jpg",
            "rf-sticker-fluent3d-rofl.gif",
            "rf-sticker--a.webp",
            "rf-sticker-a-.webp",
            "../rf-sticker-fluent3d-rofl.webp",
            "rf-sticker-fluent3d-rofl.webp\n",
            "rf-sticker-fluent_3d-rofl.webp",
        ]
        for name in badNames {
            #expect(!StickerMessageGuard.isValidFileName(name), "Expected invalid filename: \(name)")
            #expect(!message(attachments: [validAttachment(name: name)]).isStickerMessage)
        }
    }

    @Test func rejectsSpoofedNonImageBytesOnceDownloaded() throws {
        let spoofedURL = FileManager.default.temporaryDirectory.appendingPathComponent("spoofed-\(UUID().uuidString).webp")
        try Data("not a real webp file".utf8).write(to: spoofedURL)
        defer { try? FileManager.default.removeItem(at: spoofedURL) }

        let sticker = message()
        #expect(StickerMessageGuard.rendersAsSticker(sticker, transferState: .idle))
        #expect(!StickerMessageGuard.rendersAsSticker(sticker, transferState: .ready(spoofedURL)))

        let validWebPHeader = Data("RIFF\u{10}\u{00}\u{00}\u{00}WEBPVP8L".utf8)
        let webpURL = FileManager.default.temporaryDirectory.appendingPathComponent("valid-\(UUID().uuidString).webp")
        try validWebPHeader.write(to: webpURL)
        defer { try? FileManager.default.removeItem(at: webpURL) }

        #expect(StickerMessageGuard.rendersAsSticker(sticker, transferState: .ready(webpURL)))
    }

    @Test func mlsAttachmentParsingPreservesStickerMetadataAndThumbnail() {
        let thumbBytes = Data("RIFF\u{10}\u{00}\u{00}\u{00}WEBPVP8L".utf8)
        let encoded = thumbBytes.base64EncodedString()
        let json = JSONValue.array([
            .object([
                "attachment_id": .string("att-1"),
                "name": .string("rf-sticker-fluent3d-rofl.webp"),
                "mime": .string("image/webp"),
                "size": .number(7242),
                "width": .number(256),
                "height": .number(256),
                "animated": .bool(false),
                "inline_thumbnail": .object([
                    "mime_type": .string("image/webp"),
                    "width": .number(192),
                    "height": .number(192),
                    "encoded_image": .string(encoded),
                ]),
            ])
        ])
        let parsed = MlsGroupParsing.attachments(json)
        #expect(parsed.count == 1)
        #expect(parsed[0].width == 256)
        #expect(parsed[0].height == 256)
        #expect(parsed[0].animated == false)
        #expect(parsed[0].thumbnail?.mime == "image/webp")
        #expect(parsed[0].thumbnail?.width == 192)
        #expect(parsed[0].thumbnail?.height == 192)
        #expect(parsed[0].thumbnail?.data == thumbBytes)
    }
}
