// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
public struct PermissionsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let state: PermissionsState
    public let onAction: (PermissionsAction) -> Void
    public init(state: PermissionsState, onAction: @escaping (PermissionsAction) -> Void) { self.state = state; self.onAction = onAction }
    private func copy(_ key: String) -> String { FeaturePermissionsStrings.text(key, locale: locale) }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(copy("title"), onBack: { dismiss() }, tag: "permissions-header")
            ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
                Text(copy("intro")).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap)
                KitSectionCard {
                    let all = Array(DevicePermission.allCases.enumerated())
                    ForEach(all, id: \.element.id) { index, permission in
                        VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                            HStack(alignment: .firstTextBaseline, spacing: theme.gap) {
                                Text(copy(permission.rawValue)).rfFont(.size(theme.size_mobile_body), weight: .medium).foregroundStyle(theme.text)
                                Spacer(minLength: 0)
                                Text(copy("status." + state.snapshot[permission].rawValue)).rfFont(.caption).foregroundStyle(theme.secondary)
                            }
                            Text(copy(permission.rawValue + ".detail")).rfFont(.caption).foregroundStyle(theme.secondary)
                        }
                        .padding(.horizontal, KitMetrics.gutter)
                        .padding(.vertical, KitMetrics.summaryGap)
                        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                        .overlay(alignment: .bottom) {
                            if index < all.count - 1 {
                                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("permission-status-" + permission.rawValue)
                    }
                }
                if state.busy { KitTipBar(copy("loading"), icon: "loader-circle", loading: true, tag: "permissions-loading") }
                if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                KitButton(copy("openSettings"), action: { onAction(.openSettings) }, kind: .secondary, enabled: !state.busy, tag: "permissions-open-settings")
            }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
        } }
        .rfHidesNavigationBar()
    }
}
