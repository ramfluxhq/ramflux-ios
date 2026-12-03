// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import RamfluxCore

/// The chat's reading of an MLS group timeline (`group.history`, `group.send`, `group.mark_read`). It keeps the existing
/// group conversation readable and writable as text; the group UI built on the full MLS method set is batch GROUP-MLS-UI.
enum GroupTimeline {
    static let pageSize = 50
    /// One page of history, newest first. Unsent own posts (no log position yet) come first, then appended rows by log
    /// position. Service rows (membership, settings, void, dissolved) are not chat bubbles here.
    static func page(_ body: JSONValue, readPositions: GroupReadPositions, group: String) async throws -> MessageWindowPage {
        let rows = try ProxyGateway.rows(body, "posts")
        guard rows.count <= 200 else { throw AppFailure.invalidData }
        var records: [(sequence: UInt64?, record: MessageRecord)] = []
        var positions: [String: UInt64] = [:]
        for row in rows {
            guard let kind = row["kind"]?.string, ["text", "attachment", "card"].contains(kind) else { continue }
            let post = try ProxyGateway.text(row, "post_id"); guard post.utf8.count <= 256 else { throw AppFailure.invalidData }
            let sequence = MessagePage.unsigned(row["log_seq"])
            let appended = ProxyGateway.integer(row["appended_at"])
            let author = row["author"]
            let own = author?["is_me"]?.bool
            let anchor = author?["anchor"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            let sender = author?["display"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? anchor ?? ""
            let stamp = appended.map { $0 > 10_000_000_000 ? $0 / 1000 : $0 }.flatMap { (0...253402300799).contains($0) ? $0 : nil }
            // Unsent rows sort after every appended row: newest.
            let order = MessageOrder(milliseconds: appended ?? Int64.max, logical: sequence.map { Int64(clamping: $0) } ?? Int64.max, sequence: post)
            let state = row["state"]?.string
            let messageKind: MessageRecord.Kind
            if state == "deleted" { messageKind = .deleted }
            else if kind == "text", state != "undecryptable", let text = row["body"]?.string, text.utf8.count <= 65_536 { messageKind = .text(text) }
            else { messageKind = .unsupported(AppDataStrings.text("chat.message.unsupported")) }
            if let sequence { positions[post] = sequence }
            records.append((sequence, MessageRecord(id: post, sender: sender, kind: messageKind, isOwn: own, timestamp: stamp, replyTo: row["reply_to"]?.string, authorAnchor: anchor, order: order)))
        }
        guard Set(records.map(\.record.id)).count == records.count else { throw AppFailure.invalidData }
        await readPositions.note(group: group, positions)
        records.sort { ($0.sequence ?? UInt64.max) > ($1.sequence ?? UInt64.max) }
        let oldest = records.compactMap(\.sequence).min()
        let before: MessageCursor? = body["more"] == .bool(true) && oldest != nil ? MessageCursor(value: .object(["before_log_seq": .unsigned(oldest ?? 0)])) : nil
        // No journal cursor: the chat reloads the newest page on every group event instead of following changes.
        return MessageWindowPage(records: MessagePage.resolveReplies(records.map(\.record)), nextBefore: before, snapshotSequence: nil)
    }
    static func request(group: String, before: MessageCursor?) -> JSONValue {
        var body: [String: JSONValue] = ["group_id": .string(group), "limit": .number(Double(pageSize))]
        if let before, let sequence = MessagePage.unsigned(before.value["before_log_seq"]) { body["before_log_seq"] = .unsigned(sequence) }
        return .object(body)
    }
    /// `group.send` states: everything the SDK keeps (sent, uploading, queued, delayed) is admitted; `rate_limited` and
    /// `failed` are not stored.
    static func outcome(_ body: JSONValue) throws -> SendOutcome {
        guard let post = body["post_id"]?.string, !post.isEmpty, post.utf8.count <= 256, let state = body["state"]?.string else { throw AppFailure.outcomeUnknown }
        switch state {
        case "sent", "uploading", "queued", "delayed_privacy": return SendOutcome(messageID: post, state: .submitted)
        case "rate_limited", "failed": return SendOutcome(messageID: post, state: .failed)
        default: throw AppFailure.outcomeUnknown
        }
    }
}

/// The log position of each post the chat showed, so the read mark (`group.mark_read` takes a log position) can be set
/// from the message id the timeline reports. Bounded per group; positions are not secret.
actor GroupReadPositions {
    private var positions: [String: [String: UInt64]] = [:]
    func note(group: String, _ rows: [String: UInt64]) {
        var current = positions[group] ?? [:]
        current.merge(rows) { _, new in new }
        if current.count > 4096 { current = rows }
        if positions[group] == nil, positions.count >= 64 { positions.removeAll() }
        positions[group] = current
    }
    func position(group: String, post: String) -> UInt64? { positions[group]?[post] }
}
