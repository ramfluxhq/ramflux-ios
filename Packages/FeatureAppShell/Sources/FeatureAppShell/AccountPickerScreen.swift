// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign

/// Navigation adapter only; all asynchronous work belongs to AppShellViewModel.
public struct AccountPickerScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public let state: AppShellState
    public let onAction: (AppShellAction) -> Void
    public init(state: AppShellState, onAction: @escaping (AppShellAction) -> Void) { self.state = state; self.onAction = onAction }
    public var body: some View {
        RFPage {
            VStack(spacing: theme.gap) {
                Button(FeatureAppShellStrings.text("account.add", locale: locale)) { onAction(.open(.onboarding)) }.disabled(state.busy)
                if state.session.accounts.isEmpty {
                    RFUnavailableView(title: FeatureAppShellStrings.text("shell.accounts.empty.title", locale: locale), message: FeatureAppShellStrings.text("shell.accounts.empty.message", locale: locale))
                } else {
                    List(state.session.accounts) { account in
                        Button(account.displayName) { onAction(.selectAccount(account.id)) }.disabled(state.busy)
                    }.scrollContentBackground(.hidden)
                }
            }.padding(theme.gap)
        }.navigationTitle(FeatureAppShellStrings.text("shell.accounts.title", locale: locale))
    }
}
