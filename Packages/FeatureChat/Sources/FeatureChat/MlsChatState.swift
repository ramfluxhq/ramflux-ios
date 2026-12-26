// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
import RFLocalization

/// What the shared chat screen shows extra for an MLS group (MLS-GUI M2). Nil for a direct chat, so a direct chat renders
/// exactly as before. The entries come from the account-scoped `MlsGroupSession`; the screen only displays them.
public struct MlsChatState: Equatable, Sendable {
    public var entries: [MlsTimelineEntry] = []
    /// The composer is removed and a banner shows instead (removed, banned or left).
    public var readOnly: MlsReadOnly?
    /// Sending is temporarily paused until this time (unix milliseconds).
    public var composerOffUntil: Int64?
    /// The post waiting for the "Delete for everyone" confirmation.
    public var deleteTarget: String?
    public var mentionCandidates: [MlsMemberRow] = []
    /// The error of the last explicit action (delete), shown once.
    public var actionError: MlsGroupError?
    /// Subtle non-fatal notice when a queued edit or reaction is refused (`mutation_refused`).
    public var mutationNotice: MlsMutationRefusedNotice?
    /// True while the group is still joining or syncing (`readiness?.ready == false`, `rosterReady == false`, or an early readiness refusal).
    public var syncing = false
    /// M3: the catch-up state (running or rejoining with the reason), the banners in order (at most two show, then "+N"),
    /// the privacy-delay ETA, and the state of the skip and void dialogs.
    public var catchUp: MlsCatchUpView?
    public var banners: [MlsBanner] = []
    /// Unix milliseconds a message sent now goes out around.
    public var privacyEta: Int64?
    /// The "Skip" dialog is open. Its confirm is the only path to `skip: true`.
    public var skipDialog = false
    /// The commit the "Undo this change" confirmation is about.
    public var voidTarget: Int64?
    /// A `head_commit_rejected` banner names this commit; its action opens the same confirmation.
    public var rejectedLogSeq: Int64?
    /// Bumped by "Show" on the undecryptable banner: the timeline scrolls to the placeholder.
    public var scrollSerial = 0
    public init() {}
    /// The posted rows as the records the shared bubble draws, newest first: what the action menu, the text selection and
    /// the reply quote look up by id.
    public func messageRecords(locale: Locale = .current) -> [MessageRecord] {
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
        return entries.compactMap { if case .post(let row) = $0 { MlsChatMapping.record(row, locale: locale, previews: previews) } else { nil } }.reversed()
    }
}

/// Localised text of the group chat: send states, typed errors and timeline lines. Names are bidi-isolated.
public enum MlsChatText {
    static func name(_ actor: MlsActorName, locale: Locale) -> String {
        if actor.isMe { return FeatureChatStrings.text("group.members.you", locale: locale) }
        guard let display = actor.display, !display.isEmpty else { return FeatureChatStrings.text("group.member.unnamed", locale: locale) }
        return RFBidi.isolate(display)
    }
    public static func displayName(_ author: MlsAuthor?, locale: Locale) -> String {
        guard let author else { return FeatureChatStrings.text("group.member.unnamed", locale: locale) }
        if author.isMe { return FeatureChatStrings.text("group.members.you", locale: locale) }
        guard let display = author.display, !display.isEmpty else { return FeatureChatStrings.text("group.member.unnamed", locale: locale) }
        return display
    }
    static func time(_ millis: Int64, locale: Locale) -> String {
        Date(timeIntervalSince1970: TimeInterval(millis) / 1000).formatted(.dateTime.hour().minute().locale(locale))
    }
    /// A duration in minutes under one hour, otherwise hours.
    static func duration(_ seconds: Int, locale: Locale) -> String {
        let style = Duration.UnitsFormatStyle(allowedUnits: seconds < 3600 ? [.minutes] : [.hours], width: .wide).locale(locale)
        let value = seconds < 3600 ? max(1, (seconds + 59) / 60) : max(1, (seconds + 3599) / 3600)
        return (seconds < 3600 ? Duration.seconds(value * 60) : Duration.seconds(value * 3600)).formatted(style)
    }

    /// The text of a typed refusal (`group.error.*`).
    public static func error(_ error: MlsGroupError, locale: Locale, now: Date = Date()) -> String {
        switch error {
        case .notMember: FeatureChatStrings.text("group.error.notMember", locale: locale)
        case .notAdmin: FeatureChatStrings.text("group.error.notAdmin", locale: locale)
        case .notOwner, .ownerRequired: FeatureChatStrings.text("group.error.notOwner", locale: locale)
        case .ownerProtected, .ownerMustTransfer: FeatureChatStrings.text("group.error.ownerProtected", locale: locale)
        case .tierUnavailable: FeatureChatStrings.text("group.error.tierUnavailable", locale: locale)
        case .groupFull: FeatureChatStrings.text("group.error.groupFull", locale: locale)
        case .paced(let retryAt): retryAt.map { FeatureChatStrings.format("group.error.paced", time($0, locale: locale), locale: locale) } ?? FeatureChatStrings.text("group.error.rateLimited", locale: locale)
        case .rateLimited: FeatureChatStrings.text("group.error.rateLimited", locale: locale)
        case .rejoinNeeded: FeatureChatStrings.text("group.error.rejoinNeeded", locale: locale)
        case .tooLarge(let bytes), .attachmentTooLarge(let bytes): FeatureChatStrings.format("group.error.tooLarge", (bytes.map { Int64($0) } ?? 0).formatted(.byteCount(style: .file).locale(locale)), locale: locale)
        case .hostUnreachable, .offline, .ownerDeviceUnavailable: FeatureChatStrings.text("group.error.hostUnreachable", locale: locale)
        case .unknownInvite: FeatureChatStrings.text("group.error.unknownInvite", locale: locale)
        case .requestNotFound, .requestDecided: FeatureChatStrings.text("group.error.requestNotFound", locale: locale)
        case .messageNotFound: FeatureChatStrings.text("group.error.messageNotFound", locale: locale)
        case .notAuthor: FeatureChatStrings.text("group.error.notAuthor", locale: locale)
        case .voidNotHead: FeatureChatStrings.text("group.error.voidNotHead", locale: locale)
        case .unavailable: FeatureChatStrings.text("group.error.unavailable", locale: locale)
        case .notReady, .policyNotReady, .catchUpRunning: FeatureChatStrings.text("group.readiness.syncing", locale: locale)
        case .memberNotFound, .memberLeaving, .tooManyDevices, .banCapacity, .groupDissolved, .authorityConflict, .authorityLimit, .operationPending, .operationConflict, .banned, .tooManyAttachments, .avatarTooLarge, .avatarInvalidImage, .settingsConflict, .editConflict, .reactionCapacity, .mutationRefused, .delayedPrivacy, .queued, .groupInviteForbidden, .generic:
            FeatureChatStrings.text("group.error.generic", locale: locale)
        }
    }

    /// Subtle non-fatal notice for a `mutation_refused` event.
    public static func mutationRefused(_ notice: MlsMutationRefusedNotice, locale: Locale) -> String {
        switch notice.reason {
        case "edit_conflict": FeatureChatStrings.text("group.notice.mutationRefused.editConflict", locale: locale)
        case "reaction_capacity": FeatureChatStrings.text("group.notice.mutationRefused.reactionCapacity", locale: locale)
        default: FeatureChatStrings.text("group.notice.mutationRefused", locale: locale)
        }
    }

    /// The status line under an own bubble that is not posted yet.
    public static func status(_ state: MlsPendingPost.State, locale: Locale) -> String {
        switch state {
        case .submitting: FeatureChatStrings.text("group.send.sending", locale: locale)
        case .queued(let reason):
            switch reason {
            case .catchingUp: FeatureChatStrings.text("group.send.queued.catchingUp", locale: locale)
            case .hostUnreachable: FeatureChatStrings.text("group.send.queued.hostUnreachable", locale: locale)
            case .fetchingTokens: FeatureChatStrings.text("group.send.queued.fetchingTokens", locale: locale)
            case .unknown: FeatureChatStrings.text("group.send.queued.generic", locale: locale)
            }
        case .delayed(let after): FeatureChatStrings.format("group.send.delayed", time(after, locale: locale), locale: locale)
        case .notSent: FeatureChatStrings.text("group.send.failed", locale: locale)
        }
    }
    public static func notSentDetail(_ reason: MlsNotSentReason, locale: Locale) -> String {
        switch reason {
        case .error(let error): self.error(error, locale: locale)
        case .rateLimited(let quota):
            if let reset = quota.resetsAt { FeatureChatStrings.format("group.send.rateLimited", time(reset, locale: locale), locale: locale) }
            else { FeatureChatStrings.text("group.send.rateLimited.noReset", locale: locale) }
        case .failed: FeatureChatStrings.text("group.error.generic", locale: locale)
        }
    }

    /// One service line of the group timeline.
    public static func line(_ line: MlsServiceLine, locale: Locale) -> String {
        func n(_ actor: MlsActorName?) -> String { actor.map { name($0, locale: locale) } ?? FeatureChatStrings.text("group.member.unnamed", locale: locale) }
        return switch line.kind {
        case .joined(let names): many(names, one: "group.timeline.joined", other: "group.timeline.joinedMany", locale: locale)
        case .left(let names): many(names, one: "group.timeline.left", other: "group.timeline.leftMany", locale: locale)
        case .removed(let by, let target) where target.isMe && by != nil: FeatureChatStrings.format("group.timeline.removedYou", n(by), locale: locale)
        case .banned(let by, let target) where target.isMe && by != nil: FeatureChatStrings.format("group.timeline.bannedYou", n(by), locale: locale)
        case .roleAdmin(let by, let target) where target.isMe: FeatureChatStrings.format("group.timeline.roleAdminYou", n(by), locale: locale)
        case .roleMember(let by, let target) where target.isMe: FeatureChatStrings.format("group.timeline.roleMemberYou", n(by), locale: locale)
        case .removed(let by, let target): by.map { FeatureChatStrings.format("group.timeline.removed", name($0, locale: locale), name(target, locale: locale), locale: locale) } ?? FeatureChatStrings.format("group.timeline.removedPassive", name(target, locale: locale), locale: locale)
        case .banned(let by, let target): by.map { FeatureChatStrings.format("group.timeline.banned", name($0, locale: locale), name(target, locale: locale), locale: locale) } ?? FeatureChatStrings.format("group.timeline.bannedPassive", name(target, locale: locale), locale: locale)
        case .roleAdmin(let by, let target): FeatureChatStrings.format("group.timeline.roleAdmin", n(by), name(target, locale: locale), locale: locale)
        case .roleMember(let by, let target): FeatureChatStrings.format("group.timeline.roleMember", n(by), name(target, locale: locale), locale: locale)
        case .name(let by, let value): FeatureChatStrings.format("group.timeline.name", n(by), RFBidi.isolate(String(value.text.prefix(64))), locale: locale)
        case .approvalOn(let by): FeatureChatStrings.format("group.timeline.approvalOn", n(by), locale: locale)
        case .approvalOff(let by): FeatureChatStrings.format("group.timeline.approvalOff", n(by), locale: locale)
        case .void(let by): by.map { FeatureChatStrings.format("group.timeline.voidBy", name($0, locale: locale), locale: locale) } ?? FeatureChatStrings.text("group.timeline.void", locale: locale)
        case .undecryptable(let count): FeatureChatStrings.format("group.timeline.undecryptable", count, locale: locale)
        case .updated: FeatureChatStrings.text("group.timeline.updated", locale: locale)
        }
    }
    private static func many(_ names: [MlsActorName], one: String, other: String, locale: Locale) -> String {
        guard let first = names.first else { return FeatureChatStrings.text("group.timeline.updated", locale: locale) }
        if names.count == 1 { return FeatureChatStrings.format(one, name(first, locale: locale), locale: locale) }
        return FeatureChatStrings.format(other, name(first, locale: locale), names.count - 1, locale: locale)
    }
    // MARK: M3 texts (warnings, catch-up, privacy delay, hints). One place, so a banner and its info row say the same.

    /// The banner or info row text of a warning code (common 4.6). `host_ip_visible` is the M2 info row and has no text here.
    public static func warning(_ code: MlsWarningCode, locale: Locale) -> String {
        switch code {
        case .forkAlarm: FeatureChatStrings.text("group.warning.forkAlarm", locale: locale)
        case .rejoinNeeded(let reason): rejoin(reason, locale: locale)
        case .undecryptable(let count, _): FeatureChatStrings.format("group.warning.undecryptable", count, locale: locale)
        case .admissionNeedsOnline: FeatureChatStrings.text("group.warning.admissionNeedsOnline", locale: locale)
        case .hostUnusual: FeatureChatStrings.text("group.warning.hostUnusual", locale: locale)
        case .headCommitRejected: FeatureChatStrings.text("group.warning.headCommitRejected", locale: locale)
        case .membershipUnconfirmed: FeatureChatStrings.text("group.warning.membershipUnconfirmed", locale: locale)
        case .hostIpVisible, .unknown: FeatureChatStrings.text("group.warning.generic", locale: locale)
        }
    }
    /// The rejoin text follows the reason; no reason is the plain "rejoining" line.
    public static func rejoin(_ reason: MlsRejoinReason?, locale: Locale) -> String {
        switch reason {
        case nil: FeatureChatStrings.text("group.catchup.rejoining", locale: locale)
        case .pruned?: FeatureChatStrings.text("group.warning.rejoinNeeded.pruned", locale: locale)
        case .gateRejected?: FeatureChatStrings.text("group.warning.rejoinNeeded.gateRejected", locale: locale)
        case .applyFailed?: FeatureChatStrings.text("group.warning.rejoinNeeded.applyFailed", locale: locale)
        case .welcomeExpired?: FeatureChatStrings.text("group.warning.rejoinNeeded.welcomeExpired", locale: locale)
        case .stateLost?: FeatureChatStrings.text("group.warning.rejoinNeeded.stateLost", locale: locale)
        case .unknown?: FeatureChatStrings.text("group.warning.rejoinNeeded.generic", locale: locale)
        }
    }
    public static func catchUp(_ view: MlsCatchUpView, locale: Locale) -> String {
        switch view {
        case .rejoining(let reason): rejoin(reason, locale: locale)
        case .running(let done, let total, _, _): total > 0 ? FeatureChatStrings.format("group.catchup.running", done, total, locale: locale) : FeatureChatStrings.text("group.catchup.runningIndeterminate", locale: locale)
        }
    }
    public static func hintInvite(locale: Locale) -> String { FeatureChatStrings.text("group.hint.agent.invite", locale: locale) }
    /// Phones get no "Open agents" action: only this text (they do not create agents).
    public static func hintMobile(locale: Locale) -> String { FeatureChatStrings.text("group.hint.agent.mobile", locale: locale) }
    public static func privacyInfo(locale: Locale) -> String { FeatureChatStrings.text("group.privacyDelay.info", locale: locale) }
    /// "Messages you send now go out around <time>": the time of day, in the platform format.
    public static func privacyEta(_ sendAfter: Int64, locale: Locale) -> String {
        FeatureChatStrings.format("group.privacyDelay.eta", time(sendAfter, locale: locale), locale: locale)
    }

    public static func banner(_ reason: MlsReadOnly, locale: Locale) -> String {
        switch reason {
        case .left: FeatureChatStrings.text("group.leave.done", locale: locale)
        case .removed: FeatureChatStrings.text("group.state.removed", locale: locale)
        case .banned: FeatureChatStrings.text("group.state.banned", locale: locale)
        case .dissolved(let by, let closerReason):
            if let by, closerReason != "closer_unverified" {
                FeatureChatStrings.format("group.state.dissolvedBy", name(MlsActorName(display: by.display, isMe: by.isMe, aiFlag: by.aiFlag), locale: locale), locale: locale)
            } else {
                FeatureChatStrings.text("group.state.dissolved", locale: locale)
            }
        }
    }
}

/// How a posted group row becomes the record the shared bubble draws.
enum MlsChatMapping {
    static func record(_ row: MlsPostRow, locale: Locale, previews: [String: String]) -> MessageRecord {
        let post = row.post
        let kind: MessageRecord.Kind
        if row.isDeleted { kind = .deleted }
        else {
            switch post.body {
            case .text(let value): kind = .text(value)
            case .media(let caption):
                if let caption, !caption.isEmpty {
                    kind = .text(caption)
                } else if !post.attachments.isEmpty {
                    kind = .text("")
                } else {
                    kind = .unsupported(FeatureChatStrings.text("group.message.attachment", locale: locale))
                }
            case .card:
                // Valid group cards render via `FeatureCards` (`SurfaceCardView`) when `state.cards[postID]`
                // is attached; unprojected or unavailable cards fail closed to safe unsupported copy and
                // never render `"Attachment"` or raw card JSON.
                kind = .unsupported(AppDataStrings.text("chat.message.unsupported", locale: locale))
            default: kind = .unsupported(FeatureChatStrings.text("group.timeline.updated", locale: locale))
            }
        }
        if row.isDeleted {
            return MessageRecord(id: post.postID, sender: row.isMine ? "" : MlsChatText.displayName(post.author, locale: locale), kind: .deleted, isOwn: row.isMine, timestamp: post.appendedAt.map { $0 / 1000 }, delivery: nil, attachments: [], edited: false, replyTo: nil, replyPreview: nil, reactions: [], authorAnchor: post.author?.anchor, revision: Int64(post.revision))
        }
        let mappedReactions = post.reactions.filter { $0.count > 0 }.map { MessageReaction(token: $0.token, count: $0.count, mine: $0.mine) }
        let mappedAttachments = post.attachments.map { att in
            AttachmentRecord(id: att.attachmentID, name: att.name, mime: att.mime, messageID: post.postID, index: att.index, size: att.size, thumbnail: att.thumbnail, availableUntil: att.expired ? 0 : nil, width: att.width, height: att.height, durationMs: att.durationMs, animated: att.animated)
        }
        return MessageRecord(id: post.postID, sender: row.isMine ? "" : MlsChatText.displayName(post.author, locale: locale), kind: kind, isOwn: row.isMine, timestamp: post.appendedAt.map { $0 / 1000 }, delivery: row.isMine ? .sent : nil, attachments: mappedAttachments, edited: post.editedAt != nil || post.revision > 1, replyTo: post.replyTo, replyPreview: post.replyTo.flatMap { previews[$0] }, reactions: mappedReactions, authorAnchor: post.author?.anchor, revision: Int64(post.revision))
    }
}
