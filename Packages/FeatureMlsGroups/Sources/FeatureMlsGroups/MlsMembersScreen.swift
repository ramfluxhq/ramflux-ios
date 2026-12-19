// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// Members: a lazy list that pages in 20 rows before the end, role headers, the AI marker from `ai_flag`, "You", "Member"
/// for a null name, devices, an error row with "Try again" (the only retry), and search with a progress line.
public struct MlsMembersScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MlsGroupModel
    @State private var confirmation: MlsAdminConfirmation?
    @State private var resetAgentTarget: MlsMemberRow?
    @State private var pendingLocalMute: MlsMemberRow?
    private let muteStore: MlsLocalMemberMuteStore = .shared
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 36
    public init(model: MlsGroupModel) { self.model = model }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureMlsGroupsStrings.text("group.members.title", locale: locale), onBack: { dismiss() }, tag: "mls-members-header")
            KitSearchField(value: $model.search, placeholder: FeatureMlsGroupsStrings.text("group.members.search", locale: locale), tag: "mls-members-search")
                .padding(.horizontal, theme.gap)
                .padding(.vertical, theme.gap / 2)
            if model.members.loadingAll && !model.search.isEmpty {
                Text(FeatureMlsGroupsStrings.format("group.members.loadingAll", model.members.rows.count, model.info?.members ?? model.members.rows.count, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap).accessibilityIdentifier("mls-members-progress")
            }
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                if let notice = model.admin.notice, !noticeIsAtRow(notice) { noticeView(notice, id: "mls-member-error") }
                if let until = model.admin.pacedUntil { KitTipBar(MlsChatText.error(.paced(retryAt: until), locale: locale), icon: "clock-3", tag: "mls-member-paced") }
                else if model.admin.busy != nil, model.isAdmin { KitTipBar(FeatureMlsGroupsStrings.text("group.member.action.busy", locale: locale), icon: "info", loading: true, tag: "mls-member-busy") }
            }.padding(.horizontal, theme.gap).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
                ForEach(sections, id: \.0) { section in
                    KitSectionCard(FeatureMlsGroupsStrings.text(section.0, locale: locale)) {
                        ForEach(Array(section.1.enumerated()), id: \.element.id) { idx, member in
                            row(member, hairline: idx < section.1.count - 1)
                                .onAppear { model.memberAppeared(member.anchor) }
                        }
                    }
                }
                if model.filteredMembers.isEmpty, model.members.phase == .done, !model.members.loadingAll {
                    VStack(spacing: theme.gap) {
                        KitStatusHero(icon: "users")
                        Text(FeatureMlsGroupsStrings.text("group.members.noResults", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                }
                switch model.members.phase {
                case .loading:
                    if model.members.rows.isEmpty { RFLoadingView() } else { KitSpinner(size: KitMetrics.iconAction, tint: theme.secondary).frame(maxWidth: .infinity).padding(theme.gap) }
                case .pageError:
                    KitTipBar(FeatureMlsGroupsStrings.text("group.members.pageError", locale: locale), icon: "circle-alert", action: FeatureMlsGroupsStrings.text("group.list.retry", locale: locale), onAction: { model.retryMembers() }, tag: "mls-members-error")
                default: EmptyView()
                }
            }.padding(theme.gap) }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("mls-members-list")
        } }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.openMembers() }
        .onDisappear { model.stop() }
        .onChange(of: model.search) { _, _ in model.searchChanged() }
        .mlsAdminConfirm($confirmation) { model.perform($0) }
        .sheet(item: $resetAgentTarget) { agent in
            MlsAgentResetSheet(
                agentName: agent.display ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale),
                onConfirm: { model.resetGroupAgent(agent.anchor); resetAgentTarget = nil },
                onCancel: { resetAgentTarget = nil }
            )
        }
        .confirmationDialog(
            FeatureMlsGroupsStrings.text("group.member.muteLocal.confirm.title", locale: locale),
            isPresented: Binding(get: { pendingLocalMute != nil }, set: { if !$0 { pendingLocalMute = nil } }),
            titleVisibility: .visible
        ) {
            Button(FeatureMlsGroupsStrings.text("group.member.action.muteLocal", locale: locale), role: .destructive) {
                if let target = pendingLocalMute {
                    muteStore.setMuted(true, groupID: model.groupID, anchor: target.anchor)
                }
                pendingLocalMute = nil
            }
            Button(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), role: .cancel) {
                pendingLocalMute = nil
            }
        } message: {
            Text(FeatureMlsGroupsStrings.text("group.member.muteLocal.confirm.body", locale: locale))
        }
    }
    /// A refusal that names a member shows under that member's row; any other shows above the list.
    private func noticeIsAtRow(_ notice: MlsAdminNotice) -> Bool {
        if case .member(let anchor)? = notice.target { return model.members.rows.contains { $0.anchor == anchor } }
        return false
    }
    private func noticeView(_ notice: MlsAdminNotice, id: String) -> some View {
        KitTipBar(MlsChatText.error(notice.error, locale: locale), icon: "circle-alert", action: FeatureMlsGroupsStrings.text("group.common.close", locale: locale), onAction: { model.clearNotice() }, tag: id)
    }
    private var sections: [(String, [MlsMemberRow])] {
        let rows = model.filteredMembers
        let parts: [(String, [MlsMemberRow])] = [("group.members.section.owner", rows.filter { $0.role == .owner }), ("group.members.section.admins", rows.filter { $0.role == .admin }), ("group.members.section.members", rows.filter { $0.role != .owner && $0.role != .admin })]
        return parts.filter { !$0.1.isEmpty }
    }
    /// The rows in the order they show (owner, admins, members): the menu id is the position in it.
    private var shownOrder: [MlsMemberRow] { sections.flatMap(\.1) }
    private func row(_ member: MlsMemberRow, hairline: Bool) -> some View {
        VStack(alignment: .leading, spacing: theme.gap / 2) {
            memberLine(member)
            if let notice = model.admin.notice, case .member(let anchor)? = notice.target, anchor == member.anchor {
                noticeView(notice, id: "mls-member-error-row")
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.bottom, KitMetrics.summaryGap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if hairline { Rectangle().fill(theme.line).frame(height: KitMetrics.hairline) }
        }
    }
    private func memberLine(_ member: MlsMemberRow) -> some View {
        HStack(spacing: theme.gap) {
            KitAvatar(String(MlsChatText.displayName(MlsAuthor(anchor: member.anchor, display: member.display, isMe: member.isMe), locale: locale).prefix(1)), size: avatarSize, kind: member.aiFlag ? .agent : .person)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: theme.gap / 2) {
                    if member.isMe { Text(FeatureChatStrings.text("group.members.you", locale: locale)).rfFont(.body, weight: .medium) }
                    else if let display = member.display, !display.isEmpty { Text(untrusted: display).rfFont(.body, weight: .medium) }
                    else { Text(FeatureChatStrings.text("group.member.unnamed", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary) }
                    if member.aiFlag { KitAIMarker(tag: "mls-member-ai") }
                    if !member.isMe, muteStore.isMuted(groupID: model.groupID, anchor: member.anchor) {
                        Text(FeatureMlsGroupsStrings.text("group.member.mutedBadge", locale: locale))
                            .rfFont(.caption)
                            .foregroundStyle(theme.secondary)
                            .accessibilityIdentifier("mls-member-muted-badge")
                    }
                }
                Text(FeatureMlsGroupsStrings.format("group.members.devices", member.devices, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 0)
            if member.aiFlag, model.isAdmin, model.readOnly == nil {
                KitButton(FeatureMlsGroupsStrings.text("group.agent.reset.button", locale: locale), action: { resetAgentTarget = member }, kind: .secondary, size: .compact, tag: "mls-agent-reset-" + member.anchor)
            }
            if let index = shownOrder.firstIndex(where: { $0.anchor == member.anchor }) {
                MlsMemberMenu(member: member, index: index, model: model, muteStore: muteStore, onPick: { confirmation = $0 }) { target, mute in
                    if mute {
                        pendingLocalMute = target
                    } else {
                        muteStore.setMuted(false, groupID: model.groupID, anchor: target.anchor)
                    }
                }
            }
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, KitMetrics.summaryGap)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
