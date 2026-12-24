// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import AppData
import FeatureCards
import RFDesign
@testable import FeatureChat

@Suite(.timeLimit(.minutes(1)))
struct AgentBadgePlacementTests {
    private let en = Locale(identifier: "en")
    private let ar = Locale(identifier: "ar")
    private let stamp: Int64 = 1_767_225_660

    @Test @MainActor func placementMatrixRoutesEveryMessageKindBelowReplyQuote() {
        let groupReply = MessageRecord(
            id: "g-reply",
            sender: "QA-Bot-R4",
            kind: .text("PONG-GRP-982A"),
            isOwn: false,
            timestamp: stamp,
            replyTo: "p-prev",
            replyPreview: "@QA-Bot-R4 reply PONG-GRP-982A"
        )
        let groupPlain = MessageRecord(
            id: "g-plain",
            sender: "QA-Bot-R4",
            kind: .text("Hello group"),
            isOwn: false,
            timestamp: stamp
        )
        let dmReply = MessageRecord(
            id: "dm-reply",
            sender: "",
            kind: .text("DM answer"),
            isOwn: false,
            timestamp: stamp,
            replyTo: "dm-prev",
            replyPreview: "Ping?"
        )
        let dmPlain = MessageRecord(
            id: "dm-plain",
            sender: "",
            kind: .text("DM hello"),
            isOwn: false,
            timestamp: stamp
        )
        let mediaOnly = MessageRecord(
            id: "g-media",
            sender: "QA-Bot-R4",
            kind: .text(""),
            isOwn: false,
            timestamp: stamp,
            attachments: [AttachmentRecord(id: "a#0", name: "clip.mp4", mime: "video/mp4", messageID: "g-media", index: 0, size: 253_000)],
            replyTo: "p-prev",
            replyPreview: "Send clip"
        )
        let stickerOnly = MessageRecord(
            id: "g-sticker",
            sender: "QA-Bot-R4",
            kind: .text(""),
            isOwn: false,
            timestamp: stamp,
            attachments: [AttachmentRecord(id: "s#0", name: "rf-sticker-fluent3d-rofl.webp", mime: "image/webp", messageID: "g-sticker", index: 0, size: 4096, width: 256, height: 256, animated: false)]
        )
        let joinLink = MessageRecord(
            id: "dm-join",
            sender: "",
            kind: .text("ramflux://group/join?l=rfinv-abc123"),
            isOwn: false,
            timestamp: stamp
        )
        let ownReply = MessageRecord(
            id: "own-reply",
            sender: "",
            kind: .text("My reply"),
            isOwn: true,
            timestamp: stamp,
            replyTo: "p-prev",
            replyPreview: "Quoted"
        )
        let callRow = MessageRecord(
            id: "call-1",
            sender: "QA-Bot-R4",
            kind: .callHistory,
            isOwn: false,
            timestamp: stamp
        )
        let cardSurface = CardSurface(surfaceRef: "ref-1", conversationID: "grp-1", messageID: "g-card", authorPrincipalID: "bot", version: 1, closed: false, outOfSync: false)
        let cardState = CardMessageState(surface: cardSurface, display: nil)
        let cardMsg = MessageRecord(id: "g-card", sender: "QA-Bot-R4", kind: .unsupported("Card"), isOwn: false, timestamp: stamp, replyTo: "p-prev", replyPreview: "Open form")

        let agentMedia = MessageMedia(authorIsAgent: true)
        let humanMedia = MessageMedia(authorIsAgent: false)
        let cardMedia = MessageMedia(card: cardState, authorIsAgent: true)

        // Positive controls: text bubbles (group/DM, reply/non-reply) place [AI] inside KitBubble header.
        #expect(MessageBubble.agentBadgePlacement(message: groupReply, isGroup: true, media: agentMedia) == .inlineInTextBubble)
        #expect(MessageBubble.agentBadgePlacement(message: groupPlain, isGroup: true, media: agentMedia) == .inlineInTextBubble)
        #expect(MessageBubble.agentBadgePlacement(message: dmReply, isGroup: false, media: agentMedia) == .inlineInTextBubble)
        #expect(MessageBubble.agentBadgePlacement(message: dmPlain, isGroup: false, media: agentMedia) == .inlineInTextBubble)

        // Positive controls: cards reuse SurfaceCardView's inline author header; media/sticker-only render below quote; join links render inside card.
        #expect(MessageBubble.agentBadgePlacement(message: cardMsg, isGroup: true, media: cardMedia) == .inlineInCard)
        #expect(MessageBubble.agentBadgePlacement(message: mediaOnly, isGroup: true, media: agentMedia) == .aboveMedia)
        #expect(MessageBubble.agentBadgePlacement(message: stickerOnly, isGroup: true, media: agentMedia) == .aboveMedia)
        #expect(MessageBubble.agentBadgePlacement(message: joinLink, isGroup: false, media: agentMedia) == .inlineInJoinCard)

        // Negative controls: human messages, own outgoing messages, and call history never show an agent badge.
        #expect(MessageBubble.agentBadgePlacement(message: groupReply, isGroup: true, media: humanMedia) == .none)
        #expect(MessageBubble.agentBadgePlacement(message: dmReply, isGroup: false, media: humanMedia) == .none)
        #expect(MessageBubble.agentBadgePlacement(message: ownReply, isGroup: true, media: agentMedia) == .none)
        #expect(MessageBubble.agentBadgePlacement(message: callRow, isGroup: true, media: agentMedia) == .none)
    }

    @MainActor
    private func renderRGBA(
        _ message: MessageRecord,
        isGroup: Bool,
        authorIsAgent: Bool,
        locale: Locale,
        direction: LayoutDirection = .leftToRight,
        typeSize: DynamicTypeSize = .large
    ) throws -> (width: Int, height: Int, rgba: [UInt8]) {
        _ = DesignFonts.registered
        let view = MessageBubble(
            message: message,
            isGroup: isGroup,
            media: MessageMedia(authorIsAgent: authorIsAgent),
            onAction: { _ in }
        )
        .frame(width: 393, alignment: .topLeading)
        .background(Color.white)
        .environment(\.rfTheme, .light)
        .environment(\.locale, locale)
        .environment(\.layoutDirection, direction)
        .environment(\.dynamicTypeSize, typeSize)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        renderer.isOpaque = true
        let cg = try #require(renderer.cgImage)
        var rgba = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = try #require(CGContext(
            data: &rgba,
            width: cg.width,
            height: cg.height,
            bitsPerComponent: 8,
            bytesPerRow: cg.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return (cg.width, cg.height, rgba)
    }

    private static func maxChannelDelta(_ lhs: ArraySlice<UInt8>, _ rhs: ArraySlice<UInt8>) -> Int {
        guard lhs.count == rhs.count else { return 255 }
        var peak = 0
        for (a, b) in zip(lhs, rhs) {
            let delta = abs(Int(a) - Int(b))
            if delta > peak { peak = delta }
        }
        return peak
    }

    @Test @MainActor func groupReplyPlacesAIBadgeInlineInsideBubbleNotAboveQuoteBar() throws {
        let reply = MessageRecord(
            id: "grp-reply-1",
            sender: "QA-Bot-R4",
            kind: .text("PONG-GRP-982A"),
            isOwn: false,
            timestamp: stamp,
            replyTo: "prev-1",
            replyPreview: "@QA-Bot-R4 reply PONG-GRP-982A"
        )
        let human = try renderRGBA(reply, isGroup: true, authorIsAgent: false, locale: en)
        let agent = try renderRGBA(reply, isGroup: true, authorIsAgent: true, locale: en)

        // Because [AI] sits inline beside QA-Bot-R4 inside the bubble header rather than on a separate
        // floating row above the reply quote bar, total height stays unchanged and the top quote band
        // (rows 0..<32) matches within ±2/255 GPU anti-aliasing tolerance, while the bubble region below
        // renders the high-contrast [AI] pill (> 40/255 channel delta).
        #expect(abs(agent.height - human.height) <= 1, "AI badge must sit inline beside sender name without adding an extra row above the quote bar (human=\(human.height), agent=\(agent.height))")
        let quoteBandBytes = min(32, min(human.height, agent.height)) * human.width * 4
        #expect(Self.maxChannelDelta(agent.rgba.prefix(quoteBandBytes), human.rgba.prefix(quoteBandBytes)) <= 2, "Top reply quote band must remain free of any orphan [AI] badge")
        #expect(Self.maxChannelDelta(agent.rgba[...], human.rgba[...]) > 40, "Agent bubble must actually render the inline [AI] pill inside the bubble")

        // Non-reply group message: inline placement keeps the exact same height while rendering [AI].
        let nonReply = MessageRecord(
            id: "grp-plain-1",
            sender: "QA-Bot-R4",
            kind: .text("PONG-GRP-5D9B"),
            isOwn: false,
            timestamp: stamp
        )
        let humanPlain = try renderRGBA(nonReply, isGroup: true, authorIsAgent: false, locale: en)
        let agentPlain = try renderRGBA(nonReply, isGroup: true, authorIsAgent: true, locale: en)
        #expect(abs(agentPlain.height - humanPlain.height) <= 1)
        #expect(Self.maxChannelDelta(agentPlain.rgba[...], humanPlain.rgba[...]) > 40)
    }

    @Test @MainActor func dmReplyAndRtlAndDynamicTypeNeverStrandOrphanAIBadgeAboveQuote() throws {
        // 1:1 DM reply (no sender name header): top quote band must still stay free of any orphan pill
        // above the quote bar (within ±2/255 GPU anti-aliasing tolerance), while [AI] renders inside the bubble below.
        let dmReply = MessageRecord(
            id: "dm-reply-1",
            sender: "",
            kind: .text("PONG-DM-1"),
            isOwn: false,
            timestamp: stamp,
            replyTo: "dm-prev",
            replyPreview: "Ping agent"
        )
        let dmHuman = try renderRGBA(dmReply, isGroup: false, authorIsAgent: false, locale: en)
        let dmAgent = try renderRGBA(dmReply, isGroup: false, authorIsAgent: true, locale: en)
        let dmQuoteBandBytes = min(30, min(dmHuman.height, dmAgent.height)) * dmHuman.width * 4
        #expect(Self.maxChannelDelta(dmAgent.rgba.prefix(dmQuoteBandBytes), dmHuman.rgba.prefix(dmQuoteBandBytes)) <= 2)
        #expect(Self.maxChannelDelta(dmAgent.rgba[...], dmHuman.rgba[...]) > 40)

        // RTL (Arabic) + Accessibility Dynamic Type (.accessibility3) group reply.
        let rtlReply = MessageRecord(
            id: "rtl-reply-1",
            sender: "مساعد QA-Bot-R4",
            kind: .text("تم التحقق بنجاح"),
            isOwn: false,
            timestamp: stamp,
            replyTo: "rtl-prev",
            replyPreview: "@QA-Bot-R4 تحقق من الرد"
        )
        for typeSize in [DynamicTypeSize.large, .accessibility3] {
            let humanRTL = try renderRGBA(rtlReply, isGroup: true, authorIsAgent: false, locale: ar, direction: .rightToLeft, typeSize: typeSize)
            let agentRTL = try renderRGBA(rtlReply, isGroup: true, authorIsAgent: true, locale: ar, direction: .rightToLeft, typeSize: typeSize)
            #expect(abs(agentRTL.height - humanRTL.height) <= 1)
            let bandBytes = min(28, min(humanRTL.height, agentRTL.height)) * humanRTL.width * 4
            #expect(Self.maxChannelDelta(agentRTL.rgba.prefix(bandBytes), humanRTL.rgba.prefix(bandBytes)) <= 2)
            #expect(Self.maxChannelDelta(agentRTL.rgba[...], humanRTL.rgba[...]) > 40)
        }
    }
}
