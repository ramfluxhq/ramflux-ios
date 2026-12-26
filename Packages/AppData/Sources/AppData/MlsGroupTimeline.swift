// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

// The timeline of one MLS group (common 3.3): a bounded, deduplicated window of posts keyed by `(group_id, log_seq)`,
// the own posts that are not yet posted, and the projection into rows and service lines. Pure value types: the session
// owns them, the views only read snapshots.

/// A name as a service line shows it: `display`, or "Member" when nil, or "You" for the own account.
public struct MlsActorName: Equatable, Sendable {
    public let display: String?
    public let isMe: Bool
    public let aiFlag: Bool
    public init(display: String?, isMe: Bool, aiFlag: Bool = false) { self.display = display; self.isMe = isMe; self.aiFlag = aiFlag }
}

/// A centred line of the group timeline. `device_added` and `device_removed` never become lines.
public struct MlsServiceLine: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case joined([MlsActorName]), left([MlsActorName])
        case removed(by: MlsActorName?, target: MlsActorName), banned(by: MlsActorName?, target: MlsActorName)
        case roleAdmin(by: MlsActorName?, target: MlsActorName), roleMember(by: MlsActorName?, target: MlsActorName)
        case name(by: MlsActorName?, MlsGroupName), approvalOn(by: MlsActorName?), approvalOff(by: MlsActorName?)
        /// A void row: who undid the change (M3).
        case void(by: MlsActorName?)
        /// `undecryptable{count, from_log_seq}`: one placeholder at `from_log_seq` (common 3.7).
        case undecryptable(count: Int)
        case updated
    }
    public let id: String
    public let kind: Kind
    /// The `log_seq` of the commit row this line belongs to (membership, settings and void rows), nil for the others.
    public let logSeq: Int64?
    /// This is the head commit and the viewer may undo it (common 2.6).
    public let voidable: Bool
    /// A later void row undid this commit: it shows the "Undone" mark.
    public let voided: Bool
    /// The void of this commit is running or waiting for its row.
    public let undoing: Bool
    public init(id: String, kind: Kind, logSeq: Int64? = nil, voidable: Bool = false, voided: Bool = false, undoing: Bool = false) { self.id = id; self.kind = kind; self.logSeq = logSeq; self.voidable = voidable; self.voided = voided; self.undoing = undoing }
}

/// A group name inside a service line (untrusted text).
public struct MlsGroupName: Equatable, Sendable { public let text: String; public init(_ text: String) { self.text = text } }

public enum MlsNotSentReason: Equatable, Sendable {
    case error(MlsGroupError)
    case rateLimited(MlsQuota)
    case failed(String)
}

/// An own post that is not posted yet. `localID` is a client-made UUID; a post found in history (r4 item 8) uses `post:<post_id>`.
public struct MlsPendingPost: Equatable, Sendable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum State: Equatable, Sendable {
        case submitting
        case queued(MlsQueueReason)
        case delayed(sendAfter: Int64)
        case notSent(MlsNotSentReason)
    }
    public var id: String { localID }
    public let localID: String
    public let groupID: String
    public let text: String
    public let replyTo: String?
    public let mentions: [String]
    public var postID: String?
    /// Unix milliseconds when the user sent (or the SDK recorded) this pending post; used to place it chronologically.
    public var createdAt: Int64?
    /// Highest `log_seq` already present in the group timeline when this post was queued locally, used to
    /// suppress duplicate rendering when an own `group.event(.post)` or `group.history` row lands before `group.send` returns.
    public let baselineLastSeq: Int64
    public var state: State
    public init(localID: String, groupID: String, text: String, replyTo: String?, mentions: [String], postID: String? = nil, createdAt: Int64? = nil, baselineLastSeq: Int64 = 0, state: State) { self.localID = localID; self.groupID = groupID; self.text = text; self.replyTo = replyTo; self.mentions = mentions; self.postID = postID; self.createdAt = createdAt; self.baselineLastSeq = baselineLastSeq; self.state = state }
    public var description: String { "MlsPendingPost" }
    public var debugDescription: String { description }
    public var canRetry: Bool { if case .notSent = state { true } else { false } }
}

/// A posted row of the timeline: a text, attachment or card post, or a tombstone.
public struct MlsPostRow: Equatable, Sendable, Identifiable {
    public var id: String { post.postID }
    public let post: MlsPost
    public let isMine: Bool
    public let isDeleted: Bool
    /// Own posted rows only (they have a `log_seq`).
    public let canDelete: Bool
    public let deleting: Bool
    public let authorIsAgent: Bool
    public init(post: MlsPost, isMine: Bool, isDeleted: Bool, canDelete: Bool = true, deleting: Bool = false, authorIsAgent: Bool = false) {
        self.post = post
        self.isMine = isMine
        self.isDeleted = isDeleted
        self.canDelete = canDelete
        self.deleting = deleting
        self.authorIsAgent = authorIsAgent
    }
}

public enum MlsTimelineEntry: Equatable, Sendable, Identifiable {
    case post(MlsPostRow)
    case service(MlsServiceLine)
    case pending(MlsPendingPost)
    /// "Earlier messages are not available on this device".
    case floor
    public var id: String {
        switch self {
        case .post(let row): "post:" + row.id
        case .service(let line): "service:" + line.id
        case .pending(let pending): "pending:" + pending.localID
        case .floor: "floor"
        }
    }
}

public struct MlsTimelineSnapshot: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case loading, ready, failed(MlsGroupError) }
    public var groupID: String
    public var entries: [MlsTimelineEntry] = []
    public var phase: Phase = .loading
    public var olderAvailable = false
    public var loadingOlder = false
    public var detached = false
    public var readOnly: MlsReadOnly?
    /// Unix milliseconds until which the composer is paused after a transient server backoff; nil when it is on.
    public var composerOffUntil: Int64?
    /// The error of the last explicit action on the group (delete), until the view clears it.
    public var actionError: MlsGroupError?
    /// Subtle non-fatal notice when a queued edit or reaction is refused (`mutation_refused`).
    public var mutationNotice: MlsMutationRefusedNotice?
    /// Posts with an edit or reaction currently queued for ordered replay.
    public var pendingMutations: Set<String> = []
    public var newestLogSeq: Int64 = 0
    public init(groupID: String) { self.groupID = groupID }
}

/// The mutable store behind a snapshot.
struct MlsTimelineStore {
    static let window = 600
    var groupID = ""
    var posts: [Int64: MlsPost] = [:]
    var byPostID: [String: Int64] = [:]
    var pending: [MlsPendingPost] = []
    var floor: Int64 = 0
    var last: Int64 = 0
    var olderMore = false
    var loadingOlder = false
    var loaded = false
    var phase: MlsTimelineSnapshot.Phase = .loading
    var detached = false
    var filling = false
    var fillQueued = false
    var deleting: Set<String> = []
    var tombstoned: Set<String> = []
    var readOnly: MlsReadOnly?
    var composerOffUntil: Int64?
    var actionError: MlsGroupError?
    var mutationNotice: MlsMutationRefusedNotice?
    var pendingMutations: Set<String> = []
    var seenSeq: [Int64] = []

    var oldest: Int64? { posts.keys.min() }

    static func shouldReplace(existing: MlsPost, with incoming: MlsPost, authoritativeReactions: Bool = true) -> Bool {
        if existing.state == .deleted { return false }
        if incoming.state == .deleted { return true }
        if case .card(nil, _) = existing.body, case .card(.some, _) = incoming.body { return true }
        if incoming.revision > existing.revision { return true }
        if incoming.revision == existing.revision {
            if existing.editedAt == nil, incoming.editedAt != nil { return true }
            if let oldEdit = existing.editedAt, let newEdit = incoming.editedAt, newEdit > oldEdit { return true }
            if incoming.editedAt == existing.editedAt, incoming.body != existing.body {
                if case .card(.some, _) = existing.body, case .card(nil, _) = incoming.body {
                    // Keep projected card surface ref when an unprojected duplicate arrives.
                } else {
                    return true
                }
            }
        }
        if authoritativeReactions, incoming.revision >= existing.revision, incoming.reactions != existing.reactions { return true }
        if existing.attachments.isEmpty, !incoming.attachments.isEmpty { return true }
        if !incoming.attachments.isEmpty, mergedAttachments(existing: existing.attachments, incoming: incoming.attachments) != existing.attachments { return true }
        return false
    }

    private static func mergedAttachments(existing: [MlsAttachment], incoming: [MlsAttachment]) -> [MlsAttachment] {
        if incoming.isEmpty { return existing }
        guard !existing.isEmpty else { return incoming }
        var byID: [String: MlsAttachment] = [:]
        byID.reserveCapacity(existing.count)
        for item in existing where byID[item.attachmentID] == nil {
            byID[item.attachmentID] = item
        }
        return incoming.map { att in
            guard let prev = byID[att.attachmentID] else { return att }
            return MlsAttachment(
                attachmentID: att.attachmentID,
                index: att.index,
                name: att.name,
                mime: att.mime,
                size: att.size > 0 ? att.size : prev.size,
                expired: att.expired,
                width: att.width ?? prev.width,
                height: att.height ?? prev.height,
                durationMs: att.durationMs ?? prev.durationMs,
                animated: att.animated ?? prev.animated,
                thumbnail: att.thumbnail ?? prev.thumbnail
            )
        }
    }

    static func mergedPost(existing: MlsPost, incoming: MlsPost, authoritativeReactions: Bool = true) -> MlsPost {
        if incoming.state == .deleted {
            return MlsPost(
                logSeq: incoming.logSeq ?? existing.logSeq,
                postID: incoming.postID,
                author: incoming.author ?? existing.author,
                appendedAt: incoming.appendedAt ?? existing.appendedAt,
                kind: incoming.kind,
                body: .none,
                replyTo: nil,
                mentions: [],
                state: .deleted,
                revision: max(existing.revision, incoming.revision),
                editedAt: nil,
                reactions: [],
                attachments: []
            )
        }
        let keepExistingEdit = incoming.revision < existing.revision
            || (incoming.revision == existing.revision && (existing.editedAt ?? 0) > (incoming.editedAt ?? 0))
        let resolvedBody: MlsPostBody
        if keepExistingEdit {
            resolvedBody = existing.body
        } else if case .card(.some, _) = existing.body, case .card(nil, _) = incoming.body {
            resolvedBody = existing.body
        } else {
            resolvedBody = incoming.body
        }
        return MlsPost(
            logSeq: incoming.logSeq ?? existing.logSeq,
            postID: incoming.postID,
            author: incoming.author ?? existing.author,
            appendedAt: incoming.appendedAt ?? existing.appendedAt,
            kind: incoming.kind,
            body: resolvedBody,
            replyTo: keepExistingEdit ? existing.replyTo : incoming.replyTo,
            mentions: keepExistingEdit ? existing.mentions : incoming.mentions,
            state: incoming.state,
            revision: max(existing.revision, incoming.revision),
            editedAt: keepExistingEdit ? existing.editedAt : (incoming.editedAt ?? existing.editedAt),
            reactions: authoritativeReactions ? incoming.reactions : existing.reactions,
            attachments: mergedAttachments(existing: existing.attachments, incoming: incoming.attachments)
        )
    }

    /// Inserts or merges one posted row. Returns true when it is new to the window.
    @discardableResult mutating func insert(_ post: MlsPost, authoritativeReactions: Bool = true) -> Bool {
        if post.state == .deleted {
            tombstoned.insert(post.postID)
            deleting.remove(post.postID)
            pendingMutations.remove(post.postID)
        }
        guard let seq = post.logSeq else {
            // An own unsent content post from history (r4 item 8): keyed by `post_id`.
            // Service events without `log_seq` (such as snapshot-ready `settings`) must never become pending bubbles.
            guard post.kind == .text || post.kind == .attachment || post.kind == .card else { return false }
            if byPostID[post.postID] == nil, !pending.contains(where: { $0.postID == post.postID }) {
                var text = ""
                if case .text(let value) = post.body { text = value }
                else if case .media(let caption?) = post.body { text = caption }
                pending.append(MlsPendingPost(localID: "post:" + post.postID, groupID: groupID, text: text, replyTo: post.replyTo, mentions: post.mentions, postID: post.postID, createdAt: post.appendedAt, state: Self.pendingState(post.state)))
            }
            return false
        }
        pending.removeAll { $0.postID == post.postID }
        if tombstoned.contains(post.postID), post.state != .deleted {
            byPostID[post.postID] = seq
            last = max(last, seq)
            return false
        }
        if let existing = posts[seq] {
            if Self.shouldReplace(existing: existing, with: post, authoritativeReactions: authoritativeReactions) {
                posts[seq] = Self.mergedPost(existing: existing, incoming: post, authoritativeReactions: authoritativeReactions)
            }
            byPostID[post.postID] = seq
            last = max(last, seq)
            return false
        }
        posts[seq] = post.state == .deleted ? Self.mergedPost(existing: post, incoming: post) : post
        byPostID[post.postID] = seq
        last = max(last, seq)
        return true
    }
    static func pendingState(_ state: MlsPostState) -> MlsPendingPost.State {
        switch state {
        case .pending(.some(.queued(let reason))): .queued(reason)
        case .pending(.some(.delayed(let after, _))): .delayed(sendAfter: after)
        case .queued(let reason): .queued(reason)
        case .delayed(let after): .delayed(sendAfter: after)
        case .failed(let reason): .notSent(.failed(reason))
        default: .queued(.unknown(""))
        }
    }
    /// Keeps at most `window` posts by dropping from the far end.
    mutating func trim(dropping end: End) {
        let excess = posts.count - Self.window
        guard excess > 0 else { return }
        let keys = posts.keys.sorted()
        let dropped = end == .oldest ? keys.prefix(excess) : keys.suffix(excess)
        for key in dropped { if let post = posts.removeValue(forKey: key) { byPostID[post.postID] = nil } }
        if end == .oldest { olderMore = true } else { detached = true; last = posts.keys.max() ?? last }
    }
    enum End { case oldest, newest }
    mutating func noteSeq(_ seq: Int64) -> Bool {
        if seenSeq.contains(seq) { return false }
        seenSeq.append(seq); if seenSeq.count > 256 { seenSeq.removeFirst(64) }
        return true
    }
}

enum MlsTimelineProjection {
    static let maxCollapsed = 500

    struct Context {
        let isMe: (MlsAuthor) -> Bool
        let isAI: (MlsAuthor) -> Bool
        /// True when the viewer is an admin or owner (may delete others' posts).
        var isAdmin: Bool
        /// The commit row the viewer may undo (common 2.6), or nil.
        var voidable: Int64?
        /// The commit whose void is running or waiting.
        var undoing: Int64?
        /// The `undecryptable` warning: one placeholder before the first row at or after `from`.
        var undecryptable: (count: Int, from: Int64?)?
        init(isMe: @escaping (MlsAuthor) -> Bool, isAI: @escaping (MlsAuthor) -> Bool, isAdmin: Bool = false, voidable: Int64? = nil, undoing: Int64? = nil, undecryptable: (count: Int, from: Int64?)? = nil) { self.isMe = isMe; self.isAI = isAI; self.isAdmin = isAdmin; self.voidable = voidable; self.undoing = undoing; self.undecryptable = undecryptable }
    }

    static func name(_ author: MlsAuthor, _ context: Context) -> MlsActorName {
        MlsActorName(display: author.display, isMe: context.isMe(author), aiFlag: context.isAI(author))
    }

    /// The posted rows in `log_seq` order, with the membership lines collapsed (common 3.3 rule 6).
    static func entries(_ store: MlsTimelineStore, mine: (MlsPost) -> Bool, context: Context) -> [MlsTimelineEntry] {
        var out: [MlsTimelineEntry] = []
        if store.loaded, !store.olderMore, !store.posts.isEmpty { out.append(.floor) }
        var voided: Set<Int64> = []
        for case let post in store.posts.values { if case .void(let target?, _) = post.body { voided.insert(target) } }
        var placeholder = context.undecryptable
        func mark(_ line: MlsServiceLine, _ seq: Int64) -> MlsServiceLine {
            MlsServiceLine(id: line.id, kind: line.kind, logSeq: seq, voidable: seq == context.voidable, voided: voided.contains(seq), undoing: seq == context.undoing)
        }
        let sortedSeqs = store.posts.keys.sorted()
        let boundPostIDs = Set(store.pending.compactMap(\.postID))
        var claimedPostSeqs: Set<Int64> = []
        let orderedPending = store.pending.enumerated().sorted { lhs, rhs in
            let left = lhs.element.createdAt.flatMap { $0 > 0 ? $0 : nil }
            let right = rhs.element.createdAt.flatMap { $0 > 0 ? $0 : nil }
            switch (left, right) {
            case (let a?, let b?): return a != b ? a < b : lhs.offset < rhs.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element).filter { pending in
            // If `group.event(.post)` or `group.history` delivered our own text post while `group.send`
            // is still awaiting its receipt (`postID == nil, state == .submitting`), suppress at most one
            // unbound submitting bubble per newly arrived own non-deleted post so two bubbles never flash.
            guard pending.postID == nil, pending.state == .submitting else { return true }
            for seq in sortedSeqs where seq > pending.baselineLastSeq && !claimedPostSeqs.contains(seq) {
                guard let candidate = store.posts[seq],
                      candidate.kind == .text,
                      candidate.state != .deleted,
                      !store.tombstoned.contains(candidate.postID),
                      !boundPostIDs.contains(candidate.postID),
                      mine(candidate),
                      candidate.replyTo == pending.replyTo,
                      case .text(let body) = candidate.body,
                      body == pending.text else { continue }
                claimedPostSeqs.insert(seq)
                return false
            }
            return true
        }
        // Preserve FIFO visual order during rapid multi-post bursts: when an earlier post commits with a server
        // `appendedAt` a few milliseconds ahead of later `.submitting` posts still queued behind it, advance those
        // later `.submitting` timestamps monotonically past the committed row so unsent tail bubbles never jump above it.
        var adjustedPending = orderedPending
        for seq in sortedSeqs {
            guard let post = store.posts[seq], let postTime = post.appendedAt, postTime > 0, mine(post) else { continue }
            var floor = postTime
            for idx in adjustedPending.indices where adjustedPending[idx].state == .submitting && seq > adjustedPending[idx].baselineLastSeq {
                if let current = adjustedPending[idx].createdAt, current > floor {
                    floor = current
                } else {
                    floor += 1
                    adjustedPending[idx].createdAt = floor
                }
            }
        }
        var pendingIndex = 0
        for seq in sortedSeqs {
            guard let post = store.posts[seq] else { continue }
            if let postTime = post.appendedAt, postTime > 0 {
                while pendingIndex < adjustedPending.count,
                      let pendingTime = adjustedPending[pendingIndex].createdAt,
                      pendingTime > 0,
                      pendingTime < postTime {
                    out.append(.pending(adjustedPending[pendingIndex]))
                    pendingIndex += 1
                }
            }
            if let pending = placeholder, pending.from.map({ seq >= $0 }) ?? false {
                out.append(.service(MlsServiceLine(id: "undecryptable", kind: .undecryptable(count: pending.count)))); placeholder = nil
            }
            switch post.kind {
            case .text, .attachment, .card:
                let deleted = post.state == .deleted || store.tombstoned.contains(post.postID)
                let own = mine(post)
                out.append(.post(MlsPostRow(post: post, isMine: own, isDeleted: deleted, canDelete: (own || context.isAdmin) && !deleted && post.logSeq != nil, deleting: store.deleting.contains(post.postID) && !deleted, authorIsAgent: post.author.map(context.isAI) ?? false)))
            case .membership:
                guard case .membership(let changes, let by) = post.body else { continue }
                for line in membershipLines(changes, by: by, id: seq, context: context) { append(mark(line, seq), to: &out, keepApart: seq == context.voidable || voided.contains(seq)) }
            case .settings:
                guard case .settings(let name, let approval, let by) = post.body else { out.append(.service(mark(MlsServiceLine(id: String(seq), kind: .updated), seq))); continue }
                let actor = by.map { self.name($0, context) }
                var lines: [MlsServiceLine.Kind] = []
                if let name { lines.append(.name(by: actor, MlsGroupName(name))) }
                if let approval { lines.append(approval ? .approvalOn(by: actor) : .approvalOff(by: actor)) }
                if lines.isEmpty { lines = [.updated] }
                for (index, kind) in lines.enumerated() { out.append(.service(mark(MlsServiceLine(id: "\(seq).\(index)", kind: kind), seq))) }
            case .void:
                var by: MlsActorName?
                if case .void(_, let author) = post.body { by = author.map { self.name($0, context) } }
                out.append(.service(MlsServiceLine(id: String(seq), kind: .void(by: by), logSeq: seq)))
            case .dissolved:
                out.append(.service(MlsServiceLine(id: String(seq), kind: .updated, logSeq: seq)))
            case .unknown: out.append(.service(MlsServiceLine(id: String(seq), kind: .updated)))
            }
        }
        if let pending = placeholder { out.append(.service(MlsServiceLine(id: "undecryptable", kind: .undecryptable(count: pending.count)))) }
        while pendingIndex < adjustedPending.count {
            out.append(.pending(adjustedPending[pendingIndex]))
            pendingIndex += 1
        }
        return out
    }

    private static func membershipLines(_ changes: [MlsMembershipChange], by: MlsAuthor?, id: Int64, context: Context) -> [MlsServiceLine] {
        var joined: [MlsActorName] = [], left: [MlsActorName] = []
        var lines: [MlsServiceLine] = []
        for (index, change) in changes.enumerated() {
            let target = name(change.actor, context)
            let actor = by.map { name($0, context) }
            switch change.change {
            case .joined: if joined.count < maxCollapsed { joined.append(target) }
            case .left: if left.count < maxCollapsed { left.append(target) }
            case .removed: lines.append(MlsServiceLine(id: "\(id).r\(index)", kind: .removed(by: actor, target: target)))
            case .banned: lines.append(MlsServiceLine(id: "\(id).b\(index)", kind: .banned(by: actor, target: target)))
            case .unbanned: lines.append(MlsServiceLine(id: "\(id).ub\(index)", kind: .updated))
            case .roleChanged:
                switch change.role {
                case .some(.admin): lines.append(MlsServiceLine(id: "\(id).a\(index)", kind: .roleAdmin(by: actor, target: target)))
                case .some(.member): lines.append(MlsServiceLine(id: "\(id).m\(index)", kind: .roleMember(by: actor, target: target)))
                default: lines.append(MlsServiceLine(id: "\(id).u\(index)", kind: .updated))
                }
            case .deviceAdded, .deviceRemoved: break
            case .unknown: lines.append(MlsServiceLine(id: "\(id).x\(index)", kind: .updated))
            }
        }
        var result: [MlsServiceLine] = []
        if !joined.isEmpty { result.append(MlsServiceLine(id: "\(id).j", kind: .joined(joined))) }
        if !left.isEmpty { result.append(MlsServiceLine(id: "\(id).l", kind: .left(left))) }
        return result + lines
    }

    /// Appends a service line; a joined (or left) line directly after another one of the same kind merges into it.
    /// `keepApart`: the row is the head commit or an undone one, so its line keeps its own undo entry or mark.
    private static func append(_ line: MlsServiceLine, to out: inout [MlsTimelineEntry], keepApart: Bool = false) {
        if !keepApart, case .service(let previous)? = out.last, previous.voidable == false, previous.voided == false {
            switch (previous.kind, line.kind) {
            case (.joined(let a), .joined(let b)): out[out.count - 1] = .service(MlsServiceLine(id: previous.id, kind: .joined(Array((a + b).prefix(maxCollapsed))), logSeq: line.logSeq)); return
            case (.left(let a), .left(let b)): out[out.count - 1] = .service(MlsServiceLine(id: previous.id, kind: .left(Array((a + b).prefix(maxCollapsed))), logSeq: line.logSeq)); return
            default: break
            }
        }
        out.append(.service(line))
    }
}
