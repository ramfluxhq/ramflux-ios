// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization
#if canImport(UIKit)
import UIKit
#endif
public struct ChatScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let state: ChatState
    public let draftHolder: ChatComposerDraft?
    public let typingHolder: ChatTypingIndicator?
    public let onAction: (ChatAction) -> Void
    @State private var scrolledAway = false
    @State private var scrollToBottomSerial = 0
    @State private var dismissTraySignal = 0
    @State private var dismissInputSignal = 0
    @State private var sendFeedbackTrigger = 0
    @State private var copyFeedbackTrigger = 0
    @State private var errorFeedbackTrigger = 0
    @State private var copiedToastVisible = false
    @State private var copiedToastTask: Task<Void, Never>?
    public init(state: ChatState, draft: ChatComposerDraft? = nil, typing: ChatTypingIndicator? = nil, onAction: @escaping (ChatAction) -> Void) {
        self.state = state
        self.draftHolder = draft
        self.typingHolder = typing
        self.onAction = onAction
    }
    public var body: some View {
        let callsHidden = state.isGroup || state.mls != nil || state.peerIsAgent
        RFPage { VStack(spacing: 0) {
            KitChatHeader(state.displayTitle, subtitle: nil, onBack: { dismiss() }, onCall: callsHidden ? nil : { onAction(.callRequested) }, onVideoCall: callsHidden ? nil : { onAction(.videoCallRequested) }, onMore: { onAction(.detailsRequested) }, moreLabel: state.mls == nil ? nil : FeatureChatStrings.text("group.info.entry", locale: locale), moreTag: state.mls == nil ? nil : "mls-group-info-entry", aiMarker: state.peerIsAgent, tag: state.conversationID) {
                KitAvatar(String(state.displayTitle.prefix(1)), size: 36, kind: state.isGroup ? .channel : .person, imageData: state.peerAvatar, tag: state.conversationID + "-avatar")
            }
            if !state.isGroup && state.identity.isChanged {
                IdentityBanner(panel: state.identity, text: FeatureChatStrings.sentence("identity.changed.banner", [.untrusted(state.identity.presentedName.isEmpty ? state.displayTitle : state.identity.presentedName)], locale: locale), tag: "identity-banner", onReview: { onAction(.identityReview) })
            }
            if state.offline {
                KitTipBar(FeatureChatStrings.text("chat.offline.banner", locale: locale), icon: "wifi-off").padding(.horizontal, KitMetrics.gutter).padding(.top, theme.gap)
            }
            if let mls = state.mls, !mls.banners.isEmpty { MlsBannersView(mls: mls, onAction: onAction) }
            if let erase = state.historyErase { historyErase(erase).padding(.horizontal, KitMetrics.gutter).padding(.top, theme.gap) }
            if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)).padding(.horizontal, KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading) }
            let timelineEmpty = state.messages.isEmpty && state.outbox.isEmpty && (state.mls?.entries.isEmpty ?? true)
            ZStack(alignment: .bottom) {
                #if os(iOS)
                ChatTimeline(messages: state.messages, outbox: state.outbox, isGroup: state.isGroup, unreadAnchorID: state.unreadAnchorID, olderAvailable: state.olderAvailable, loadingOlder: state.loadingOlder, media: state.media, revealed: state.revealed, cards: state.cards, agentAuthors: state.agentAuthors, service: state.identity.serviceLines, mls: state.mls?.entries, mlsScroll: state.mls.map { ($0.scrollSerial, "service:mls:undecryptable") }, scrollToBottomSerial: scrollToBottomSerial, onScrolledAwayChanged: { away in
                    if scrolledAway != away { scrolledAway = away }
                }, onBeginUserScroll: {
                    dismissTraySignal &+= 1
                }, onDismissInput: {
                    dismissInputSignal &+= 1
                }, onAction: onAction)
                #else
                ScrollView { LazyVStack { ForEach(TimelineProjection.items(state.messages, outbox: state.outbox, calendar: .current, unreadAnchorID: state.unreadAnchorID, loadingOlder: state.loadingOlder, media: state.media, revealed: state.revealed, cards: state.cards, agentAuthors: state.agentAuthors, service: state.identity.serviceLines, mls: state.mls?.entries, locale: locale), id: \.id) { TimelineRow(item: $0, isGroup: state.isGroup, onAction: onAction) } } }
                #endif
                if timelineEmpty && state.loading {
                    ProgressView(FeatureChatStrings.text("chat.loading", locale: locale))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                } else if timelineEmpty && !state.loading {
                    RFUnavailableView(title: FeatureChatStrings.text("chat.empty.title", locale: locale), message: FeatureChatStrings.text("chat.empty.message", locale: locale))
                        .allowsHitTesting(false)
                }
                if state.detached {
                    Button(FeatureChatStrings.text("chat.timeline.jumpToLatest", locale: locale)) {
                        scrollToBottomSerial &+= 1
                        onAction(.jumpToLatest)
                    }
                    .rfFont(.caption).padding(theme.gap).background(theme.surface, in: Capsule()).padding(theme.gap)
                } else if scrolledAway {
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            scrollToBottomSerial &+= 1
                        } label: {
                            KitIcon(name: "chevron-down", size: KitMetrics.iconAction, tint: theme.text)
                                .frame(width: KitMetrics.hit, height: KitMetrics.hit)
                                .background(theme.surface, in: Circle())
                                .overlay(Circle().stroke(theme.line, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(FeatureChatStrings.text("chat.timeline.jumpToLatest", locale: locale)))
                        .accessibilityIdentifier("chat-scroll-to-bottom")
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.bottom, theme.gap)
                }
            }
            ChatTypingBar(
                typingHolder: typingHolder,
                fallbackPeerTyping: state.peerTyping,
                fallbackActiveAgentTurn: state.activeAgentTurn,
                fallbackStoppingAgentTurn: state.stoppingAgentTurn,
                onStopAgentTurn: { onAction(.stopAgentTurn) }
            )
            if state.staging { ProgressView(FeatureChatStrings.text("chat.media.preparing", locale: locale)).rfFont(.caption).padding(.horizontal, KitMetrics.gutter) }
            if state.held != nil && !state.sending { Button(FeatureChatStrings.text("chat.send.retry", locale: locale)) { onAction(.retrySameSend) } }
            if state.showsSendBlockPrompt {
                IdentityBanner(panel: state.identity, text: FeatureChatStrings.sentence("identity.send.blocked", [.untrusted(state.identity.presentedName.isEmpty ? state.displayTitle : state.identity.presentedName)], locale: locale), tag: "identity-composer-prompt", onReview: { onAction(.identityReview) })
            }
            if let mls = state.mls {
                MlsComposerArea(state: state, mls: mls, onAction: onAction) {
                    composerSection
                }
            } else {
                composerSection
            }
        } }.privacySensitive()
            .environment(\.mlsRetryLocked, state.mls?.composerOffUntil != nil)
            .environment(\.chatPeerName, state.isGroup ? nil : state.displayTitle)
            .overlay { if let target = actionMessage { ChatActionsOverlay(message: target, mls: state.mls, onCopy: { showCopiedToast() }, onAction: onAction) } }
            .overlay(alignment: .top) {
                if copiedToastVisible {
                    Text(FeatureChatStrings.text("chat.message.copied", locale: locale))
                        .rfFont(.caption, weight: .semibold)
                        .foregroundStyle(theme.on_primary)
                        .padding(.horizontal, theme.gap)
                        .padding(.vertical, theme.gap / 2)
                        .background(theme.primary, in: Capsule())
                        .padding(.top, KitMetrics.header + theme.gap)
                        .accessibilityIdentifier("chat-copied-toast")
                        .allowsHitTesting(false)
                }
            }
            .rfHidesNavigationBar()
            .sheet(isPresented: Binding(get: { state.pendingDelete != nil }, set: { if !$0 { onAction(.cancelDelete) } })) {
                if let pending = state.pendingDelete { MessageDeleteConfirmation(pending: pending, onAction: onAction) }
            }
            .sheet(isPresented: Binding(get: { state.pendingOutboxDelete != nil }, set: { if !$0 { onAction(.cancelOutboxDelete) } })) {
                if let id = state.pendingOutboxDelete { OutboxDeleteConfirmation(operationID: id, onAction: onAction) }
            }
            .sheet(isPresented: Binding(get: { state.pendingOutboxRemove != nil }, set: { if !$0 { onAction(.cancelOutboxRemove) } })) {
                if let id = state.pendingOutboxRemove { OutboxRemoveConfirmation(operationID: id, onAction: onAction) }
            }
            .sheet(isPresented: Binding(get: { state.reactionTarget != nil }, set: { if !$0 { onAction(.cancelReaction) } })) {
                RFPage { ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
                    HStack {
                        Text(FeatureChatStrings.text("chat.reaction.title", locale: locale)).rfFont(.page)
                        Spacer(minLength: 0)
                        Button(FeatureChatStrings.text(state.reactionRemove ? "chat.reaction.remove" : "chat.reaction.add", locale: locale)) { onAction(.reactionMode(!state.reactionRemove)) }
                            .rfFont(.caption, weight: .semibold)
                    }
                    ForEach(EmojiCatalog.categories) { category in
                        VStack(alignment: .leading, spacing: theme.gap / 2) {
                            Text(FeatureChatStrings.text(category.titleKey, locale: locale))
                                .rfFont(.caption, weight: .semibold)
                                .foregroundStyle(theme.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: KitMetrics.reactionCell))], spacing: theme.gap / 2) {
                                ForEach(category.emojis, id: \.self) { token in
                                    Button {
                                        onAction(state.reactionRemove ? .removeReaction(token) : .chooseReaction(token))
                                    } label: {
                                        Text(verbatim: token)
                                            .font(.system(size: 26))
                                            .frame(width: KitMetrics.reactionCell, height: KitMetrics.reactionCell)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text(verbatim: token))
                                }
                            }
                        }
                    }
                    Button(FeatureChatStrings.text("chat.composer.cancel", locale: locale)) { onAction(.cancelReaction) }
                }.padding(theme.gap) } }
            }
            .sheet(isPresented: Binding(get: { state.textSelectionTarget != nil }, set: { if !$0 { onAction(.closeTextSelection) } })) {
                if let id = state.textSelectionTarget, let message = state.messages.first(where: { $0.id == id }), case .text(let text) = message.kind {
                    VStack(spacing: 0) {
                        KitPageHeader(FeatureChatStrings.text("chat.message.selectText", locale: locale), actionLabel: FeatureChatStrings.text("chat.message.selectText.done", locale: locale), onAction: { onAction(.closeTextSelection) }, tag: "chat-select-text-header")
                        ScrollView { KitMessageText(text).padding(KitMetrics.gutter).accessibilityIdentifier("chat-select-text") }
                    }
                    .background(theme.nav.ignoresSafeArea())
                }
            }
            .modifier(ChatMediaSheets(state: state, onAction: onAction))
            .sheet(isPresented: Binding(get: { state.details != nil }, set: { if !$0 { onAction(.closeDetails) } })) {
                if let details = state.details { ChatDetailsSheet(state: details, title: state.displayTitle, conversationID: state.conversationID, isGroup: state.isGroup, identity: state.identity, onAction: onAction) }
            }
            // While the details sheet is open it presents the review itself, so the two sheets never compete.
            .sheet(isPresented: Binding(get: { state.identity.showsSheet && state.details == nil }, set: { if !$0 { onAction(.identityLater) } })) {
                IdentityChangeSheet(panel: state.identity, onAccept: { onAction(.identityAccept(anchor: $0)) }, onLater: { onAction(.identityLater) })
            }
            .onChange(of: state.actionTarget) { _, target in
                if target != nil { dismissInputSignal &+= 1 }
            }
            .onChange(of: state.details != nil) { _, open in
                if open { dismissInputSignal &+= 1 }
            }
            .onChange(of: state.mls?.mentionPicker == true) { _, open in
                if open { dismissInputSignal &+= 1 }
            }
            .onChange(of: state.failure) { old, new in
                if new != nil && new != old { errorFeedbackTrigger &+= 1 }
            }
            .onChange(of: state.mls?.actionError) { old, new in
                if new != nil && new != old { errorFeedbackTrigger &+= 1 }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: sendFeedbackTrigger)
            .sensoryFeedback(.success, trigger: copyFeedbackTrigger)
            .sensoryFeedback(.error, trigger: errorFeedbackTrigger)
            .onDisappear { copiedToastTask?.cancel(); copiedToastTask = nil; copiedToastVisible = false }
    }
    private func showCopiedToast() {
        copyFeedbackTrigger &+= 1
        copiedToastVisible = true
        copiedToastTask?.cancel()
        copiedToastTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedToastVisible = false
        }
    }
    private var attachAllowed: Bool {
        !state.staging && !state.sending && (state.mls == nil || (state.mls?.readOnly == nil && (state.mls?.composerOffUntil.map { $0 <= Int64(Date().timeIntervalSince1970 * 1000) } ?? true)))
    }
    private var composerSection: some View {
        ChatComposerSection(
            draftHolder: draftHolder,
            fallbackDraft: state.draft,
            composerEnabled: composerEnabled,
            attachAllowed: attachAllowed,
            replyAuthor: replyAuthor,
            replyExcerpt: replyExcerpt,
            canCloseReply: state.held == nil && state.composer != nil,
            attachSheetOpen: state.attachSheet,
            mlsComposerLocked: state.mls?.readOnly != nil || state.mls?.composerOffUntil != nil,
            dismissTraySignal: dismissTraySignal,
            dismissInputSignal: dismissInputSignal,
            onWillSend: { scrollToBottomSerial &+= 1 },
            onSendFeedback: { sendFeedbackTrigger &+= 1 },
            onAction: onAction
        )
    }
    @ViewBuilder private func historyErase(_ status: HistoryEraseStatus) -> some View {
        switch status {
        case .erasing: KitTipBar(FeatureChatStrings.text("chat.erase.inProgress", locale: locale), icon: "trash-2", loading: true, tag: "chat-erase-progress")
        case .erased: KitTipBar(FeatureChatStrings.text("chat.erase.completed", locale: locale), icon: "circle-check", tag: "chat-erase-completed")
        case .failed: KitTipBar(FeatureChatStrings.text("chat.erase.failed", locale: locale), icon: "circle-alert", action: FeatureChatStrings.text("chat.erase.retry", locale: locale), onAction: { onAction(.retryHistoryErase) }, tag: "chat-erase-failed")
        }
    }
    private var actionMessage: MessageRecord? { state.actionTarget.flatMap { id in state.messages.first { $0.id == id } } }
    private var composerEnabled: Bool { !state.sending && state.held == nil }
    private var replyAuthor: String? {
        switch state.composer {
        case .edit: FeatureChatStrings.text("chat.edit.banner", locale: locale)
        case .reply: FeatureChatStrings.text("chat.reply.banner", locale: locale)
        case nil: nil
        }
    }
    private var replyExcerpt: String? {
        if case .reply(_, let preview) = state.composer, !preview.isEmpty { return preview }
        return nil
    }
}

/// Isolated typing indicator bar observing `ChatTypingIndicator` independently of `ChatTimeline`.
private struct ChatTypingBar: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let typingHolder: ChatTypingIndicator?
    let fallbackPeerTyping: Bool
    let fallbackActiveAgentTurn: String?
    let fallbackStoppingAgentTurn: Bool
    let onStopAgentTurn: () -> Void
    var body: some View {
        let peerTyping = typingHolder?.peerTyping ?? fallbackPeerTyping
        let activeAgentTurn = typingHolder?.activeAgentTurn ?? fallbackActiveAgentTurn
        let stoppingAgentTurn = typingHolder?.stoppingAgentTurn ?? fallbackStoppingAgentTurn
        if peerTyping || activeAgentTurn != nil {
            HStack(spacing: theme.gap) {
                Text(FeatureChatStrings.text("chat.typing", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                if activeAgentTurn != nil {
                    Button(FeatureChatStrings.text("chat.agent.stop", locale: locale)) { onStopAgentTurn() }
                        .rfFont(.caption, weight: .semibold)
                        .disabled(stoppingAgentTurn)
                        .accessibilityIdentifier("chat-agent-stop")
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, 4)
        }
    }
}

/// Isolated composer + expression tray subview observing `ChatComposerDraft.text` independently so
/// keystrokes never invalidate `ChatScreen`, `KitChatHeader`, `KitAvatar`, or `ChatTimeline`.
private struct ChatComposerSection: View {
    @Environment(\.locale) private var locale
    let draftHolder: ChatComposerDraft?
    let fallbackDraft: String
    let composerEnabled: Bool
    let attachAllowed: Bool
    let replyAuthor: String?
    let replyExcerpt: String?
    let canCloseReply: Bool
    let attachSheetOpen: Bool
    let mlsComposerLocked: Bool
    let dismissTraySignal: Int
    let dismissInputSignal: Int
    let onWillSend: () -> Void
    let onSendFeedback: () -> Void
    let onAction: (ChatAction) -> Void
    @State private var inputMode = ComposerInputModeState()
    @State private var composerFocusSignal = 0
    @State private var composerDismissSignal = 0
    @State private var pendingTrayFallbackTask: Task<Void, Never>?

    private var currentDraft: String { draftHolder?.text ?? fallbackDraft }

    private var draftBinding: Binding<String> {
        Binding(get: { currentDraft }, set: { onAction(.draftChanged(Self.boundedDraft($0))) })
    }

    var body: some View {
        VStack(spacing: 0) {
            KitComposer(
                value: draftBinding,
                placeholder: FeatureChatStrings.text("chat.composer.placeholder", locale: locale),
                onSend: {
                    if composerEnabled && !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onWillSend()
                        onSendFeedback()
                    }
                    if composerEnabled { onAction(.send) }
                },
                onAttach: {
                    apply(inputMode.dismissAll())
                    onAction(.attachRequested)
                },
                sendActive: composerEnabled && !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                attachEnabled: attachAllowed,
                replyAuthor: replyAuthor,
                replyExcerpt: replyExcerpt,
                onCloseReply: canCloseReply ? { onAction(.cancelComposer) } : nil,
                onEmoji: { apply(inputMode.toggleEmoji()) },
                emojiActive: inputMode.expressionTrayOpen || inputMode.pendingExpressionTray,
                emojiEnabled: composerEnabled,
                onFocusChange: { focused in
                    inputMode.focusDidChange(focused)
                    if focused { cancelPendingTrayFallback() }
                },
                focusSignal: composerFocusSignal,
                dismissFocusSignal: composerDismissSignal,
                tag: "chat-composer"
            )
            if inputMode.expressionTrayOpen {
                ExpressionTrayView(
                    stickersEnabled: attachAllowed && composerEnabled,
                    onSelectSticker: { packID, stickerID in
                        onWillSend()
                        onSendFeedback()
                        onAction(.sendSticker(packID: packID, stickerID: stickerID))
                    },
                    onSelectEmoji: { emoji in
                        onAction(.draftChanged(Self.boundedDraft(currentDraft + emoji)))
                    }
                )
            }
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            cancelPendingTrayFallback()
            inputMode.keyboardWillShow()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            cancelPendingTrayFallback()
            inputMode.keyboardWillHide()
        }
        #endif
        .onChange(of: attachSheetOpen) { _, open in
            if open { apply(inputMode.dismissAll()) }
        }
        .onChange(of: mlsComposerLocked) { _, locked in
            if locked { apply(inputMode.dismissAll()) }
        }
        .onChange(of: dismissTraySignal) { _, _ in
            cancelPendingTrayFallback()
            inputMode.dismissTrayOnly()
        }
        .onChange(of: dismissInputSignal) { _, _ in
            apply(inputMode.dismissAll())
        }
        .onDisappear {
            cancelPendingTrayFallback()
            inputMode.dismissTrayOnly()
        }
    }

    private func apply(_ effect: ComposerInputModeState.Effect) {
        switch effect {
        case .none:
            break
        case .focusKeyboard:
            cancelPendingTrayFallback()
            composerFocusSignal &+= 1
        case .dismissKeyboard(let scheduleTrayFallback):
            composerDismissSignal &+= 1
            #if canImport(UIKit)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #endif
            if scheduleTrayFallback {
                schedulePendingTrayFallback()
            } else {
                cancelPendingTrayFallback()
            }
        }
    }

    private func schedulePendingTrayFallback() {
        pendingTrayFallbackTask?.cancel()
        pendingTrayFallbackTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            inputMode.consumePendingTrayFallback()
        }
    }

    private func cancelPendingTrayFallback() {
        pendingTrayFallbackTask?.cancel()
        pendingTrayFallbackTask = nil
    }

    private static func boundedDraft(_ value: String) -> String {
        var value = value
        while value.utf8.count > 65_536, !value.isEmpty { value.removeLast() }
        return value
    }
}

/// The message action layer (MOB-B03): a dimmed backdrop, the reaction bar and the action menu
/// with the actions the SDK supports for this message.
struct ChatActionsOverlay: View {
    let message: MessageRecord
    /// Set in a group chat: no reactions, edit, forward or local delete; "Delete for everyone" on own posted rows.
    var mls: MlsChatState?
    var onCopy: () -> Void = {}
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            theme.scrim.ignoresSafeArea().onTapGesture { onAction(.closeActions) }
                .accessibilityLabel(Text(FeatureChatStrings.text("chat.composer.cancel", locale: locale)))
                .accessibilityAddTraits(.isButton)
            VStack(alignment: message.isOwn == true ? .trailing : .leading, spacing: theme.gap) {
                if mls == nil || mls?.readOnly == nil { KitReactionBar(reactions: ChatReactionPalette.tokens, onReaction: { index in onAction(.chooseReaction(ChatReactionPalette.tokens[index])) }, onMore: { onAction(.beginReact(message.id)) }, tag: "chat-reactions") }
                KitContextMenu(entries: entries.map(\.entry), onSelect: { index in entries[index].run() }, tag: "chat-actions")
            }
            .padding(KitMetrics.gutter)
            .frame(maxWidth: .infinity, alignment: message.isOwn == true ? .trailing : .leading)
        }
    }
    private struct Entry { let entry: KitMenuEntry; let run: () -> Void }
    private func mlsEntries(_ mls: MlsChatState) -> [Entry] {
        var list: [Entry] = []
        if mls.readOnly == nil { list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("common.action.reply", locale: locale), icon: "reply"), run: { onAction(.beginReply(message.id)) })) }
        if case .text(let text) = message.kind, !text.isEmpty {
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.copy", locale: locale), icon: "copy"), run: {
                #if canImport(UIKit)
                UIPasteboard.general.string = text
                #endif
                onCopy()
                onAction(.closeActions)
            }))
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.selectText", locale: locale), icon: "type"), run: { onAction(.selectText(message.id)) }))
        }
        let deletable = mls.readOnly == nil && mls.entries.contains { if case .post(let row) = $0 { row.post.postID == message.id && row.canDelete && !row.deleting } else { false } }
        if deletable {
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("group.delete.action", locale: locale), icon: "trash-2", danger: true, groupBefore: true), run: { onAction(.mlsRequestDelete(message.id)) }))
        }
        if list.isEmpty { list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.composer.cancel", locale: locale), icon: "x"), run: { onAction(.closeActions) })) }
        return list
    }
    private var entries: [Entry] {
        if let mls { return mlsEntries(mls) }
        var list = [Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("common.action.reply", locale: locale), icon: "reply"), run: { onAction(.beginReply(message.id)) })]
        if case .text(let text) = message.kind, !text.isEmpty {
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.copy", locale: locale), icon: "copy"), run: {
                #if canImport(UIKit)
                UIPasteboard.general.string = text
                #endif
                onCopy()
                onAction(.closeActions)
            }))
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.selectText", locale: locale), icon: "type"), run: { onAction(.selectText(message.id)) }))
            if message.isOwn == true {
                list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.edit", locale: locale), icon: "pencil"), run: { onAction(.beginEdit(message.id)) }))
            }
        }
        if message.kind != .deleted, !message.attachments.isEmpty || { if case .text(let text) = message.kind { !text.isEmpty } else { false } }() {
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.forward", locale: locale), icon: "forward"), run: { onAction(.forwardRequested(message.id)) }))
        }
        list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.message.deleteMine", locale: locale), icon: "trash-2", danger: true, groupBefore: true), run: { onAction(.requestDelete(message.id, .local)) }))
        if message.isOwn == true {
            list.append(Entry(entry: KitMenuEntry(label: FeatureChatStrings.text("chat.delete.everyone", locale: locale), icon: "trash-2", danger: true), run: { onAction(.requestDelete(message.id, .everyone)) }))
        }
        return list
    }
}

/// The media presentations of the chat: attach sheet, send preview, album, gallery, viewer,
/// Quick Look, share sheet and camera. Each sheet that can open media carries its own viewer.
struct ChatMediaSheets: ViewModifier {
    let state: ChatState
    let onAction: (ChatAction) -> Void
    private func previewTitle(for preview: MediaPreview) -> String? {
        for message in state.messages {
            if let item = message.attachments.first(where: { $0.id == preview.attachmentID }), !item.name.isEmpty {
                return item.name
            }
        }
        if let gallery = state.gallery,
           let item = gallery.files.first(where: { $0.id == preview.attachmentID }) ?? gallery.media.first(where: { $0.id == preview.attachmentID }),
           !item.name.isEmpty {
            return item.name
        }
        return nil
    }
    func body(content: Content) -> some View {
        content
        .sheet(isPresented: Binding(get: { state.attachSheet }, set: { if !$0 { onAction(.closeAttach) } })) {
            AttachSheet(onAction: onAction)
                .presentationDetents([.height(310), .medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(get: { state.preview?.kind == .file && state.gallery == nil }, set: { if !$0 { onAction(.closePreview) } })) {
            #if os(iOS)
            if let preview = state.preview {
                QuickLookSheet(file: preview.file, title: previewTitle(for: preview), onClose: { onAction(.closePreview) })
            }
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { state.mediaDraft != nil }, set: { if !$0 { onAction(.cancelMediaDraft) } })) {
            if let draft = state.mediaDraft { MediaDraftSheet(draft: draft, onAction: onAction) }
        }
        .sheet(isPresented: Binding(get: { state.album != nil }, set: { if !$0 { onAction(.closeAlbum) } })) {
            if let id = state.album, let message = state.messages.first(where: { $0.id == id }) {
                MediaAlbumSheet(items: message.attachments.filter { $0.kind != .file }, states: state.media, revealed: state.revealed, onAction: onAction)
                    .fullScreenCover(isPresented: Binding(get: { state.preview?.isFullScreen == true }, set: { if !$0 { onAction(.closePreview) } })) {
                        if let preview = state.preview { MediaViewer(preview: preview, saved: state.photoSaved, shareFile: state.shareFile, onAction: onAction) }
                    }
            }
        }
        .sheet(isPresented: Binding(get: { state.gallery != nil }, set: { if !$0 { onAction(.closeGallery) } })) {
            if let gallery = state.gallery {
                ChatGallerySheet(gallery: gallery, states: state.media, revealed: state.revealed, onAction: onAction)
                    .fullScreenCover(isPresented: Binding(get: { state.preview?.isFullScreen == true }, set: { if !$0 { onAction(.closePreview) } })) {
                        if let preview = state.preview { MediaViewer(preview: preview, saved: state.photoSaved, shareFile: state.shareFile, onAction: onAction) }
                    }
                    .sheet(isPresented: Binding(get: { state.preview?.kind == .file }, set: { if !$0 { onAction(.closePreview) } })) {
                        if let preview = state.preview {
                            QuickLookSheet(file: preview.file, title: previewTitle(for: preview), onClose: { onAction(.closePreview) })
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { state.preview?.isFullScreen == true && state.album == nil && state.gallery == nil }, set: { if !$0 { onAction(.closePreview) } })) {
            if let preview = state.preview { MediaViewer(preview: preview, saved: state.photoSaved, shareFile: state.shareFile, onAction: onAction) }
        }
        .fullScreenCover(isPresented: Binding(get: { state.cameraActive }, set: { if !$0 { onAction(.permissionResolved(.camera, granted: false)) } })) { CameraCapture(onAction: onAction).ignoresSafeArea() }
        #endif
    }
}

/// The area under a group timeline: the error of the last action, the read-only banner or the daily-limit notice in
/// place of the composer, the mention button and the composer (text and attachments).
struct MlsComposerArea<Composer: View>: View {
    let state: ChatState
    let mls: MlsChatState
    let onAction: (ChatAction) -> Void
    @ViewBuilder let composer: () -> Composer
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    /// The daily post limit line (when it is low or on the first day) and the privacy-delay ETA, above the composer.
    @ViewBuilder private var quotaAndPrivacy: some View {
        if let quota = mls.quotaLine {
            Text(MlsChatText.postQuota(quota, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, KitMetrics.gutter).accessibilityIdentifier("mls-quota-line")
        }
        if let eta = mls.privacyEta {
            Text(MlsChatText.privacyEta(eta, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, KitMetrics.gutter).accessibilityIdentifier("mls-privacy-eta")
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if mls.syncing && mls.readOnly == nil {
                KitTipBar(FeatureChatStrings.text("group.readiness.syncing", locale: locale), icon: "info", tag: "mls-syncing")
                    .padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap / 2)
            }
            if let notice = mls.mutationNotice {
                KitTipBar(MlsChatText.mutationRefused(notice, locale: locale), icon: "info", action: FeatureChatStrings.text("chat.common.close", locale: locale), onAction: { onAction(.mlsDismissError) }, tag: "mls-mutation-notice")
                    .padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap / 2)
            }
            if let error = mls.actionError {
                KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", action: FeatureChatStrings.text("chat.common.close", locale: locale), onAction: { onAction(.mlsDismissError) }, tag: "mls-action-error")
                    .padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap / 2)
            }
            if let reason = mls.readOnly {
                KitTipBar(MlsChatText.banner(reason, locale: locale), icon: "info", tag: "mls-read-only").padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap)
            } else if let until = mls.composerOffUntil {
                KitTipBar(FeatureChatStrings.format("group.send.rateLimited", MlsChatText.time(until, locale: locale), locale: locale), icon: "clock-3", tag: "mls-composer-off").padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap)
                quotaAndPrivacy
            } else {
                quotaAndPrivacy
                if !mls.mentionCandidates.isEmpty {
                    HStack {
                        Button { onAction(.mlsMentionPicker(true)) } label: {
                            KitIcon(name: "at-sign", size: KitMetrics.iconInfo, tint: theme.text)
                                .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                                .background(theme.surface, in: Capsule())
                                .overlay { Capsule().strokeBorder(theme.line, lineWidth: KitMetrics.hairline) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(FeatureChatStrings.text("group.mention.action", locale: locale)))
                        .accessibilityIdentifier("mls-mention")
                        Spacer()
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.vertical, 4)
                }
                composer()
            }
        }
        .sheet(isPresented: Binding(get: { mls.skipDialog }, set: { if !$0 { onAction(.mlsCancelSkip) } })) {
            MlsConfirmSheet(
                title: FeatureChatStrings.text("group.skip.title", locale: locale),
                message: [FeatureChatStrings.text("group.skip.body", locale: locale), FeatureChatStrings.text("group.skip.bodyMore", locale: locale)].joined(separator: "\n\n"),
                confirmLabel: FeatureChatStrings.text("group.skip.confirm", locale: locale),
                cancelLabel: FeatureChatStrings.text("group.skip.cancel", locale: locale),
                destructive: true,
                confirmTag: "mls-skip-confirm",
                onConfirm: { onAction(.mlsConfirmSkip) },
                onCancel: { onAction(.mlsCancelSkip) }
            )
        }
        .sheet(isPresented: Binding(get: { mls.voidTarget != nil }, set: { if !$0 { onAction(.mlsCancelVoid) } })) {
            MlsConfirmSheet(title: FeatureChatStrings.text("group.void.title", locale: locale), message: FeatureChatStrings.text("group.void.body", locale: locale),
                            confirmLabel: FeatureChatStrings.text("group.void.confirm", locale: locale), cancelLabel: FeatureChatStrings.text("chat.composer.cancel", locale: locale),
                            destructive: true, confirmTag: "mls-void-confirm", onConfirm: { onAction(.mlsConfirmVoid) }, onCancel: { onAction(.mlsCancelVoid) })
        }
        .sheet(isPresented: Binding(get: { mls.deleteTarget != nil }, set: { if !$0 { onAction(.mlsCancelDelete) } })) {
            MlsConfirmSheet(
                title: FeatureChatStrings.text("group.delete.title", locale: locale),
                message: FeatureChatStrings.text("group.delete.title", locale: locale),
                confirmLabel: FeatureChatStrings.text("group.delete.confirm", locale: locale),
                cancelLabel: FeatureChatStrings.text("chat.composer.cancel", locale: locale),
                destructive: true,
                confirmTag: "mls-delete-confirm",
                onConfirm: { onAction(.mlsConfirmDelete) },
                onCancel: { onAction(.mlsCancelDelete) }
            )
        }
        .sheet(isPresented: Binding(get: { mls.mentionPicker }, set: { if !$0 { onAction(.mlsMentionPicker(false)) } })) {
            RFPage { VStack(spacing: 0) {
                KitPageHeader(
                    FeatureChatStrings.text("group.mention.title", locale: locale),
                    actionLabel: FeatureChatStrings.text("chat.composer.cancel", locale: locale),
                    onAction: { onAction(.mlsMentionPicker(false)) },
                    tag: "mls-mention-header"
                )
                ScrollView {
                    KitSectionCard {
                        ForEach(Array(mls.mentionCandidates.enumerated()), id: \.element.id) { index, member in
                            let display = MlsChatText.displayName(MlsAuthor(anchor: member.anchor, display: member.display), locale: locale)
                            Button { onAction(.mlsMention(member.anchor)) } label: {
                                HStack(spacing: theme.gap) {
                                    KitAvatar(String(display.prefix(1)), size: 36, kind: member.aiFlag ? .agent : .person)
                                    Text(display).rfFont(.body, weight: .medium)
                                    if member.aiFlag { KitAIMarker(tag: "mls-mention-ai") }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, KitMetrics.gutter)
                                .padding(.vertical, KitMetrics.summaryGap)
                                .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                                .overlay(alignment: .bottom) {
                                    if index < mls.mentionCandidates.count - 1 {
                                        Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                                    }
                                }
                                .contentShape(Rectangle())
                            }.buttonStyle(KitRowPressStyle())
                        }
                    }
                    .padding(theme.gap)
                }
            } }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}
