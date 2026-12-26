// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import Testing
import RamfluxCore
import RFDesign
@testable import AppData
@testable import FeatureChat

@Suite(.timeLimit(.minutes(1))) struct TimelineProjectionTests {
    @Test func newestSdkRowBecomesTheBottomRow() {
        let older = MessageRecord(id: "older", sender: "", kind: .text("older"), isOwn: false)
        let newer = MessageRecord(id: "newer", sender: "", kind: .text("newer"), isOwn: true)
        let page = TimelineProjection.chronological([newer, older])
        #expect(page.map(\.id) == ["older", "newer"])
        let arrived = MessageRecord(id: "arrived", sender: "", kind: .text("arrived"), isOwn: false)
        let next = TimelineProjection.chronological([arrived, newer, older])
        #expect(next.last?.id == "arrived")
        #expect(next.first?.id == "older")
    }

    @Test func dayChipsStartEachCalendarDayAndTheUnreadDividerPrecedesItsMessage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let dayOne: Int64 = 1_767_225_600 // 2026-01-01T00:00:00Z
        let rows = [
            MessageRecord(id: "c", sender: "", kind: .text("third"), isOwn: false, timestamp: dayOne + 86_400 + 60),
            MessageRecord(id: "b", sender: "", kind: .text("second"), isOwn: true, timestamp: dayOne + 7_200),
            MessageRecord(id: "a", sender: "", kind: .text("first"), isOwn: false, timestamp: dayOne + 3_600),
            MessageRecord(id: "z", sender: "", kind: .text("undated"), isOwn: false),
        ]
        let items = TimelineProjection.items(rows, calendar: calendar, unreadAnchorID: "c")
        #expect(items.map(\.id) == ["message:z", "day:1767225600", "message:a", "message:b", "day:1767312000", "unread", "message:c"])
        #expect(TimelineProjection.items(rows, calendar: calendar, unreadAnchorID: nil).contains(.unread) == false)
    }

    @Test func dayLabelUsesTheLocaleAndRelativeNames() {
        let today = Calendar.current.startOfDay(for: Date())
        #expect(TimelineProjection.dayLabel(today, locale: Locale(identifier: "en"), calendar: .current) == "Today")
        #expect(TimelineProjection.dayLabel(today, locale: Locale(identifier: "zh-CN"), calendar: .current) == "今天")
        #expect(!TimelineProjection.dayLabel(today, locale: Locale(identifier: "ar"), calendar: .current).isEmpty)
    }

    @Test func unreadDividerCopyResolvesInEveryShippedLocale() {
        for identifier in ["en", "zh-CN"] {
            let value = FeatureChatStrings.text("chat.timeline.unreadDivider", locale: Locale(identifier: identifier))
            #expect(value != "chat.timeline.unreadDivider" && !value.isEmpty)
        }
    }

    @Test func olderPendingOrFailedOutboxStaysBeforeNewerConfirmedMessages() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let dayOne: Int64 = 1_767_225_600 // 2026-01-01T00:00:00Z
        let dayTwo: Int64 = dayOne + 86_400
        // Confirmed server rows arrive newest-first from Core in authoritative EventOrder.
        let confirmed = [
            MessageRecord(id: "m3", sender: "me", kind: .text("succeeded today"), isOwn: true, timestamp: dayTwo + 600, order: MessageOrder(milliseconds: (dayTwo + 600) * 1000, logical: 0, sequence: "00000000000000000003")),
            MessageRecord(id: "m2", sender: "peer", kind: .text("reply day1"), isOwn: false, timestamp: dayOne + 3_700, order: MessageOrder(milliseconds: (dayOne + 3_700) * 1000, logical: 0, sequence: "00000000000000000002")),
            MessageRecord(id: "m1", sender: "me", kind: .text("earlier ok"), isOwn: true, timestamp: dayOne + 3_600, order: MessageOrder(milliseconds: (dayOne + 3_600) * 1000, logical: 0, sequence: "00000000000000000001")),
        ]
        // Older failed + sending outbox entries must slot chronologically, NEVER pinned below m3!
        let outbox = [
            OutboxEntry(operationID: "op-failed-old", text: "old failed", created: dayOne + 3_650, createdMillis: (dayOne + 3_650) * 1000, state: .failed(.offline)),
            OutboxEntry(operationID: "op-sending-mid", text: "stuck sending", created: dayTwo + 100, createdMillis: (dayTwo + 100) * 1000, state: .sending, admittedPending: true),
            OutboxEntry(operationID: "op-fresh", text: "brand new", created: dayTwo + 700, createdMillis: (dayTwo + 700) * 1000, state: .sending),
        ]
        let items = TimelineProjection.items(confirmed, outbox: outbox, calendar: calendar, unreadAnchorID: nil)
        #expect(items.map(\.id) == [
            "day:\(dayOne)",
            "message:m1",
            "outbox:op-failed-old",
            "message:m2",
            "day:\(dayTwo)",
            "outbox:op-sending-mid",
            "message:m3",
            "outbox:op-fresh",
        ])
    }

    @Test func legacySecondsOnlyOutboxDoesNotJumpAboveSameSecondConfirmedMessage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let base: Int64 = 1_767_225_600
        let confirmed = [
            MessageRecord(id: "m-next", sender: "me", kind: .text("next sec"), isOwn: true, timestamp: base + 2, order: MessageOrder(milliseconds: (base + 2) * 1000)),
            MessageRecord(id: "m-same", sender: "peer", kind: .text("same sec"), isOwn: false, timestamp: base + 1, order: MessageOrder(milliseconds: (base + 1) * 1000 + 500)),
        ]
        let outbox = [
            OutboxEntry(operationID: "op-legacy", text: "legacy vault", created: base + 1, state: .failed(.failed)),
            OutboxEntry(operationID: "op-undated", text: "no timestamp", created: 0, state: .queued),
        ]
        let items = TimelineProjection.items(confirmed, outbox: outbox, calendar: calendar, unreadAnchorID: nil)
        #expect(items.map(\.id) == [
            "day:\(base)",
            "message:m-same",
            "outbox:op-legacy",
            "message:m-next",
            "outbox:op-undated",
        ])
    }

    @Test func mlsPendingPostSlotsChronologicallyWithDayChips() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let dayOne: Int64 = 1_767_225_600
        let dayTwo: Int64 = dayOne + 86_400
        let p1 = MlsPost(logSeq: 1, postID: "p1", author: MlsAuthor(anchor: "me", isMe: true), appendedAt: (dayOne + 100) * 1000, kind: .text, body: .text("first"))
        let p2 = MlsPost(logSeq: 2, postID: "p2", author: MlsAuthor(anchor: "me", isMe: true), appendedAt: (dayTwo + 200) * 1000, kind: .text, body: .text("newer succeeded"))
        let oldFailed = MlsPendingPost(localID: "loc-1", groupID: "g", text: "older failed", replyTo: nil, mentions: [], createdAt: (dayOne + 500) * 1000, state: .notSent(.error(.offline)))
        let entries: [MlsTimelineEntry] = [
            .post(MlsPostRow(post: p1, isMine: true, isDeleted: false, canDelete: true, deleting: false, authorIsAgent: false)),
            .pending(oldFailed),
            .post(MlsPostRow(post: p2, isMine: true, isDeleted: false, canDelete: true, deleting: false, authorIsAgent: false)),
        ]
        let items = TimelineProjection.items([], calendar: calendar, unreadAnchorID: nil, mls: entries)
        #expect(items.map(\.id) == [
            "day:\(dayOne)",
            "message:p1",
            "mls-pending:loc-1",
            "day:\(dayTwo)",
            "message:p2",
        ])
    }

    @Test func timelineWindowInsertsLiveChangesStrictlyByOrderAndSequence() {
        var window = TimelineWindow()
        let first = MessageRecord(id: "m1", sender: "me", kind: .text("1"), isOwn: true, timestamp: 100, order: MessageOrder(milliseconds: 100_000, logical: 0, sequence: "9"))
        let third = MessageRecord(id: "m3", sender: "me", kind: .text("3"), isOwn: true, timestamp: 100, order: MessageOrder(milliseconds: 100_000, logical: 0, sequence: "11"))
        window.reset(MessageWindowPage(records: [third, first], nextBefore: nil, snapshotSequence: 1))
        let second = MessageRecord(id: "m2", sender: "me", kind: .text("2"), isOwn: true, timestamp: 100, order: MessageOrder(milliseconds: 100_000, logical: 0, sequence: "10"))
        window.apply(MessageChangeBatch(changes: [.row(second)], nextAfter: 2, more: false))
        // Newest-first in window; chronological reverses to m1 (seq 9), m2 (seq 10), m3 (seq 11).
        #expect(window.records.map(\.id) == ["m3", "m2", "m1"])
        #expect(TimelineProjection.chronological(window.records).map(\.id) == ["m1", "m2", "m3"])
    }

    @MainActor
    @Test func mlsJsonStringAttachmentCaptionsProjectAndRenderForPngMp4AndPdfWithoutEmptyCaptionBubbles() throws {
        func parsePost(_ raw: String) throws -> MlsPost {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
            return try #require(MlsGroupParsing.post(value))
        }
        func renderRow(_ item: TimelineItem) throws -> (width: Int, height: Int, pixels: [UInt8]) {
            let view = TimelineRow(item: item, isGroup: true, onAction: { _ in })
                .frame(width: 390)
                .background(RFTheme.light.bg)
                .environment(\.rfTheme, .light)
                .environment(\.locale, Locale(identifier: "en"))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            renderer.isOpaque = true
            let cg = try #require(renderer.cgImage)
            var buffer = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let space = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &buffer,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return (cg.width, cg.height, buffer)
        }

        let author = #"{"anchor":"a-desk","display":"Desktop","ai_flag":false,"is_me":false}"#
        let pngCap = try parsePost(#"{"log_seq":254,"post_id":"p-png-cap","author":\#(author),"appended_at":1798237992000,"kind":"attachment","body":"R15-MLS-PNG-CAP-1798237992","attachments":[{"attachment_id":"att-png-1","name":"shot.png","mime":"image/png","size":2048,"width":640,"height":480}],"state":"sent"}"#)
        let pngEmpty = try parsePost(#"{"log_seq":255,"post_id":"p-png-nocap","author":\#(author),"appended_at":1798237992000,"kind":"attachment","body":"","attachments":[{"attachment_id":"att-png-1","name":"shot.png","mime":"image/png","size":2048,"width":640,"height":480}],"state":"sent"}"#)
        let pngNull = try parsePost(#"{"log_seq":256,"post_id":"p-png-nocap","author":\#(author),"appended_at":1798237992000,"kind":"attachment","body":null,"attachments":[{"attachment_id":"att-png-1","name":"shot.png","mime":"image/png","size":2048,"width":640,"height":480}],"state":"sent"}"#)

        let mp4Cap = try parsePost(#"{"log_seq":257,"post_id":"p-mp4-cap","author":\#(author),"appended_at":1798237993000,"kind":"attachment","body":"R15-MLS-MP4-CAP-1798237992","attachments":[{"attachment_id":"att-mp4-1","name":"clip.mp4","mime":"video/mp4","size":8192,"width":640,"height":360,"duration_ms":4000}],"state":"sent"}"#)
        let mp4Empty = try parsePost(#"{"log_seq":258,"post_id":"p-mp4-nocap","author":\#(author),"appended_at":1798237993000,"kind":"attachment","body":"","attachments":[{"attachment_id":"att-mp4-1","name":"clip.mp4","mime":"video/mp4","size":8192,"width":640,"height":360,"duration_ms":4000}],"state":"sent"}"#)
        let mp4Null = try parsePost(#"{"log_seq":259,"post_id":"p-mp4-nocap","author":\#(author),"appended_at":1798237993000,"kind":"attachment","body":null,"attachments":[{"attachment_id":"att-mp4-1","name":"clip.mp4","mime":"video/mp4","size":8192,"width":640,"height":360,"duration_ms":4000}],"state":"sent"}"#)

        let pdfCap = try parsePost(#"{"log_seq":260,"post_id":"p-pdf-cap","author":\#(author),"appended_at":1798237994000,"kind":"attachment","body":"R15-MLS-PDF-CAP-1798237992","attachments":[{"attachment_id":"att-pdf-1","name":"spec.pdf","mime":"application/pdf","size":4096}],"state":"sent"}"#)
        let pdfEmpty = try parsePost(#"{"log_seq":261,"post_id":"p-pdf-nocap","author":\#(author),"appended_at":1798237994000,"kind":"attachment","body":"","attachments":[{"attachment_id":"att-pdf-1","name":"spec.pdf","mime":"application/pdf","size":4096}],"state":"sent"}"#)
        let pdfNull = try parsePost(#"{"log_seq":262,"post_id":"p-pdf-nocap","author":\#(author),"appended_at":1798237994000,"kind":"attachment","body":null,"attachments":[{"attachment_id":"att-pdf-1","name":"spec.pdf","mime":"application/pdf","size":4096}],"state":"sent"}"#)

        let replyToPng = try parsePost(#"{"log_seq":263,"post_id":"p-reply","author":\#(author),"appended_at":1798237995000,"kind":"text","body":"Ack PNG","reply_to":"p-png-cap","state":"sent"}"#)

        let entries: [MlsTimelineEntry] = [pngCap, pngEmpty, mp4Cap, mp4Empty, pdfCap, pdfEmpty, replyToPng].map {
            .post(MlsPostRow(post: $0, isMine: false, isDeleted: false))
        }
        var mlsState = MlsChatState()
        mlsState.entries = entries

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let items = TimelineProjection.mlsItems(entries, calendar: calendar, loadingOlder: false, locale: Locale(identifier: "en"))
        let messageItems: [String: TimelineItem] = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            if case .message(let rec, _) = item { return (rec.id, item) }
            return nil
        })

        // 1. Both `TimelineProjection.mlsItems` and `MlsChatState.messageRecords` project captions & reply quote previews.
        let recordsByID = Dictionary(uniqueKeysWithValues: mlsState.messageRecords(locale: Locale(identifier: "en")).map { ($0.id, $0) })
        #expect(recordsByID["p-png-cap"]?.kind == .text("R15-MLS-PNG-CAP-1798237992"))
        #expect(recordsByID["p-mp4-cap"]?.kind == .text("R15-MLS-MP4-CAP-1798237992"))
        #expect(recordsByID["p-pdf-cap"]?.kind == .text("R15-MLS-PDF-CAP-1798237992"))
        #expect(recordsByID["p-png-nocap"]?.kind == .text(""))
        #expect(recordsByID["p-mp4-nocap"]?.kind == .text(""))
        #expect(recordsByID["p-pdf-nocap"]?.kind == .text(""))
        #expect(recordsByID["p-reply"]?.replyPreview == "R15-MLS-PNG-CAP-1798237992")
        if case .message(let projectedReply, _) = messageItems["p-reply"] {
            #expect(projectedReply.replyPreview == "R15-MLS-PNG-CAP-1798237992")
        } else {
            Issue.record("Missing projected reply row")
        }

        // 2. Render proofs: captioned PNG, MP4, and PDF rows each render a caption bubble strictly taller than captionless rows,
        // and empty-string `body: ""` renders pixel-identically to `body: null` (zero bogus empty caption bubble).
        let nullItems = TimelineProjection.mlsItems(
            [pngNull, mp4Null, pdfNull].map { .post(MlsPostRow(post: $0, isMine: false, isDeleted: false)) },
            calendar: calendar,
            loadingOlder: false,
            locale: Locale(identifier: "en")
        )
        let nullByID: [String: TimelineItem] = Dictionary(uniqueKeysWithValues: nullItems.compactMap { item in
            if case .message(let rec, _) = item { return (rec.id, item) }
            return nil
        })

        for (capID, emptyID) in [("p-png-cap", "p-png-nocap"), ("p-mp4-cap", "p-mp4-nocap"), ("p-pdf-cap", "p-pdf-nocap")] {
            let capItem = try #require(messageItems[capID])
            let emptyItem = try #require(messageItems[emptyID])
            let nullItem = try #require(nullByID[emptyID])
            #expect(emptyItem == nullItem, "Empty body \"\" on \(emptyID) must project identically to null caption")
            let capRender = try renderRow(capItem)
            let emptyRender = try renderRow(emptyItem)
            let nullRender = try renderRow(nullItem)
            #expect(capRender.height >= emptyRender.height + 40, "Captioned \(capID) (\(capRender.height)px) must render a full caption bubble taller than captionless \(emptyID) (\(emptyRender.height)px)")
            #expect(emptyRender.width == nullRender.width && emptyRender.height == nullRender.height, "Empty body \"\" on \(emptyID) must match null caption dimensions")
            let maxChannelDelta = zip(emptyRender.pixels, nullRender.pixels).reduce(0) { acc, pair in
                max(acc, abs(Int(pair.0) - Int(pair.1)))
            }
            #expect(maxChannelDelta <= 2, "Empty body \"\" on \(emptyID) must render visually identically to null caption (max delta \(maxChannelDelta))")
        }
    }
}

/// The bubble side follows own versus incoming; the text direction inside follows the content.
@Suite(.timeLimit(.minutes(1))) struct BubblePlacementTests {
    @Test(arguments: [
        (true, "مرحبا، هل راجعت الملف؟", LayoutDirection.leftToRight, BubblePlacement.Side.trailing, LayoutDirection.rightToLeft),
        (false, "مرحبا، هل راجعت الملف؟", .leftToRight, .leading, .rightToLeft),
        (true, "I will take a look.", .rightToLeft, .trailing, .leftToRight),
        (false, "I will take a look.", .rightToLeft, .leading, .leftToRight),
        (false, "@nova مرحبا", .leftToRight, .leading, .rightToLeft),
        (true, "12:30 👍", .rightToLeft, .trailing, .rightToLeft),
        (true, "12:30 👍", .leftToRight, .trailing, .leftToRight),
    ])
    func placement(_ isOwn: Bool, _ text: String, _ ui: LayoutDirection, _ side: BubblePlacement.Side, _ direction: LayoutDirection) {
        let placement = BubblePlacement(isOwn: isOwn, text: text, uiDirection: ui)
        #expect(placement.side == side)
        #expect(placement.textDirection == direction)
    }

    @Test func overrideCharactersDoNotDecideTheDirection() {
        // U+202E would make the English text read right to left if it were honoured.
        let placement = BubblePlacement(isOwn: false, text: "\u{202E}hello", uiDirection: .rightToLeft)
        #expect(placement.textDirection == .leftToRight)
    }
}
