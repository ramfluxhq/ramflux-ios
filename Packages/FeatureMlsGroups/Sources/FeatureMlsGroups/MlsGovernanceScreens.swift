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
                        if model.governanceBusy {
                            KitTipBar(FeatureMlsGroupsStrings.text("group.member.action.busy", locale: locale), icon: "info", loading: true, tag: "mls-transfer-busy")
                        }
                        if let error = model.governanceError {
                            KitTipBar(
                                MlsChatText.error(error, locale: locale),
                                icon: "circle-alert",
                                action: (error == .ownerDeviceUnavailable || error == .operationPending) && model.pendingTransferAnchor != nil ? FeatureMlsGroupsStrings.text("group.transfer.retry", locale: locale) : nil,
                                onAction: { if let retryAnchor = model.pendingTransferAnchor { model.transferOwner(to: retryAnchor) } },
                                tag: "mls-transfer-error"
                            )
                        }
                        if candidates.isEmpty {
                            VStack(spacing: theme.gap) {
                                KitStatusHero(icon: "users")
                                Text(FeatureMlsGroupsStrings.text("group.transfer.empty", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary)
                            }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                        } else {
                            KitSectionCard {
                                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, member in
                                    let name = member.display.flatMap { $0.isEmpty ? nil : $0 } ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale)
                                    Button { selected = member } label: {
                                        HStack(spacing: theme.gap) {
                                            KitAvatar(String(name.prefix(1)), size: 36, kind: member.aiFlag ? .agent : .person)
                                            Text(untrusted: name).rfFont(.body, weight: .medium)
                                            if member.aiFlag { KitAIMarker(tag: "mls-transfer-ai-" + member.anchor) }
                                            Spacer(minLength: 0)
                                            KitIcon(name: "chevron-right", size: KitMetrics.glyph16, tint: theme.secondary)
                                        }
                                        .padding(.horizontal, KitMetrics.gutter)
                                        .padding(.vertical, KitMetrics.summaryGap)
                                        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                                        .overlay(alignment: .bottom) {
                                            if index < candidates.count - 1 {
                                                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(KitRowPressStyle())
                                    .disabled(model.governanceBusy)
                                    .accessibilityIdentifier("mls-transfer-pick-" + member.anchor)
                                }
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
        .sheet(item: $selected) { member in
            MlsConfirmSheet(
                title: FeatureMlsGroupsStrings.text("group.transfer.confirm.title", locale: locale),
                agentNote: member.aiFlag ? FeatureMlsGroupsStrings.text("group.member.agentNote", locale: locale) : nil,
                message: FeatureMlsGroupsStrings.sentence("group.transfer.confirm.body", [.untrusted(member.display ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale))], locale: locale),
                confirmLabel: FeatureMlsGroupsStrings.text("group.transfer.confirm.action", locale: locale),
                cancelLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                destructive: true,
                confirmTag: "mls-transfer-confirm",
                onConfirm: { model.transferOwner(to: member.anchor); selected = nil },
                onCancel: { selected = nil }
            )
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
            VStack(spacing: 0) {
                KitPageHeader(
                    FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale),
                    actionLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                    onAction: onClose,
                    tag: "mls-dissolve-header"
                )
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitSecurityWarning(
                            FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale),
                            body: FeatureMlsGroupsStrings.text("group.dissolve.body", locale: locale),
                            tone: .danger,
                            icon: "shield-alert"
                        )
                        KitSectionCard(FeatureMlsGroupsStrings.sentence("group.dissolve.typePrompt", [.untrusted(expectedName)], locale: locale)) {
                            KitTextField(
                                value: $typedName,
                                label: FeatureMlsGroupsStrings.text("group.dissolve.placeholder", locale: locale),
                                enabled: !model.governanceBusy,
                                tag: "mls-dissolve-name-field"
                            )
                            .padding(theme.gap)
                        }
                        if let error = model.governanceError {
                            KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-dissolve-error")
                        }
                        KitButton(FeatureMlsGroupsStrings.text("group.dissolve.confirm", locale: locale), action: { model.dissolve() }, kind: .destructive, enabled: matches && !model.governanceBusy, loading: model.governanceBusy, tag: "mls-dissolve-confirm")
                        KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: onClose, kind: .secondary, tag: "mls-dissolve-cancel")
                    }.padding(theme.gap)
                }
                .scrollDismissesKeyboard(.interactively)
            }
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
            VStack(spacing: 0) {
                KitPageHeader(
                    FeatureMlsGroupsStrings.text("group.leave.ownerTitle", locale: locale),
                    actionLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                    onAction: onCancel,
                    tag: "mls-owner-leave-header"
                )
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitSectionCard {
                            Text(FeatureMlsGroupsStrings.text("group.leave.owner", locale: locale))
                                .rfFont(.body)
                                .padding(theme.gap)
                        }
                        KitButton(FeatureMlsGroupsStrings.text("group.leave.transferFirst", locale: locale), action: onTransfer, kind: .secondary, tag: "mls-owner-leave-transfer")
                        KitButton(FeatureMlsGroupsStrings.text("group.dissolve.title", locale: locale), action: onDissolve, kind: .destructive, tag: "mls-owner-leave-dissolve")
                        KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: onCancel, kind: .text, tag: "mls-owner-leave-cancel")
                    }.padding(theme.gap)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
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
        MlsConfirmSheet(
            title: FeatureMlsGroupsStrings.text("group.agent.reset.title", locale: locale),
            message: FeatureMlsGroupsStrings.sentence("group.agent.reset.body", [.untrusted(agentName)], locale: locale),
            confirmLabel: FeatureMlsGroupsStrings.text("group.agent.reset.confirm", locale: locale),
            cancelLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
            destructive: true,
            confirmTag: "mls-agent-reset-confirm",
            onConfirm: onConfirm,
            onCancel: onCancel
        )
    }
}
