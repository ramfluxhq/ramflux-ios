// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import RamfluxCore
@testable import AppData
import FeatureCards
import RFDesign
@testable import FeatureChat

@Suite(.timeLimit(.minutes(1))) struct MlsGroupCardProjectionTests {
    private let en = Locale(identifier: "en")
    private let zh = Locale(identifier: "zh-CN")

    private func decodeTree(_ batchJSON: String) throws -> CardTree {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(batchJSON.utf8))
        let batch = try CardMutationBatch.decode(value)
        return try CardTree().applying(batch)
    }

    private func formCardTree() throws -> CardTree {
        try decodeTree(#"""
        {
          "schema": "ramflux.card.mutations.v1",
          "session": 1,
          "previous_version": 0,
          "version": 1,
          "signed_version": 1,
          "signed_hash": "h-form",
          "edit_seq": 0,
          "locale": "en",
          "format_locale": "en",
          "direction": "ltr",
          "host_slots": [],
          "mutations": [
            {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": ["title", "notes", "submit"], "kind": "Column", "scope": "root", "attrs": {}}},
            {"op": "upsert", "parent": "root", "index": 0, "node": {"key": "title", "component_id": "title", "parent_key": "root", "children": [], "kind": "Text", "scope": "root", "attrs": {"text": "Incident Report"}}},
            {"op": "upsert", "parent": "root", "index": 1, "node": {"key": "notes", "component_id": "notes", "parent_key": "root", "children": [], "kind": "TextField", "scope": "root", "attrs": {"label": "Notes", "value": "Initial summary"}}},
            {"op": "upsert", "parent": "root", "index": 2, "node": {"key": "submit", "component_id": "submit", "parent_key": "root", "children": ["submit_label"], "kind": "Button", "scope": "root", "attrs": {"variant": "primary"}}},
            {"op": "upsert", "parent": "submit", "index": 0, "node": {"key": "submit_label", "component_id": "submit_label", "parent_key": "submit", "children": [], "kind": "Text", "scope": "root", "attrs": {"text": "Submit"}}}
          ]
        }
        """#)
    }

    private func barChartCardTree() throws -> CardTree {
        try decodeTree(#"""
        {
          "schema": "ramflux.card.mutations.v1",
          "session": 2,
          "previous_version": 0,
          "version": 1,
          "signed_version": 1,
          "signed_hash": "h-chart",
          "edit_seq": 0,
          "locale": "en",
          "format_locale": "en",
          "direction": "ltr",
          "host_slots": [],
          "mutations": [
            {"op": "upsert", "parent": null, "index": 0, "node": {"key": "root", "component_id": "root", "parent_key": null, "children": ["chart"], "kind": "Column", "scope": "root", "attrs": {}}},
            {"op": "upsert", "parent": "root", "index": 0, "node": {"key": "chart", "component_id": "chart", "parent_key": "root", "children": [], "kind": "Chart", "scope": "root", "attrs": {"kind": "bar", "unit": "ms", "series": [{"id": "latency", "label": "Latency", "points": [{"label": "Mon", "value": 42}, {"label": "Tue", "value": 68}]}]}}}
          ]
        }
        """#)
    }

    @Test func projectedGroupCardsAttachToTimelineWhileNullDeletedAndMismatchedFailClosed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let stampMs: Int64 = 1_767_225_660_000
        let agent = MlsAuthor(anchor: "a-agent", display: "Nova", aiFlag: true, isMe: false)
        let formTree = try formCardTree()
        let chartTree = try barChartCardTree()

        let textPost = MlsPost(logSeq: 1, postID: "p-text", author: MlsAuthor(anchor: "a-user", display: "Alice"), appendedAt: stampMs, kind: .text, body: .text("Please share the metrics"))
        let formPost = MlsPost(logSeq: 2, postID: "p-form", author: agent, appendedAt: stampMs + 10_000, kind: .card, body: .card(surfaceRef: "ref-form", surfaceID: "form-1"), replyTo: "p-text", reactions: [MlsReaction(token: "👍", count: 2, mine: false)])
        let chartPost = MlsPost(logSeq: 3, postID: "p-chart", author: agent, appendedAt: stampMs + 20_000, kind: .card, body: .card(surfaceRef: "ref-chart", surfaceID: "chart-1"))
        let nullRefPost = MlsPost(logSeq: 4, postID: "p-null", author: agent, appendedAt: stampMs + 30_000, kind: .card, body: .card(surfaceRef: nil, surfaceID: nil))
        let deletedCardPost = MlsPost(logSeq: 5, postID: "p-deleted", author: agent, appendedAt: stampMs + 40_000, kind: .card, body: .card(surfaceRef: "ref-del", surfaceID: "del-1"), state: .deleted)
        let mismatchPost = MlsPost(logSeq: 6, postID: "p-mismatch", author: agent, appendedAt: stampMs + 50_000, kind: .card, body: .card(surfaceRef: "ref-expected", surfaceID: "m-1"))

        let entries: [MlsTimelineEntry] = [
            .post(MlsPostRow(post: textPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: false)),
            .post(MlsPostRow(post: formPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: true)),
            .post(MlsPostRow(post: chartPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: true)),
            .post(MlsPostRow(post: nullRefPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: true)),
            .post(MlsPostRow(post: deletedCardPost, isMine: false, isDeleted: true, canDelete: false, deleting: false, authorIsAgent: true)),
            .post(MlsPostRow(post: mismatchPost, isMine: false, isDeleted: false, canDelete: false, deleting: false, authorIsAgent: true)),
        ]

        let formSurface = CardSurface(surfaceRef: "ref-form", conversationID: "grp-1", messageID: "p-form", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let chartSurface = CardSurface(surfaceRef: "ref-chart", conversationID: "grp-1", messageID: "p-chart", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let straySurface = CardSurface(surfaceRef: "ref-stray", conversationID: "grp-1", messageID: "p-null", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let deletedSurface = CardSurface(surfaceRef: "ref-del", conversationID: "grp-1", messageID: "p-deleted", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let wrongSurface = CardSurface(surfaceRef: "ref-other", conversationID: "grp-1", messageID: "p-mismatch", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)

        let cards: [String: CardMessageState] = [
            "p-form": CardMessageState(surface: formSurface, display: CardDisplay(surfaceRef: "ref-form", tree: formTree, renderAllowed: true, fallbackText: "Incident Form", resident: true, phase: .live)),
            "p-chart": CardMessageState(surface: chartSurface, display: CardDisplay(surfaceRef: "ref-chart", tree: chartTree, renderAllowed: true, fallbackText: "Latency Chart", resident: true, phase: .live)),
            "p-null": CardMessageState(surface: straySurface, display: CardDisplay(surfaceRef: "ref-stray", tree: formTree, renderAllowed: true, fallbackText: "Stray", resident: true, phase: .live)),
            "p-deleted": CardMessageState(surface: deletedSurface, display: CardDisplay(surfaceRef: "ref-del", tree: formTree, renderAllowed: true, fallbackText: "Deleted", resident: true, phase: .live)),
            "p-mismatch": CardMessageState(surface: wrongSurface, display: CardDisplay(surfaceRef: "ref-other", tree: formTree, renderAllowed: true, fallbackText: "Wrong", resident: true, phase: .live)),
        ]

        let items = TimelineProjection.items([], calendar: calendar, unreadAnchorID: nil, cards: cards, mls: entries, locale: en)
        var byID: [String: (MessageRecord, MessageMedia)] = [:]
        for item in items {
            if case .message(let record, let media) = item { byID[record.id] = (record, media) }
        }

        // Positive controls: Interactive Form and Bar Chart cards attach with author, AI badge, timestamp, reply, and reactions intact.
        let formRow = try #require(byID["p-form"])
        #expect(formRow.1.card?.surface.surfaceRef == "ref-form")
        #expect(formRow.1.card?.display?.tree?.nodes["notes"]?.kind == "TextField")
        #expect(formRow.1.authorIsAgent == true)
        #expect(formRow.0.sender == "Nova")
        #expect(formRow.0.timestamp == (stampMs + 10_000) / 1000)
        #expect(formRow.0.replyTo == "p-text")
        #expect(formRow.0.replyPreview == "Please share the metrics")
        #expect(formRow.0.reactions == [MessageReaction(token: "👍", count: 2)])

        let chartRow = try #require(byID["p-chart"])
        #expect(chartRow.1.card?.surface.surfaceRef == "ref-chart")
        #expect(chartRow.1.card?.display?.tree?.nodes["chart"]?.kind == "Chart")
        #expect(chartRow.1.authorIsAgent == true)
        #expect(chartRow.0.sender == "Nova")

        // Negative control 1: `surfaceRef == nil` never attaches a card and renders safe unsupported copy, NEVER "Attachment".
        let nullRow = try #require(byID["p-null"])
        #expect(nullRow.1.card == nil)
        #expect(nullRow.0.kind == .unsupported(AppDataStrings.text("chat.message.unsupported", locale: en)))
        #expect(nullRow.0.kind != .unsupported(FeatureChatStrings.text("group.message.attachment", locale: en)))
        let zhItems = TimelineProjection.items([], calendar: calendar, unreadAnchorID: nil, cards: cards, mls: entries, locale: zh)
        let zhNull = try #require(zhItems.compactMap { item -> MessageRecord? in
            if case .message(let record, _) = item, record.id == "p-null" { return record }
            return nil
        }.first)
        #expect(zhNull.kind == .unsupported(AppDataStrings.text("chat.message.unsupported", locale: zh)))
        #expect(zhNull.kind != .unsupported(FeatureChatStrings.text("group.message.attachment", locale: zh)))

        // Negative control 2: deleted/tombstoned card post drops its card and renders as `.deleted`.
        let deletedRow = try #require(byID["p-deleted"])
        #expect(deletedRow.0.kind == .deleted)
        #expect(deletedRow.1.card == nil)

        // Negative control 3: mismatched `surfaceRef` never attaches.
        let mismatchRow = try #require(byID["p-mismatch"])
        #expect(mismatchRow.1.card == nil)
    }

    @Test @MainActor func groupCardBubbleRendersThroughSurfaceCardViewRatherThanUnsupportedFallback() throws {
        let formTree = try formCardTree()
        let chartTree = try barChartCardTree()
        let stamp: Int64 = 1_767_225_660
        let baseRecord = MessageRecord(id: "p-card", sender: "Nova", kind: .unsupported(AppDataStrings.text("chat.message.unsupported", locale: en)), isOwn: false, timestamp: stamp, reactions: [MessageReaction(token: "👍", count: 1)])

        func render(_ record: MessageRecord, _ media: MessageMedia) throws -> (height: Int, darkInk: Int, rgba: [UInt8]) {
            let view = MessageBubble(message: record, isGroup: true, media: media, onAction: { _ in })
                .frame(width: 390, alignment: .topLeading)
                .background(Color.white)
                .environment(\.rfTheme, .light)
                .environment(\.locale, en)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            renderer.isOpaque = true
            let cg = try #require(renderer.cgImage)
            var rgba = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let ctx = try #require(CGContext(
                data: &rgba, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            // Count dark foreground ink (text, primary button fill, chart bars) excluding light bubble surfaces.
            let darkInk = stride(from: 0, to: rgba.count, by: 4).filter {
                rgba[$0] < 160 || rgba[$0 + 1] < 160 || rgba[$0 + 2] < 160
            }.count
            return (cg.height, darkInk, rgba)
        }

        let fallback = try render(baseRecord, MessageMedia(authorIsAgent: true))
        let formSurface = CardSurface(surfaceRef: "ref-form", conversationID: "grp-1", messageID: "p-card", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let formCard = CardMessageState(surface: formSurface, display: CardDisplay(surfaceRef: "ref-form", tree: formTree, renderAllowed: true, fallbackText: "Incident Form", resident: true, phase: .live))
        let formRendered = try render(baseRecord, MessageMedia(card: formCard, authorIsAgent: true))

        let chartSurface = CardSurface(surfaceRef: "ref-chart", conversationID: "grp-1", messageID: "p-card", authorPrincipalID: "a-agent", version: 1, closed: false, outOfSync: false)
        let chartCard = CardMessageState(surface: chartSurface, display: CardDisplay(surfaceRef: "ref-chart", tree: chartTree, renderAllowed: true, fallbackText: "Latency Chart", resident: true, phase: .live))
        let chartRendered = try render(baseRecord, MessageMedia(card: chartCard, authorIsAgent: true))

        // Positive controls: Interactive Form and Bar Chart render taller and with distinct foreground ink vs the unsupported fallback.
        #expect(formRendered.height > fallback.height)
        #expect(formRendered.darkInk > fallback.darkInk)
        #expect(chartRendered.height > fallback.height)
        #expect(chartRendered.darkInk > fallback.darkInk)
        #expect(formRendered.rgba != chartRendered.rgba)

        // Negative control: a tombstoned `.deleted` message ignores `media.card` and matches a plain tombstone bubble.
        let deletedRecord = MessageRecord(id: "p-card", sender: "Nova", kind: .deleted, isOwn: false, timestamp: stamp)
        let deletedPlain = try render(deletedRecord, MessageMedia(authorIsAgent: true))
        let deletedWithStaleCard = try render(deletedRecord, MessageMedia(card: formCard, authorIsAgent: true))
        #expect(deletedPlain.height == deletedWithStaleCard.height)
        #expect(deletedPlain.rgba == deletedWithStaleCard.rgba)
    }
}
