// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign

/// Navigation adapter only; all asynchronous work belongs to AppShellViewModel.
public struct AppShellHost: View {
    @Environment(\.locale) private var locale
    @Bindable public var coordinator: AppShellCoordinator
    private let tabContent: (AppTab, String?) -> AnyView?
    private let destination: (AppRoute) -> AnyView
    private let lockPage: ((AccountRecord) -> AnyView)?
    private let tabUnreadCounts: (String?) -> (messages: UInt, groups: UInt)
    public init(coordinator: AppShellCoordinator, tabContent: @escaping (AppTab, String?) -> AnyView? = { _, _ in nil }, lockPage: ((AccountRecord) -> AnyView)? = nil, tabUnreadCounts: @escaping (String?) -> (messages: UInt, groups: UInt) = { _ in (0, 0) }, destination: @escaping (AppRoute) -> AnyView = { _ in AnyView(RFUnavailableView(title: FeatureAppShellStrings.text("common.appName"), message: UnavailableReason.featureNotInstalled.message)) }) { self.coordinator = coordinator; self.destination = destination; self.tabContent = tabContent; self.lockPage = lockPage; self.tabUnreadCounts = tabUnreadCounts }
    public var body: some View {
        NavigationStack(path: $coordinator.path) {
            let shellState = resolvedShellState
            AppShellScreen(state: shellState, onAction: coordinator.send, featureContent: tabContent(shellState.tab, shellState.featureAccount), lockPage: lockPage)
                .rfHidesNavigationBar()
                .navigationDestination(for: AppRoute.self) { route in
                    // One header per screen: the kit header is the only one, so the system bar is hidden on every route
                    // (the interactive pop gesture is kept by RFPresentation).
                    destination(route).rfHidesNavigationBar()
                }
        }.sheet(item: $coordinator.sheet) { _ in
            AccountPickerScreen(state: coordinator.viewModel.state, onAction: coordinator.send)
        }
    }
    private var resolvedShellState: AppShellState {
        var state = coordinator.viewModel.state
        let counts = tabUnreadCounts(state.featureAccount)
        state.messagesUnread = counts.messages
        state.groupsUnread = counts.groups
        return state
    }
    private func title(_ route: AppRoute) -> String {
        switch route { case .settings: FeatureAppShellStrings.text("settings.title", locale: locale); case .conversation: FeatureAppShellStrings.text("shell.conversation.title", locale: locale); case .devices: FeatureAppShellStrings.text("settings.devices.title", locale: locale); case .contacts: FeatureAppShellStrings.text("common.tab.contacts", locale: locale); default: FeatureAppShellStrings.text("common.appName", locale: locale) }
    }
}
