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
    #if canImport(UIKit) && canImport(AVFoundation)
    @State private var scannerPresented = false
    #endif
    public let state: ContactsState
    public let onAction: (ContactsAction) -> Void
    public init(state: ContactsState, onAction: @escaping (ContactsAction) -> Void) { self.state = state; self.onAction = onAction }
    /// Only the contact list pulls to refresh; the event stream keeps every page current.
    private var page: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(title, onBack: handleBack, actions: headerActions, tag: "contacts-header")
                if state.mode == .contacts {
                    scrolling.refreshable { onAction(.refresh) }
                } else {
                    scrolling
                }
            }
        }
    }
    private var headerActions: [KitHeaderAction] {
        guard state.mode == .contacts else { return [] }
        return [
            KitHeaderAction(icon: "qr-code", label: FeatureContactsStrings.text("contacts.myCard.title", locale: locale), tag: "contacts-my-card", action: { onAction(.mode(.myCard)) }),
            KitHeaderAction(icon: "scan-line", label: FeatureContactsStrings.text("contacts.add.scanQr", locale: locale), tag: "contacts-scan", action: {
                #if canImport(UIKit) && canImport(AVFoundation)
                scannerPresented = true
                #endif
            }),
            KitHeaderAction(icon: "user-plus", label: FeatureContactsStrings.text("contacts.add.action", locale: locale), tag: "contacts-add", action: { onAction(.mode(.add)) }),
        ]
    }
    private var showsInitialLoad: Bool {
        guard state.loading else { return false }
        switch state.mode {
        case .contacts: return state.contacts.isEmpty
        case .strangers, .sent: return state.requests.isEmpty
        case .profile: return state.selected == nil
        case .request: return state.selectedRequest == nil
        case .myCard: return state.ownCard == nil
        case .add: return false
        }
    }
    private var scrolling: some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
            if state.pendingMutation != nil {
                KitButton(FeatureContactsStrings.text("contacts.reconcile", locale: locale), action: { onAction(.retryPendingMutation) }, kind: .secondary, size: .compact, enabled: !state.busy, tag: "contacts-reconcile")
            }
            if showsInitialLoad { RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap) }
            content
            if let failure = state.failure {
                RFFailureView(
                    title: failure.title(locale: locale),
                    message: failure.message(locale: locale),
                    retry: myCardRetry(for: failure)
                )
            }
        }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
        .scrollDismissesKeyboard(.interactively)
    }
    private func myCardRetry(for failure: AppFailure) -> (() -> Void)? {
        guard state.mode == .myCard, state.ownCard == nil, !state.loading, !state.busy,
              failure != .sdkUnavailable, failure != .unsupported else {
            return nil
        }
        return { onAction(.refresh) }
    }
    public var body: some View {
        page
            .privacySensitive().rfHidesNavigationBar()
            .sheet(item: Binding(get: { state.pending }, set: { if $0 == nil { onAction(.cancelDecision) } })) { pending in
                RFPage {
                    VStack(spacing: 0) {
                        KitPageHeader(
                            FeatureContactsStrings.text("contacts.request.title", locale: locale),
                            tag: "contacts-decision-header"
                        )
                        ScrollView {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                KitSectionCard {
                                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                                        Text(untrusted: pending.request.name).rfFont(.body, weight: .semibold)
                                        KitIdentifierText(pending.request.principal, color: theme.secondary).textSelection(.enabled)
                                        Text(pending.action == .accept ? FeatureContactsStrings.text("contacts.decision.confirmAccept", locale: locale) : FeatureContactsStrings.text("contacts.decision.confirmOther", locale: locale))
                                            .foregroundStyle(theme.secondary)
                                    }
                                    .padding(theme.gap)
                                }
                                RFHostConfirmationActions(summary: FeatureContactsStrings.sentence("contacts.decision.summary", [.localized(AppDataStrings.status(pending.action.rawValue, locale: locale)), .untrusted(pending.request.name), .identifier(pending.request.principal)], locale: locale), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: pending.action != .accept, confirm: { onAction(.confirmDecision) }, cancel: { onAction(.cancelDecision) }).id(pending.id)
                                if state.busy { KitTipBar(FeatureContactsStrings.text("contacts.decision.applying", locale: locale), icon: "loader-circle", loading: true) }
                                if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                            }
                            .padding(theme.gap)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(state.busy)
            }
            .sheet(isPresented: Binding(get: { state.mode.isProfile && state.identity.showsSheet }, set: { if !$0 { onAction(.identityLater) } })) {
                IdentityChangeSheet(panel: state.identity, onAccept: { onAction(.identityAccept(anchor: $0)) }, onLater: { onAction(.identityLater) })
            }
            .sheet(item: Binding(get: { state.pendingChange }, set: { if $0 == nil { onAction(.cancelChange) } })) { pending in
                RFPage {
                    VStack(spacing: 0) {
                        KitPageHeader(
                            changeLabel(pending.change),
                            tag: "contacts-change-header"
                        )
                        ScrollView {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                KitSectionCard {
                                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                                        Text(untrusted: pending.contact.displayName).rfFont(.body, weight: .semibold)
                                        KitIdentifierText(pending.contact.id, color: theme.secondary).textSelection(.enabled)
                                        Text(FeatureContactsStrings.text("contacts.change.confirm." + pending.change.rawValue, locale: locale))
                                            .foregroundStyle(theme.secondary)
                                    }
                                    .padding(theme.gap)
                                }
                                RFHostConfirmationActions(summary: FeatureContactsStrings.sentence("contacts.decision.summary", [.localized(changeLabel(pending.change)), .untrusted(pending.contact.displayName), .identifier(pending.contact.id)], locale: locale), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: pending.change == .remove || pending.change == .block, confirm: { onAction(.confirmChange) }, cancel: { onAction(.cancelChange) }).id(pending.id)
                                if state.busy { KitTipBar(FeatureContactsStrings.text("contacts.change.applying", locale: locale), icon: "loader-circle", loading: true) }
                                if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                            }
                            .padding(theme.gap)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(state.busy)
            }
            #if canImport(UIKit) && canImport(AVFoundation)
            .fullScreenCover(isPresented: $scannerPresented) {
                ContactQrScannerSheet { parsed in
                    scannerPresented = false
                    if state.mode != .add { onAction(.mode(.add)) }
                    onAction(.principal(parsed))
                    onAction(.add)
                }
            }
            #endif
    }
    private func handleBack() {
        if state.mode == state.entryMode {
            dismiss()
            return
        }
        switch state.mode {
        case .add, .strangers, .sent, .myCard:
            onAction(.mode(state.entryMode))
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
        if state.loadingMore { KitSpinner(size: KitMetrics.iconAction, tint: theme.secondary).frame(maxWidth: .infinity).padding(theme.gap) }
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
            KitSearchField(value: Binding(get: { state.query }, set: { onAction(.filter($0)) }), placeholder: FeatureContactsStrings.text("contacts.filter.placeholder", locale: locale), tag: "contact-filter")
            KitSectionCard {
                KitRow(FeatureContactsStrings.text("contacts.strangers.title", locale: locale), action: { onAction(.mode(.strangers)) }, icon: "user-round", tag: "contacts-strangers")
                KitRow(FeatureContactsStrings.text("contacts.sent.title", locale: locale), action: { onAction(.mode(.sent)) }, icon: "forward", tag: "contacts-sent")
            }
            let rows = state.contacts
            if rows.isEmpty && !state.loading {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "users")
                    Text(FeatureContactsStrings.text("contacts.empty.title", locale: locale)).rfFont(.body, weight: .semibold)
                    Text(FeatureContactsStrings.text("contacts.empty.message", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, theme.gap)
            } else if !rows.isEmpty {
                KitSectionCard {
                    ForEach(rows) { contact in
                        let pendingStatus = contact.isPendingOutgoingRequest ? AppDataStrings.status("pending", locale: locale) : ""
                        let rowPreview = contact.isPendingOutgoingRequest
                            ? FeatureContactsStrings.format("request.sentStatus", pendingStatus, locale: locale)
                            : Self.listSubtitle(contact)
                        KitConversationRow(contact.displayName, preview: rowPreview, time: pendingStatus, aiMarker: contact.classification.isAIAgent, tag: contact.id, action: { onAction(.mode(.profile(contact.id))) }) {
                            KitAvatar(String(contact.displayName.prefix(1)), size: 44, kind: contact.classification.isAIAgent ? .agent : .person, imageData: state.avatars[contact.id], tag: contact.id + "-avatar")
                        }
                        .background { pageTriggers(id: contact.id, first: rows.first?.id, last: rows.last?.id) }
                    }
                }
            }
            pagingFooter
        case .myCard:
            if let card = state.ownCard {
                MyContactCardView(
                    card: card,
                    displayName: state.ownDisplayName,
                    username: state.ownUsername,
                    onScan: {
                        #if canImport(UIKit) && canImport(AVFoundation)
                        scannerPresented = true
                        #endif
                    }
                )
            }
        case .add:
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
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
                    let resolvedCurrent = state.usernameLookup?.text == state.principal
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
                }
                .padding(theme.gap)
            }
            KitSectionCard {
                KitRow(
                    FeatureContactsStrings.text("contacts.add.scanQr", locale: locale),
                    action: {
                        #if canImport(UIKit) && canImport(AVFoundation)
                        scannerPresented = true
                        #endif
                    },
                    icon: "scan-line",
                    enabled: !state.busy && !state.unknownMutation,
                    tag: "contacts-add-scan"
                )
            }
            if state.lookingUp { KitTipBar(FeatureContactsStrings.text("contacts.username.lookingUp", locale: locale), icon: "loader-circle", loading: true) }
            if let found = state.usernameLookup, found.text == state.principal {
                // The result card: what the directory holds for the name. Sending targets only this text.
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        HStack(spacing: theme.gap) {
                            KitAvatar(String((found.resolution.displayName ?? found.text.trimmingCharacters(in: CharacterSet(charactersIn: "@"))).prefix(1)), size: 44, kind: .person)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(FeatureContactsStrings.format("contacts.username.found", found.text.hasPrefix("@") ? String(found.text.dropFirst()) : found.text, locale: locale)).rfFont(.body, weight: .semibold)
                                if let name = found.resolution.displayName { Text(untrusted: name).rfFont(.caption).foregroundStyle(theme.secondary) }
                            }
                        }
                        if let bio = found.resolution.bio { Text(untrusted: bio).rfFont(.caption).foregroundStyle(theme.secondary) }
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
                    .padding(theme.gap)
                }
            }
        case .strangers, .sent:
            KitTipBar(FeatureContactsStrings.text("contacts.strangers.replyNote", locale: locale), icon: "info")
            let requests = state.requests
            if requests.isEmpty && !state.loading {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "mail")
                    Text(FeatureContactsStrings.text("contacts.requests.empty.title", locale: locale)).rfFont(.body, weight: .semibold)
                    Text(FeatureContactsStrings.text("contacts.requests.empty.message", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, theme.gap)
            } else if !requests.isEmpty {
                KitSectionCard {
                    ForEach(requests) { request in
                        requestRow(request).background { pageTriggers(id: request.id, first: requests.first?.id, last: requests.last?.id) }
                    }
                }
            }
            pagingFooter
        case .request(let id):
            if let request = state.selectedRequest, request.id == id { requestDetails(request) }
            else if !state.loading {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "mail")
                    Text(FeatureContactsStrings.text("contacts.request.missing", locale: locale)).foregroundStyle(theme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
            }
        case .profile(let id):
            if let contact = state.selected, contact.id == id {
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        HStack(spacing: theme.gap) {
                            KitAvatar(String(contact.displayName.prefix(1)), size: KitMetrics.avatar52, kind: contact.classification.isAIAgent ? .agent : .person, imageData: state.avatars[contact.id], tag: "contact-profile-avatar")
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(untrusted: contact.displayName).rfFont(.page, weight: .semibold)
                                    if contact.classification.isAIAgent { KitAIMarker(tag: "contact-ai") }
                                }
                                if contact.isPendingOutgoingRequest {
                                    Text(FeatureContactsStrings.format("request.sentStatus", AppDataStrings.status("pending", locale: locale), locale: locale))
                                        .rfFont(.caption)
                                        .foregroundStyle(theme.secondary)
                                        .accessibilityIdentifier("contact-pending-badge")
                                }
                                KitIdentifierText(contact.id, color: theme.secondary).textSelection(.enabled)
                            }
                        }
                        if !contact.blocked {
                            let canCommunicate = !state.busy && !contact.isPendingOutgoingRequest
                            HStack(spacing: theme.gap) {
                                KitButton(FeatureContactsStrings.text("contacts.profile.message", locale: locale), action: { onAction(.message(contact)) }, kind: .primary, enabled: canCommunicate, loading: state.busy && !contact.isPendingOutgoingRequest, tag: "contact-message")
                                KitButton(FeatureContactsStrings.text("contacts.profile.call", locale: locale), action: { onAction(.call(contact)) }, kind: .secondary, enabled: canCommunicate, tag: "contact-call")
                            }
                        }
                    }
                    .padding(theme.gap)
                }
                if contact.blocked {
                    KitTipBar(FeatureContactsStrings.text("contacts.profile.blocked", locale: locale), icon: "ban", tag: "contact-blocked-notice")
                } else if contact.isPendingOutgoingRequest {
                    KitTipBar(FeatureContactsStrings.text("contacts.profile.requestPending", locale: locale), icon: "clock-3", tag: "contact-pending-notice")
                }
                IdentityEncryptionSection(panel: state.identity, showsSecurity: false, onReview: { onAction(.identityReview) })
                changeButtons(contact)
            } else if !state.loading {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "user-round")
                    Text(FeatureContactsStrings.text("contacts.profile.missing", locale: locale)).foregroundStyle(theme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
            }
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
        let name = RFUntrustedText.clean(request.name)
        let preview = request.direction == "outbound" ? FeatureContactsStrings.format("request.sentStatus", AppDataStrings.status(request.state, locale: locale), locale: locale) : RFUntrustedText.clean(request.preview ?? "")
        return KitConversationRow(name, preview: preview, time: AppDataStrings.status(request.state, locale: locale), aiMarker: request.classification.isAIAgent, tag: request.id, action: { onAction(.mode(.request(request.id))) }) {
            KitAvatar(String(name.prefix(1)), size: 44, kind: request.classification.isAIAgent ? .agent : .person)
        }
    }
    private func requestDetails(_ request: ContactRequestRecord) -> some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            KitTipBar(FeatureContactsStrings.text("contacts.request.firstContact", locale: locale), icon: "shield-alert", tag: "contacts-request-first-contact")
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    HStack(spacing: theme.gap) {
                        KitAvatar(String(RFUntrustedText.clean(request.name).prefix(1)), size: 48, kind: request.classification.isAIAgent ? .agent : .person)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(untrusted: request.name).rfFont(.body, weight: .semibold)
                                if request.classification.isAIAgent { KitAIMarker() }
                            }
                            Text(AppDataStrings.status(request.state, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                        }
                    }
                    KitIdentifierText(request.principal, color: theme.secondary).textSelection(.enabled)
                    if let preview = request.preview, !preview.isEmpty {
                        Text(untrusted: preview, kind: .messageBody)
                    }
                }
                .padding(theme.gap)
            }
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
