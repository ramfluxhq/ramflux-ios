// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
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
    @Environment(\.dismiss) private var dismiss
    public var body: some View {
        RFPage {
            VStack(spacing: 0) {
                // A sheet: the title names what it lists and Done closes it (no back chevron).
                KitPageHeader(FeatureAppShellStrings.text("shell.accounts.yours", locale: locale),
                              actionLabel: FeatureAppShellStrings.text("shell.nav.done", locale: locale), onAction: { dismiss() }, tag: "account-picker-header")
                if state.session.accounts.isEmpty {
                    RFUnavailableView(title: FeatureAppShellStrings.text("shell.accounts.empty.title", locale: locale), message: FeatureAppShellStrings.text("shell.accounts.empty.message", locale: locale))
                        .padding(theme.gap)
                    addAccount.padding(theme.gap)
                    Spacer(minLength: 0)
                } else {
                    List {
                        Section {
                            // Name, short id line (two accounts can share a name) and, for a locked account, "Locked" as a trailing label.
                            // Tapping a locked row opens that account's lock page.
                            ForEach(Array(state.session.accounts.enumerated()), id: \.element.id) { index, account in
                                Button { onAction(account.isLocked ? .unlockAccount(account.id) : .selectAccount(account.id)) } label: {
                                    HStack {
                                        KitAccountRow(name: account.title(locale: locale), initial: account.initial(locale: locale), shortID: account.shortID)
                                        Spacer(minLength: theme.gap)
                                        if account.isLocked { Text(FeatureAppShellStrings.text("shell.accounts.locked", locale: locale)).foregroundStyle(theme.secondary) }
                                    }
                                }
                                .disabled(state.busy)
                                .accessibilityIdentifier("account-row-\(index)")
                            }
                        }
                        // One secondary action after the rows: create, link or recover one more account.
                        Section { addAccount }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
    }
    private var addAccount: some View {
        KitButton(FeatureAppShellStrings.text(state.session.accounts.isEmpty ? "account.add" : "account.addAnother", locale: locale),
                  action: { onAction(.open(.onboarding)) }, kind: .secondary, enabled: !state.busy, tag: "picker-add-account")
    }
}
