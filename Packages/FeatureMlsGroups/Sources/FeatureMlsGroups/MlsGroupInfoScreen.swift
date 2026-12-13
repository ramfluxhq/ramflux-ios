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
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureMlsGroupsStrings.text("group.info.title", locale: locale), onBack: { dismiss() }, tag: "mls-info-header")
            ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
            if let info = model.info {
                HStack(spacing: theme.gap) {
                    groupAvatarView(name: info.name)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(untrusted: info.name).rfFont(.page).accessibilityIdentifier("mls-info-name")
                        if model.isAdmin, model.readOnly == nil {
                            HStack(spacing: theme.gap) {
                                #if canImport(PhotosUI)
                                PhotosPicker(FeatureMlsGroupsStrings.text("group.avatar.change", locale: locale), selection: $avatarPickerItem, matching: .images)
                                    .rfFont(.caption).foregroundStyle(theme.accent)
                                    .disabled(avatarWorking)
                                    .accessibilityIdentifier("mls-avatar-change")
                                #endif
                                if model.avatarPath != nil || model.avatarData != nil {
                                    Button(FeatureMlsGroupsStrings.text("group.avatar.remove", locale: locale)) { model.clearAvatar() }
                                        .rfFont(.caption).foregroundStyle(theme.danger)
                                        .disabled(avatarWorking)
                                        .accessibilityIdentifier("mls-avatar-clear")
                                }
                                if avatarWorking {
                                    ProgressView().controlSize(.small).accessibilityIdentifier("mls-avatar-progress")
                                }
                            }
                        }
                    }
                }
                if let error = model.avatarError {
                    KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-avatar-error")
                }
                if info.isSyncing {
                    KitTipBar(FeatureMlsGroupsStrings.text("group.readiness.syncing", locale: locale), icon: "info", tag: "mls-info-syncing")
                }
                Text(FeatureMlsGroupsStrings.format("group.info.members", info.members, locale: locale)).rfFont(.body)
                if info.agents > 0 {
                    HStack(spacing: theme.gap / 2) { KitAIMarker(tag: "mls-info-ai"); Text(FeatureMlsGroupsStrings.format("group.info.agents", info.agents, locale: locale)).rfFont(.body) }
                }
                if !model.admin.warningRows.isEmpty {
                    Text(FeatureMlsGroupsStrings.text("group.info.warnings", locale: locale)).rfFont(.body, weight: .semibold).accessibilityAddTraits(.isHeader).accessibilityIdentifier("mls-info-warnings-header")
                    ForEach(Array(model.admin.warningRows.enumerated()), id: \.offset) { _, code in warningRow(code) }
                }
                if let host = info.visibleHost {
                    KitTipBar(FeatureMlsGroupsStrings.sentence("group.warning.hostIpVisible", [.untrusted(host)], locale: locale), icon: "info", tag: "mls-info-host-ip")
                }
                Text(FeatureMlsGroupsStrings.text(info.approval ? "group.info.approvalOn" : "group.info.approvalOff", locale: locale)).rfFont(.body)
                if MlsPrivacyRule.showsInfo(info.privacyDelay) {
                    Text(MlsChatText.privacyInfo(locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-info-privacy")
                }
                if model.readOnly == nil {
                    MlsPushPicker(current: info.push, saving: model.admin.pushSaving, failed: model.admin.pushFailed, onChoose: { model.choosePush($0) })
                    if model.canInvite {
                        entry("group.invite.title", id: "mls-info-invites", action: onInvites)
                        if let quota = info.commitQuota, MlsQuotaRule.shows(quota) {
                            Text(MlsChatText.commitQuota(quota, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-info-quota-commit")
                        }
                    }
                }
                if model.showsRequestsEntry { requestsEntry }
                if model.isAdmin && model.readOnly == nil { entry("group.bans.title", id: "mls-bans-entry", action: onBans) }
                if model.showsSettings { entry("group.info.settingsEntry", id: "mls-settings-entry", action: onSettings) }
                if model.isOwner && model.readOnly == nil {
                    entry("group.transfer.title", id: "mls-transfer-entry", action: onTransferOwner)
                    Button(action: { showDissolve = true }) { HStack { Text(FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale)).rfFont(.body).foregroundStyle(theme.danger); Spacer() }.frame(minHeight: KitMetrics.hit).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityIdentifier("mls-dissolve-entry")
                }
                entry("group.info.membersEntry", id: "mls-info-members", action: onMembers)
            } else { RFLoadingView() }
            KitButton(FeatureMlsGroupsStrings.text("group.info.refresh", locale: locale), action: { model.refresh() }, kind: .secondary, tag: "mls-info-refresh")
            if let error = model.leaveError {
                Text(error == .ownerProtected || error == .ownerMustTransfer ? FeatureMlsGroupsStrings.text("group.leave.owner", locale: locale) : MlsChatText.error(error, locale: locale)).rfFont(.caption).foregroundStyle(error.isReadinessRefusal ? theme.secondary : theme.danger).accessibilityIdentifier("mls-leave-error")
            }
            if let reason = model.readOnly { Text(MlsChatText.banner(reason, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-left") }
            else {
                KitButton(FeatureMlsGroupsStrings.text("group.info.leave", locale: locale), action: {
                    if model.isOwner { showOwnerLeave = true } else { confirmLeave = true }
                }, kind: .destructive, enabled: !model.leaving, loading: model.leaving, tag: "mls-info-leave")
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
        .confirmationDialog(FeatureMlsGroupsStrings.text("group.leave.title", locale: locale), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button(FeatureMlsGroupsStrings.text("group.leave.confirm", locale: locale), role: .destructive) { model.leave() }.accessibilityIdentifier("mls-leave-confirm")
            Button(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), role: .cancel) {}
        } message: { Text(FeatureMlsGroupsStrings.text("group.leave.body", locale: locale)) }
    }
    /// The requests entry with its count: the loaded rows, "more than" while a next page exists (the info has no count).
    private var requestsEntry: some View {
        let requests = model.admin.requests
        let text = requests.more ? FeatureMlsGroupsStrings.format("group.requests.entryMore", requests.count, locale: locale) : FeatureMlsGroupsStrings.format("group.requests.entry", requests.count, locale: locale)
        return Button(action: onRequests) { HStack { Text(FeatureMlsGroupsStrings.text("group.info.requestsEntry", locale: locale)).rfFont(.body); Spacer(); Text(text).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-requests-count"); KitIcon(name: "chevron-right", size: KitMetrics.glyph16, tint: theme.secondary) }.frame(minHeight: KitMetrics.hit).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityIdentifier("mls-requests-entry")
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
            KitAvatar(String(name.prefix(1)), size: 48, kind: .channel, imageData: model.avatarData, tag: "mls-info-avatar")
            if avatarWorking {
                Circle()
                    .fill(theme.scrim)
                    .frame(width: 48, height: 48)
                ProgressView()
                    .tint(theme.on_primary)
                    .controlSize(.small)
            }
        }
    }
    private func entry(_ key: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack { Text(FeatureMlsGroupsStrings.text(key, locale: locale)).rfFont(.body); Spacer(); KitIcon(name: "chevron-right", size: KitMetrics.glyph16, tint: theme.secondary) }.frame(minHeight: KitMetrics.hit).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}
