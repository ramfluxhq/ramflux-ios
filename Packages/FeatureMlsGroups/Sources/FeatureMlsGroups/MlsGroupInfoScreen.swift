// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Group info: name, counts, the `host_ip_visible` row, approval, the warning rows and the admission hint, the per-device push
/// picker, the invites entry with the commit quota line, the requests and settings entries (owner and admins), the members
/// entry, Refresh and Leave (confirmed). The invite entry shows for every member (r4 item 9).
public struct MlsGroupInfoScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupModel
    let onMembers: () -> Void
    let onInvites: () -> Void
    let onRequests: () -> Void
    let onSettings: () -> Void
    let onBans: () -> Void
    let onTransferOwner: () -> Void
    @State private var confirmLeave = false
    @State private var showOwnerLeave = false
    @State private var showDissolve = false
    #if canImport(PhotosUI)
    @State private var avatarPickerItem: PhotosPickerItem?
    @State private var pickingAvatar = false
    #endif
    private var avatarWorking: Bool {
        #if canImport(PhotosUI)
        return pickingAvatar || model.avatarBusy
        #else
        return model.avatarBusy
        #endif
    }
    public init(model: MlsGroupModel, onMembers: @escaping () -> Void, onInvites: @escaping () -> Void, onRequests: @escaping () -> Void = {}, onSettings: @escaping () -> Void = {}, onBans: @escaping () -> Void = {}, onTransferOwner: @escaping () -> Void = {}) {
        self.model = model; self.onMembers = onMembers; self.onInvites = onInvites; self.onRequests = onRequests; self.onSettings = onSettings; self.onBans = onBans; self.onTransferOwner = onTransferOwner
    }
    /// Title and value for the Group Info approval row, ensuring the value never repeats the row's label.
    public static func approvalRowTexts(approval: Bool, locale: Locale) -> (title: String, value: String) {
        (
            title: FeatureMlsGroupsStrings.text("group.settings.approval", locale: locale),
            value: FeatureMlsGroupsStrings.text(approval ? "group.info.approvalOn" : "group.info.approvalOff", locale: locale)
        )
    }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureMlsGroupsStrings.text("group.info.title", locale: locale), onBack: { dismiss() }, tag: "mls-info-header")
            ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
            if let info = model.info {
                // Hero Card: group avatar, title, member/agent summary & admin avatar controls
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        HStack(spacing: theme.gap) {
                            groupAvatarView(name: info.name)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(untrusted: info.name).rfFont(.page, weight: .semibold).lineLimit(2).accessibilityIdentifier("mls-info-name")
                                HStack(spacing: theme.gap / 2) {
                                    Text(FeatureMlsGroupsStrings.format("group.info.members", info.members, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                                    if info.agents > 0 {
                                        KitAIMarker(tag: "mls-info-ai")
                                        Text(FeatureMlsGroupsStrings.format("group.info.agents", info.agents, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if model.isAdmin, model.readOnly == nil {
                            HStack(spacing: theme.gap) {
                                #if canImport(PhotosUI)
                                PhotosPicker(selection: $avatarPickerItem, matching: .images) {
                                    MlsAvatarChangeLabel()
                                }
                                .buttonStyle(.plain)
                                .disabled(avatarWorking)
                                .accessibilityIdentifier("mls-avatar-change")
                                #endif
                                if model.avatarPath != nil || model.avatarData != nil {
                                    KitButton(FeatureMlsGroupsStrings.text("group.avatar.remove", locale: locale), action: { model.clearAvatar() }, kind: .destructive, size: .compact, enabled: !avatarWorking, loading: model.avatarBusy, tag: "mls-avatar-clear")
                                }
                                if avatarWorking {
                                    KitSpinner(size: KitMetrics.iconInfo, tint: theme.secondary, tag: "mls-avatar-progress")
                                }
                            }
                        }
                    }
                    .padding(theme.gap)
                }
                if let error = model.avatarError {
                    KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-avatar-error")
                }
                if info.isSyncing {
                    KitTipBar(FeatureMlsGroupsStrings.text("group.readiness.syncing", locale: locale), icon: "info", tag: "mls-info-syncing")
                }
                if !model.admin.warningRows.isEmpty {
                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                        Text(FeatureMlsGroupsStrings.text("group.info.warnings", locale: locale)).rfFont(.caption, weight: .semibold).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap).accessibilityAddTraits(.isHeader).accessibilityIdentifier("mls-info-warnings-header")
                        ForEach(Array(model.admin.warningRows.enumerated()), id: \.offset) { _, code in warningRow(code) }
                    }
                }
                if let host = info.visibleHost {
                    KitTipBar(FeatureMlsGroupsStrings.sentence("group.warning.hostIpVisible", [.untrusted(host)], locale: locale), icon: "info", tag: "mls-info-host-ip")
                }
                // Details & Navigation Card
                KitSectionCard(
                    footer: MlsPrivacyRule.showsInfo(info.privacyDelay) ? MlsChatText.privacyInfo(locale: locale) : nil
                ) {
                    let approvalRow = Self.approvalRowTexts(approval: info.approval, locale: locale)
                    KitKeyValueRow(
                        approvalRow.title,
                        value: approvalRow.value,
                        icon: "shield"
                    )
                    KitRow(FeatureMlsGroupsStrings.text("group.info.membersEntry", locale: locale), action: onMembers, icon: "users", value: String(info.members), tag: "mls-info-members")
                    if model.readOnly == nil && model.canInvite {
                        KitRow(FeatureMlsGroupsStrings.text("group.invite.title", locale: locale), action: onInvites, icon: "link", tag: "mls-info-invites")
                    }
                    if model.showsRequestsEntry {
                        requestsEntry
                    }
                    if model.showsSettings {
                        KitRow(FeatureMlsGroupsStrings.text("group.info.settingsEntry", locale: locale), action: onSettings, icon: "sliders-horizontal", tag: "mls-settings-entry")
                    }
                    if model.isAdmin && model.readOnly == nil {
                        KitRow(FeatureMlsGroupsStrings.text("group.bans.title", locale: locale), action: onBans, icon: "ban", tag: "mls-bans-entry")
                    }
                    if model.isOwner && model.readOnly == nil {
                        KitRow(FeatureMlsGroupsStrings.text("group.transfer.title", locale: locale), action: onTransferOwner, icon: "user-cog", tag: "mls-transfer-entry")
                    }
                }
                if model.readOnly == nil, model.canInvite, let quota = info.commitQuota, MlsQuotaRule.shows(quota) {
                    Text(MlsChatText.commitQuota(quota, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap).accessibilityIdentifier("mls-info-quota-commit")
                }
                if MlsPrivacyRule.showsInfo(info.privacyDelay) {
                    Color.clear.frame(width: 0, height: 0).accessibilityIdentifier("mls-info-privacy")
                }
                // Notifications Card
                if model.readOnly == nil {
                    MlsPushPicker(current: info.push, saving: model.admin.pushSaving, failed: model.admin.pushFailed, onChoose: { model.choosePush($0) })
                }
            } else { RFLoadingView() }
            KitButton(FeatureMlsGroupsStrings.text("group.info.refresh", locale: locale), action: { model.refresh() }, kind: .secondary, tag: "mls-info-refresh")
            if let error = model.leaveError {
                KitTipBar(error == .ownerProtected || error == .ownerMustTransfer ? FeatureMlsGroupsStrings.text("group.leave.owner", locale: locale) : MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-leave-error")
            }
            if let reason = model.readOnly {
                KitTipBar(MlsChatText.banner(reason, locale: locale), icon: "info", tag: "mls-left")
            } else {
                KitSectionCard {
                    if model.isOwner {
                        KitRow(FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale), action: { showDissolve = true }, icon: "trash-2", trailing: .none, tag: "mls-dissolve-entry")
                    }
                    KitRow(FeatureMlsGroupsStrings.text("group.info.leave", locale: locale), action: {
                        if model.isOwner { showOwnerLeave = true } else { confirmLeave = true }
                    }, icon: "user-minus", trailing: .none, enabled: !model.leaving, tag: "mls-info-leave")
                }
            }
        }.padding(theme.gap) }
        } }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.loadAvatar() }
        .onDisappear { model.stop() }
        .onChange(of: model.info?.avatar?.avatarID) { _, _ in model.loadAvatar() }
        #if canImport(PhotosUI)
        .onChange(of: avatarPickerItem) { _, item in
            guard let item else { return }
            pickingAvatar = true
            Task {
                defer { pickingAvatar = false; avatarPickerItem = nil }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    model.uploadAvatar(data)
                }
            }
        }
        #endif
        .onChange(of: model.leaveError) { _, error in if error == .ownerMustTransfer { showOwnerLeave = true } }
        .sheet(isPresented: $showOwnerLeave) {
            MlsOwnerLeaveSheet(
                onTransfer: { showOwnerLeave = false; onTransferOwner() },
                onDissolve: { showOwnerLeave = false; showDissolve = true },
                onCancel: { showOwnerLeave = false }
            )
        }
        .sheet(isPresented: $showDissolve) {
            MlsDissolveSheet(model: model, onClose: { showDissolve = false })
        }
        .sheet(isPresented: $confirmLeave) {
            MlsConfirmSheet(
                title: FeatureMlsGroupsStrings.text("group.leave.title", locale: locale),
                message: FeatureMlsGroupsStrings.text("group.leave.body", locale: locale),
                confirmLabel: FeatureMlsGroupsStrings.text("group.leave.confirm", locale: locale),
                cancelLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                destructive: true,
                confirmTag: "mls-leave-confirm",
                onConfirm: { confirmLeave = false; model.leave() },
                onCancel: { confirmLeave = false }
            )
        }
    }
    /// The requests entry with its count: the loaded rows, "more than" while a next page exists (the info has no count).
    private var requestsEntry: some View {
        let requests = model.admin.requests
        let text = requests.more ? FeatureMlsGroupsStrings.format("group.requests.entryMore", requests.count, locale: locale) : FeatureMlsGroupsStrings.format("group.requests.entry", requests.count, locale: locale)
        return KitRow(FeatureMlsGroupsStrings.text("group.info.requestsEntry", locale: locale), action: onRequests, icon: "user-plus", value: text, tag: "mls-requests-entry")
    }
    /// A warning row repeats the banner text. The admission row also carries the hint for members of a group that is not read-only.
    @ViewBuilder private func warningRow(_ code: MlsWarningCode) -> some View {
        MlsBannerCard(severity: MlsBanner(kind: .warning(code)).severity, icon: MlsBanner(kind: .warning(code)).iconName, text: MlsChatText.warning(code, locale: locale), tag: "mls-warning-" + code.name) { EmptyView() }
        if case .admissionNeedsOnline = code, model.readOnly == nil, model.canInvite {
            VStack(alignment: .leading, spacing: 4) {
                Button(MlsChatText.hintInvite(locale: locale), action: onInvites).buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-hint-invite")
                Text(MlsChatText.hintMobile(locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-hint-mobile")
            }
        }
    }
    @ViewBuilder private func groupAvatarView(name: String) -> some View {
        ZStack {
            KitAvatar(String(name.prefix(1)), size: 64, kind: .channel, imageData: model.avatarData, tag: "mls-info-avatar")
            if avatarWorking {
                Circle()
                    .fill(theme.scrim)
                    .frame(width: 64, height: 64)
                KitSpinner(size: KitMetrics.iconAction, tint: theme.on_primary)
            }
        }
    }
}

private struct MlsAvatarChangeLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        HStack(spacing: 6) {
            KitIcon(name: "camera", size: KitMetrics.glyph16, tint: theme.text)
            Text(FeatureMlsGroupsStrings.text("group.avatar.change", locale: locale)).rfFont(.caption, weight: .medium).foregroundStyle(theme.text)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_button))
        .overlay { RoundedRectangle(cornerRadius: theme.radius_button).strokeBorder(theme.line, lineWidth: KitMetrics.hairline) }
    }
}
