// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFLocalization
import RamfluxCore

enum ReactionToken {
    static func valid(_ token: String) -> Bool {
        guard (1...64).contains(token.utf8.count), token.count == 1 else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            !scalar.properties.isWhitespace && !CharacterSet.controlCharacters.contains(scalar)
        }
    }
}

/// The opaque `next_before` identity of the read model. It is passed back unchanged as
/// `before_order_key`; the client never builds or inspects it.
public struct MessageCursor: Sendable, Equatable {
    let value: JSONValue
}

/// Read-receipt anchor for a non-displayed incoming peer row (`task` or `surface`) that counts
/// toward Core's direct-message unread projection.
public struct PeerReadMark: Sendable, Equatable {
    public let id: String
    public let order: MessageOrder
    public init(id: String, order: MessageOrder) {
        self.id = id
        self.order = order
    }
    public static func advances(_ candidate: PeerReadMark, past current: PeerReadMark?) -> Bool {
        guard let current else { return true }
        if candidate.order != current.order { return candidate.order > current.order }
        return candidate.id > current.id
    }
}

/// One page of the read model, newest first.
public struct MessageWindowPage: Sendable, Equatable {
    public let records: [MessageRecord]
    /// Cursor for the next older page; nil when the beginning of history was reached.
    public let nextBefore: MessageCursor?
    /// The journal head the page was read at; changes are followed from it.
    public let snapshotSequence: UInt64?
    /// Highest-order non-deleted incoming peer `task` / `surface` / `service` row on this page, if any.
    public let hiddenPeerReadMark: PeerReadMark?
    /// Stored `read_through_message_id` resolved to its `PeerReadMark` when present on this page.
    public let readThroughMark: PeerReadMark?
    public init(
        records: [MessageRecord],
        nextBefore: MessageCursor? = nil,
        snapshotSequence: UInt64? = nil,
        hiddenPeerReadMark: PeerReadMark? = nil,
        readThroughMark: PeerReadMark? = nil
    ) {
        self.records = records
        self.nextBefore = nextBefore
        self.snapshotSequence = snapshotSequence
        self.hiddenPeerReadMark = hiddenPeerReadMark
        self.readThroughMark = readThroughMark
    }
}

/// One change batch of the read model: each changed row in its current state, oldest change first.
public struct MessageChangeBatch: Sendable, Equatable {
    public enum Change: Sendable, Equatable {
        /// A displayable row in its current state (content, tombstone, unsupported, call).
        case row(MessageRecord)
        /// A row this client does not display (service, control, surface, task, self sync).
        case hidden(String)
    }
    public let changes: [Change]
    public let nextAfter: UInt64
    public let more: Bool
    /// Highest-order non-deleted incoming peer `task` / `surface` row in this batch, if any.
    public let hiddenPeerReadMark: PeerReadMark?
    public init(changes: [Change], nextAfter: UInt64, more: Bool, hiddenPeerReadMark: PeerReadMark? = nil) {
        self.changes = changes; self.nextAfter = nextAfter; self.more = more; self.hiddenPeerReadMark = hiddenPeerReadMark
    }
}

enum MessagePage {
    static let readModel = "ramflux.message.read_model.v1"
    private static let hiddenKinds: Set<String> = ["edit", "reaction", "receipt", "delete", "typing", "service", "control", "surface", "task", "self_sync"]
    static let maxAttachments = 16

    static func records(body: JSONValue, conversation: String) throws -> [MessageRecord] { try page(body: body, conversation: conversation).records }

    static func page(body: JSONValue, conversation: String) throws -> MessageWindowPage {
        guard body["schema"] == .string(readModel), body["conversation_id"] == .string(conversation) else { throw AppFailure.invalidData }
        let rows = try ProxyGateway.rows(body, "messages")
        guard rows.count <= 100 else { throw AppFailure.invalidData }
        let records = try fold(rows, conversation)
        let readThroughID = body["read_through_message_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        var newestHiddenPeerMark: PeerReadMark?
        var resolvedReadThroughMark: PeerReadMark?
        for row in rows {
            if let id = row["id"]?.string {
                if let mark = hiddenPeerReadMark(row, id: id),
                   PeerReadMark.advances(mark, past: newestHiddenPeerMark) {
                    newestHiddenPeerMark = mark
                }
                if let readThroughID, id == readThroughID, let order = rowOrder(row) {
                    resolvedReadThroughMark = PeerReadMark(id: id, order: order)
                }
            }
        }
        let before: MessageCursor?
        switch body["next_before"] {
        case nil, .null?: before = nil
        case .object(let value)?: before = MessageCursor(value: .object(value))
        default: throw AppFailure.invalidData
        }
        return MessageWindowPage(
            records: records,
            nextBefore: before,
            snapshotSequence: unsigned(body["snapshot_sequence"]),
            hiddenPeerReadMark: newestHiddenPeerMark,
            readThroughMark: resolvedReadThroughMark
        )
    }

    static func changes(body: JSONValue, conversation: String) throws -> MessageChangeBatch {
        guard body["schema"] == .string(readModel), body["conversation_id"] == .string(conversation) else { throw AppFailure.invalidData }
        let rows = try ProxyGateway.rows(body, "changes")
        guard rows.count <= 100, let next = unsigned(body["next_after"]), let more = body["more"]?.bool else { throw AppFailure.invalidData }
        var changes: [MessageChangeBatch.Change] = []
        var hiddenMarksByID: [String: PeerReadMark] = [:]
        var seen = Set<String>()
        for row in rows {
            guard row["conversation_id"] == .string(conversation), let id = row["id"]?.string, !id.isEmpty, id.utf8.count <= 256 else { throw AppFailure.invalidData }
            let normalizedID = normalizeIdentifier(id)
            // A later change of the same row in one batch replaces the earlier one.
            if !seen.insert(normalizedID).inserted { changes.removeAll { change in
                switch change { case .row(let record): normalizeIdentifier(record.id) == normalizedID; case .hidden(let hidden): normalizeIdentifier(hidden) == normalizedID }
            } }
            traceChange(row, id: id)
            if let record = try record(row, conversation, overlays: [:]) {
                hiddenMarksByID.removeValue(forKey: normalizedID)
                changes.append(.row(record))
            } else {
                if let mark = hiddenPeerReadMark(row, id: id) {
                    hiddenMarksByID[normalizedID] = mark
                } else {
                    hiddenMarksByID.removeValue(forKey: normalizedID)
                }
                changes.append(.hidden(id))
            }
        }
        var newestHiddenPeerMark: PeerReadMark?
        for mark in hiddenMarksByID.values where PeerReadMark.advances(mark, past: newestHiddenPeerMark) {
            newestHiddenPeerMark = mark
        }
        return MessageChangeBatch(changes: changes, nextAfter: next, more: more, hiddenPeerReadMark: newestHiddenPeerMark)
    }

    private static func rowOrder(_ row: JSONValue) -> MessageOrder? {
        guard let hlcMs = ProxyGateway.integer(row["hlc_ms"]), hlcMs > 0 else { return nil }
        let deviceSequence = row["device_sequence"]?.string ?? unsigned(row["device_sequence"]).map { String($0) } ?? ""
        return MessageOrder(milliseconds: hlcMs, logical: ProxyGateway.integer(row["hlc_logical"]) ?? 0, sequence: deviceSequence)
    }

    private static func hiddenPeerReadMark(_ row: JSONValue, id: String) -> PeerReadMark? {
        let kindName = row["kind"]?.string ?? ""
        guard kindName == "task" || kindName == "surface" || kindName == "service" else { return nil }
        guard row["is_own"]?.bool == false else { return nil }
        let state = row["state"]?.string
        if state == "tombstone" || (row["erasure"] != nil && row["erasure"] != .null) { return nil }
        guard let order = rowOrder(row) else { return nil }
        return PeerReadMark(id: id, order: order)
    }

    static func normalizeIdentifier(_ value: String) -> String { MessageIdentifier.normalized(value) }

    /// Debug builds only: the shape of one change row as the SDK delivered it, so a read receipt that is not
    /// applied can be told apart from one that is applied but not shown. Ids, kinds, states and the receipt
    /// states only; never content, names or device ids.
    private static func traceChange(_ row: JSONValue, id: String) {
        EventDiagnostics.note({
            let receipts: String
            if case .array(let entries)? = row["receipts"] { receipts = entries.map { $0["state"]?.string ?? "?" }.joined(separator: ",") } else { receipts = "-" }
            let keys: String
            if case .object(let fields) = row { keys = fields.keys.sorted().joined(separator: ",") } else { keys = "-" }
            return "change row id=\(id) kind=\(row["kind"]?.string ?? "-") state=\(row["state"]?.string ?? "-") own=\(row["is_own"]?.bool.map { "\($0)" } ?? "-") journal=\(unsigned(row["journal_sequence"]).map { "\($0)" } ?? "-") revision=\(ProxyGateway.integer(row["revision"]).map { "\($0)" } ?? "-") receipts=[\(receipts)] keys=[\(keys)]"
        }())
    }

    private static func fold(_ rows: [JSONValue], _ conversation: String) throws -> [MessageRecord] {
        // The unified read model folds edits into their target; legacy edit rows are still
        // applied so an older store never shows a stale body.
        var overlays: [String: (revision: Int64, text: String)] = [:]
        for row in rows where row["kind"] == .string("edit") {
            guard let edit = row["content"]?["edit"], let raw = edit["target"]?["id"]?.string, let text = edit["replacement"]?["text"]?.string, text.utf8.count <= 65_536 else { continue }
            let target = normalizeIdentifier(raw)
            guard !target.isEmpty else { continue }
            let revision = ProxyGateway.integer(edit["revision"]) ?? ProxyGateway.integer(row["revision"]) ?? 0
            if let current = overlays[target], current.revision > revision { continue }
            overlays[target] = (revision, text)
        }
        var records: [MessageRecord] = []
        var hasPatchedCallOrder = false
        for row in rows {
            guard row["conversation_id"] == .string(conversation) else { throw AppFailure.invalidData }
            guard let id = row["id"]?.string, !id.isEmpty, id.utf8.count <= 256 else { throw AppFailure.invalidData }
            if let record = try record(row, conversation, overlays: overlays) {
                if record.kind == .callHistory, (ProxyGateway.integer(row["hlc_ms"]) ?? 0) <= 0, record.order != nil {
                    hasPatchedCallOrder = true
                }
                records.append(record)
            }
        }
        guard Set(records.map { normalizeIdentifier($0.id) }).count == records.count else { throw AppFailure.invalidData }
        if hasPatchedCallOrder {
            // Shared call summary identities carry `hlc_ms = 0` in the store, so Core lists them after timed
            // messages; re-order by their patched display order (newest first) while preserving relative order
            // for rows without an order.
            records = records.enumerated().sorted { lhs, rhs in
                switch (lhs.element.order, rhs.element.order) {
                case (let a?, let b?): if a != b { return a > b }; return lhs.offset < rhs.offset
                default: return lhs.offset < rhs.offset
                }
            }.map(\.element)
        }
        return resolveReplies(records)
    }

    /// Fills reply previews from rows of the same window. A quoted message outside the window
    /// keeps only its reference.
    static func resolveReplies(_ records: [MessageRecord]) -> [MessageRecord] {
        var previews: [String: String] = [:]
        for record in records { if case .text(let text) = record.kind { previews[normalizeIdentifier(record.id)] = text } }
        return records.map { record in
            guard let reply = record.replyTo else { return record }
            return record.withReplyPreview(previews[reply] ?? record.replyPreview)
        }
    }


    private static func record(_ row: JSONValue, _ conversation: String, overlays: [String: (revision: Int64, text: String)]) throws -> MessageRecord? {
        guard let id = row["id"]?.string else { throw AppFailure.invalidData }
        let kindName = row["kind"]?.string ?? ""
        let state = row["state"]?.string
        if hiddenKinds.contains(kindName) { return nil }
        let own = row["is_own"]?.bool
        let stamp = displayTime(ProxyGateway.integer(row["hlc_ms"]))
        let sender = row["author"]?["device_id"]?.string ?? row["author"]?["account_anchor"]?.string ?? ""
        let anchor = row["author"]?["account_anchor"]?.string
        let deviceSequence = row["device_sequence"]?.string ?? unsigned(row["device_sequence"]).map { String($0) } ?? ""
        let order = ProxyGateway.integer(row["hlc_ms"]).map { MessageOrder(milliseconds: $0, logical: ProxyGateway.integer(row["hlc_logical"]) ?? 0, sequence: deviceSequence) }
        let journal = unsigned(row["journal_sequence"])
        if state == "tombstone" || (row["erasure"] != nil && row["erasure"] != .null) {
            return MessageRecord(id: id, sender: "", kind: .deleted, isOwn: own, timestamp: stamp, authorAnchor: anchor, order: order, journalSequence: journal)
        }
        if kindName == "call" {
            let parsed = parseCallSummary(row)
            let callStamp = stamp ?? parsed.timestamp
            let callOrder: MessageOrder? = {
                if let raw = ProxyGateway.integer(row["hlc_ms"]), raw > 0 { return order }
                if let fallback = callStamp {
                    return MessageOrder(milliseconds: fallback * 1000, logical: ProxyGateway.integer(row["hlc_logical"]) ?? 0, sequence: row["device_sequence"]?.string ?? "")
                }
                return nil
            }()
            return MessageRecord(id: id, sender: "", kind: .callHistory, isOwn: own, timestamp: callStamp, authorAnchor: anchor, order: callOrder, journalSequence: journal, callSummary: parsed.info)
        }
        if state == "unsupported" || kindName == "unsupported" {
            return MessageRecord(id: id, sender: sender, kind: .unsupported(AppDataStrings.text("chat.message.unsupported")), isOwn: own, timestamp: stamp, authorAnchor: anchor, order: order, journalSequence: journal)
        }
        guard kindName == "message" || state == "content" else { return nil }
        let rowRevision = ProxyGateway.integer(row["revision"]) ?? 0
        let message = row["content"]?["message"]
        var text = row["text"]?.string ?? message?["text"]?.string
        var edited = row["edited"] == .bool(true) || rowRevision > 0
        var revision = rowRevision
        if let overlay = overlays[normalizeIdentifier(id)], overlay.revision > rowRevision || text == nil {
            text = overlay.text
            edited = true
            revision = max(revision, overlay.revision)
        }
        let attachments = media(message, messageID: id, conversation: conversation)
        let kind: MessageRecord.Kind
        if let text, text.utf8.count <= 65_536 { kind = .text(text) }
        else { kind = .unsupported(AppDataStrings.text("chat.message.unsupported")) }
        let reply = (message?["replyTo"] ?? message?["reply_to"])?["id"]?.string.map(normalizeIdentifier)
        let receipts = own == true ? receiptRows(row["receipts"]) : []
        return MessageRecord(id: id, sender: sender, kind: kind, isOwn: own, timestamp: stamp, delivery: own == true ? receipts.map(\.state).max() : nil, receipts: receipts,
                             attachments: attachments, edited: edited, replyTo: reply?.isEmpty == false ? reply : nil, reactions: reactions(row["reactions"]),
                             authorAnchor: anchor, order: order, journalSequence: journal, revision: revision)
    }

    /// Parses `content.message.media[]`. Generated content uses protobuf JSON (camelCase); the
    /// snake_case spelling is accepted too. Items that fail validation are skipped, never guessed.
    static func media(_ message: JSONValue?, messageID: String, conversation: String = "") -> [AttachmentRecord] {
        guard case .array(let items)? = message?["media"], items.count <= maxAttachments else { return [] }
        return items.enumerated().compactMap { index, item in
            func field(_ camel: String, _ snake: String) -> JSONValue? { item[camel] ?? item[snake] }
            guard let mime = field("mimeType", "mime_type")?.string, (1...256).contains(mime.utf8.count) else { return nil }
            let rawName = field("fileName", "file_name")?.string ?? ""
            let name = rawName.utf8.count <= 256 ? rawName : ""
            let size = ProxyGateway.integer(field("size", "size")).flatMap { $0 >= 0 ? $0 : nil }
            let manifest = field("largeManifest", "large_manifest")
            let expires = ProxyGateway.integer(manifest?["expiresAt"] ?? manifest?["expires_at"]).flatMap { $0 > 0 ? $0 : nil }
            let length = ProxyGateway.integer(manifest?["plaintextLength"] ?? manifest?["plaintext_length"])
            // ProtoJSON writes `durationMs` (uint64) as a decimal string; numbers are accepted too.
            let duration = ProxyGateway.integer(field("durationMs", "duration_ms"))
            let width = ProxyGateway.integer(field("width", "width")).flatMap { Int(exactly: $0) }, height = ProxyGateway.integer(field("height", "height")).flatMap { Int(exactly: $0) }
            return AttachmentRecord(id: messageID + "#" + String(index), name: name, mime: mime.lowercased(), messageID: messageID, conversationID: conversation, index: index,
                                    size: size ?? length, thumbnail: thumbnail(field("inlineThumbnail", "inline_thumbnail")), availableUntil: expires,
                                    width: width, height: height, durationMs: duration, animated: field("animated", "animated")?.bool)
        }
    }

    private static func thumbnail(_ value: JSONValue?) -> AttachmentThumbnail? {
        guard let value, let mime = (value["mimeType"] ?? value["mime_type"])?.string, mime.hasPrefix("image/"),
              let width = ProxyGateway.integer(value["width"]), let height = ProxyGateway.integer(value["height"]),
              (1...4096).contains(width), (1...4096).contains(height),
              let encoded = (value["encodedImage"] ?? value["encoded_image"])?.string, encoded.utf8.count <= 32_768,
              let data = Data(base64Encoded: encoded), !data.isEmpty else { return nil }
        return AttachmentThumbnail(mime: mime, width: Int(width), height: Int(height), data: data)
    }

    private static func parseCallSummary(_ row: JSONValue) -> (timestamp: Int64?, info: CallSummaryInfo?) {
        let call = row["content"]?["call"]
        let summary = call?["summary"] ?? call
        func intField(_ keys: [String]) -> Int64? {
            for container in [summary, call, row] {
                guard let container else { continue }
                for key in keys {
                    if let value = ProxyGateway.integer(container[key]), value > 0 { return value }
                }
            }
            return nil
        }
        let timestamp = displayTime(intField(["started_at_ms", "startedAtMs", "created_at_ms", "createdAtMs", "createdAt", "created_at", "ended_at_ms", "endedAtMs", "endedAt", "ended_at", "answeredAt", "answered_at"]))
        let outcome = parseCallOutcome(summary?["outcome"] ?? call?["outcome"] ?? row["outcome"])
        let rawDuration = intField(["durationSeconds", "duration_seconds"])
        let isVideo = summary?["video"]?.bool
            ?? summary?["isVideo"]?.bool
            ?? summary?["is_video"]?.bool
            ?? summary?["videoNegotiated"]?.bool
            ?? summary?["video_negotiated"]?.bool
            ?? false
        let info = (outcome != nil || rawDuration != nil || isVideo)
            ? CallSummaryInfo(outcome: outcome, durationSeconds: rawDuration, isVideo: isVideo)
            : nil
        return (timestamp, info)
    }

    private static func parseCallOutcome(_ value: JSONValue?) -> CallSummaryInfo.Outcome? {
        guard let value else { return nil }
        if let raw = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let normalized = raw.lowercased()
                .replacingOccurrences(of: "call_summary_outcome_", with: "")
            switch normalized {
            case "completed": return .completed
            case "missed", "timeout": return .missed
            case "declined", "busy": return .declined
            case "cancelled", "canceled": return .cancelled
            case "answered_elsewhere", "answeredelsewhere": return .answeredElsewhere
            case "failed": return .failed
            default: return nil
            }
        }
        if let code = ProxyGateway.integer(value) {
            switch code {
            case 1: return .completed
            case 2: return .missed
            case 3: return .declined
            case 4: return .cancelled
            case 5: return .answeredElsewhere
            case 6: return .failed
            default: return nil
            }
        }
        return nil
    }

    private static func displayTime(_ raw: Int64?) -> Int64? {
        guard let raw, raw > 0 else { return nil }
        let seconds = raw > 10_000_000_000 ? raw / 1000 : raw
        return (1...253402300799).contains(seconds) ? seconds : nil
    }

    static func unsigned(_ value: JSONValue?) -> UInt64? {
        switch value {
        case .unsigned(let number)?: number
        case .number(let number)?: number >= 0 ? UInt64(exactly: number) : nil
        case .string(let text)?: UInt64(text)
        default: nil
        }
    }

    private static func reactions(_ value: JSONValue?) -> [MessageReaction] {
        guard case .array(let values) = value, values.count <= 64 else { return [] }
        var seen = Set<String>()
        return values.compactMap { entry in
            guard let token = entry["token"]?.string, ReactionToken.valid(token), seen.insert(token).inserted,
                  let count = ProxyGateway.integer(entry["count"]), (1...10_000).contains(count) else { return nil }
            let mine = entry["mine"] == .bool(true)
                || entry["is_me"] == .bool(true)
                || entry["me"] == .bool(true)
                || entry["reacted_by_me"] == .bool(true)
            return MessageReaction(token: token, count: Int(count), mine: mine)
        }
    }

    /// Structured receipts of an own message; the UI folds them into ticks.
    static func receiptRows(_ value: JSONValue?) -> [MessageReceipt] {
        guard case .array(let values) = value, values.count <= 1024 else { return [] }
        return values.compactMap { entry in
            guard let device = entry["device_id"]?.string, !device.isEmpty, device.utf8.count <= 256 else { return nil }
            switch entry["state"]?.string {
            case "sent": return MessageReceipt(device: device, state: .sent)
            case "delivered": return MessageReceipt(device: device, state: .delivered)
            case "read": return MessageReceipt(device: device, state: .read)
            default: return nil
            }
        }
    }
}
