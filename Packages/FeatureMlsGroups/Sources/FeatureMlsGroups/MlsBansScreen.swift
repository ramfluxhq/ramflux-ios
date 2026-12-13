// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// Admin/owner-only list of banned members (`group.bans.list`) with confirmed unban (`group.member.unban`).
public struct MlsBansScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupModel
    @State private var unbanTarget: MlsBanRow?
    public init(model: MlsGroupModel) { self.model = model }

    public var body: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(FeatureMlsGroupsStrings.text("group.bans.title", locale: locale), onBack: { dismiss() }, tag: "mls-bans-header")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: theme.gap) {
                        if let error = model.bansError {
                            KitTipBar(MlsChatText.error(error, locale: locale), icon: "circle-alert", tag: "mls-bans-error")
                        }
                        if model.bansLoading && model.bans.isEmpty {
                            RFLoadingView()
                        } else if model.bans.isEmpty {
                            VStack(spacing: theme.gap) {
                                KitStatusHero(icon: "shield")
                                Text(FeatureMlsGroupsStrings.text("group.bans.empty", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-bans-empty")
                            }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                        } else {
                            KitSectionCard {
                                ForEach(Array(model.bans.enumerated()), id: \.element.id) { index, row in
                                    let display = row.display.flatMap { $0.isEmpty ? nil : $0 } ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale)
                                    let unbanning = model.unbanningAnchors.contains(row.anchor)
                                    HStack(spacing: theme.gap) {
                                        KitAvatar(String(display.prefix(1)), size: 36, kind: row.aiFlag ? .agent : .person)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                Text(untrusted: display).rfFont(.body, weight: .medium)
                                                if row.aiFlag { KitAIMarker(tag: "mls-ban-ai-" + row.anchor) }
                                            }
                                            if row.bannedAt > 0 {
                                                Text(MlsGroupsText.dateTime(row.bannedAt, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                        KitButton(FeatureMlsGroupsStrings.text("group.bans.unban", locale: locale), action: { unbanTarget = row }, kind: .secondary, size: .compact, enabled: !unbanning, loading: unbanning, tag: "mls-unban-" + row.anchor)
                                    }
                                    .padding(.horizontal, KitMetrics.gutter)
                                    .padding(.vertical, KitMetrics.summaryGap)
                                    .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                                    .overlay(alignment: .bottom) {
                                        if index < model.bans.count - 1 {
                                            Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                                        }
                                    }
                                }
                            }
                        }
                    }.padding(theme.gap)
                }
                .refreshable { model.loadBans() }
            }
        }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.loadBans() }
        .onDisappear { model.stop() }
        .sheet(item: $unbanTarget) { target in
            MlsConfirmSheet(
                title: FeatureMlsGroupsStrings.text("group.bans.unbanConfirm.title", locale: locale),
                message: FeatureMlsGroupsStrings.text("group.bans.unbanConfirm.body", locale: locale),
                confirmLabel: FeatureMlsGroupsStrings.text("group.bans.unban", locale: locale),
                cancelLabel: FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale),
                destructive: false,
                confirmTag: "mls-unban-confirm",
                onConfirm: { model.unban(target.anchor); unbanTarget = nil },
                onCancel: { unbanTarget = nil }
            )
        }
    }
}
