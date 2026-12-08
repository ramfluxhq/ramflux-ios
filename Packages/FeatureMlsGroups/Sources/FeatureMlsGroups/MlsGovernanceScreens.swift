// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// Step 1 & 2 of owner transfer: pick an active non-self member, then confirm naming the new owner and consequence.
public struct MlsOwnerTransferScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupModel
    @State private var selected: MlsMemberRow?
    public init(model: MlsGroupModel) { self.model = model }

    private var candidates: [MlsMemberRow] {
        model.members.rows.filter { !$0.isMe && $0.role != .owner }
    }

    public var body: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(FeatureMlsGroupsStrings.text("group.transfer.title", locale: locale), onBack: { dismiss() }, tag: "mls-transfer-header")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: theme.gap) {
                        Text(FeatureMlsGroupsStrings.text("group.transfer.subtitle", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                        if let error = model.governanceError {
                            Text(MlsChatText.error(error, locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).accessibilityIdentifier("mls-transfer-error")
                            if error == .ownerDeviceUnavailable || error == .operationPending, let retryAnchor = model.pendingTransferAnchor {
                                KitButton(FeatureMlsGroupsStrings.text("group.transfer.retry", locale: locale), action: { model.transferOwner(to: retryAnchor) }, kind: .secondary, size: .compact, tag: "mls-transfer-retry")
                            }
                        }
                        if candidates.isEmpty {
                            Text(FeatureMlsGroupsStrings.text("group.transfer.empty", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary)
                        } else {
                            ForEach(candidates) { member in
                                Button { selected = member } label: {
                                    HStack(spacing: theme.gap) {
                                        Text(untrusted: member.display ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale)).rfFont(.body)
                                        if member.aiFlag { KitAIMarker(tag: "mls-transfer-ai-" + member.anchor) }
                                        Spacer(minLength: 0)
                                        KitIcon(name: "chevron-right", size: KitMetrics.glyph16, tint: theme.secondary)
                                    }.frame(minHeight: KitMetrics.hit).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("mls-transfer-pick-" + member.anchor)
                            }
                        }
                    }.padding(theme.gap)
                }
            }
        }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.openMembers() }
        .onDisappear { model.stop() }
        .onChange(of: model.myRole) { _, role in if role != .owner { dismiss() } }
        .confirmationDialog(FeatureMlsGroupsStrings.text("group.transfer.confirm.title", locale: locale), isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible) {
            Button(FeatureMlsGroupsStrings.text("group.transfer.confirm.action", locale: locale), role: .destructive) {
                if let member = selected { model.transferOwner(to: member.anchor) }
                selected = nil
            }.accessibilityIdentifier("mls-transfer-confirm")
            Button(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), role: .cancel) { selected = nil }
        } message: {
            if let member = selected {
                Text(FeatureMlsGroupsStrings.sentence("group.transfer.confirm.body", [.untrusted(member.display ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale))], locale: locale))
            }
        }
    }
}

/// Two-step dissolve confirmation: owner must type the exact group name before dissolving.
public struct MlsDissolveSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let model: MlsGroupModel
    let onClose: () -> Void
    @State private var typedName = ""
    public init(model: MlsGroupModel, onClose: @escaping () -> Void) { self.model = model; self.onClose = onClose }

    private var expectedName: String { model.info?.name ?? "" }
    private var matches: Bool { !expectedName.isEmpty && typedName.trimmingCharacters(in: .whitespacesAndNewlines) == expectedName }

    public var body: some View {
        RFPage {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale)).rfFont(.page)
                Text(FeatureMlsGroupsStrings.text("group.dissolve.body", locale: locale)).rfFont(.body)
                Text(FeatureMlsGroupsStrings.sentence("group.dissolve.typePrompt", [.untrusted(expectedName)], locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                TextField(FeatureMlsGroupsStrings.text("group.dissolve.placeholder", locale: locale), text: $typedName)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("mls-dissolve-name-field")
                if let error = model.governanceError {
                    Text(MlsChatText.error(error, locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).accessibilityIdentifier("mls-dissolve-error")
                }
                KitButton(FeatureMlsGroupsStrings.text("group.dissolve.confirm", locale: locale), action: { model.dissolve() }, kind: .destructive, enabled: matches && !model.governanceBusy, loading: model.governanceBusy, tag: "mls-dissolve-confirm")
                KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: onClose, kind: .text, tag: "mls-dissolve-cancel")
                Spacer(minLength: 0)
            }.padding(theme.gap)
        }
        .onChange(of: model.readOnly) { _, reason in if reason != nil { onClose() } }
    }
}

/// Choice sheet shown when the owner taps Leave or when `group.leave` returns `owner_must_transfer`.
public struct MlsOwnerLeaveSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let onTransfer: () -> Void
    let onDissolve: () -> Void
    let onCancel: () -> Void
    public init(onTransfer: @escaping () -> Void, onDissolve: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onTransfer = onTransfer; self.onDissolve = onDissolve; self.onCancel = onCancel
    }
    public var body: some View {
        RFPage {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(FeatureMlsGroupsStrings.text("group.leave.ownerTitle", locale: locale)).rfFont(.page)
                Text(FeatureMlsGroupsStrings.text("group.leave.owner", locale: locale)).rfFont(.body)
                KitButton(FeatureMlsGroupsStrings.text("group.leave.transferFirst", locale: locale), action: onTransfer, kind: .secondary, tag: "mls-owner-leave-transfer")
                KitButton(FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale), action: onDissolve, kind: .destructive, tag: "mls-owner-leave-dissolve")
                KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: onCancel, kind: .text, tag: "mls-owner-leave-cancel")
                Spacer(minLength: 0)
            }.padding(theme.gap)
        }
    }
}

/// Confirmation dialog for resetting a hosted agent's shared group history (`/new` contract).
/// Visible ONLY to group owner, group admin, or the hosted agent's custodian.
public struct MlsAgentResetSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let agentName: String
    let onConfirm: () -> Void
    let onCancel: () -> Void
    public init(agentName: String, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.agentName = agentName; self.onConfirm = onConfirm; self.onCancel = onCancel
    }
    public var body: some View {
        RFPage {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(FeatureMlsGroupsStrings.text("group.agent.reset.title", locale: locale)).rfFont(.page)
                Text(FeatureMlsGroupsStrings.sentence("group.agent.reset.body", [.untrusted(agentName)], locale: locale)).rfFont(.body)
                KitButton(FeatureMlsGroupsStrings.text("group.agent.reset.confirm", locale: locale), action: onConfirm, kind: .destructive, tag: "mls-agent-reset-confirm")
                KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: onCancel, kind: .text, tag: "mls-agent-reset-cancel")
                Spacer(minLength: 0)
            }.padding(theme.gap)
        }
    }
}
