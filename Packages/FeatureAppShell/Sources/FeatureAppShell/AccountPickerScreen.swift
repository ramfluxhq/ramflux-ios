// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import SwiftUI
import AppData
import RFDesign

/// Navigation adapter only; all asynchronous work belongs to AppShellViewModel.
/// Presented as a sheet from the workspace (the account switcher, with Done), or as the root of the shell while no account is
/// open and two or more are listed (row 6 of lead decision 10.17, no Done: there is nothing under it to return to).
public struct AccountPickerScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public let state: AppShellState
    public let onAction: (AppShellAction) -> Void
    public let root: Bool
    public init(state: AppShellState, onAction: @escaping (AppShellAction) -> Void, root: Bool = false) { self.state = state; self.onAction = onAction; self.root = root }
    /// The open account the shell shows; its row is marked "Current". None while the cover is up.
    private var current: String? { state.appLocked ? nil : state.session.activeAccountID }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The row's trailing state: "Locked" for a closed account, "Current" for the open one the shell shows.
    private func status(_ account: AccountRecord) -> String? {
        if account.isLocked { return FeatureAppShellStrings.text("shell.accounts.locked", locale: locale) }
        return account.id == current ? FeatureAppShellStrings.text("shell.accounts.current", locale: locale) : nil
    }
    public var body: some View {
        RFPage {
            VStack(spacing: 0) {
                // The title names what it lists; as a sheet, Done closes it (no back chevron).
                if root {
                    KitPageHeader(FeatureAppShellStrings.text("shell.accounts.yours", locale: locale), tag: "account-picker-header")
                } else {
                    KitPageHeader(FeatureAppShellStrings.text("shell.accounts.yours", locale: locale),
                                  actionLabel: FeatureAppShellStrings.text("shell.nav.done", locale: locale), onAction: { dismiss() }, tag: "account-picker-header")
                }
                if state.session.accounts.isEmpty {
                    RFUnavailableView(title: FeatureAppShellStrings.text("shell.accounts.empty.title", locale: locale), message: FeatureAppShellStrings.text("shell.accounts.empty.message", locale: locale))
                        .padding(theme.gap)
                    addAccount.padding(theme.gap)
                    Spacer(minLength: 0)
                } else {
                    List {
                        Section {
                            // Name, short id line (two accounts can share a name) and a trailing state: "Current" for the open account
                            // the shell shows, "Locked" for a closed one. Tapping a locked row opens that account's lock page.
                            ForEach(Array(state.session.accounts.enumerated()), id: \.element.id) { index, account in
                                Button { onAction(account.isLocked ? .unlockAccount(account.id) : .selectAccount(account.id)) } label: {
                                    // At accessibility text sizes the state goes under the row, so the name and short id keep the width.
                                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: KitMetrics.labelGap)) : AnyLayout(HStackLayout())
                                    layout {
                                        KitAccountRow(name: account.title(locale: locale), initial: account.initial(locale: locale), shortID: account.shortID)
                                        if !typeSize.isAccessibilitySize { Spacer(minLength: theme.gap) }
                                        if let status = status(account) { Text(status).foregroundStyle(theme.secondary) }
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
