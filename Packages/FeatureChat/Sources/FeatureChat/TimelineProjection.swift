// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import AppData
import FeatureCards

/// One row of the chat timeline. Every row has a stable id derived from SDK ids (or the local
/// operation id for unadmitted sends), never from display text or position.
enum TimelineItem: Equatable, Sendable {
    /// Shown at the top while an older page loads.
    case history
    /// The start of a calendar day; shown as a date chip above that day's first message.
    case day(Date)
    /// The divider above the first unread message.
    case unread
    case message(MessageRecord, MessageMedia)
    /// A send the SDK has not admitted yet (queued, sending or failed).
    case outbox(OutboxEntry)
    /// An identity or encryption line made on this device; never a message row.
    case service(ServiceLine)
    /// An own group post that is not posted yet (MLS, M2).
    case mlsPending(MlsPendingPost)

    var id: String {
        switch self {
        case .history: "history"
        case .day(let start): "day:" + String(Int64(start.timeIntervalSince1970))
        case .unread: "unread"
        case .message(let record, _): "message:" + record.id
        case .outbox(let entry): "outbox:" + entry.operationID
        case .service(let line): "service:" + line.id
        case .mlsPending(let pending): "mls-pending:" + pending.localID
        }
    }
}

/// The transfer states of one message's attachments, so a finished download reconfigures only
/// that row.
struct MessageMedia: Equatable, Sendable {
    var states: [String: MediaTransferState] = [:]
    var revealed: Set<String> = []
    /// The agent surface this message carried, if any.
    var card: CardMessageState?
    /// The incoming message's author is a participant the SDK verified as an AI agent.
    var authorIsAgent = false
    /// A group post whose "Delete for everyone" is in flight (MLS, M2).
    var deleting = false
    static let none = MessageMedia()
}

enum TimelineProjection {
    /// The SDK page is newest first. The timeline is oldest at the top and newest at the bottom.
    static func chronological(_ messages: [MessageRecord]) -> [MessageRecord] {
        Array(messages.reversed())
    }

    /// Chronological rows with a day chip where the calendar day changes, the unread divider
    /// above `unreadAnchorID`, and unadmitted sends merged at their creation time (never pinned
    /// below newer confirmed messages). Confirmed rows keep their exact authoritative sequence order.
    /// Messages without a valid timestamp start no new day. Linear in the window size; the window is bounded.
    static func items(_ messages: [MessageRecord], outbox: [OutboxEntry] = [], calendar: Calendar, unreadAnchorID: String?, loadingOlder: Bool = false, media: [String: MediaTransferState] = [:], revealed: Set<String> = [], cards: [String: CardMessageState] = [:], agentAuthors: Set<String> = [], service: [ServiceLine] = [], mls: [MlsTimelineEntry]? = nil, locale: Locale = .current) -> [TimelineItem] {
        if let mls { return mlsItems(mls, calendar: calendar, loadingOlder: loadingOlder, media: media, revealed: revealed, cards: cards, locale: locale) }
        var items: [TimelineItem] = []
        items.reserveCapacity(messages.count + outbox.count + service.count + 8)
        if loadingOlder { items.append(.history) }
        var currentDay: Date?
        var emittedDays = Set<Date>()
        func emitDayIfNeeded(_ day: Date?) {
            guard let day, day != currentDay else { return }
            currentDay = day
            if emittedDays.insert(day).inserted { items.append(.day(day)) }
        }
        // Stabilize outbox order by creation time while keeping FIFO order for ties and undated entries.
        let orderedOutbox = outbox.enumerated().sorted { lhs, rhs in
            switch (sortMillis(of: lhs.element), sortMillis(of: rhs.element)) {
            case (let a?, let b?): return a != b ? a < b : lhs.offset < rhs.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
        var outboxIndex = 0
        for message in chronological(messages) {
            if let msgMillis = sortMillis(of: message) {
                while outboxIndex < orderedOutbox.count,
                      let entryMillis = sortMillis(of: orderedOutbox[outboxIndex]),
                      entryMillis < msgMillis {
                    let entry = orderedOutbox[outboxIndex]
                    emitDayIfNeeded(day(of: entry, calendar: calendar))
                    items.append(.outbox(entry))
                    outboxIndex += 1
                }
            }
            emitDayIfNeeded(day(of: message, calendar: calendar))
            if message.id == unreadAnchorID { items.append(.unread) }
            var slice = MessageMedia.none
            for attachment in message.attachments {
                if let value = media[attachment.id] { slice.states[attachment.id] = value }
                if revealed.contains(attachment.id) { slice.revealed.insert(attachment.id) }
            }
            slice.card = cards[message.id]
            slice.authorIsAgent = message.isOwn == false && message.authorAnchor.map(agentAuthors.contains) == true
            items.append(.message(message, slice))
        }
        // Identity lines follow the messages in the order they happened; they carry no timestamp of a message.
        for line in service { items.append(.service(line)) }
        while outboxIndex < orderedOutbox.count {
            let entry = orderedOutbox[outboxIndex]
            emitDayIfNeeded(day(of: entry, calendar: calendar))
            items.append(.outbox(entry))
            outboxIndex += 1
        }
        return items
    }

    /// The group timeline: the session's entries in their order, with a day chip where the day changes.
    static func mlsItems(_ entries: [MlsTimelineEntry], calendar: Calendar, loadingOlder: Bool, media: [String: MediaTransferState] = [:], revealed: Set<String> = [], cards: [String: CardMessageState] = [:], locale: Locale) -> [TimelineItem] {
        var items: [TimelineItem] = []
        items.reserveCapacity(entries.count + 8)
        if loadingOlder { items.append(.history) }
        var previews: [String: String] = [:]
        for case .post(let row) in entries where !row.isDeleted {
            switch row.post.body {
            case .text(let text) where !text.isEmpty:
                previews[row.post.postID] = String(text.prefix(120))
            case .media(let caption?) where !caption.isEmpty:
                previews[row.post.postID] = String(caption.prefix(120))
            default:
                break
            }
        }
        var currentDay: Date?
        var emittedDays = Set<Date>()
        func emitDayIfNeeded(_ day: Date?) {
            guard let day, day != currentDay else { return }
            currentDay = day
            if emittedDays.insert(day).inserted { items.append(.day(day)) }
        }
        for entry in entries {
            switch entry {
            case .post(let row):
                let record = MlsChatMapping.record(row, locale: locale, previews: previews)
                emitDayIfNeeded(day(of: record, calendar: calendar))
                var slice = MessageMedia.none
                for attachment in record.attachments {
                    if let value = media[attachment.id] { slice.states[attachment.id] = value }
                    if revealed.contains(attachment.id) { slice.revealed.insert(attachment.id) }
                }
                if !row.isDeleted, case .card(let surfaceRef?, _) = row.post.body,
                   let card = cards[record.id], card.surface.surfaceRef == surfaceRef {
                    slice.card = card
                }
                slice.authorIsAgent = row.authorIsAgent && !row.isMine
                slice.deleting = row.deleting
                items.append(.message(record, slice))
            case .service(let line): items.append(.service(ServiceLine(id: "mls:" + line.id, kind: .mls(line), name: "")))
            case .pending(let pending):
                emitDayIfNeeded(day(ofMillis: pending.createdAt, calendar: calendar))
                items.append(.mlsPending(pending))
            case .floor: items.append(.service(ServiceLine(id: "mls-floor", kind: .mlsFloor, name: "")))
            }
        }
        return items
    }

    private static func sortMillis(of message: MessageRecord) -> Int64? {
        if let order = message.order, order.milliseconds > 0 { return order.milliseconds }
        if let timestamp = message.timestamp, (1...253_402_300_799).contains(timestamp) { return timestamp * 1000 }
        return nil
    }

    private static func sortMillis(of entry: OutboxEntry) -> Int64? {
        if let millis = entry.createdMillis, millis > 0 { return millis }
        if (1...253_402_300_799).contains(entry.created) { return entry.created * 1000 + 999 }
        return nil
    }

    static func date(of message: MessageRecord) -> Date? {
        guard let timestamp = message.timestamp, (1...253402300799).contains(timestamp) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(timestamp))
    }

    static func date(of entry: OutboxEntry) -> Date? {
        if let millis = entry.createdMillis, millis > 0 {
            let seconds = millis / 1000
            if (1...253_402_300_799).contains(seconds) {
                return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
            }
        }
        guard (1...253_402_300_799).contains(entry.created) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(entry.created))
    }

    static func day(of message: MessageRecord, calendar: Calendar) -> Date? {
        date(of: message).map { calendar.startOfDay(for: $0) }
    }

    static func day(of entry: OutboxEntry, calendar: Calendar) -> Date? {
        date(of: entry).map { calendar.startOfDay(for: $0) }
    }

    static func day(ofMillis millis: Int64?, calendar: Calendar) -> Date? {
        guard let millis, millis > 0 else { return nil }
        let seconds = millis / 1000
        guard (1...253_402_300_799).contains(seconds) else { return nil }
        return calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }

    /// The date chip label in the active locale and calendar: "Today" and "Yesterday" where the
    /// locale has them, otherwise the medium date. Formatters are cached per locale, calendar
    /// and time zone, because building one per row is expensive.
    static func dayLabel(_ day: Date, locale: Locale, calendar: Calendar) -> String {
        DayFormatters.shared.formatter(locale: locale, calendar: calendar).string(from: day)
    }
}

/// A small cache of relative day formatters. `DateFormatter` is thread safe for formatting on
/// the supported OS versions; the cache itself is guarded by a mutex.
final class DayFormatters: Sendable {
    static let shared = DayFormatters()
    private struct Key: Hashable { let locale: String; let calendar: Calendar.Identifier; let zone: String }
    private let cache = Mutex<[Key: DateFormatterBox]>([:])
    func formatter(locale: Locale, calendar: Calendar) -> DateFormatter {
        let key = Key(locale: locale.identifier, calendar: calendar.identifier, zone: calendar.timeZone.identifier)
        return cache.withLock { cache in
            if let box = cache[key] { return box.formatter }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            formatter.doesRelativeDateFormatting = true
            if cache.count > 16 { cache.removeAll() }
            cache[key] = DateFormatterBox(formatter: formatter)
            return formatter
        }
    }
}
private final class DateFormatterBox: @unchecked Sendable {
    let formatter: DateFormatter
    init(formatter: DateFormatter) { self.formatter = formatter }
}
