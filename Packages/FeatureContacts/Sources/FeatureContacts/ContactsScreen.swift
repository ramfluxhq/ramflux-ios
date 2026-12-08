// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign
import RFLocalization
public struct ContactsScreen: View {
    /// The line under a contact's name in the list: never the internal principal id, so a contact
    /// whose subtitle is its id shows no subtitle.
    static func listSubtitle(_ contact: ContactRecord) -> String { contact.subtitle == contact.id ? "" : contact.subtitle }
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let state: ContactsState
    public let onAction: (ContactsAction) -> Void
    public init(state: ContactsState, onAction: @escaping (ContactsAction) -> Void) { self.state = state; self.onAction = onAction }
    /// Only the contact list pulls to refresh; the event stream keeps every page current.
    private var page: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(title, onBack: handleBack, tag: "contacts-header")
                if state.mode == .contacts {
                    scrolling.refreshable { onAction(.refresh) }
                } else {
                    scrolling
                }
            }
        }
    }
    private var scrolling: some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
            if state.pendingMutation != nil {
                KitButton(FeatureContactsStrings.text("contacts.reconcile", locale: locale), action: { onAction(.retryPendingMutation) }, kind: .secondary, size: .compact, enabled: !state.busy, tag: "contacts-reconcile")
            }
            if state.loading { ProgressView(FeatureContactsStrings.text("contacts.loading", locale: locale)) }
            content
            if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
        }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
        .scrollDismissesKeyboard(.interactively)
    }
    public var body: some View {
        page
            .privacySensitive().rfHidesNavigationBar()
            .sheet(item: Binding(get: { state.pending }, set: { if $0 == nil { onAction(.cancelDecision) } })) { pending in
                NavigationStack { RFPage { VStack(alignment: .leading, spacing: theme.gap) {
                    Text(untrusted: pending.request.name).rfFont(.body, weight: .semibold)
                    KitIdentifierText(pending.request.principal).textSelection(.enabled)
                    Text(pending.action == .accept ? FeatureContactsStrings.text("contacts.decision.confirmAccept", locale: locale) : FeatureContactsStrings.text("contacts.decision.confirmOther", locale: locale))
                    RFHostConfirmationActions(summary: FeatureContactsStrings.sentence("contacts.decision.summary", [.localized(AppDataStrings.status(pending.action.rawValue, locale: locale)), .untrusted(pending.request.name), .identifier(pending.request.principal)], locale: locale), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: pending.action != .accept, confirm: { onAction(.confirmDecision) }, cancel: { onAction(.cancelDecision) }).id(pending.id)
                    if state.busy { ProgressView(FeatureContactsStrings.text("contacts.decision.applying", locale: locale)) }
                    if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                }.padding(theme.gap) } }.interactiveDismissDisabled(state.busy)
            }
            .sheet(isPresented: Binding(get: { state.mode.isProfile && state.identity.showsSheet }, set: { if !$0 { onAction(.identityLater) } })) {
                IdentityChangeSheet(panel: state.identity, onAccept: { onAction(.identityAccept(anchor: $0)) }, onLater: { onAction(.identityLater) })
            }
            .sheet(item: Binding(get: { state.pendingChange }, set: { if $0 == nil { onAction(.cancelChange) } })) { pending in
                NavigationStack { RFPage { VStack(alignment: .leading, spacing: theme.gap) {
                    Text(untrusted: pending.contact.displayName).rfFont(.body, weight: .semibold)
                    KitIdentifierText(pending.contact.id).textSelection(.enabled)
                    Text(FeatureContactsStrings.text("contacts.change.confirm." + pending.change.rawValue, locale: locale))
                    RFHostConfirmationActions(summary: FeatureContactsStrings.sentence("contacts.decision.summary", [.localized(changeLabel(pending.change)), .untrusted(pending.contact.displayName), .identifier(pending.contact.id)], locale: locale), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: pending.change == .remove || pending.change == .block, confirm: { onAction(.confirmChange) }, cancel: { onAction(.cancelChange) }).id(pending.id)
                    if state.busy { ProgressView(FeatureContactsStrings.text("contacts.change.applying", locale: locale)) }
                    if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                }.padding(theme.gap) } }.interactiveDismissDisabled(state.busy)
            }
    }
    private func handleBack() {
        switch state.mode {
        case .add, .strangers, .sent, .myCard:
            onAction(.mode(.contacts))
        case .request:
            onAction(.mode(state.selectedRequest?.direction == "outbound" ? .sent : .strangers))
        case .contacts, .profile:
            dismiss()
        }
    }
    private func changeLabel(_ change: ContactChange) -> String {
        switch change {
        case .remove: FeatureContactsStrings.text("contacts.profile.remove", locale: locale)
        case .block: FeatureContactsStrings.text("contacts.profile.block", locale: locale)
        case .unblock: FeatureContactsStrings.text("contacts.profile.unblock", locale: locale)
        }
    }
    @ViewBuilder private var pagingFooter: some View {
        if state.loadingMore { ProgressView(FeatureContactsStrings.text("contacts.loadingMore", locale: locale)) }
    }
    private func pageTriggers(id: String, first: String?, last: String?) -> some View {
        Color.clear.frame(height: 0).onAppear {
            if id == last && state.canLoadMore { onAction(.loadMore) }
            if id == first && state.canLoadBefore { onAction(.loadBefore) }
        }
    }
    private var title: String {
        switch state.mode { case .contacts: FeatureContactsStrings.text("common.tab.contacts", locale: locale); case .strangers: FeatureContactsStrings.text("contacts.strangers.title", locale: locale); case .sent: FeatureContactsStrings.text("contacts.sent.title", locale: locale); case .add: FeatureContactsStrings.text("contacts.add.title", locale: locale); case .profile: FeatureContactsStrings.text("contacts.profile.title", locale: locale); case .request: FeatureContactsStrings.text("contacts.request.title", locale: locale); case .myCard: FeatureContactsStrings.text("contacts.myCard.title", locale: locale) }
    }
    @ViewBuilder private var content: some View {
        switch state.mode {
        case .contacts:
            HStack {
                Button(FeatureContactsStrings.text("contacts.strangers.title", locale: locale)) { onAction(.mode(.strangers)) }
                    .accessibilityIdentifier("contacts-strangers")
                Button(FeatureContactsStrings.text("contacts.sent.title", locale: locale)) { onAction(.mode(.sent)) }
                    .accessibilityIdentifier("contacts-sent")
                Spacer()
                Button { onAction(.mode(.add)) } label: {
                    HStack(spacing: 6) {
                        KitIcon(name: "user-plus", size: KitMetrics.glyph16, tint: theme.primary)
                        Text(FeatureContactsStrings.text("contacts.add.action", locale: locale))
                    }
                }
                .accessibilityIdentifier("contacts-add")
            }
            Button { onAction(.mode(.myCard)) } label: {
                HStack(spacing: 6) {
                    KitIcon(name: "qr-code", size: KitMetrics.glyph16, tint: theme.primary)
                    Text(FeatureContactsStrings.text("contacts.myCard.title", locale: locale))
                }
            }
            .accessibilityIdentifier("contacts-my-card")
            KitSearchField(value: Binding(get: { state.query }, set: { onAction(.filter($0)) }), placeholder: FeatureContactsStrings.text("contacts.filter.placeholder", locale: locale), tag: "contact-filter")
            let rows = state.contacts
            if rows.isEmpty && !state.loading { RFUnavailableView(title: FeatureContactsStrings.text("contacts.empty.title", locale: locale), message: FeatureContactsStrings.text("contacts.empty.message", locale: locale)) }
            ForEach(rows) { contact in
                KitConversationRow(contact.displayName, preview: Self.listSubtitle(contact), time: "", aiMarker: contact.classification.isAIAgent, tag: contact.id, action: { onAction(.mode(.profile(contact.id))) }) {
                    KitAvatar(String(contact.displayName.prefix(1)), size: 44, kind: .person, imageData: state.avatars[contact.id], tag: contact.id + "-avatar")
                }
                .background { pageTriggers(id: contact.id, first: rows.first?.id, last: rows.last?.id) }
            }
            pagingFooter
        case .myCard:
            if let card = state.ownCard { MyContactCardView(card: card) }
        case .add:
            KitTextField(
                value: Binding(get: { state.principal }, set: { onAction(.principal($0)) }),
                label: FeatureContactsStrings.text("contacts.add.address", locale: locale),
                placeholder: FeatureContactsStrings.text("contacts.add.address", locale: locale),
                enabled: !state.busy,
                tag: "contacts-add-address"
            )
            .rfAddressInput()
            .submitLabel(.search)
            .onSubmit { onAction(.add) }
            if state.lookingUp { ProgressView(FeatureContactsStrings.text("contacts.username.lookingUp", locale: locale)) }
            let resolvedCurrent = state.usernameLookup?.text == state.principal
            if let found = state.usernameLookup, found.text == state.principal {
                // The result card: what the directory holds for the name. Sending targets only this text.
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    Text(FeatureContactsStrings.format("contacts.username.found", found.text.hasPrefix("@") ? String(found.text.dropFirst()) : found.text, locale: locale)).rfFont(.body, weight: .semibold)
                    if let name = found.resolution.displayName { Text(untrusted: name) }
                    if let bio = found.resolution.bio { Text(untrusted: bio).rfFont(.caption) }
                    if found.resolution.reachOpen {
                        KitTextField(
                            value: Binding(get: { state.openMessage }, set: { onAction(.openMessage($0)) }),
                            label: FeatureContactsStrings.text("contacts.username.openPlaceholder", locale: locale),
                            placeholder: FeatureContactsStrings.text("contacts.username.openPlaceholder", locale: locale),
                            enabled: !state.busy,
                            tag: "contacts-open-message-input"
                        )
                        .submitLabel(.send)
                        .onSubmit {
                            if !state.busy && !state.unknownMutation && !state.openMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                onAction(.sendOpenMessage)
                            }
                        }
                        KitButton(
                            FeatureContactsStrings.text("contacts.username.sendMessage", locale: locale),
                            action: { onAction(.sendOpenMessage) },
                            kind: .primary,
                            enabled: !state.busy && !state.unknownMutation && !state.openMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            loading: state.busy,
                            tag: "contacts-username-message"
                        )
                    }
                    KitButton(
                        FeatureContactsStrings.text("contacts.username.send", locale: locale),
                        action: { onAction(.sendUsername) },
                        kind: found.resolution.reachOpen ? .secondary : .primary,
                        enabled: !state.busy && !state.unknownMutation,
                        tag: "contacts-username-send"
                    )
                }
            }
            if !resolvedCurrent {
                KitButton(
                    FeatureContactsStrings.text(state.principal.hasPrefix("@") ? "contacts.username.lookup" : "contacts.add.send", locale: locale),
                    action: { onAction(.add) },
                    kind: .primary,
                    enabled: !state.busy && !state.unknownMutation && !state.lookingUp && !state.principal.isEmpty,
                    loading: state.busy || state.lookingUp,
                    tag: "contacts-add-send"
                )
            }
        case .strangers, .sent:
            Text(FeatureContactsStrings.text("contacts.strangers.replyNote", locale: locale)).rfFont(.caption)
            let requests = state.requests
            if requests.isEmpty && !state.loading { RFUnavailableView(title: FeatureContactsStrings.text("contacts.requests.empty.title", locale: locale), message: FeatureContactsStrings.text("contacts.requests.empty.message", locale: locale)) }
            ForEach(requests) { request in
                requestRow(request).background { pageTriggers(id: request.id, first: requests.first?.id, last: requests.last?.id) }
            }
            pagingFooter
        case .request(let id):
            if let request = state.selectedRequest, request.id == id { requestDetails(request) }
            else if !state.loading { Text(FeatureContactsStrings.text("contacts.request.missing", locale: locale)) }
        case .profile(let id):
            if let contact = state.selected, contact.id == id {
                HStack(spacing: theme.gap) {
                    KitAvatar(String(contact.displayName.prefix(1)), size: KitMetrics.avatar52, kind: .person, imageData: state.avatars[contact.id], tag: "contact-profile-avatar")
                    Text(untrusted: contact.displayName).rfFont(.page)
                    if contact.classification.isAIAgent { KitAIMarker(tag: "contact-ai") }
                }
                KitIdentifierText(contact.id).textSelection(.enabled)
                if contact.blocked { Label(FeatureContactsStrings.text("contacts.profile.blocked", locale: locale), systemImage: "hand.raised") }
                if !contact.blocked {
                    KitButton(FeatureContactsStrings.text("contacts.profile.message", locale: locale), action: { onAction(.message(contact)) }, kind: .primary, enabled: !state.busy, loading: state.busy, tag: "contact-message")
                    KitButton(FeatureContactsStrings.text("contacts.profile.call", locale: locale), action: { onAction(.call(contact)) }, kind: .secondary, enabled: !state.busy, tag: "contact-call")
                }
                IdentityEncryptionSection(panel: state.identity, showsSecurity: false, onReview: { onAction(.identityReview) })
                changeButtons(contact)
            } else if !state.loading { Text(FeatureContactsStrings.text("contacts.profile.missing", locale: locale)) }
        }
    }
    @ViewBuilder private func changeButtons(_ contact: ContactRecord) -> some View {
        let enabled = !state.busy && !state.unknownMutation
        if ContactsViewModel.allows(.unblock, contact: contact) {
            KitButton(FeatureContactsStrings.text("contacts.profile.unblock", locale: locale), action: { onAction(.requestChange(.unblock)) }, kind: .secondary, enabled: enabled, tag: "contact-unblock")
        }
        if ContactsViewModel.allows(.block, contact: contact) {
            KitButton(FeatureContactsStrings.text("contacts.profile.block", locale: locale), action: { onAction(.requestChange(.block)) }, kind: .secondary, enabled: enabled, tag: "contact-block")
        }
        if ContactsViewModel.allows(.remove, contact: contact) {
            KitButton(FeatureContactsStrings.text("contacts.profile.remove", locale: locale), action: { onAction(.requestChange(.remove)) }, kind: .destructive, enabled: enabled, tag: "contact-remove")
        }
    }
    private func requestRow(_ request: ContactRequestRecord) -> some View {
        KitRow(RFUntrustedText.clean(request.name), action: { onAction(.mode(.request(request.id))) }, value: request.direction == "outbound" ? FeatureContactsStrings.format("request.sentStatus", AppDataStrings.status(request.state, locale: locale), locale: locale) : RFUntrustedText.clean(request.preview ?? ""), tagLabel: AppDataStrings.status(request.state, locale: locale), aiMarker: request.classification.isAIAgent, tag: request.id)
    }
    private func requestDetails(_ request: ContactRequestRecord) -> some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            Label(FeatureContactsStrings.text("contacts.request.firstContact", locale: locale), systemImage: "exclamationmark.shield")
            Text(untrusted: request.name).rfFont(.body, weight: .semibold); KitIdentifierText(request.principal).textSelection(.enabled)
            if let preview = request.preview { Text(untrusted: preview, kind: .messageBody) }
            Text(AppDataStrings.status(request.state, locale: locale))
            if request.direction == "inbound" && request.state == "pending" {
                let actionsEnabled = !state.busy && !state.unknownMutation
                HStack(spacing: theme.gap) {
                    KitButton(FeatureContactsStrings.text("contacts.request.decline", locale: locale), action: { onAction(.requestDecision(request.id, .decline)) }, kind: .secondary, size: .compact, enabled: actionsEnabled, tag: "contacts-request-decline")
                    KitButton(FeatureContactsStrings.text("contacts.request.accept", locale: locale), action: { onAction(.requestDecision(request.id, .accept)) }, kind: .primary, size: .compact, enabled: actionsEnabled, tag: "contacts-request-accept")
                }
                KitButton(FeatureContactsStrings.text("contacts.request.block", locale: locale), action: { onAction(.requestDecision(request.id, .block)) }, kind: .destructive, size: .compact, enabled: actionsEnabled, tag: "contacts-request-block")
            }
        }
    }
}
