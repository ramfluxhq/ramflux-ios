// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization
public struct AgentsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public let state: AgentsState
    public let onAction: (AgentsAction) -> Void
    public init(state: AgentsState, onAction: @escaping (AgentsAction) -> Void) { self.state = state; self.onAction = onAction }
    private func copy(_ key: String) -> String { FeatureAgentsStrings.text("agents." + key, locale: locale) }
    private var showingDirectory: Bool { state.failure == nil && !state.loading && !state.entries.isEmpty }
    public var body: some View {
        RFPage {
            switch state.mode {
            case .directory: directory
            case .profile(let id): detail(id, editing: false)
            case .edit(let id): detail(id, editing: true)
            }
        }
        .rfHidesNavigationBar()
        .privacySensitive()
        .sheet(isPresented: Binding(get: { state.confirmingDelete || state.confirmingEdit }, set: { if !$0 { onAction(.cancelConfirmation) } })) {
            RFPage {
                VStack(spacing: 0) {
                    KitPageHeader(copy(state.confirmingDelete ? "remove" : "edit"), tag: "agent-confirm-header")
                    ScrollView {
                        VStack(alignment: .leading, spacing: theme.gap) {
                            KitSectionCard {
                                Text(copy(state.confirmingDelete ? "remove.confirm" : "edit.confirm"))
                                    .foregroundStyle(theme.secondary)
                                    .padding(theme.gap)
                            }
                            if state.confirmingDelete {
                                KitButton(copy("remove"), action: { onAction(.confirmDelete) }, kind: .destructive, enabled: !state.busy, loading: state.busy, tag: "agent-confirm-remove")
                            }
                            if state.confirmingEdit {
                                KitButton(copy("save"), action: { onAction(.confirmSave) }, kind: .primary, enabled: !state.busy, loading: state.busy, tag: "agent-confirm-save")
                            }
                            KitButton(copy("cancel"), action: { onAction(.cancelConfirmation) }, kind: .secondary, enabled: !state.busy, tag: "agent-confirm-cancel")
                        }
                        .padding(theme.gap)
                    }
                }
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
    private var directory: some View {
        VStack(spacing: 0) {
            KitPageHeader(AppTab.agents.title(locale: locale), large: true, tag: "agents-header")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.gap) {
                    if state.loading && state.entries.isEmpty { RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap) }
                    if let failure = state.failure {
                        RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) { onAction(.retry) }
                            .padding(.horizontal, theme.gap)
                    }
                    if let creation = state.creation { creationCard(creation).padding(.horizontal, theme.gap) }
                    if showingDirectory || !state.query.isEmpty {
                        KitSearchField(value: Binding(get: { state.query }, set: { onAction(.query($0)) }), placeholder: copy("search"), tag: "agents-search")
                            .padding(.horizontal, theme.gap)
                        if state.entries.isEmpty {
                            searchMiss.padding(.horizontal, theme.gap)
                        } else {
                            KitSectionCard {
                                ForEach(state.entries) { entry in
                                    KitConversationRow(entry.name, preview: entry.detail, time: "", tag: "agent-" + entry.id, action: { onAction(.mode(.profile(entry.id))) }) {
                                        KitAvatar("", size: 44, kind: .agent, icon: entry.icon, tag: entry.id + "-avatar")
                                    }
                                    .contextMenu { Button(copy("message")) { onAction(.chat(entry.id)) } }
                                    .onAppear { if entry.id == state.entries.last?.id && state.canLoadMore { onAction(.loadMore) } }
                                }
                            }
                            .padding(.horizontal, theme.gap)
                            if state.loadingMore { KitSpinner(size: KitMetrics.iconAction, tint: theme.secondary).frame(maxWidth: .infinity).padding(theme.gap) }
                            Text(copy("directory.note")).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap).padding(.top, 4)
                        }
                    } else if state.failure == nil && !state.loading {
                        KitTipBar(copy("desktop"), icon: "info", tag: "agents-desktop").padding(.horizontal, theme.gap)
                        noAgents.padding(.horizontal, theme.gap)
                    }
                }
                .padding(.vertical, theme.gap)
                .frame(maxWidth: theme.column_max, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
    private func detail(_ id: String, editing: Bool) -> some View {
        VStack(spacing: 0) {
            KitPageHeader(copy(editing ? "edit" : "profile"), onBack: { onAction(.mode(editing ? .profile(id) : .directory)) }, tag: "agent-header")
            ScrollView {
                VStack(alignment: .leading, spacing: theme.gap) {
                    if state.loading && state.selected == nil { RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap) }
                    if let agent = state.selected, agent.id == id {
                        if editing {
                            KitSectionCard {
                                VStack(alignment: .leading, spacing: theme.gap) {
                                    KitTextField(value: Binding(get: { state.draft.name }, set: { onAction(.draftName($0)) }), label: copy("name"), tag: "agent-name")
                                    KitTextField(value: Binding(get: { state.draft.responsibility }, set: { onAction(.draftResponsibility($0)) }), label: copy("goal"), tag: "agent-responsibility")
                                    KitButton(copy("save"), action: { onAction(.save) }, enabled: !state.busy, loading: state.busy, tag: "agent-save")
                                }
                                .padding(theme.gap)
                            }
                        } else {
                            KitSectionCard {
                                VStack(alignment: .leading, spacing: theme.gap) {
                                    HStack(spacing: 12) {
                                        KitAvatar("", size: 52, kind: .agent, icon: KitAgentIcon.name(agent.persona.avatar), tag: "agent-avatar")
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(untrusted: agent.persona.name.isEmpty ? agent.id : agent.persona.name).rfFont(.page, weight: .semibold)
                                            KitIdentifierText(agent.id, color: theme.secondary, tag: "agent-anchor").textSelection(.enabled)
                                        }
                                    }
                                    if !agent.persona.responsibility.isEmpty {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(copy("goal")).rfFont(.caption).foregroundStyle(theme.secondary)
                                            Text(untrusted: agent.persona.responsibility, kind: .messageBody)
                                        }
                                    }
                                    HStack(spacing: theme.gap) {
                                        KitButton(copy("message"), action: { onAction(.chat(agent.id)) }, enabled: !state.loading, tag: "agent-chat")
                                        KitButton(copy("edit"), action: { onAction(.mode(.edit(agent.id))) }, kind: .secondary, enabled: !state.busy, tag: "agent-edit")
                                    }
                                }
                                .padding(theme.gap)
                            }
                            KitSectionCard(copy("access")) {
                                KitKeyValueRow(copy("access.dm"), value: AppDataStrings.status(agent.access.dm, locale: locale), tag: "agent-access-dm")
                                KitKeyValueRow(copy("access.groups"), value: AppDataStrings.status(agent.access.groupInviters, locale: locale), hairline: false, tag: "agent-access-groups")
                            }
                            KitButton(copy("remove"), action: { onAction(.delete) }, kind: .destructive, enabled: !state.busy, tag: "agent-remove")
                        }
                    }
                    if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                }
                .padding(theme.gap)
                .frame(maxWidth: theme.column_max, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
    private func creationCard(_ creation: AgentCreationRequest) -> some View {
        KitSectionCard(copy("creation.title")) {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(copy("creation.message")).rfFont(.caption).foregroundStyle(theme.secondary)
                KitIdentifierText(creation.id, color: theme.secondary, tag: "agent-creation-id")
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.vertical, KitMetrics.summaryGap)
            if let expires = creation.expiresAt {
                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                KitKeyValueRow(
                    copy("creation.expires"),
                    value: Date(timeIntervalSince1970: TimeInterval(expires > 100_000_000_000 ? expires / 1000 : expires)).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)),
                    hairline: false
                )
            }
            VStack(alignment: .leading, spacing: theme.gap) {
                if state.busy {
                    KitTipBar(copy("creation.submitting"), icon: "loader-circle", loading: true)
                }
                RFHostConfirmationActions(
                    summary: copy("creation.confirm.summary"),
                    confirmLabel: copy("creation.approve"),
                    cancelLabel: copy("creation.decline"),
                    enabled: !state.busy && !creation.requestHash.isEmpty,
                    cancelEnabled: !state.busy && !creation.requestHash.isEmpty,
                    grantsAuthority: true,
                    confirmTag: "agent-creation-approve-hit",
                    cancelTag: "agent-creation-decline-hit",
                    confirm: { onAction(.decideCreation(approved: true)) },
                    cancel: { onAction(.decideCreation(approved: false)) }
                )
                .id(creation.id + ":" + creation.requestHash)
            }
            .padding(theme.gap)
        }
    }
    private var noAgents: some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            KitStatusHero(icon: "bot", tag: "agents-none")
            Text(copy("none.title")).rfFont(.body, weight: .semibold)
            Text(copy("none.message")).rfFont(.caption).foregroundStyle(theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
    private var searchMiss: some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            KitStatusHero(icon: "search-x", tag: "agents-empty")
            Text(copy("empty.title")).rfFont(.body, weight: .semibold)
            Text(copy("empty.message")).rfFont(.caption).foregroundStyle(theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
