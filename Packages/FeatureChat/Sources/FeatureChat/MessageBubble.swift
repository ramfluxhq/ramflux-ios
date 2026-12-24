// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureCards
import RFDesign
import RFLocalization

/// Where a message bubble sits and how its text runs. The side follows own versus incoming in
/// the UI's direction (own messages on the trailing side); the text direction inside follows the
/// message content, not the UI language.
struct BubblePlacement: Equatable, Sendable {
    enum Side: Equatable, Sendable { case leading, trailing }
    let side: Side
    let textDirection: LayoutDirection

    init(isOwn: Bool, text: String, uiDirection: LayoutDirection) {
        side = isOwn ? .trailing : .leading
        textDirection = KitMessageText.direction(of: text, surrounding: uiDirection)
    }

    var alignment: HorizontalAlignment { side == .trailing ? .trailing : .leading }
    var frameAlignment: Alignment { side == .trailing ? .trailing : .leading }
}

public struct MessageBubble: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.layoutDirection) private var layoutDirection
    public let isGroup: Bool
    public let message: MessageRecord
    let media: MessageMedia
    public let onAction: (ChatAction) -> Void
    public init(message: MessageRecord, isGroup: Bool = false, onAction: @escaping (ChatAction) -> Void = { _ in }) { self.init(message: message, isGroup: isGroup, media: .none, onAction: onAction) }
    init(message: MessageRecord, isGroup: Bool, media: MessageMedia, onAction: @escaping (ChatAction) -> Void) { self.isGroup = isGroup; self.message = message; self.media = media; self.onAction = onAction }
    /// Where the verified `[AI]` marker sits for a message bubble so it always appears inline beside
    /// the author header below any reply quote bar and never floats as an orphan pill above a quote.
    enum AgentBadgePlacement: Equatable, Sendable {
        case none
        case inlineInTextBubble
        case inlineInCard
        case inlineInJoinCard
        case aboveMedia
    }

    static func agentBadgePlacement(message: MessageRecord, isGroup: Bool, media: MessageMedia) -> AgentBadgePlacement {
        guard media.authorIsAgent, message.isOwn != true, message.kind != .callHistory else { return .none }
        if media.card != nil && message.kind != .deleted {
            return .inlineInCard
        }
        let sticker = isStickerMessage(message, media: media)
        let showsBubble = showsTextBubble(message, isSticker: sticker)
        if showsBubble {
            if groupJoinLink(for: message, isGroup: isGroup) != nil {
                return .inlineInJoinCard
            }
            return .inlineInTextBubble
        }
        return .aboveMedia
    }

    public var body: some View {
        if message.kind == .callHistory {
            HStack(spacing: theme.gap / 2) {
                KitIcon(name: callHistoryIcon, size: KitMetrics.iconInfo, tint: theme.secondary).accessibilityHidden(true)
                Text(callHistoryLabel).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(theme.gap)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("message-call-history")
        } else {
            let placement = BubblePlacement(isOwn: own, text: text, uiDirection: layoutDirection)
            let badgePlacement = Self.agentBadgePlacement(message: message, isGroup: isGroup, media: media)
            let showsExternalSender = isGroup && !own && !message.sender.isEmpty && (isSticker || badgePlacement == .aboveMedia)
            VStack(alignment: placement.alignment, spacing: theme.gap / 2) {
                quote
                if showsExternalSender || badgePlacement == .aboveMedia {
                    HStack(alignment: .center, spacing: KitMetrics.bubbleGap) {
                        if showsExternalSender {
                            Text(RFUntrustedText(message.sender, kind: .identity).text)
                                .rfFont(.caption, weight: .semibold)
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                        }
                        if badgePlacement == .aboveMedia {
                            KitAIMarker(tag: message.id + "-ai")
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, theme.gap / 2)
                }
                if message.kind != .deleted, !message.attachments.isEmpty {
                    // Photos and videos first with the caption below (media design 4.1); file cards
                    // follow the text, as on MOB-B02. Stickers render chromeless and transparent.
                    if isSticker {
                        StickerAttachmentView(
                            attachment: message.attachments[0],
                            state: media.states[message.attachments[0].id] ?? .idle,
                            revealed: media.revealed.contains(message.attachments[0].id),
                            onAction: onAction
                        )
                    } else {
                        let visual = message.attachments.filter { $0.kind != .file }
                        if visual.count == 1 {
                            MediaAttachmentView(attachment: visual[0], state: media.states[visual[0].id] ?? .idle, revealed: media.revealed.contains(visual[0].id), isOwn: own, time: clock, onAction: onAction)
                        } else if visual.count > 1 {
                            MediaAlbumGrid(messageID: message.id, items: visual, states: media.states, revealed: media.revealed, onAction: onAction)
                        }
                    }
                }
                if !showsTextBubble, media.card == nil, message.kind != .deleted, message.attachments.contains(where: { $0.kind != .file }) {
                    // Photos, videos and albums carry the time and the delivery ticks of a text bubble on a line
                    // under the tile, where the unadmitted sending states sit.
                    KitReceiptMeta(time: clock, own: own, read: message.delivery == .read, sentOnly: own && (message.delivery ?? .sent) == .sent,
                                   ink: theme.text, meta: theme.secondary)
                        .padding(.horizontal, theme.gap / 2)
                }
                if let card = media.card, message.kind != .deleted {
                    SurfaceCardView(card: card, author: message.sender, isAgent: media.authorIsAgent,
                                    onEvent: { key, event in onAction(.cardEvent(surfaceRef: card.surface.surfaceRef, key: key, event: event)) },
                                    onAnswer: { answer in onAction(.cardAnswer(surfaceRef: card.surface.surfaceRef, answer: answer)) },
                                    onResync: { onAction(.cardResync(surfaceRef: card.surface.surfaceRef)) })
                    if (clock?.isEmpty == false) || (own && message.delivery == .read) {
                        KitReceiptMeta(time: clock, own: own, read: message.delivery == .read, sentOnly: own && (message.delivery ?? .sent) == .sent,
                                       ink: theme.text, meta: theme.secondary)
                            .padding(.horizontal, theme.gap / 2)
                    }
                }
                if showsTextBubble && (media.card == nil || message.kind == .deleted) {
                    if let joinLink = groupJoinLink {
                        VStack(alignment: .leading, spacing: theme.gap / 2) {
                            HStack(alignment: .center, spacing: KitMetrics.headerGap) {
                                Text(FeatureChatStrings.text("chat.groupInvite.title", locale: locale)).rfFont(.body, weight: .semibold)
                                if badgePlacement == .inlineInJoinCard {
                                    KitAIMarker(tag: message.id + "-ai")
                                        .fixedSize()
                                }
                            }
                            Text(FeatureChatStrings.text("chat.groupInvite.body", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                            KitButton(FeatureChatStrings.text("chat.groupInvite.join", locale: locale), action: { onAction(.openGroupJoinLink(joinLink)) }, kind: .secondary, size: .compact, tag: "dm-group-join-" + message.id)
                        }
                        .padding(theme.gap)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_md))
                        .privacySensitive()
                        .accessibilityIdentifier("dm-group-join-card")
                    } else {
                        KitBubble(text, kind: own ? .own : .incoming, time: clock, edited: message.edited ? FeatureChatStrings.text("chat.edited", locale: locale) : nil, sender: isGroup && !own ? message.sender : nil,
                                  aiMarker: badgePlacement == .inlineInTextBubble, aiMarkerTag: badgePlacement == .inlineInTextBubble ? message.id + "-ai" : nil,
                                  read: message.delivery == .read, sentOnly: own && (message.delivery ?? .sent) == .sent && message.kind != .deleted, deleted: message.kind == .deleted, tag: message.id)
                    }
                }
                if message.kind != .deleted {
                    ForEach(message.attachments.filter { $0.kind == .file }) { attachment in
                        MediaAttachmentView(attachment: attachment, state: media.states[attachment.id] ?? .idle, revealed: media.revealed.contains(attachment.id), isOwn: own, time: clock, onAction: onAction)
                    }
                }
                if media.deleting {
                    Text(FeatureChatStrings.text("group.delete.deleting", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-deleting")
                }
                if message.kind != .deleted && !message.reactions.isEmpty {
                    HStack(spacing: theme.gap / 2) {
                        ForEach(message.reactions) { reaction in
                            HStack(spacing: 2) {
                                Text(verbatim: reaction.token)
                                Text(reaction.count, format: .number.locale(locale))
                            }
                            .padding(.horizontal, theme.gap / 2)
                            .background(reaction.mine ? theme.accent.opacity(0.16) : theme.surface, in: Capsule())
                            .overlay {
                                if reaction.mine {
                                    Capsule().strokeBorder(theme.accent.opacity(0.45), lineWidth: 1)
                                }
                            }
                        }
                    }
                    .rfFont(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: placement.frameAlignment)
            .padding(.horizontal, theme.gap)
            // The same breathing room above and below every message kind (text, photo, album, file), so
            // consecutive bubbles never touch.
            .padding(.vertical, KitMetrics.bubbleGap)
            .contentShape(Rectangle())
            // Bubble text is not selectable here: a long press always opens the message actions,
            // whose "Select text" shows the text with system selection.
            .environment(\.kitMessageTextSelectable, false)
            .onLongPressGesture { if actionable { onAction(.openActions(message.id)) } }
            .accessibilityElement(children: .combine)
            // The side as a stable identifier, for UI tests that check own versus incoming placement.
            .accessibilityIdentifier(placement.side == .trailing ? "message-own" : "message-incoming")
            .accessibilityAction(named: Text(FeatureChatStrings.text("chat.message.actions", locale: locale))) { if actionable { onAction(.openActions(message.id)) } }
        }
    }
    private var actionable: Bool { message.kind != .deleted && message.kind != .callHistory }
    /// A DM text message carrying a `ramflux://group/join?l=...` link renders as a Join card without exposing the raw link.
    private static func groupJoinLink(for message: MessageRecord, isGroup: Bool) -> String? {
        guard !isGroup, message.kind != .deleted, case .text(let raw) = message.kind else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("ramflux://group/join?l="), let url = URL(string: trimmed), case .groupJoin(let link)? = AppRoute.parse(url) else { return nil }
        return link
    }
    private var groupJoinLink: String? { Self.groupJoinLink(for: message, isGroup: isGroup) }
    private static func isStickerMessage(_ message: MessageRecord, media: MessageMedia) -> Bool {
        guard message.attachments.count == 1 else { return false }
        let transferState = media.states[message.attachments[0].id] ?? .idle
        return StickerMessageGuard.rendersAsSticker(message, transferState: transferState)
    }
    private var isSticker: Bool { Self.isStickerMessage(message, media: media) }
    /// A message whose only content is attachments shows no empty text bubble.
    private static func showsTextBubble(_ message: MessageRecord, isSticker: Bool) -> Bool {
        if isSticker { return false }
        if case .text(let body) = message.kind, body.isEmpty, !message.attachments.isEmpty { return false }
        return true
    }
    private var showsTextBubble: Bool { Self.showsTextBubble(message, isSticker: isSticker) }
    @ViewBuilder private var quote: some View {
        if let preview = message.replyPreview {
            HStack(spacing: theme.gap / 2) {
                Capsule()
                    .fill(own ? theme.on_primary : theme.accent)
                    .frame(width: KitMetrics.replyAccentWidth)
                KitMessageText(preview, size: theme.size_secondary, color: theme.secondary, lines: 2, fillsWidth: false)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, theme.gap)
            .padding(.vertical, theme.gap / 2)
            .background(own ? theme.outgoing_quote : theme.incoming_quote, in: RoundedRectangle(cornerRadius: theme.radius_sm))
        } else if message.replyTo != nil {
            HStack(spacing: theme.gap / 2) {
                Capsule()
                    .fill(own ? theme.on_primary : theme.accent)
                    .frame(width: KitMetrics.replyAccentWidth)
                Text(FeatureChatStrings.text("chat.reply.quote", locale: locale))
                    .rfFont(.caption)
                    .foregroundStyle(theme.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, theme.gap)
            .padding(.vertical, theme.gap / 2)
            .background(own ? theme.outgoing_quote : theme.incoming_quote, in: RoundedRectangle(cornerRadius: theme.radius_sm))
        }
    }
    /// Own messages sit on the trailing side in direct and group conversations alike.
    private var own: Bool { message.isOwn == true }
    private var clock: String? {
        TimelineProjection.date(of: message).map { $0.formatted(.dateTime.hour().minute().locale(locale)) }
    }
    private var text: String {
        switch message.kind {
        case .text(let text): text
        case .deleted: FeatureChatStrings.text(own ? "chat.message.deletedOwn" : "chat.message.deleted", locale: locale)
        case .callHistory: callHistoryLabel
        case .unsupported(let reason): reason
        }
    }
    private var callHistoryIcon: String {
        if let outcome = message.callSummary?.outcome, [.missed, .declined, .failed].contains(outcome) { return "phone-off" }
        if message.callSummary?.isVideo == true { return "video" }
        return message.isOwn == false ? "phone-incoming" : "phone"
    }
    private var callHistoryLabel: String {
        Self.callSummaryText(message: message, clock: clock, locale: locale)
    }
    static func callSummaryText(message: MessageRecord, clock: String?, locale: Locale) -> String {
        var parts: [String] = []
        if let isOwn = message.isOwn {
            parts.append(FeatureChatStrings.text(isOwn ? "chat.call.outgoing" : "chat.call.incoming", locale: locale))
        }
        if let outcome = message.callSummary?.outcome {
            let key: String = switch outcome {
            case .completed: "chat.call.completed"
            case .missed: "chat.call.missed"
            case .declined: "chat.call.declined"
            case .cancelled: "chat.call.cancelled"
            case .answeredElsewhere: "chat.call.answeredElsewhere"
            case .failed: "chat.call.failed"
            }
            parts.append(FeatureChatStrings.text(key, locale: locale))
        }
        if let duration = message.callSummary?.durationSeconds, duration > 0 {
            parts.append(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond).locale(locale)))
        } else if let clock {
            parts.append(clock)
        }
        guard !parts.isEmpty else { return FeatureChatStrings.text("chat.message.callHistory", locale: locale) }
        let separator = FeatureChatStrings.text("chat.call.separator", locale: locale)
        return parts.joined(separator: separator)
    }
}

/// A send the SDK has not admitted: pending with a clock (MOB-B08), or failed with a tappable
/// red alert mark beside a clean outgoing bubble and a subtle tap-to-retry hint.
struct OutboxBubble: View {
    let entry: OutboxEntry
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.chatPeerName) private var peerName
    var body: some View {
        VStack(alignment: .trailing, spacing: theme.gap / 2) {
            if !entry.media.isEmpty {
                if entry.text.isEmpty && failed {
                    HStack(alignment: .center, spacing: theme.gap / 2) {
                        failedMark
                        OutboxMediaTiles(entry: entry)
                    }
                } else {
                    OutboxMediaTiles(entry: entry)
                }
            }
            if !entry.text.isEmpty || entry.media.isEmpty {
                HStack(alignment: .center, spacing: theme.gap / 2) {
                    if failed { failedMark }
                    KitBubble(entry.text, kind: .own, time: failed || !entry.media.isEmpty ? nil : FeatureChatStrings.text(entry.state == .sending ? "chat.outbox.sending" : "chat.outbox.pending", locale: locale), pending: !failed && entry.state != .cancelled, tag: "outbox-" + entry.operationID)
                }
            }
            if !entry.media.isEmpty, let status = mediaStatus {
                // One line when it fits; long translations stack the actions under the status.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: theme.gap) { mediaStatusLine(status) }
                    VStack(alignment: .trailing, spacing: theme.gap / 2) { mediaStatusLine(status) }
                }
            }
            if entry.deleteNotDone {
                deleteNotDoneLine
            } else if entry.stopped {
                stoppedLine
            } else if case .failed(let failure) = entry.state {
                notSentLine(failure)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, theme.gap)
        .padding(.vertical, KitMetrics.bubbleGap)
        .accessibilityElement(children: .contain)
    }
    private var retryableFailure: Bool {
        if entry.deleteNotDone { return true }
        if entry.stopped { return false }
        if case .failed(let failure) = entry.state { return failure != .localStorage }
        return false
    }
    @ViewBuilder private var failedMark: some View {
        if retryableFailure {
            Button { onAction(.retryOutbox(entry.operationID)) } label: {
                KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: theme.danger)
                    .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(FeatureChatStrings.text("chat.outbox.tapToRetry", locale: locale)))
            .accessibilityIdentifier("outbox-retry-icon-" + entry.operationID)
        } else {
            KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: theme.danger)
                .accessibilityHidden(true)
        }
    }
    /// Subtle tap-to-retry hint with an info menu for details and discard/delete. A media send that
    /// may have reached some devices is removed only by deleting it for everyone.
    @ViewBuilder private func notSentLine(_ failure: AppFailure) -> some View {
        VStack(alignment: .trailing, spacing: theme.gap / 2) {
            HStack(spacing: theme.gap / 2) {
                if failure != .localStorage {
                    Button { onAction(.retryOutbox(entry.operationID)) } label: {
                        Text(FeatureChatStrings.text("chat.outbox.tapToRetry", locale: locale))
                            .rfFont(.caption)
                            .foregroundStyle(theme.danger)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-retry-" + entry.operationID)
                } else {
                    Text(FeatureChatStrings.text("chat.outbox.failed", locale: locale))
                        .rfFont(.caption)
                        .foregroundStyle(theme.danger)
                        .accessibilityIdentifier("outbox-not-sent-" + entry.operationID)
                }
                notSentDetailsMenu(failure)
            }
            if !entry.media.isEmpty {
                Text(ChatMediaText.sendFailure(failure, peer: peerName, locale: locale))
                    .rfFont(.caption)
                    .foregroundStyle(theme.secondary)
            }
        }
    }
    @ViewBuilder private func notSentDetailsMenu(_ failure: AppFailure) -> some View {
        Menu {
            Text(failure.message(locale: locale))
            if entry.notSentAfterIssue {
                Button(FeatureChatStrings.text("chat.delete.everyone", locale: locale), role: .destructive) { onAction(.requestOutboxDelete(entry.operationID)) }
            } else {
                Button(FeatureChatStrings.text("chat.outbox.discard", locale: locale), role: .destructive) { onAction(.discardOutbox(entry.operationID)) }
            }
        } label: {
            KitIcon(name: "info", size: KitMetrics.metaIcon, tint: theme.secondary)
                .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(FeatureChatStrings.text("chat.outbox.details", locale: locale)))
    }
    private var failed: Bool { if case .failed = entry.state { true } else { false } }
    /// A delete for everyone that stopped: "Not deleted for everyone." (and, when core could not say
    /// whether the message went out, "It may have reached the chat.") read as one element, then Retry
    /// and "Remove from this phone" in visual order.
    @ViewBuilder private var deleteNotDoneLine: some View {
        let first = FeatureChatStrings.text("chat.media.deleteNotDone", locale: locale)
        let second = entry.deleteMayHaveReached ? FeatureChatStrings.text("chat.media.deleteMayHaveReached", locale: locale) : nil
        VStack(alignment: .trailing, spacing: theme.gap / 2) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(first).rfFont(.caption).foregroundStyle(theme.danger)
                if let second { Text(second).rfFont(.caption).foregroundStyle(theme.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("outbox-delete-not-done-" + entry.operationID)
            HStack(spacing: theme.gap) {
                Button(FeatureChatStrings.text("chat.outbox.retry", locale: locale)) { onAction(.retryOutbox(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-retry-" + entry.operationID)
                Button(FeatureChatStrings.text("chat.outbox.removeLocal", locale: locale), role: .destructive) { onAction(.requestOutboxRemove(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-remove-" + entry.operationID)
            }
        }
    }
    /// A send the phone stopped after its request may have been sent: "Sending stopped." and "It may
    /// have reached the chat." read as one element, then "Delete for everyone" and "Remove from this
    /// phone" in visual order. There is no Retry.
    @ViewBuilder private var stoppedLine: some View {
        VStack(alignment: .trailing, spacing: theme.gap / 2) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(FeatureChatStrings.text("chat.media.sendStopped", locale: locale)).rfFont(.caption).foregroundStyle(theme.danger)
                Text(FeatureChatStrings.text("chat.media.deleteMayHaveReached", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("outbox-send-stopped-" + entry.operationID)
            HStack(spacing: theme.gap) {
                Button(FeatureChatStrings.text("chat.delete.everyone", locale: locale), role: .destructive) { onAction(.requestOutboxDelete(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-delete-" + entry.operationID)
                Button(FeatureChatStrings.text("chat.outbox.removeLocal", locale: locale), role: .destructive) { onAction(.requestOutboxRemove(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-remove-" + entry.operationID)
            }
        }
    }
    @ViewBuilder private func mediaStatusLine(_ status: String) -> some View {
        if entry.state == .cancelled && entry.notSentAfterIssue {
            // An issued send never reads "Cancelled": its request may have been sent, so the row says
            // what the phone knows ("Sending stopped.", "It may have reached the chat.").
            VStack(alignment: .trailing, spacing: 0) {
                Text(status).rfFont(.caption).foregroundStyle(theme.danger)
                Text(FeatureChatStrings.text("chat.media.deleteMayHaveReached", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("outbox-status-" + entry.operationID)
        } else {
            Text(status).rfFont(.caption).foregroundStyle(theme.secondary)
                .accessibilityIdentifier("outbox-status-" + entry.operationID)
        }
        // A plain Cancel only until the request may have been sent; after that Cancel asks
        // "Delete for everyone?" (below).
        if entry.cancellable {
            Button(FeatureChatStrings.text("chat.outbox.cancel", locale: locale)) { onAction(.cancelOutbox(entry.operationID)) }
                .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                .accessibilityIdentifier("outbox-cancel-" + entry.operationID)
        }
        if entry.pausable {
            Button(FeatureChatStrings.text("chat.outbox.pause", locale: locale)) { onAction(.pauseOutbox(entry.operationID)) }
                .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                .accessibilityIdentifier("outbox-pause-" + entry.operationID)
        }
        if entry.resumable {
            Button(FeatureChatStrings.text("chat.outbox.resume", locale: locale)) { onAction(.resumeOutbox(entry.operationID)) }
                .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                .accessibilityIdentifier("outbox-resume-" + entry.operationID)
        }
        if entry.cancelDeletesForEveryone {
            Button(FeatureChatStrings.text("chat.outbox.cancel", locale: locale)) { onAction(.requestOutboxDelete(entry.operationID)) }
                .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                .accessibilityIdentifier("outbox-delete-" + entry.operationID)
        }
        if entry.state == .cancelled {
            // For a send whose request may have been sent, "Send again" first proves that the message
            // never went out (or the row becomes "Sending stopped."). A cancel whose mark could not be
            // stored erased the staged files, so there is nothing to send again.
            if entry.sendAgainOffered {
                Button(FeatureChatStrings.text("chat.outbox.sendAgain", locale: locale)) { onAction(.retryOutbox(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-send-again-" + entry.operationID)
            }
            if entry.notSentAfterIssue {
                Button(FeatureChatStrings.text("chat.delete.everyone", locale: locale), role: .destructive) { onAction(.requestOutboxDelete(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-delete-" + entry.operationID)
            } else {
                Button(FeatureChatStrings.text("chat.outbox.discard", locale: locale), role: .destructive) { onAction(.discardOutbox(entry.operationID)) }
                    .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain)
                    .accessibilityIdentifier("outbox-discard-" + entry.operationID)
            }
        }
    }
    /// The status of a cancelled media row: "Cancelled" only when no request went out; an issued
    /// send says "Sending stopped." (contract O6), never "Cancelled".
    static func cancelledKey(_ entry: OutboxEntry) -> String { entry.notSentAfterIssue ? "chat.media.sendStopped" : "chat.outbox.cancelled" }
    /// The line under a media send's tiles: waiting, preparing or sending with a percentage, paused
    /// at its percentage, or cancelled. A failure has its own line below.
    private var mediaStatus: String? {
        if entry.deletingNow { return FeatureChatStrings.text("chat.outbox.deleting", locale: locale) }
        if entry.resumable {
            guard case .uploading(let fraction?, _)? = entry.progress else { return FeatureChatStrings.text("chat.outbox.paused", locale: locale) }
            return FeatureChatStrings.format("chat.outbox.pausedPercent", ChatMediaText.percent(fraction, locale: locale), locale: locale)
        }
        switch (entry.state, entry.progress) {
        case (.queued, _): return FeatureChatStrings.text("chat.outbox.pending", locale: locale)
        case (.sending, .preparing(let fraction)?):
            return FeatureChatStrings.format("chat.outbox.preparingPercent", ChatMediaText.percent(fraction, locale: locale), locale: locale)
        case (.sending, .uploading(let fraction?, _)?):
            return FeatureChatStrings.format("chat.outbox.sendingPercent", ChatMediaText.percent(fraction, locale: locale), locale: locale)
        case (.sending, _): return FeatureChatStrings.text("chat.outbox.sending", locale: locale)
        case (.cancelled, _): return FeatureChatStrings.text(Self.cancelledKey(entry), locale: locale)
        case (.failed, _): return nil
        }
    }
}

/// The staged items of an unadmitted media send, each with its state: a clock while queued, a
/// ring while sending (filled with the prepared fraction, then with the item's confirmed upload
/// fraction; indeterminate before the first transfer snapshot), a pause mark over the frozen ring
/// while paused, an alert when failed, a stop mark when cancelled.
struct OutboxMediaTiles: View {
    let entry: OutboxEntry
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        if entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           entry.media.count == 1,
           StickerMessageGuard.isStickerUpload(entry.media[0]) {
            PipelineImage(source: .file(entry.media[0].file), maxPixel: StickerAttachmentView.decodePixels, contentMode: .fit)
                .frame(width: StickerAttachmentView.displaySide, height: StickerAttachmentView.displaySide)
                .overlay(alignment: .bottomTrailing) { badge(0).padding(theme.gap / 2) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(FeatureChatStrings.text("chat.media.sticker", locale: locale)))
        } else {
            HStack(spacing: theme.gap / 2) {
                ForEach(Array(entry.media.prefix(4).enumerated()), id: \.offset) { index, item in
                    ZStack {
                        theme.surface
                        if item.mime.hasPrefix("image/") { PipelineImage(source: .file(item.file), maxPixel: ChatMediaText.tilePixels) }
                        if index == 3 && entry.media.count > 4 {
                            Text(verbatim: "+" + (entry.media.count - 3).formatted(.number.locale(locale))).rfFont(.page).foregroundStyle(theme.text)
                        }
                    }
                    .frame(width: ChatMediaText.tileSide, height: ChatMediaText.tileSide)
                    .clipShape(RoundedRectangle(cornerRadius: theme.radius_md))
                    .overlay(alignment: .bottomTrailing) { badge(index).padding(theme.gap / 2) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(FeatureChatStrings.format("chat.outbox.media", entry.media.count, locale: locale)))
        }
    }
    @ViewBuilder private func badge(_ index: Int) -> some View {
        let tile: OutboxEntry.UploadTile? = if case .uploading(let fraction, let tiles)? = entry.progress { tiles.indices.contains(index) ? tiles[index] : OutboxEntry.UploadTile(fraction: fraction) } else { nil }
        if !entry.deleting, entry.resumable || tile?.paused == true {
            ZStack {
                TransferRing(fraction: tile?.fraction ?? 0)
                KitIcon(name: "pause", size: KitMetrics.iconInfo * 0.6, tint: theme.text)
            }.padding(2).background(theme.overlay, in: Circle())
        } else {
            stateBadge(tile)
        }
    }
    @ViewBuilder private func stateBadge(_ tile: OutboxEntry.UploadTile?) -> some View {
        if entry.deletingNow {
            ProgressView().controlSize(.small).padding(2).background(theme.overlay, in: Circle())
        } else {
            stateMark(tile)
        }
    }
    @ViewBuilder private func stateMark(_ tile: OutboxEntry.UploadTile?) -> some View {
        switch entry.state {
        case .queued: KitIcon(name: "clock-3", size: KitMetrics.iconInfo, tint: theme.text).padding(2).background(theme.overlay, in: Circle())
        case .sending:
            if case .preparing(let fraction)? = entry.progress {
                TransferRing(fraction: fraction).padding(2).background(theme.overlay, in: Circle())
            } else if let fraction = tile?.fraction {
                TransferRing(fraction: fraction).padding(2).background(theme.overlay, in: Circle())
            } else {
                ProgressView().controlSize(.small).padding(2).background(theme.overlay, in: Circle())
            }
        case .failed: KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: theme.danger).padding(2).background(theme.overlay, in: Circle())
        case .cancelled: KitIcon(name: "ban", size: KitMetrics.iconInfo, tint: theme.secondary).padding(2).background(theme.overlay, in: Circle())
        }
    }
}

/// The confirmation before an uploading media send is stopped: once the upload has started the
/// message may already be sealed for the recipients, so stopping it deletes it for everyone.
struct OutboxDeleteConfirmation: View {
    let operationID: String
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        RFPage { VStack(alignment: .leading, spacing: theme.gap) {
            Text(FeatureChatStrings.text("chat.outbox.deleteSending.title", locale: locale)).rfFont(.page)
            Text(FeatureChatStrings.text("chat.outbox.deleteSending.fact", locale: locale))
            RFHostConfirmationActions(summary: FeatureChatStrings.text("chat.delete.everyone.summary", locale: locale), cancelLabel: FeatureChatStrings.text("chat.outbox.deleteSending.keep", locale: locale),
                                      enabled: true, destructive: true, confirm: { onAction(.confirmOutboxDelete) }, cancel: { onAction(.cancelOutboxDelete) }).id(operationID)
        }.padding(theme.gap) }
    }
}

/// The confirmation before a delete for everyone that stopped is removed from this phone: anyone
/// who already received the message keeps it, and a later Retry is given up.
struct OutboxRemoveConfirmation: View {
    let operationID: String
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        RFPage { VStack(alignment: .leading, spacing: theme.gap) {
            Text(FeatureChatStrings.text("chat.outbox.removeLocal.title", locale: locale)).rfFont(.page)
            Text(FeatureChatStrings.text("chat.outbox.removeLocal.fact", locale: locale))
            RFHostConfirmationActions(summary: FeatureChatStrings.text("chat.outbox.removeLocal.confirm", locale: locale), confirmLabel: FeatureChatStrings.text("chat.outbox.removeLocal.confirm", locale: locale),
                                      enabled: true, destructive: true, confirm: { onAction(.confirmOutboxRemove) }, cancel: { onAction(.cancelOutboxRemove) }).id(operationID)
        }.padding(theme.gap) }
    }
}

/// A determinate progress ring: a faint track and the filled arc from the top, clockwise in
/// every language (progress is not text). The percentage is in the row's status line.
struct TransferRing: View {
    let fraction: Double
    @Environment(\.rfTheme) private var theme
    var body: some View {
        ZStack {
            Circle().stroke(theme.secondary.opacity(0.35), lineWidth: 2.5)
            Circle().trim(from: 0, to: min(1, max(0, fraction))).stroke(theme.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: KitMetrics.iconInfo, height: KitMetrics.iconInfo)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// Display text for an attachment's type and size; sizes use the locale's byte formatter.
enum ChatAttachmentText {
    static func meta(_ attachment: AttachmentRecord, locale: Locale) -> String {
        let type = typeLabel(attachment)
        guard let size = attachment.size else { return type }
        let formatted = size.formatted(.byteCount(style: .file).locale(locale))
        return RFSentence.compose(FeatureChatStrings.text("chat.attachment.typeSize", locale: locale), [.identifier(type), .localized(formatted)], locale: locale)
    }
    /// The real extension from the file name (upper case, Latin), else the declared subtype.
    static func typeLabel(_ attachment: AttachmentRecord) -> String {
        let clean = RFUntrustedText.clean(attachment.name)
        if let dot = clean.lastIndex(of: "."), clean.index(after: dot) < clean.endIndex {
            let ext = clean[clean.index(after: dot)...]
            if ext.count <= 8, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { return ext.uppercased() }
        }
        return (attachment.mime?.split(separator: "/").last.map(String.init) ?? "").uppercased()
    }
    static func icon(_ attachment: AttachmentRecord) -> String {
        switch attachment.kind {
        case .image, .animated: "images"
        case .video: "video"
        case .file: "file-text"
        }
    }
}

/// One timeline row: the history loader, a date chip, the unread divider, a message or an
/// unadmitted send.
struct TimelineRow: View {
    let item: TimelineItem
    let isGroup: Bool
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme

    var body: some View {
        switch item {
        case .history:
            ProgressView(FeatureChatStrings.text("chat.timeline.loadingOlder", locale: locale)).rfFont(.caption).frame(maxWidth: .infinity).padding(theme.gap)
        case .day(let start):
            KitDateChip(TimelineProjection.dayLabel(start, locale: locale, calendar: .current))
        case .unread:
            KitUnreadDivider(FeatureChatStrings.text("chat.timeline.unreadDivider", locale: locale))
                .padding(.horizontal, theme.gap)
        case .message(let record, let media):
            MessageBubble(message: record, isGroup: isGroup, media: media, onAction: onAction)
        case .outbox(let entry):
            OutboxBubble(entry: entry, onAction: onAction)
        case .service(let line):
            ServiceLineView(line: line, onAction: onAction)
        case .mlsPending(let pending):
            MlsPendingBubble(pending: pending, onAction: onAction)
        }
    }
}

/// An own group post that is not posted yet (MLS, M2): sending, queued with its reason, delayed with its time, or not sent
/// with a Retry that is an explicit tap (nothing is sent again by itself).
private struct MlsRetryLockedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Sending is temporarily paused: Retry waits until the pause lifts, like the composer does.
    var mlsRetryLocked: Bool { get { self[MlsRetryLockedKey.self] } set { self[MlsRetryLockedKey.self] = newValue } }
}

struct MlsPendingBubble: View {
    let pending: MlsPendingPost
    let onAction: (ChatAction) -> Void
    @Environment(\.mlsRetryLocked) private var retryLocked
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        VStack(alignment: .trailing, spacing: theme.gap / 2) {
            HStack(alignment: .center, spacing: theme.gap / 2) {
                if notSent {
                    Button { onAction(.mlsRetry(pending.localID)) } label: {
                        KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: retryLocked ? theme.secondary : theme.danger)
                            .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(retryLocked)
                    .accessibilityLabel(Text(FeatureChatStrings.text("chat.outbox.tapToRetry", locale: locale)))
                    .accessibilityIdentifier("mls-retry-icon-" + pending.localID)
                }
                KitBubble(pending.text, kind: .own, time: nil, pending: !notSent, tag: "mls-pending-" + pending.localID)
            }
            HStack(spacing: theme.gap / 2) {
                if case .queued = pending.state { KitIcon(name: "clock-3", size: KitMetrics.iconInfo, tint: theme.secondary).accessibilityHidden(true) }
                if case .delayed = pending.state { KitIcon(name: "clock-3", size: KitMetrics.iconInfo, tint: theme.secondary).accessibilityHidden(true) }
                if notSent && !retryLocked {
                    Button(FeatureChatStrings.text("chat.outbox.tapToRetry", locale: locale)) { onAction(.mlsRetry(pending.localID)) }
                        .rfFont(.caption).foregroundStyle(theme.danger).buttonStyle(.plain).accessibilityIdentifier("mls-retry")
                } else {
                    Text(MlsChatText.status(pending.state, locale: locale)).rfFont(.caption).foregroundStyle(notSent ? theme.danger : theme.secondary)
                        .accessibilityIdentifier("mls-send-state")
                    if notSent {
                        Button(FeatureChatStrings.text("group.send.retry", locale: locale)) { onAction(.mlsRetry(pending.localID)) }
                            .rfFont(.caption).foregroundStyle(theme.secondary).buttonStyle(.plain).disabled(true).accessibilityIdentifier("mls-retry")
                    }
                }
                if notSent {
                    Menu {
                        Button(FeatureChatStrings.text("chat.outbox.discard", locale: locale), role: .destructive) { onAction(.mlsDiscard(pending.localID)) }
                    } label: {
                        KitIcon(name: "info", size: KitMetrics.metaIcon, tint: theme.secondary)
                            .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(FeatureChatStrings.text("chat.outbox.details", locale: locale)))
                }
            }
            if case .notSent(let reason) = pending.state, showsNotSentDetail(reason) {
                Text(MlsChatText.notSentDetail(reason, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).multilineTextAlignment(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, theme.gap)
        .accessibilityElement(children: .contain)
    }
    private var notSent: Bool { if case .notSent = pending.state { true } else { false } }
    private func showsNotSentDetail(_ reason: MlsNotSentReason) -> Bool {
        if case .failed = reason, !retryLocked { return false }
        return true
    }
}

/// The confirmation before a message is deleted, for this phone only or for everyone.
struct MessageDeleteConfirmation: View {
    let pending: PendingMessageDelete
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    /// The copy keys of each scope: delete for everyone is titled "Delete for everyone?" (the
    /// contract string), delete for me names this phone's own devices.
    static func copyKeys(for scope: MessageDeleteScope) -> (heading: String, fact: String, summary: String) {
        scope == .everyone
            ? (heading: "chat.outbox.deleteSending.title", fact: "chat.delete.everyone.fact", summary: "chat.delete.everyone.summary")
            : (heading: "chat.delete.mine.title", fact: "chat.delete.mine.fact", summary: "chat.delete.mine.summary")
    }
    var body: some View {
        let keys = Self.copyKeys(for: pending.scope)
        RFPage { VStack(alignment: .leading, spacing: theme.gap) {
            Text(FeatureChatStrings.text(keys.heading, locale: locale)).rfFont(.page)
            Text(FeatureChatStrings.text(keys.fact, locale: locale))
            RFHostConfirmationActions(summary: FeatureChatStrings.text(keys.summary, locale: locale), enabled: true, destructive: true, confirm: { onAction(.confirmDelete) }, cancel: { onAction(.cancelDelete) }).id(pending.messageID + pending.scope.rawValue)
        }.padding(theme.gap) }
    }
}
