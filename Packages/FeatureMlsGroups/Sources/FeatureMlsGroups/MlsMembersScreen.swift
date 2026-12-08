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
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 36
    public init(model: MlsGroupModel) { self.model = model }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureMlsGroupsStrings.text("group.members.title", locale: locale), onBack: { dismiss() }, tag: "mls-members-header")
            KitSearchField(value: $model.search, placeholder: FeatureMlsGroupsStrings.text("group.members.search", locale: locale), tag: "mls-members-search").padding(.horizontal, theme.gap)
            if model.members.loadingAll && !model.search.isEmpty {
                Text(FeatureMlsGroupsStrings.format("group.members.loadingAll", model.members.rows.count, model.info?.members ?? model.members.rows.count, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap).accessibilityIdentifier("mls-members-progress")
            }
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                if let notice = model.admin.notice, !noticeIsAtRow(notice) { noticeView(notice, id: "mls-member-error") }
                if let until = model.admin.pacedUntil { Text(MlsChatText.error(.paced(retryAt: until), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-member-paced") }
                else if model.admin.busy != nil, model.isAdmin { Text(FeatureMlsGroupsStrings.text("group.member.action.busy", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-member-busy") }
            }.padding(.horizontal, theme.gap).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
                ForEach(sections, id: \.0) { section in
                    Text(FeatureMlsGroupsStrings.text(section.0, locale: locale)).rfFont(.caption, weight: .semibold).foregroundStyle(theme.secondary).padding(.top, theme.gap)
                    ForEach(section.1) { member in row(member).onAppear { model.memberAppeared(member.anchor) } }
                }
                if model.filteredMembers.isEmpty, model.members.phase == .done, !model.members.loadingAll { Text(FeatureMlsGroupsStrings.text("group.members.noResults", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary) }
                switch model.members.phase {
                case .loading: ProgressView().frame(maxWidth: .infinity)
                case .pageError:
                    HStack(spacing: theme.gap) {
                        Text(FeatureMlsGroupsStrings.text("group.members.pageError", locale: locale)).rfFont(.caption).foregroundStyle(theme.danger)
                        Button(FeatureMlsGroupsStrings.text("group.list.retry", locale: locale)) { model.retryMembers() }.rfFont(.caption).accessibilityIdentifier("mls-members-retry")
                    }.accessibilityIdentifier("mls-members-error")
                default: EmptyView()
                }
            }.padding(.horizontal, theme.gap) }.accessibilityIdentifier("mls-members-list")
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
    }
    /// A refusal that names a member shows under that member's row; any other shows above the list.
    private func noticeIsAtRow(_ notice: MlsAdminNotice) -> Bool {
        if case .member(let anchor)? = notice.target { return model.members.rows.contains { $0.anchor == anchor } }
        return false
    }
    private func noticeView(_ notice: MlsAdminNotice, id: String) -> some View {
        HStack(spacing: theme.gap / 2) {
            Text(MlsChatText.error(notice.error, locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier(id)
            Button(FeatureMlsGroupsStrings.text("group.common.close", locale: locale)) { model.clearNotice() }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-member-error-close")
        }
    }
    private var sections: [(String, [MlsMemberRow])] {
        let rows = model.filteredMembers
        let parts: [(String, [MlsMemberRow])] = [("group.members.section.owner", rows.filter { $0.role == .owner }), ("group.members.section.admins", rows.filter { $0.role == .admin }), ("group.members.section.members", rows.filter { $0.role != .owner && $0.role != .admin })]
        return parts.filter { !$0.1.isEmpty }
    }
    /// The rows in the order they show (owner, admins, members): the menu id is the position in it.
    private var shownOrder: [MlsMemberRow] { sections.flatMap(\.1) }
    private func row(_ member: MlsMemberRow) -> some View {
        VStack(alignment: .leading, spacing: theme.gap / 2) {
            memberLine(member)
            if let notice = model.admin.notice, case .member(let anchor)? = notice.target, anchor == member.anchor { noticeView(notice, id: "mls-member-error-row") }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func memberLine(_ member: MlsMemberRow) -> some View {
        HStack(spacing: theme.gap) {
            KitAvatar(String(MlsChatText.displayName(MlsAuthor(anchor: member.anchor, display: member.display, isMe: member.isMe), locale: locale).prefix(1)), size: avatarSize, kind: member.aiFlag ? .agent : .person)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: theme.gap / 2) {
                    if member.isMe { Text(FeatureChatStrings.text("group.members.you", locale: locale)).rfFont(.body) }
                    else if let display = member.display, !display.isEmpty { Text(untrusted: display).rfFont(.body) }
                    else { Text(FeatureChatStrings.text("group.member.unnamed", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary) }
                    if member.aiFlag { KitAIMarker(tag: "mls-member-ai") }
                }
                Text(FeatureMlsGroupsStrings.format("group.members.devices", member.devices, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 0)
            if member.aiFlag, model.isAdmin, model.readOnly == nil {
                Button(FeatureMlsGroupsStrings.text("group.agent.reset.button", locale: locale)) { resetAgentTarget = member }
                    .rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-agent-reset-" + member.anchor)
            }
            if let index = shownOrder.firstIndex(where: { $0.anchor == member.anchor }) { MlsMemberMenu(member: member, index: index, model: model) { confirmation = $0 } }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain)
    }
}
