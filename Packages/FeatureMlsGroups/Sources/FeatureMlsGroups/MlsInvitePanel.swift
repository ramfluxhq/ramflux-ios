// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import CoreGraphics
import AppData
import FeatureChat
import RFDesign
import RFLocalization
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
#endif

/// The invite panel: a secret note, the link (monospace, middle-truncated, left to right), Copy, Share, a QR code, the
/// duration and uses presets, "New link", and the list with badges. Revoke asks first and shows "Revoked" only after the reply.
/// Every member may create invites (r4 item 9). Copy and Share happen only on a tap.
public struct MlsInvitePanel: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupModel
    let coordinator: MlsGroupsCoordinator?
    let pushed: Bool
    let onClose: () -> Void
    @State private var days = 7
    @State private var uses = 100
    @State private var copied: String?
    @State private var revokeTarget: String?
    @State private var qr: CGImage?
    @State private var showingContactPicker = false
    @State private var pickedContacts: Set<String> = []
    @State private var sentToastCount: Int?
    public init(model: MlsGroupModel, coordinator: MlsGroupsCoordinator? = nil, pushed: Bool = false, onClose: @escaping () -> Void = {}) {
        self.model = model; self.coordinator = coordinator; self.pushed = pushed; self.onClose = onClose
    }
    private var live: MlsInvite? { model.invites.invites.first { !$0.revoked && !$0.isExpired(now: nowMillis) } }
    private var nowMillis: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            if pushed {
                KitPageHeader(FeatureMlsGroupsStrings.text("group.invite.title", locale: locale), onBack: { onClose(); dismiss() }, tag: "mls-invite-header")
            } else {
                KitPageHeader(FeatureMlsGroupsStrings.text("group.invite.title", locale: locale), actionLabel: FeatureMlsGroupsStrings.text("group.common.close", locale: locale), onAction: onClose, tag: "mls-invite-header")
            }
            ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
                KitTipBar(FeatureMlsGroupsStrings.text(model.info?.approval == false ? "group.invite.secretNoteOpen" : "group.invite.secretNote", locale: locale), icon: "lock", tag: "mls-invite-note")
                if let invite = live {
                    KitSectionCard {
                        VStack(alignment: .leading, spacing: theme.gap) {
                            linkBlock(invite)
                            if let qr { KitQrCode(qr, label: FeatureMlsGroupsStrings.text("group.invite.qr", locale: locale), tag: "mls-invite-qr").privacySensitive().frame(maxWidth: .infinity) }
                        }
                        .padding(theme.gap)
                    }
                }
                if model.canInvite {
                    presets
                    if let coordinator, live != nil {
                        KitButton(FeatureMlsGroupsStrings.text("group.invite.contactsButton", locale: locale), action: { coordinator.loadInvitableContacts(); showingContactPicker = true }, kind: .secondary, tag: "mls-invite-contacts")
                    }
                }
                if let sent = sentToastCount {
                    KitTipBar(FeatureMlsGroupsStrings.format("group.invite.contactsSent", sent, locale: locale), icon: "circle-check", tag: "mls-invite-sent-toast")
                }
                if let error = model.invites.error {
                    KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-invite-error")
                }
                if model.invites.loading && model.invites.invites.isEmpty {
                    RFLoadingView()
                } else if !model.invites.invites.isEmpty {
                    KitSectionCard(FeatureMlsGroupsStrings.text("group.invite.list", locale: locale)) {
                        ForEach(Array(model.invites.invites.enumerated()), id: \.element.id) { index, invite in
                            row(invite, hairline: index < model.invites.invites.count - 1)
                        }
                    }
                }
            }.padding(theme.gap) }
            .scrollDismissesKeyboard(.interactively)
        } }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.loadInvites() }
        .onDisappear { model.stop() }
        .task(id: live?.inviteID) { qr = live.flatMap(Self.qrImage) }
        .sheet(isPresented: Binding(get: { revokeTarget != nil }, set: { if !$0 { revokeTarget = nil } })) {
            MlsConfirmSheet(
                title: FeatureMlsGroupsStrings.text("group.invite.revokeConfirm.title", locale: locale),
                message: FeatureMlsGroupsStrings.text("group.invite.revokeConfirm.body", locale: locale),
                confirmLabel: FeatureMlsGroupsStrings.text("group.invite.revoke", locale: locale),
                cancelLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                destructive: true,
                confirmTag: "mls-invite-revoke-confirm",
                onConfirm: { if let id = revokeTarget { model.revoke(id) }; revokeTarget = nil },
                onCancel: { revokeTarget = nil }
            )
        }
        .sheet(isPresented: $showingContactPicker) {
            if let coordinator, let invite = live {
                RFPage {
                    VStack(spacing: 0) {
                        KitPageHeader(
                            FeatureMlsGroupsStrings.text("group.invite.contactsTitle", locale: locale),
                            actionLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                            onAction: { showingContactPicker = false },
                            tag: "mls-invite-contacts-header"
                        )
                        ScrollView {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                KitSectionCard {
                                    ForEach(Array(coordinator.invitableContacts.enumerated()), id: \.element.id) { index, contact in
                                        let label = contact.displayName.isEmpty ? contact.id : contact.displayName
                                        Button {
                                            if pickedContacts.contains(contact.id) { pickedContacts.remove(contact.id) }
                                            else { pickedContacts.insert(contact.id) }
                                        } label: {
                                            HStack(spacing: theme.gap) {
                                                KitCheckbox(checked: pickedContacts.contains(contact.id)) { checked in
                                                    if checked { pickedContacts.insert(contact.id) } else { pickedContacts.remove(contact.id) }
                                                }
                                                .allowsHitTesting(false)
                                                KitAvatar(String(label.prefix(1)), size: 36, kind: contact.classification.isAIAgent ? .agent : .person)
                                                Text(untrusted: label).rfFont(.body)
                                                if contact.classification.isAIAgent {
                                                    KitAIMarker(tag: "mls-invite-contact-ai-" + contact.id)
                                                }
                                                Spacer(minLength: 0)
                                            }
                                            .padding(.horizontal, KitMetrics.gutter)
                                            .padding(.vertical, KitMetrics.summaryGap)
                                            .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                                            .overlay(alignment: .bottom) {
                                                if index < coordinator.invitableContacts.count - 1 {
                                                    Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                                                }
                                            }
                                            .contentShape(Rectangle())
                                        }.buttonStyle(KitRowPressStyle())
                                    }
                                }
                                KitButton(FeatureMlsGroupsStrings.text("group.invite.contactsSend", locale: locale), action: {
                                    let chosen = pickedContacts
                                    pickedContacts = []
                                    showingContactPicker = false
                                    Task { sentToastCount = await coordinator.sendInviteLink(invite.link, to: chosen) }
                                }, enabled: !pickedContacts.isEmpty, tag: "mls-invite-contacts-send")
                                KitButton(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), action: { showingContactPicker = false }, kind: .secondary, tag: "mls-invite-contacts-cancel")
                            }.padding(theme.gap)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
            }
        }
    }
    @ViewBuilder private func linkBlock(_ invite: MlsInvite) -> some View {
        Text(verbatim: RFBidi.isolateLeftToRight(invite.link)).font(.system(.footnote, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            .padding(theme.gap).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_md))
            .privacySensitive().accessibilityIdentifier("mls-invite-link")
        HStack(spacing: theme.gap) {
            KitButton(FeatureMlsGroupsStrings.text(copied == invite.inviteID ? "group.invite.copied" : "group.invite.copy", locale: locale), action: { copy(invite) }, kind: .secondary, size: .compact, tag: "mls-invite-copy")
            ShareLink(item: invite.link) {
                HStack(spacing: 6) {
                    KitIcon(name: "forward", size: KitMetrics.glyph16, tint: theme.text)
                    Text(FeatureMlsGroupsStrings.text("group.invite.share", locale: locale)).rfFont(.caption, weight: .semibold).foregroundStyle(theme.text)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_button))
                .overlay { RoundedRectangle(cornerRadius: theme.radius_button).strokeBorder(theme.line, lineWidth: KitMetrics.hairline) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mls-invite-share")
        }
    }
    private static let dayOptions = [1, 7]
    private static let useOptions = [1, 10, 100]
    private var presets: some View {
        KitSectionCard {
            VStack(alignment: .leading, spacing: theme.gap) {
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    Text(FeatureMlsGroupsStrings.text("group.invite.duration", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                    KitSegmented(
                        labels: Self.dayOptions.map { FeatureMlsGroupsStrings.format("group.invite.duration.day", $0, locale: locale) },
                        selected: Self.dayOptions.firstIndex(of: days) ?? 1,
                        onSelect: { days = Self.dayOptions[$0] },
                        tag: "mls-invite-days"
                    )
                }
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    Text(FeatureMlsGroupsStrings.text("group.invite.uses", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                    KitSegmented(
                        labels: Self.useOptions.map { FeatureMlsGroupsStrings.format("group.invite.maxUses", $0, locale: locale) },
                        selected: Self.useOptions.firstIndex(of: uses) ?? 2,
                        onSelect: { uses = Self.useOptions[$0] },
                        tag: "mls-invite-uses"
                    )
                }
                KitButton(FeatureMlsGroupsStrings.text("group.invite.new", locale: locale), action: { model.createInvite(maxUses: uses, ttlSeconds: days * 86_400) }, kind: .secondary, enabled: !model.invites.creating, loading: model.invites.creating, tag: "mls-invite-new")
            }
            .padding(theme.gap)
        }
    }
    @ViewBuilder private func row(_ invite: MlsInvite, hairline: Bool) -> some View {
        let expired = invite.isExpired(now: nowMillis)
        HStack(alignment: .center, spacing: theme.gap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(FeatureMlsGroupsStrings.format("group.invite.maxUses", invite.maxUses, locale: locale)).rfFont(.body, weight: .medium)
                if let left = invite.usesLeft { Text(FeatureMlsGroupsStrings.format("group.invite.usesLeft", left, invite.maxUses, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary) }
                Text(FeatureMlsGroupsStrings.format("group.invite.expires", MlsGroupsText.dateTime(invite.expiresAt, locale: locale), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            }
            Spacer(minLength: 0)
            if invite.revoked { badge("group.invite.revoked", "mls-invite-badge-revoked-" + invite.inviteID) }
            else if expired { badge("group.invite.expired", "mls-invite-badge-expired-" + invite.inviteID) }
            else if model.invites.revoking.contains(invite.inviteID) { KitSpinner(size: KitMetrics.iconInfo, tint: theme.secondary) }
            else if model.canInvite {
                KitButton(FeatureMlsGroupsStrings.text("group.invite.revoke", locale: locale), action: { revokeTarget = invite.inviteID }, kind: .destructive, size: .compact, tag: "mls-invite-revoke-" + invite.inviteID)
            }
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, KitMetrics.summaryGap)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
        .overlay(alignment: .bottom) {
            if hairline { Rectangle().fill(theme.line).frame(height: KitMetrics.hairline) }
        }
    }
    private func badge(_ key: String, _ id: String) -> some View {
        Text(FeatureMlsGroupsStrings.text(key, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, 8).padding(.vertical, 2).background(theme.surface, in: Capsule()).accessibilityIdentifier(id)
    }
    /// Copies on the tap only: local to this device, and gone after 120 seconds (S1).
    private func copy(_ invite: MlsInvite) {
        #if canImport(UIKit)
        UIPasteboard.general.setItems([[UTType.plainText.identifier: invite.link]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        #endif
        copied = invite.inviteID
    }
    private static func qrImage(_ invite: MlsInvite) -> CGImage? {
        Array(invite.link.utf8).withUnsafeBytes { KitQrCode.render($0) }
    }
}
