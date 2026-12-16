// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import UIKit
import FeatureAppShell
import AppData
import FeatureOnboarding
import FeatureConversations
import FeatureChat
import FeatureContacts
import FeatureSettings
import FeaturePermissions
import FeatureDelivery
import FeatureAgents
import FeatureCalls
import FeatureMlsGroups
import RFDesign

@main struct RamfluxApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @State private var runtime = AppLifecycleCoordinator()
    @State private var composition = AppComposition()
    @State private var captured = false
    private var coordinator: AppShellCoordinator { composition.shell }
    private var appearance: AppearanceMode { composition.appearance }
    private var coverWanted: Bool { coordinator.viewModel.state.privacyShield || coordinator.viewModel.state.appLocked }
    var body: some Scene {
        WindowGroup {
            #if RAMFLUX_MLS_GALLERY
            // Debug only: `-RamfluxMlsGallery 1` shows the MLS gallery as the root, so a source-only simulator build reaches it.
            if MlsGalleryLaunch.enabled { MlsGalleryRoot(appearance: appearance) } else { appRoot.environment(\.mlsGalleryDestination, { AnyView(MlsGalleryView()) }) }
            #else
            appRoot
            #endif
        }
    }

    /// True root-level launch gate:
    /// 1. `opening`: branded MOB-S01 splash screen (no `AppShellScreen`, no bottom tabs).
    /// 2. `ready` with zero accounts & no active account: dedicated root onboarding `NavigationStack`
    ///    (`canDismiss: false`), so edge-swipe cannot escape into an empty 4-tab shell.
    /// 3. Locked account(s) / unlocked active account / failure states: `AppShellHost`
    ///    (which renders full-screen `AccountLockPage` or `AccountPickerScreen(root: true)` when no account is open,
    ///    and the 4-tab `AppShellScreen` only when `activeAccountID != nil`).
    @ViewBuilder private var rootGate: some View {
        let session = coordinator.viewModel.state.session
        if session.phase == .opening {
            OnboardingScreen(state: OnboardingState(stage: .launch), onAction: { _ in })
        } else if session.phase == .ready, session.accounts.isEmpty, session.activeAccountID == nil {
            NavigationStack(path: $composition.rootOnboardingPath) {
                OnboardingHost(coordinator: composition.onboarding, canDismiss: false)
                    .rfHidesNavigationBar()
                    .navigationDestination(for: AppRoute.self) { route in
                        rootOnboardingDestination(route).rfHidesNavigationBar()
                    }
            }
        } else {
            let showCallChrome = !coordinator.viewModel.state.appLocked && !coordinator.viewModel.state.privacyShield && session.activeAccountID != nil
            let callSession = showCallChrome ? composition.activeCallSession : nil
            let isExpandedCall = callSession?.minimized == false
            ZStack {
                VStack(spacing: 0) {
                    if let callSession, callSession.minimized {
                        ActiveCallReturnBar(
                            state: callSession.coordinator.viewModel.state,
                            onAction: callSession.coordinator.send,
                            onExpand: { composition.restoreActiveCall() }
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    AppShellHost(coordinator: coordinator, tabContent: { tab, account in composition.tabContent(tab, account: account) }, lockPage: { account in composition.lockPage(for: account, pushed: false) }, tabUnreadCounts: { account in composition.tabUnreadCounts(account: account) }) { route in
                        shellDestination(route)
                    }
                    .overlay {
                        InAppBannerOverlay(banner: composition.banner, captured: captured, locked: coordinator.viewModel.state.privacyShield,
                                           onOpen: { composition.openBanner($0) }, onDismiss: { composition.dismissBanner($0) })
                    }
                }
                .accessibilityHidden(isExpandedCall)

                if let callSession {
                    CallsHost(
                        coordinator: callSession.coordinator,
                        retireOnDisappear: false,
                        isMinimized: callSession.minimized,
                        onMinimize: { composition.minimizeActiveCall() },
                        onClose: { composition.endAndClearActiveCall(callID: callSession.coordinator.viewModel.state.selected?.id) },
                        onDismissTerminal: { composition.endAndClearActiveCall(callID: callSession.coordinator.viewModel.state.selected?.id) }
                    )
                    .id(callSession.id)
                    .opacity(callSession.minimized ? 0 : 1)
                    .offset(y: callSession.minimized ? -24 : 0)
                    .allowsHitTesting(!callSession.minimized)
                    .accessibilityHidden(callSession.minimized)
                    .accessibilityAddTraits(callSession.minimized ? [] : .isModal)
                    .transition(.opacity)
                    .zIndex(20)
                }
            }
            .animation(.easeOut(duration: 0.25), value: callSession?.id)
            .animation(.easeOut(duration: 0.22), value: callSession?.minimized)
            .onChange(of: callSession?.coordinator.viewModel.state.stage) { _, stage in
                if let callSession, callSession.minimized, stage == .ended {
                    composition.endAndClearActiveCall(callID: callSession.coordinator.viewModel.state.selected?.id)
                }
            }
        }
    }

    private func rootOnboardingDestination(_ route: AppRoute) -> AnyView {
        switch route {
        case .recoverNetworking(let account):
            return AnyView(OnboardingHost(coordinator: composition.networkingRecovery(account: account)))
        default:
            let settings = composition.settings(account: nil, route: route)
            return AnyView(SettingsHost(coordinator: settings,
                                        onHostAppear: { composition.settingsDidAppear(route: route) },
                                        onHostDisappear: { composition.settingsDidDisappear(route: route, coordinator: settings) }).id(ObjectIdentifier(settings)))
        }
    }

    private func shellDestination(_ route: AppRoute) -> AnyView {
        switch route {
        case .systemPermissions: return AnyView(PermissionsHost(coordinator: composition.permissions))
        case .delivery: return AnyView(DeliveryHost(coordinator: composition.delivery))
        case .calls(let conversation):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                if conversation == nil {
                    return AnyView(CallsHost(coordinator: composition.callsHistory(account: account), showsHistoryDetailForEnded: true, onStartCall: { conv, video in composition.openCall(account: account, conversation: conv, video: video) }))
                }
                return AnyView(CallsHost(coordinator: composition.activeCallSession?.coordinator ?? composition.callsHistory(account: account), onStartCall: { conv, video in composition.openCall(account: account, conversation: conv, video: video) }))
            }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .videoCall:
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(CallsHost(coordinator: composition.activeCallSession?.coordinator ?? composition.callsHistory(account: account), onStartCall: { conv, video in composition.openCall(account: account, conversation: conv, video: video) }))
            }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupConversation(_, let group, _):
            if let account = coordinator.viewModel.state.session.activeAccountID { return AnyView(MlsGroupShellHost(coordinator: composition.mlsGroups(account: account), groupID: group).id(group)) }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupInfo(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                let mls = composition.mlsGroups(account: account)
                return AnyView(MlsGroupInfoScreen(
                    model: mls.detail(group),
                    onMembers: { coordinator.send(.open(.groupMembers(group))) },
                    onInvites: { coordinator.send(.open(.groupInvites(group))) },
                    onRequests: { coordinator.send(.open(.groupRequests(group))) },
                    onSettings: { coordinator.send(.open(.groupSettings(group))) },
                    onBans: { coordinator.send(.open(.groupBans(group))) },
                    onTransferOwner: { coordinator.send(.open(.groupTransferOwner(group))) }
                ).id("group-info-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupInvites(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                let mls = composition.mlsGroups(account: account)
                return AnyView(MlsInvitePanel(model: mls.detail(group), coordinator: mls, pushed: true, onClose: {}).id("group-invites-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupMembers(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(MlsMembersScreen(model: composition.mlsGroups(account: account).detail(group)).id("group-members-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupRequests(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(MlsRequestsScreen(model: composition.mlsGroups(account: account).detail(group)).id("group-requests-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupSettings(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(MlsSettingsScreen(model: composition.mlsGroups(account: account).detail(group)).id("group-settings-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupBans(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(MlsBansScreen(model: composition.mlsGroups(account: account).detail(group)).id("group-bans-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupTransferOwner(let group):
            if let account = coordinator.viewModel.state.session.activeAccountID {
                return AnyView(MlsOwnerTransferScreen(model: composition.mlsGroups(account: account).detail(group)).id("group-transfer-" + group))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .groupJoin(let link):
            if let account = coordinator.viewModel.state.session.activeAccountID { return AnyView(MlsJoinSheet(model: composition.mlsGroups(account: account), initialLink: link, pushed: true)) }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .conversation(let id):
            if let account = coordinator.viewModel.state.session.activeAccountID { return AnyView(ChatHost(coordinator: composition.chat(account: account, conversation: id))) }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .mediaStorage:
            if let account = coordinator.viewModel.state.session.activeAccountID { return AnyView(MediaStorageHost(repository: composition.repositories.chat, account: account)) }
            else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage")) }
        case .contacts, .strangers, .contact, .myCard:
            if let account = coordinator.viewModel.state.session.activeAccountID {
                let mode: ContactsMode = switch route { case .strangers: .strangers; case .contact(let id): .profile(id); case .myCard: .myCard; default: .contacts }
                return AnyView(ContactsHost(coordinator: composition.contacts(account: account, mode: mode)))
            } else { return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.contactsMessage")) }
        case .onboarding, .recoverAccount, .linkDevice: return AnyView(OnboardingHost(coordinator: composition.onboarding, canDismiss: !coordinator.viewModel.state.session.accounts.isEmpty))
        case .recoverNetworking(let account): return AnyView(OnboardingHost(coordinator: composition.networkingRecovery(account: account)))
        case .unlockAccount(let account):
            if let record = coordinator.viewModel.state.session.accounts.first(where: { $0.id == account }) { return composition.lockPage(for: record, pushed: true) }
            return composition.lockedScreen(message: RamfluxAppStrings.text("app.locked.conversationMessage"))
        case .notices: return AnyView(NoticesScreen())
        case .shellNavigation:
            return AnyView(NavigationEditorScreen(
                order: Binding(get: { coordinator.shortcutOrder }, set: { coordinator.shortcutOrder = $0 }),
                hidden: Binding(get: { coordinator.shortcutHidden }, set: { coordinator.shortcutHidden = $0 }),
                onBack: { if !coordinator.path.isEmpty { coordinator.path.removeLast() } }
            ))
        default:
            // A replaced coordinator is a new view: its identity makes SwiftUI run `appeared`, which reads the account again.
            let settings = composition.settings(account: coordinator.viewModel.state.session.activeAccountID, route: route)
            return AnyView(SettingsHost(coordinator: settings,
                                        onHostAppear: { composition.settingsDidAppear(route: route) },
                                        onHostDisappear: { composition.settingsDidDisappear(route: route, coordinator: settings) }).id(ObjectIdentifier(settings)))
        }
    }

    @ViewBuilder private var appRoot: some View {
            RFThemeScope(selection: appearance.rawValue) {
                rootGate
            }
                .overlay(alignment: .top) {
                    // Shown once after an account was removed from this device, in the top safe area so it never covers a button below.
                    if let notice = composition.removedNotice {
                        Text(notice)
                            .padding(KitMetrics.gutter)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, KitMetrics.gutter)
                            .padding(.top, KitMetrics.headerGap)
                            .accessibilityIdentifier("app-removed-notice")
                            .transition(.opacity)
                    }
                }
                .background(CaptureStateProbe(captured: $captured).frame(width: 0, height: 0).allowsHitTesting(false))
                .background(PermissionsPresentationHost(coordinator: composition.permissions))
                .sheet(item: Binding(get: { composition.forwarding }, set: { if $0 == nil { composition.forwardChosen(nil) } })) { request in
                    ForwardTargetsScreen(repository: composition.repositories.conversations, avatars: composition.repositories.avatars, mlsGroups: composition.repositories.mlsGroups, account: request.account, excluding: request.conversation,
                                         onPick: { composition.forwardChosen($0) }, onCancel: { composition.forwardChosen(nil) })
                }
                .onAppear { composition.notifier.setActive(phase == .active); composition.permissions.send(phase == .active ? .foreground : .sceneInactive); composition.startPreferences(); coordinator.send(phase == .active ? .appeared : .sceneInactive) }
                .onDisappear { coordinator.send(.disappeared) }
                .onOpenURL { coordinator.send(.deepLink($0)) }
                // The device locked: the app-lock lifecycle `device_locked` (background and foreground follow the scene phase below).
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in composition.deviceLocked() }
                // The lock and privacy cover lives in the window, above every sheet and pushed screen; sheets are dismissed as it rises.
                .onChange(of: coverWanted, initial: true) { _, wanted in
                    if wanted { composition.dismissPresentedSheets() }
                    PrivacyCover.setStateCover(visible: wanted, appearance: appearance.rawValue) { AnyView(StateCoverContent(coordinator: coordinator, composition: composition)) }
                }
                .onChange(of: coordinator.viewModel.state.session) { _, session in composition.sessionChanged(session) }
                .onChange(of: coordinator.path) { _, path in composition.pathChanged(path) }
                .onChange(of: composition.rootOnboardingPath) { _, path in composition.rootOnboardingPathChanged(path) }
                // The activation answered (the lock was read): the cover held for the app lock may go.
                .onChange(of: coordinator.viewModel.state.busy) { _, busy in if !busy { PrivacyCover.releaseAppLockHold() } }
                .onChange(of: phase) { _, phase in
                    switch phase {
                    case .active: composition.notifier.setActive(true); composition.permissions.send(.foreground); composition.startPreferences(); coordinator.send(.sceneActive); composition.returnedToForeground()
                    case .inactive: composition.notifier.setActive(false); composition.permissions.send(.sceneInactive); coordinator.send(.sceneInactive)
                    case .background: composition.notifier.setActive(false); composition.permissions.send(.sceneInactive); composition.clearLockRecovery(); composition.enterBackground(); runtime.enterBackground(coordinator)
                    @unknown default: composition.notifier.setActive(false); composition.permissions.send(.sceneInactive); coordinator.send(.sceneInactive)
                    }
                }
    }
}

/// The content of the window-level cover: the app name with the failure and retry, or the account-code field of the app lock.
private struct StateCoverContent: View {
    let coordinator: AppShellCoordinator
    let composition: AppComposition
    var body: some View {
        let state = coordinator.viewModel.state
        // Restore on an exhausted lock opens the recovery flow inside this cover, in place of the lock form.
        if state.appLocked, let account = state.session.activeAccountID, let recovery = composition.lockRecovery(for: account) {
            // The recovery keeps the cover's quiet way out under its own steps.
            OnboardingHost(coordinator: recovery)
                .safeAreaInset(edge: .bottom) {
                    AppLockCoverExitButton(exit: AppLockCoverExit(accountCount: state.session.accounts.count), enabled: !state.busy) { composition.leaveLockCover($0) }
                        .padding(.horizontal, KitMetrics.gutter)
                }
        } else {
            AppShellCover(state: state, onRetry: { coordinator.send(.retry) },
                          lock: state.appLocked ? state.session.activeAccountID.map { composition.appLock(account: $0) } : nil,
                          onExit: { composition.leaveLockCover($0) })
        }
    }
}
