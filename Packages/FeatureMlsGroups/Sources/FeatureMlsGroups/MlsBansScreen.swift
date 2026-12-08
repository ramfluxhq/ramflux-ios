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
                            Text(MlsChatText.error(error, locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).accessibilityIdentifier("mls-bans-error")
                        }
                        if model.bansLoading && model.bans.isEmpty {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if model.bans.isEmpty {
                            Text(FeatureMlsGroupsStrings.text("group.bans.empty", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-bans-empty")
                        } else {
                            ForEach(model.bans) { row in
                                HStack(spacing: theme.gap) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(untrusted: row.display ?? FeatureMlsGroupsStrings.text("group.member.unnamed", locale: locale)).rfFont(.body)
                                            if row.aiFlag { KitAIMarker(tag: "mls-ban-ai-" + row.anchor) }
                                        }
                                        if row.bannedAt > 0 {
                                            Text(MlsGroupsText.dateTime(row.bannedAt, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Button(FeatureMlsGroupsStrings.text("group.bans.unban", locale: locale)) { unbanTarget = row }
                                        .rfFont(.caption).foregroundStyle(theme.accent).accessibilityIdentifier("mls-unban-" + row.anchor)
                                }
                                .padding(.vertical, 4)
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
        .confirmationDialog(FeatureMlsGroupsStrings.text("group.bans.unbanConfirm.title", locale: locale), isPresented: Binding(get: { unbanTarget != nil }, set: { if !$0 { unbanTarget = nil } }), titleVisibility: .visible) {
            Button(FeatureMlsGroupsStrings.text("group.bans.unban", locale: locale)) {
                if let target = unbanTarget { model.unban(target.anchor) }
                unbanTarget = nil
            }.accessibilityIdentifier("mls-unban-confirm")
            Button(FeatureMlsGroupsStrings.text("group.common.cancel", locale: locale), role: .cancel) { unbanTarget = nil }
        } message: {
            Text(FeatureMlsGroupsStrings.text("group.bans.unbanConfirm.body", locale: locale))
        }
    }
}
