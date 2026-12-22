// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import UIKit
import SwiftUI
import RFDesign
import RFLocalization
import AppData
import FeatureAppShell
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
import RFMedia
import Observation
import UserNotifications
import Push
@Observable @MainActor final class AppComposition {
    let repositories: AppRepositories
    let shell: AppShellCoordinator
    @ObservationIgnored private let devicePermissions: any DevicePermissionsRepository
    @ObservationIgnored lazy var permissions = PermissionsCoordinator(repository: devicePermissions) { [weak self] event in self?.permissionSettled(event) }
    @ObservationIgnored private var permissionWaiters: [DevicePermission: [@MainActor (Bool) -> Void]] = [:]
    /// Runs the permission explanation and system prompt for a feature and reports whether the
    /// permission is usable. Feature hosts receive this as their permission-request handler.
    func requestPermission(_ permission: DevicePermission, resolved: @escaping @MainActor (Bool) -> Void) {
        permissionWaiters[permission, default: []].append(resolved)
        permissions.send(.need(permission))
    }
    private func permissionSettled(_ event: PermissionsEvent) {
        let (permission, granted): (DevicePermission, Bool) = switch event { case .ready(let value): (value, true); case .declined(let value): (value, false) }
        let waiters = permissionWaiters.removeValue(forKey: permission) ?? []
        waiters.forEach { $0(granted) }
    }
    /// Navigation path for the dedicated root onboarding stack (fresh install with zero accounts).
    var rootOnboardingPath: [AppRoute] = []
    @ObservationIgnored lazy var onboarding = OnboardingCoordinator(repository: repositories.onboarding, nodes: repositories.nodes, pairing: repositories.pairing, credentials: repositories.credentials, created: { [weak self] account in self?.permissions.send(.accountCreated(account.id)) },
        restoreBackup: { [weak self] in
            guard let self else { return }
            let session = self.shell.viewModel.state.session
            if session.phase == .ready, session.accounts.isEmpty, session.activeAccountID == nil {
                self.rootOnboardingPath.append(.restoreBackup)
            } else {
                self.shell.send(.open(.restoreBackup))
            }
        }) { [weak self] account in
        self?.rootOnboardingPath = []
        self?.shell.path = []
        if account != nil { self?.shell.send(.retry) }
    }
    /// The locked state of a pushed screen: the lock page of the first locked account, or, when the device lists none, the way to the picker.
    func lockedScreen(message: String) -> AnyView {
        if let account = shell.viewModel.state.session.accounts.first(where: \.isLocked) { return lockPage(for: account, pushed: true) }
        return AnyView(LockedScreen(message: message, onAccounts: { [weak self] in self?.shell.send(.openAccounts) }))
    }
    /// The lock page of a locked account (not the app lock): the code field, the states and Unlock, or the recovery inside it.
    /// `pushed` pages (opened from the picker or the switcher) carry a back control and "Back to accounts", which returns to the
    /// picker (the root picker, or the switcher over the open account). The root one, which replaces the tabs while it is the
    /// only account listed, offers "Add another account" instead.
    func lockPage(for account: AccountRecord, pushed: Bool) -> AnyView {
        if let recovery = lockRecovery(for: account.id) { return AnyView(OnboardingHost(coordinator: recovery)) }
        let back: () -> Void = { [weak self] in self?.shell.closeUnlock() }
        let backToAccounts: () -> Void = { [weak self] in
            guard let self else { return }
            self.shell.closeUnlock()
            if self.shell.viewModel.state.session.activeAccountID != nil { self.shell.send(.openAccounts) }
        }
        return AnyView(AccountLockPage(model: appLock(account: account.id), onBack: pushed ? back : nil, onBackToAccounts: pushed ? backToAccounts : nil,
                                       onAddAccount: pushed ? nil : { [weak self] in self?.shell.send(.open(.onboarding)) }))
    }
    /// The app lock's code field for the active account. Success re-activates the shell only: the navigation
    /// path and any sheet stay as they were, so the same conversation is back underneath.
    /// One model per account id: a lock page pushed over another one keeps its own removal state and name.
    @ObservationIgnored private var appLockScreens: [String: AppLockModel] = [:]
    func appLock(account: String) -> AppLockModel {
        // The one account this page is bound to, by id, as `account.list` names it (only its own name and initial are drawn).
        let record = shell.viewModel.state.session.accounts.first { $0.id == account }
        if let existing = appLockScreens[account] {
            return existing
        }
        let model = AppLockModel(repository: repositories.onboarding, settings: repositories.settings, credentials: repositories.credentials, account: account, record: record,
                                 onUnlocked: { [weak self] in
                                    // A lock page opened from the picker is a pushed route: it leaves with the unlock. The app lock never moves the navigation.
                                    if self?.shell.path.contains(.unlockAccount(account)) == true { self?.shell.closeUnlock() }
                                    self?.shell.send(.retry) }, onRestore: { [weak self] in self?.restoreFromLock(account: account) },
                                 onRemoved: { [weak self] in self?.lockedAccountRemoved(account) })
        appLockScreens[account] = model; return model
    }
    /// The user left the app-lock cover for the account list ("Back to accounts") or for a new account ("Add another
    /// account"). The recovery inside the cover is dropped (its ceremony is cancelled, as on going to the background), and every
    /// screen kept for the locked account is retired before the cover comes down, so none stays on the navigation path or in
    /// memory to be reached by back, a link or a notification. Nothing builds them again meanwhile: the shell host gives the
    /// tabs no account under the shield, and `sessionChanged` retires anything built for the account once the lock ends
    /// without it open. The lock itself is untouched: the account stays locked, its wait and attempts stay as the core holds them.
    func leaveLockCover(_ exit: AppLockCoverExit) {
        guard shell.viewModel.state.appLocked else { return }
        clearLockRecovery()
        retireAccountScreens()
        shell.sheet = nil
        shell.path = []
        shell.send(exit.action)
    }
    /// Drops the feature coordinators kept for the account the window showed (inbox, chat, contacts, groups, calls, agents,
    /// tasks and settings pages); the next account builds its own.
    private func retireAccountScreens() {
        inbox?.2.send(.disappeared); inbox = nil
        currentChat?.3.send(.disappeared); currentChat = nil
        contactsPages.values.forEach { $0.send(.disappeared) }; contactsPages = [:]; contactsAccount = nil
        for module in mlsModules.values { module.stop(); module.reset() }; mlsModules = [:]
        endAndClearActiveCall()
        historyCalls?.1.send(.disappeared); historyCalls = nil
        currentAgents?.1.send(.disappeared); currentAgents = nil
        settingsPages.values.forEach(retireSettings); settingsPages = [:]; visibleSettingsRoutes = []; settingsAccount = nil
        directPeerHints = [:]
    }
    /// Shown at the top after an account was removed from this device ("<name> was removed from this device."); clears itself.
    private(set) var removedNotice: String?
    @ObservationIgnored private var removedNoticeTask: Task<Void, Never>?
    /// The SDK erased the locked account (`account.remove_local`). Drop what the client holds for it, forget the cover's
    /// state and go where the app goes when an account disappears: the shell reads the accounts again and shows the
    /// account picker when others exist, onboarding otherwise.
    private func lockedAccountRemoved(_ account: String) {
        // The name is read before anything else changes: the session no longer lists the account once it is read again.
        let record = appLockScreens[account]?.account ?? shell.viewModel.state.session.accounts.first { $0.id == account }
        let name = (record ?? AccountRecord(id: account, displayName: "", isLocked: true)).title()
        showRemovedNotice(name)
        repositories.credentials.deleteBiometricUnlockCode(accountID: account)
        clearLockRecovery()
        appLockScreens[account] = nil
        accountLocked()
        rootOnboardingPath = []
        shell.path = []
        shell.send(.retry)
        landAfterRemoval()
    }
    /// Once the session is re-read after a removal the shell follows one rule: another open account's workspace,
    /// the root picker, the remaining account's lock page, or the root onboarding gate when no account remains.
    private func landAfterRemoval() {
        Task { [weak self] in
            await self?.shell.viewModel.settle()
            guard let self, !self.shell.viewModel.state.privacyShield, self.shell.viewModel.state.session.phase == .ready,
                  self.shell.viewModel.state.session.activeAccountID == nil else { return }
            self.shell.send(.selectTab(.messages))
        }
    }
    /// An account was removed from the Settings page: the same landing and toast as a removal from the lock page.
    private func accountRemovedFromSettings(_ name: String) {
        showRemovedNotice(name)
        accountLocked(); shell.path = []; shell.send(.retry)
        landAfterRemoval()
    }
    /// An account was permanently deleted from Settings (`account.delete`).
    private func accountDeletedFromSettings(_ name: String) {
        showNotice(key: "app.deleted.notice", name: name)
        retireAccountScreens()
        accountLocked(); rootOnboardingPath = []; shell.path = []; shell.send(.retry)
        landAfterRemoval()
    }
    /// This secondary mobile device was unlinked from Settings (`device.unlink_self`).
    private func accountUnlinkedFromSettings(_ name: String) {
        showNotice(key: "app.unlinked.notice", name: name)
        retireAccountScreens()
        accountLocked(); rootOnboardingPath = []; shell.path = []; shell.send(.retry)
        landAfterRemoval()
    }
    /// A peer device was revoked from Settings (`device.revoke`): return to `.devices` and refresh its list.
    private func deviceRevokedFromSettings(_ deviceID: String) {
        if shell.popRevokedDevice(deviceID) {
            settingsPages[.devices]?.send(SettingsAction.refresh)
        }
    }
    /// Hangs up any active CallKit call cleanly BEFORE `account.delete` or `device.unlink_self` starts,
    /// without touching push routes, media caches, or biometric Keychain entries prior to SDK `Ok`.
    private func prepareForDestructiveAccountAction() {
        endAndClearActiveCall()
        callService.stop()
    }
    private func showRemovedNotice(_ name: String) {
        showNotice(key: "app.removed.notice", name: name)
    }
    private func showNotice(key: String, name: String) {
        removedNotice = RFSentence.compose(RamfluxAppStrings.text(key), [.untrusted(name)], locale: .current)
        removedNoticeTask?.cancel()
        removedNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.removedNotice = nil
        }
    }
    /// The recovery flow the lock cover shows in place of the lock form after Restore on an exhausted lock, keyed by the
    /// locked account. It is drawn inside the cover, so no shell route opens under it and no account content is reached.
    /// Back dismisses it. It is cleared when the app goes to the background and when the lock lifts.
    private(set) var lockRecovery: (account: String, coordinator: OnboardingCoordinator)?
    /// The recovery flow for `account` while the cover shows that account's lock; nil for any other account.
    func lockRecovery(for account: String) -> OnboardingCoordinator? {
        guard let lockRecovery, lockRecovery.account == account else { return nil }
        return lockRecovery.coordinator
    }
    func restoreFromLock(account: String) {
        guard lockRecovery == nil else { return }
        // A refusal that moves the lock screen closes the recovery; the cover reads the app-lock state again and shows the
        // lock form with the countdown or the exhausted page. A success keeps the cover until the state says unlocked.
        let coordinator = OnboardingCoordinator(repository: repositories.onboarding, nodes: repositories.nodes, credentials: repositories.credentials, initialState: .recoverLockedAccount(account, name: appLockScreens[account]?.account?.displayName ?? shell.viewModel.state.session.accounts.first { $0.id == account }?.displayName ?? ""),
            lockRecoveryEnded: { [weak self] failure in
                self?.lockRecovery = nil
                self?.appLockScreens[account]?.recoveryEnded(failure)
            }) { [weak self] recovered in
            self?.lockRecovery = nil
            if recovered != nil { self?.shell.send(.retry) }
        }
        lockRecovery = (account, coordinator)
    }
    /// The recovery ceremony for a restored account whose networking is pending, opened from the backup done step or the
    /// account page. It is bound to that account (no id to type); its local code field takes the code set at restore. Any
    /// end leaves the page, and a recovered account makes the shell read the accounts again.
    @ObservationIgnored private var networkingRecoveries: (account: String, coordinator: OnboardingCoordinator)?
    func networkingRecovery(account: String) -> OnboardingCoordinator {
        if let networkingRecoveries, networkingRecoveries.account == account { return networkingRecoveries.coordinator }
        if let previous = networkingRecoveries?.coordinator { Task { @MainActor in previous.send(.disappeared) } }
        let name = shell.viewModel.state.session.accounts.first { $0.id == account }?.displayName ?? ""
        let coordinator = OnboardingCoordinator(repository: repositories.onboarding, nodes: repositories.nodes, credentials: repositories.credentials, initialState: .recoverRestoredAccount(account, name: name)) { [weak self] recovered in
            guard let self else { return }
            if self.networkingRecoveries?.account == account { self.networkingRecoveries = nil }
            self.rootOnboardingPath = []
            self.shell.path = []
            if recovered != nil { self.shell.send(.retry) }
        }
        networkingRecoveries = (account, coordinator)
        return coordinator
    }
    /// Drops the lock's recovery flow so the next lock shows the code form, not the recovery page.
    func clearLockRecovery() {
        lockRecovery?.coordinator.send(.disappeared)
        lockRecovery = nil
        for model in appLockScreens.values { model.conceal() }
    }
    /// The content of a tab for `account`, as the shell host asks for it (the host passes no account while its shield is up).
    /// The Messages, Groups and Agents tabs build and keep that account's coordinator; More needs no account.
    func tabContent(_ tab: AppTab, account: String?) -> AnyView? {
        if tab == .messages, let account { return AnyView(VStack(spacing: 0) { NotificationPermissionBanner(state: permissions.viewModel.state, onAction: permissions.send); ConversationsHost(coordinator: conversations(account: account)) }) }
        if tab == .groups, let account { return AnyView(MlsGroupsHost(model: mlsGroups(account: account), embedded: true)) }
        if tab == .agents, let account { return AnyView(AgentsHost(coordinator: agents(account: account))) }
        if tab == .more {
            let shell = shell
            return AnyView(MoreHubScreen(
                order: Binding(get: { shell.shortcutOrder }, set: { shell.shortcutOrder = $0 }),
                hidden: Binding(get: { shell.shortcutHidden }, set: { shell.shortcutHidden = $0 }),
                onAction: { shell.send($0) }
            ))
        }
        return nil
    }
    /// Unread badge counts for the bottom tab bar for the active unlocked account (0 when locked or no unread).
    func tabUnreadCounts(account: String?) -> (messages: UInt, groups: UInt) {
        _ = inboxGeneration
        guard let account else { return (0, 0) }
        let messages: UInt = if let inbox, inbox.0 == account {
            inbox.2.viewModel.state.rows.reduce(0) { total, row in
                row.muted ? total : total + (row.unreadCount ?? 0)
            }
        } else {
            0
        }
        let groups: UInt = if let module = mlsModules[account] {
            module.list.rows.reduce(0) { total, row in
                total + UInt(max(0, row.unread))
            }
        } else {
            0
        }
        return (messages, groups)
    }
    /// The accounts whose feature coordinators are kept in memory (inbox, chat, contacts, groups, calls, agents and
    /// settings pages).
    var accountsWithScreens: Set<String> {
        var accounts = Set([inbox?.0, currentChat?.0, activeCallSession?.account, historyCalls?.0, currentAgents?.0].compactMap { $0 })
        if !contactsPages.isEmpty, let contactsAccount { accounts.insert(contactsAccount) }
        accounts.formUnion(mlsModules.keys)
        if !settingsPages.isEmpty, let settingsAccount { accounts.insert(settingsAccount) }
        return accounts
    }
    @ObservationIgnored private var inbox: (String, String, ConversationsCoordinator)?
    /// Bumped asynchronously when `inbox` is created so `tabUnreadCounts` re-subscribes without
    /// mutating `@Observable` state during SwiftUI `body` evaluation.
    private var inboxGeneration: UInt64 = 0
    func conversations(account: String) -> ConversationsCoordinator {
        let title = shell.viewModel.state.session.accounts.first { $0.id == account }?.displayName ?? ""
        // The title is part of the coordinator: while the app lock is engaged the SDK hides the account's name, so the
        // inbox is built again once the real name is back after the unlock.
        if let inbox, inbox.0 == account, inbox.1 == title { return inbox.2 }
        if let previous = inbox?.2 { Task { @MainActor in previous.send(.disappeared) } }
        let coordinator = ConversationsCoordinator(repository: repositories.conversations, identity: repositories.identity, avatars: repositories.avatars, mlsGroups: repositories.mlsGroups, account: account, accountTitle: title) { [weak self] route in self?.shell.send(.open(route)) }
        inbox = (account, title, coordinator)
        Task { @MainActor [weak self] in self?.inboxGeneration &+= 1 }
        return coordinator
    }
    @ObservationIgnored private var currentChat: (String, String, String?, ChatCoordinator)?
    /// Peer contacts remembered when opening a direct conversation or call from Contacts, so the header
    /// shows the contact's name, avatar and agent marker immediately even before the inbox lists the row.
    @ObservationIgnored private var directPeerHints: [String: ContactRecord] = [:]
    /// Opens a conversation; `group` is the SDK `group_id` of a group conversation (nil for a direct one).
    func chat(account: String, conversation: String, group: String? = nil, title: String? = nil) -> ChatCoordinator {
        if let currentChat, currentChat.0 == account, currentChat.1 == conversation, currentChat.2 == group { return currentChat.3 }
        if let previous = currentChat?.3 { Task { @MainActor in previous.send(.disappeared) } }
        // A direct conversation takes the name its directory row or contacts hint resolved (contact name or short identifier).
        let row = inbox.flatMap { $0.0 == account ? $0.2.viewModel.state.rows.first { $0.id == conversation } : nil }
        let hint = group == nil ? directPeerHints[account + "\u{0}" + conversation] : nil
        let hintName = hint.flatMap { $0.displayName.isEmpty ? nil : $0.displayName }
        let resolved = title ?? row?.title ?? hintName
        let peer = group == nil ? (row?.peer ?? hint?.id) : nil
        let isAgent = group == nil && (row?.classification.isAIAgent == true || hint?.classification.isAIAgent == true)
        let coordinator = ChatCoordinator(repository: repositories.chat, cards: repositories.cards, identity: repositories.identity, avatars: repositories.avatars, agents: repositories.agents, peerContact: peer, account: account, conversation: conversation, isGroup: group != nil, groupID: group, title: resolved,
                                          peerIsAgent: isAgent) { [weak self] event in
            self?.chatEvent(event, account: account, conversation: conversation)
        }
        currentChat = (account, conversation, group, coordinator); return coordinator
    }
    /// A message waiting for its forward target; drives the conversation picker sheet.
    struct ForwardRequest: Identifiable, Equatable { let id: String; let account: String; let conversation: String }
    var forwarding: ForwardRequest?
    private func chatEvent(_ event: ChatEvent, account: String, conversation: String) {
        switch event {
        case .navigate(let route): shell.send(.open(route))
        case .requestPermission(let permission):
            requestPermission(permission) { [weak self] granted in self?.openChat(account, conversation)?.send(.permissionResolved(permission, granted: granted)) }
        case .chooseForwardTarget(let message): forwarding = ForwardRequest(id: message, account: account, conversation: conversation)
        case .messageSubmitted: break
        case .readMarked:
            if let inbox, inbox.0 == account, inbox.2.viewModel.isObserving {
                inbox.2.send(.refresh)
            }
        }
    }
    /// The picker closed: forwards to the chosen conversation, or does nothing when it was cancelled.
    func forwardChosen(_ target: ForwardTarget?) {
        guard let request = forwarding else { return }
        forwarding = nil
        guard let target, let chat = openChat(request.account, request.conversation) else { return }
        chat.send(.forwardTo(messageID: request.id, conversation: target.conversation, groupID: target.groupID))
    }
    /// Closes every presented sheet (account picker, forward target, permission prompts) while the cover rises.
    func dismissPresentedSheets() {
        shell.sheet = nil
        forwardChosen(nil)
        let permission = permissions.viewModel.state
        if permission.explanation != nil { permissions.send(.cancelExplanation) }
        if permission.permissionNeeded != nil { permissions.send(.dismissNeeded) }
    }
    private func openChat(_ account: String, _ conversation: String) -> ChatCoordinator? {
        guard let currentChat, currentChat.0 == account, currentChat.1 == conversation else { return nil }
        return currentChat.3
    }
    @ObservationIgnored private var contactsPages: [ContactsMode: ContactsCoordinator] = [:]
    @ObservationIgnored private var contactsAccount: String?
    func contacts(account: String, mode: ContactsMode) -> ContactsCoordinator {
        if contactsAccount != account {
            let previous = Array(contactsPages.values)
            contactsPages = [:]
            contactsAccount = account
            if !previous.isEmpty { Task { @MainActor in previous.forEach { $0.send(.disappeared) } } }
        }
        if let existing = contactsPages[mode] { return existing }
        let ownDisplayName = shell.viewModel.state.session.accounts.first { $0.id == account }?.displayName
        let coordinator = ContactsCoordinator(repository: repositories.contacts, identity: repositories.identity, avatars: repositories.avatars, settings: repositories.settings, account: account, ownDisplayName: ownDisplayName, mode: mode,
                                              onDirectContact: { [weak self] conversation, contact in
            self?.directPeerHints[account + "\u{0}" + conversation] = contact
        }) { [weak self] route in self?.shell.send(.open(route)) }
        contactsPages[mode] = coordinator; return coordinator
    }
    /// One MLS group session per account: it owns the join, send and timeline records, so they outlive every view. Lock
    /// and removal clear it; it refuses writes until the account is admitted again after the unlock.
    @ObservationIgnored private var mlsSessions: [String: MlsGroupSession] = [:]
    @ObservationIgnored private var mlsModules: [String: MlsGroupsCoordinator] = [:]
    func mlsSession(account: String) -> MlsGroupSession {
        if let existing = mlsSessions[account] { return existing }
        let session = MlsGroupSession(account: account, repository: repositories.mlsGroups)
        mlsSessions[account] = session; return session
    }
    /// The MLS groups module of an account.
    func mlsGroups(account: String) -> MlsGroupsCoordinator {
        if let existing = mlsModules[account] { return existing }
        let module = MlsGroupsCoordinator(session: mlsSession(account: account), account: account, contacts: repositories.contacts, chat: repositories.chat, conversations: repositories.conversations, agents: repositories.agents, settings: repositories.settings, cards: repositories.cards)
        module.onOpenGroup = { [weak self] group in
            self?.shell.send(.open(.groupConversation(group, group: group, title: nil)))
        }
        module.onOpenRoute = { [weak self] route in
            self?.shell.send(.open(route))
        }
        module.onRequestPermission = { [weak self] permission, resolved in
            self?.requestPermission(permission, resolved: resolved)
        }
        mlsModules[account] = module; return module
    }
    private func clearMlsSession(_ account: String, forget: Bool) async {
        let session = mlsSessions[account]
        mlsModules[account]?.stop(); mlsModules[account]?.reset(); mlsModules[account] = nil
        if forget { mlsSessions[account] = nil; MlsGroupsCoordinator.purgeNoticeFlags(account: account) }
        await session?.clear()
    }
    struct ActiveCallSession: Identifiable {
        let id = UUID()
        let account: String
        let coordinator: CallsCoordinator
        var minimized: Bool
    }
    var activeCallSession: ActiveCallSession?
    @ObservationIgnored private var historyCalls: (String, CallsCoordinator)?
    @ObservationIgnored private var suppressedLiveCallIDs: Set<String> = []

    func callsHistory(account: String) -> CallsCoordinator {
        if let historyCalls, historyCalls.0 == account { return historyCalls.1 }
        if let previous = historyCalls?.1 { Task { @MainActor in previous.send(.disappeared) } }
        let coordinator = makeCallsCoordinator(account: account, mode: .history, preferVideo: false, dialPeerName: nil, autoDial: false)
        historyCalls = (account, coordinator)
        return coordinator
    }

    func openCall(account: String, conversation: String, video: Bool = false) {
        if let current = activeCallSession, current.account == account {
            let state = current.coordinator.viewModel.state
            let stage = state.stage
            let sameConversation = state.mode == .dial(conversation) || state.selected?.conversationID == conversation
            let isLive = stage.map { [.outgoing, .incoming, .connecting, .inCall, .connectionLost].contains($0) } ?? false
            if sameConversation && stage != .ended && stage != .failed {
                restoreActiveCall()
                return
            }
            if isLive {
                restoreActiveCall()
                return
            }
            current.coordinator.send(.disappeared)
            activeCallSession = nil
        }
        let coordinator = makeCallsCoordinator(
            account: account,
            mode: .dial(conversation),
            preferVideo: video,
            dialPeerName: resolvedDialPeerName(account: account, conversation: conversation),
            autoDial: true
        )
        activeCallSession = ActiveCallSession(account: account, coordinator: coordinator, minimized: false)
    }

    func presentIncomingCall(account: String, row: CallRecord) {
        suppressedLiveCallIDs.remove(row.id)
        if let current = activeCallSession, current.account == account {
            if current.coordinator.viewModel.state.selected?.id == row.id {
                return
            }
            if let stage = current.coordinator.viewModel.state.stage,
               [.outgoing, .incoming, .connecting, .inCall, .connectionLost].contains(stage) {
                return
            }
            current.coordinator.send(.disappeared)
            activeCallSession = nil
        }
        let coordinator = makeCallsCoordinator(
            account: account,
            mode: .detail(row.id),
            preferVideo: row.videoNegotiated || row.videoOffered,
            dialPeerName: resolvedDialPeerName(account: account, conversation: row.conversationID),
            autoDial: false
        )
        activeCallSession = ActiveCallSession(account: account, coordinator: coordinator, minimized: false)
    }

    private func ensureLiveCallSession(account: String, row: CallRecord) {
        guard activeCallSession == nil, !suppressedLiveCallIDs.contains(row.id) else { return }
        let coordinator = makeCallsCoordinator(
            account: account,
            mode: .detail(row.id),
            preferVideo: row.videoNegotiated || row.videoOffered,
            dialPeerName: resolvedDialPeerName(account: account, conversation: row.conversationID),
            autoDial: false
        )
        activeCallSession = ActiveCallSession(account: account, coordinator: coordinator, minimized: false)
    }

    func minimizeActiveCall() {
        guard var session = activeCallSession else { return }
        if session.coordinator.viewModel.state.camera {
            session.coordinator.send(.control(.camera(false)))
        }
        session.minimized = true
        activeCallSession = session
    }

    func restoreActiveCall() {
        guard var session = activeCallSession else { return }
        session.minimized = false
        activeCallSession = session
    }

    func endAndClearActiveCall(callID: String? = nil) {
        if let callID, !callID.isEmpty {
            if suppressedLiveCallIDs.count > 32 { suppressedLiveCallIDs.removeAll() }
            suppressedLiveCallIDs.insert(callID)
        }
        guard let session = activeCallSession else { return }
        activeCallSession = nil
        session.coordinator.send(.disappeared)
    }

    func enterBackground() {
        repositories.session.noteBackgroundTransition()
        if let session = activeCallSession, session.coordinator.viewModel.state.camera {
            session.coordinator.send(.control(.camera(false)))
        }
    }

    private func resolvedDialPeerName(account: String, conversation: String) -> String? {
        if let currentChat, currentChat.0 == account, currentChat.1 == conversation {
            let title = currentChat.3.viewModel.state.displayTitle
            if !title.isEmpty && title != conversation { return title }
        }
        if let inbox, inbox.0 == account, let row = inbox.2.viewModel.state.rows.first(where: { $0.id == conversation }), !row.title.isEmpty, row.title != conversation {
            return row.title
        }
        if let hint = directPeerHints[account + "\u{0}" + conversation], !hint.displayName.isEmpty {
            return hint.displayName
        }
        return nil
    }

    private func makeCallsCoordinator(account: String, mode: CallsMode, preferVideo: Bool, dialPeerName: String?, autoDial: Bool) -> CallsCoordinator {
        CallsCoordinator(
            repository: repositories.calls,
            microphone: repositories.microphone,
            avatars: repositories.avatars,
            account: account,
            mode: mode,
            preferVideo: preferVideo,
            dialPeerName: dialPeerName,
            autoDial: autoDial,
            permissions: self,
            peerNames: ContactCallPeerNames(contacts: repositories.contacts),
            onOutgoing: { [weak self] row in
                guard let service = self?.callService else { return }
                Task { await service.outgoingStarted(row) }
            },
            onMuteChanged: { [weak self] callID, muted in
                guard let service = self?.callService else { return }
                Task { await service.requestMute(callID: callID, muted: muted) }
            }
        )
    }
    @ObservationIgnored private var currentAgents: (String, AgentsCoordinator)?
    func agents(account: String) -> AgentsCoordinator {
        if let currentAgents, currentAgents.0 == account { return currentAgents.1 }
        if let previous = currentAgents?.1 { Task { @MainActor in previous.send(.disappeared) } }
        let coordinator = AgentsCoordinator(repository: repositories.agents, account: account) { [weak self] event in if case .navigate(let route) = event { self?.shell.send(.open(route)) } }
        currentAgents = (account, coordinator); return coordinator
    }
    var appearance: AppearanceMode = .system
    @ObservationIgnored private var preferenceTask: Task<Void, Never>?
    /// One coordinator per Settings page on the navigation path, for one account. Settings pages stack (Settings, Account,
    /// Privacy, App lock), and SwiftUI rebuilds every destination on the path when the shell changes: a single cached page
    /// made each rebuild replace the others, so the page on top lost its state and its pending change.
    @ObservationIgnored private var settingsPages: [AppRoute: SettingsCoordinator] = [:]
    @ObservationIgnored private var visibleSettingsRoutes: Set<AppRoute> = []
    @ObservationIgnored private var settingsAccount: String?
    /// Pure read/lazy-create for SwiftUI `body`: NEVER synchronously mutates `@Observable` state of
    /// existing coordinators or retires popped routes (doing so during `body` creates an infinite
    /// Observation tracking feedback loop on NavigationStack Back transitions).
    func settings(account: String?, route: AppRoute) -> SettingsCoordinator {
        // A nil account is the shell reporting none for a moment (a foreground still opening, a failed activation), not a
        // different account: the open pages keep their account and their state. Only a real change replaces them.
        if let account, account != settingsAccount {
            let stale = Array(settingsPages.values)
            settingsPages = [:]; visibleSettingsRoutes = []; settingsAccount = account
            if !stale.isEmpty { Task { @MainActor [weak self] in stale.forEach { self?.retireSettings($0) } } }
        }
        if let page = settingsPages[route] {
            return page
        }
        let owner = account ?? settingsAccount
        let accountRecord = shell.viewModel.state.session.accounts.first { $0.id == owner }
        let coordinator = SettingsCoordinator(repository: repositories.settings, backup: repositories.backup, pairing: repositories.pairing, nodes: repositories.nodes,
            preferences: repositories.preferences, avatars: repositories.avatars, credentials: repositories.credentials,
            beforeDestructiveAccountAction: { [weak self] in self?.prepareForDestructiveAccountAction() },
            account: owner, accountRecord: accountRecord, route: route) { [weak self] event in
            switch event {
            case .navigate(let route):
                guard let self else { return }
                if !self.rootOnboardingPath.isEmpty, self.shell.viewModel.state.session.activeAccountID == nil {
                    self.rootOnboardingPath.append(route)
                } else {
                    self.shell.send(.open(route))
                }
            case .locked:
                self?.settingsPages.values.forEach { self?.retireSettings($0) }
                self?.settingsPages = [:]
                self?.visibleSettingsRoutes = []
                self?.settingsAccount = nil
                self?.accountLocked(); self?.shell.path = []; self?.shell.send(.retry)
            case .appearanceChanged(let mode): self?.appearance = mode
            case .appLockChanged(let enabled): Task { [session = self?.repositories.session] in await session?.appLockConfigured(enabled: enabled) }
            case .restored: self?.rootOnboardingPath = []; self?.shell.path = []; self?.shell.send(.retry)
            case .recoverNetworking(let account):
                guard let self else { return }
                let session = self.shell.viewModel.state.session
                if !self.rootOnboardingPath.isEmpty || (session.accounts.isEmpty && session.activeAccountID == nil) {
                    self.rootOnboardingPath.append(.recoverNetworking(account))
                } else {
                    self.shell.send(.open(.recoverNetworking(account)))
                }
            case .removed(let name): self?.accountRemovedFromSettings(name)
            case .deleted(let name): self?.accountDeletedFromSettings(name)
            case .unlinked(let name): self?.accountUnlinkedFromSettings(name)
            case .deviceRevoked(let deviceID): self?.deviceRevokedFromSettings(deviceID)
            case .openSystemSettings: if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
        settingsPages[route] = coordinator; return coordinator
    }
    func settingsDidAppear(route: AppRoute) {
        visibleSettingsRoutes.insert(route)
    }
    func settingsDidDisappear(route: AppRoute, coordinator: SettingsCoordinator) {
        visibleSettingsRoutes.remove(route)
        if !shell.path.contains(route), !rootOnboardingPath.contains(route), settingsPages[route] === coordinator {
            settingsPages[route] = nil
            retireSettings(coordinator)
        }
    }
    /// Retires off-screen settings routes that were popped off `shell.path` or `rootOnboardingPath`
    /// (called from `.onChange`, outside SwiftUI `body`). Routes still animating out stay alive until `settingsDidDisappear`.
    func pathChanged(_ path: [AppRoute]) {
        retirePoppedSettingsRoutes()
    }
    func rootOnboardingPathChanged(_ path: [AppRoute]) {
        retirePoppedSettingsRoutes()
    }
    private func retirePoppedSettingsRoutes() {
        let onPath = Set(shell.path).union(rootOnboardingPath)
        for (open, page) in Array(settingsPages) where !onPath.contains(open) && !visibleSettingsRoutes.contains(open) {
            settingsPages[open] = nil
            retireSettings(page)
        }
    }
    private func retireSettings(_ page: SettingsCoordinator) {
        page.send(SettingsAction.disappeared); page.send(BackupAction.disappeared); page.send(PairingAction.disappeared)
    }
    /// Local message notifications while the app is not active (see docs/permissions.md).
    @ObservationIgnored lazy var notifier = MessageNotifier(conversations: repositories.conversations, center: NativeMessageNotificationCenter())
    @ObservationIgnored private var notificationDelegate: MessageNotificationDelegate?
    #if canImport(PushKit) && os(iOS)
    @ObservationIgnored private var voipPushController: VoipPushController?
    #endif
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var networkBinding: NetworkChangeBinding?
    @ObservationIgnored private var sessionEventsTask: Task<Void, Never>?
    /// The Settings delivery page for the active account.
    @ObservationIgnored private(set) lazy var delivery = DeliveryCoordinator(repository: repositories.delivery, account: { [weak self] in self?.shell.viewModel.state.session.activeAccountID })
    /// Registers the unlocked account's APNs and PushKit VoIP push routes in both Debug and Release.
    @ObservationIgnored lazy var routeRegistrar = RouteRegistrar(repository: repositories.pushRoutes, registry: RouteRegistry(), store: DeliveryLocalStore())
    /// The in-app banner on screen, if any. It lives in memory only: never logged, restored or donated.
    var banner: InAppBanner?
    /// New incoming messages while the app is in the foreground, from the same directory stream as the
    /// notifier; the conversation on screen, muted conversations and own messages raise nothing.
    @ObservationIgnored lazy var bannerFeed = InAppBannerFeed(conversations: repositories.conversations, chat: repositories.chat,
        isOpen: { [weak self] id in self?.isConversationOpen(id) ?? false }, deliver: { [weak self] banner in self?.banner = banner })
    private func isConversationOpen(_ id: String) -> Bool {
        switch shell.path.last {
        case .conversation(let open)?: open == id
        case .groupConversation(let open, _, _)?: open == id
        default: false
        }
    }
    /// A tap on the banner opens its conversation through the shell's route policy; while the app is locked
    /// the shell holds the route until the unlock completes.
    func openBanner(_ banner: InAppBanner) {
        self.banner = nil
        shell.send(.openWhenReady(banner.route, account: banner.account))
    }
    func dismissBanner(_ id: UUID) { if banner?.id == id { banner = nil } }
    /// The scene is about to become inactive: no banner may be on screen for the snapshot.
    private func sceneResigning() { banner = nil; bannerFeed.setForeground(false) }
    /// Follows the active unlocked account; a locked session stops notifications, a concealed one keeps them.
    func sessionChanged(_ session: SessionSnapshot) {
        // Sync open settings & app-lock models outside SwiftUI `body`.
        for record in session.accounts {
            if let lock = appLockScreens[record.id], lock.account != record { lock.account = record }
        }
        if session.activeAccountID != nil, !rootOnboardingPath.isEmpty {
            rootOnboardingPath = []
        }
        if let active = session.activeAccountID {
            if let existingCallAccount = activeCallSession?.account, existingCallAccount != active {
                endAndClearActiveCall()
            }
            if let existing = settingsAccount, existing != active {
                let stale = Array(settingsPages.values)
                settingsPages = [:]; visibleSettingsRoutes = []; settingsAccount = active
                stale.forEach(retireSettings)
            } else if settingsAccount == active, let record = session.accounts.first(where: { $0.id == active }) {
                for page in settingsPages.values { page.viewModel.updateAccount(record) }
            }
        }
        // The lock-recovery state is keyed by the locked account: a change of account drops it (G05f audit F4).
        if let lockRecovery, lockRecovery.account != session.activeAccountID { clearLockRecovery() }
        // Not ready (opening, failed, stopped): nothing of the account is followed for banners or notifications.
        guard session.phase == .ready else { notifier.follow(account: nil); bannerFeed.follow(account: nil); banner = nil; return }
        // An engaged app lock: nothing of the account runs (notifications, banners, calls, sends) until the code is entered.
        // The delivered notifications go with the lock; while it is on, posts carry only the generic "New message".
        guard !session.appLocked else {
            // The app lock seals every account open in the chat (not only the one on screen), queued in
            // order with the unlocks so a fast unlock never runs before it.
            chatLifecycle.seal(chat: repositories.chat)
            // The chat drops its decoded unsent rows (captions, file names, prepare ids) while locked;
            // it reads them again from the sealed store after the unlock.
            currentChat?.3.send(.appLocked)
            notifier.follow(account: nil); bannerFeed.follow(account: nil); notifier.appLockEngaged()
            lockWasEngaged = true; lockHeldAccount = session.activeAccountID; accountLocked(); return
        }
        if lockWasEngaged {
            lockWasEngaged = false; clearLockRecovery()
            // Only the code of the account the lock held brings its screens back. The lock can also end with no account open
            // (the user left the cover for the account list or a new account) or with another one: the held account stays
            // locked, so nothing of it may stay in memory or read again; screens built for it meanwhile are retired too.
            if let held = lockHeldAccount, session.activeAccountID == held { reloadScreensAfterAppLock() } else { retireAccountScreens() }
            lockHeldAccount = nil
        }
        notifier.follow(account: session.activeAccountID)
        bannerFeed.follow(account: session.activeAccountID)
        if banner?.account != session.activeAccountID { banner = nil }
        guard session.activeAccountID != unlockedAccount else { return }
        unlockedAccount = session.activeAccountID
        callService.stop()
        guard let account = session.activeAccountID else { return }
        // The account is admitted again: the MLS session accepts writes after a lock cleared it.
        if let mls = mlsSessions[account] { Task { await mls.admit() } }
        // After unlock: queued sends resume with their operation ids, and the system call UI follows the account.
        chatLifecycle.unlock(account: account, chat: repositories.chat)
        callService.start(account: account)
        UIApplication.shared.registerForRemoteNotifications()
        Task { [routeRegistrar] in await routeRegistrar.register(account: account) }
    }
    /// The app lock was engaged and has not been released yet.
    @ObservationIgnored private var lockWasEngaged = false
    /// The account the engaged app lock held (the active account of the locked session).
    @ObservationIgnored private var lockHeldAccount: String?
    /// The code was accepted: the screens kept as they were (same navigation path) failed their reads while the lock was
    /// engaged, so each open one reads again instead of showing the locked state it caught.
    private func reloadScreensAfterAppLock() {
        inbox?.2.send(.refresh)
        currentChat?.3.send(.refresh)
        contactsPages.values.forEach { $0.send(.refresh) }
        for module in mlsModules.values { module.refresh() }
        activeCallSession?.coordinator.send(.refresh)
        historyCalls?.1.send(.refresh)
        currentAgents?.1.send(.retry)
        for (route, page) in settingsPages where shell.path.contains(route) { page.send(SettingsAction.refresh) }
    }
    /// The account the composition last saw unlocked; calls and the outbox follow it.
    @ObservationIgnored private var unlockedAccount: String?
    /// The chat's seals and unlocks, run in the order they were asked for.
    @ObservationIgnored private let chatLifecycle = ChatLifecycleQueue()
    /// One system call integration per process (one CallKit provider). It reports nothing while the
    /// media engine refuses (see docs/app-shell.md, "Calls and the media engine boundary").
    @ObservationIgnored private(set) lazy var callService: CallSystemService = {
        let service = CallSystemService(
            repository: repositories.calls,
            provider: CallKitProvider(supportsVideo: true),
            audio: CallAudioSession(),
            peerNames: ContactCallPeerNames(contacts: repositories.contacts)
        )
        service.onIncomingCall = { [weak self] account, row in
            guard let self, self.unlockedAccount == account, !self.shell.viewModel.state.privacyShield else { return }
            self.presentIncomingCall(account: account, row: row)
        }
        service.onLiveCallObserved = { [weak self] account, row in
            guard let self, self.unlockedAccount == account, !self.shell.viewModel.state.privacyShield else { return }
            self.ensureLiveCallSession(account: account, row: row)
        }
        return service
    }()
    /// Call wakes that must ring (PushKit and the debug injector) report a placeholder to the system call UI.
    @ObservationIgnored private(set) lazy var callWakeHandler = CallWakeHandler(bridge: callService.bridge)
    /// Handles a PushKit VoIP incoming push synchronously on the main actor. Always reports an
    /// incoming call to CallKit before invoking `completion()` to satisfy iOS 13+ PushKit rules.
    func handleVoipPush(_ payload: WakePayload, completion: @escaping @MainActor () -> Void) {
        guard payload.wakeClass == .call, let routeTag = payload.routeTag else {
            PushLog.call.notice("push.voip.invalid")
            callWakeHandler.reportInvalidPushSync(completion: completion)
            return
        }
        callWakeHandler.ringSync { _ in
            completion()
        }
        Task { [weak self] in
            await self?.wakeSessionForIncomingCall(routeTag: routeTag)
        }
    }
    /// Wakes a suspended or cold-launched session so Core reconnects and delivers the real
    /// `incomingRinging` row that adopts the PushKit CallKit placeholder. If activation fails or the
    /// account is locked / unavailable, ends the placeholder immediately so CallKit never hangs.
    private func wakeSessionForIncomingCall(routeTag: String) async {
        let sessionState = shell.viewModel.state.session
        if sessionState.phase != .ready {
            let result = await repositories.session.activate()
            if case .failure = result {
                callWakeHandler.cancelPlaceholder()
                return
            }
        } else {
            await repositories.session.networkRecovered()
        }
        guard let account = unlockedAccount ?? RouteRegistry()?.account(for: routeTag),
              shell.viewModel.state.session.activeAccountID == account,
              !shell.viewModel.state.appLocked else {
            callWakeHandler.cancelPlaceholder()
            return
        }
        callService.start(account: account)
    }
    /// A remote notification delivered to the app process (clears, debug wakes). Returns what the system is told.
    func handleRemoteWake(_ userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        #if RAMFLUX_DEBUG_WAKE
        if let mode = DebugWakeInjector.mode(userInfo: userInfo) { await runDebugWake(mode, payload: WakePayload(userInfo: userInfo)); return .newData }
        #endif
        let payload = WakePayload(userInfo: userInfo)
        // While the app is active in the foreground, the full Core client already owns the data root
        // and receives messages directly; skip wake-fetch lock contention and only refresh MLS.
        if UIApplication.shared.applicationState == .active, payload.wakeClass == .message {
            if let account = unlockedAccount {
                Task { [mls = mlsSession(account: account)] in await mls.refreshAll() }
            }
            return .noData
        }
        let output = await WakeHost.processor().process(payload: payload, original: nil, source: .remoteNotification)
        if let account = unlockedAccount, case .showGeneric(.message) = output.result {
            Task { [mls = mlsSession(account: account)] in await mls.refreshAll() }
        }
        // Only a clear acts here (it removes the generic notification); there is nothing to fetch for a background push.
        return output.result == .clearMessages ? .newData : .noData
    }
    #if RAMFLUX_DEBUG_WAKE
    /// Runs a wake through the shared processor with the debug source and logs the result kind only.
    func runDebugWake(_ mode: DebugWakeInjector.Mode, payload: WakePayload) async {
        let processor = WakeHost.processor()
        let output = await processor.process(payload: payload, original: nil, source: mode == .remote ? .remoteNotification : .debugInjector, overrideClass: mode == .nse ? .message : nil)
        PushLog.wake.notice("push.debug.result \(String(describing: output.result).prefix(40), privacy: .public)")
        if case .ringCall = output.result { await callWakeHandler.ring() }
    }
    #endif
    private func accountLocked() { unlockedAccount = nil; banner = nil; callService.stop(); endAndClearActiveCall() }
    /// The device is locking (protected data becomes unavailable): the open accounts' app-lock deadlines are armed while the
    /// SDK still runs. Never blocks the main thread; failures are logged by the repository.
    func deviceLocked() {
        Task { [session = repositories.session] in await session.deviceLocked() }
    }
    /// The scene is active again: the SDK resumed without asking for anything and the account stayed
    /// unlocked, so a send the suspension interrupted (it completes as suspended and stays queued) is
    /// flushed again with its operation id once the session is back, and any open inbox/chat refreshes
    /// and reconciles pending async sends.
    func returnedToForeground() {
        Task { [weak self, chat = repositories.chat, session = repositories.session, routeRegistrar] in
            await self?.shell.viewModel.settle()
            guard let self else { return }
            await session.networkRecovered()
            guard !self.shell.viewModel.state.appLocked,
                  let account = self.unlockedAccount,
                  self.shell.viewModel.state.session.activeAccountID == account else { return }
            self.chatLifecycle.unlock(account: account, chat: chat)
            await self.mlsSession(account: account).refreshAll()
            self.inbox?.2.send(.refresh)
            self.currentChat?.3.send(.refresh)
            await routeRegistrar.register(account: account)
        }
    }
    private func startNetworkMonitoring() {
        networkBinding?.cancel()
        networkBinding = NetworkReachability.shared.bind(to: repositories.session)
        NetworkReachability.shared.start()
        networkTask?.cancel()
        networkTask = Task { [weak self] in
            for await event in NetworkReachability.shared.events() {
                guard !Task.isCancelled, let self else { break }
                if case .online = event {
                    await self.handleNetworkRecovered()
                }
            }
        }
    }
    private func handleNetworkRecovered() async {
        await repositories.session.networkRecovered()
        guard let account = unlockedAccount, !shell.viewModel.state.appLocked else { return }
        _ = await repositories.chat.flushPendingOutbox(account: account)
        await mlsSession(account: account).refreshAll()
        currentChat?.3.send(.refresh)
        await routeRegistrar.register(account: account)
    }
    /// Account-scoped stores react before the SDK locks or removes the account.
    private func registerLifecycle() {
        repositories.lifecycle.register { [weak self, chat = repositories.chat, chatLifecycle = self.chatLifecycle] event in
            switch event {
            case .willLock(let account):
                await MainActor.run { self?.accountLocked() }
                await self?.clearMlsSession(account, forget: false)
                await chatLifecycle.seal(account: account, chat: chat).value
                ImagePipeline.shared.purge()
                KitAvatarCache.shared.purge()
            case .willAppLock:
                // "Lock now" engages the app lock: every account open in the chat is sealed.
                await MainActor.run { self?.accountLocked() }
                let accounts = await MainActor.run(body: { self.map { Array($0.mlsSessions.keys) } ?? [] })
                for account in accounts { await self?.clearMlsSession(account, forget: false) }
                await chatLifecycle.seal(chat: chat).value
                ImagePipeline.shared.purge()
                KitAvatarCache.shared.purge()
            case .willLeave(let account):
                await self?.routeRegistrar.deregister(account: account)
            case .willPurgeMedia(let account):
                await MainActor.run { self?.accountLocked() }
                await chat.purgeMedia(account: account)
                ImagePipeline.shared.purge()
                KitAvatarCache.shared.purge()
            case .willRemove(let account):
                await MainActor.run { self?.accountLocked() }
                self?.repositories.credentials.deleteBiometricUnlockCode(accountID: account)
                await self?.clearMlsSession(account, forget: true)
                await chat.purgeAccount(account: account)
                ImagePipeline.shared.purge()
                KitAvatarCache.shared.purge()
            case .didDeleteOrUnlink(let account):
                // Strictly post-Ok local-only cleanup (never calls `device.push_route.set(null)`).
                await self?.routeRegistrar.forgetLocal(account: account)
                self?.repositories.credentials.deleteBiometricUnlockCode(accountID: account)
                let slotIdentifier = AccountSlots.localIdentifier(account: account)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [slotIdentifier])
                AccountSlots.remove(account: account)
                UserDefaultsPairingOperationStore().clear(account: account)
                await self?.clearMlsSession(account, forget: true)
                await chat.purgeAccount(account: account)
                ImagePipeline.shared.purge()
                KitAvatarCache.shared.purge()
                await MainActor.run {
                    self?.appLockScreens[account] = nil
                    if self?.lockRecovery?.account == account { self?.clearLockRecovery() }
                    self?.accountLocked()
                }
            }
        }
    }
    /// Observes `account.session.changed` so passive `remote_deleted` or external `deleted`/`unlinked`
    /// transitions run full post-delete local-only cleanup, inform the user, and land cleanly.
    private func startSessionEventObservation() {
        sessionEventsTask?.cancel()
        sessionEventsTask = Task { [weak self, session = repositories.session, lifecycle = repositories.lifecycle] in
            let stream = await session.sessionChangedEvents()
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                guard event.state.requiresPostDeleteCleanup else { continue }
                let accountName = await MainActor.run { () -> String in
                    let record = self.appLockScreens[event.accountID]?.account
                        ?? self.shell.viewModel.state.session.accounts.first { $0.id == event.accountID }
                    return (record ?? AccountRecord(id: event.accountID, displayName: "", isLocked: false)).title()
                }
                await lifecycle.notify(.didDeleteOrUnlink(account: event.accountID))
                await MainActor.run {
                    let key: String = switch event.state {
                    case .remoteDeleted: "app.remoteDeleted.notice"
                    case .unlinked: "app.unlinked.notice"
                    default: "app.deleted.notice"
                    }
                    if self.removedNotice == nil {
                        self.showNotice(key: key, name: accountName)
                    }
                    self.retireAccountScreens()
                    self.rootOnboardingPath = []
                    self.shell.path = []
                    self.shell.send(.retry)
                    self.landAfterRemoval()
                }
            }
        }
    }
    private func openNotification(_ token: String) {
        guard let account = notifier.account(for: token) else { return }
        shell.send(.selectTab(.messages))
        shell.send(.openWhenReady(nil, account: account))
        ensureSessionActiveForNotificationOpen()
    }
    private func openRemoteNotification(routeTag: String) {
        guard let account = RouteRegistry()?.account(for: routeTag) else { return }
        shell.send(.selectTab(.messages))
        shell.send(.openWhenReady(nil, account: account))
        ensureSessionActiveForNotificationOpen()
    }
    private func ensureSessionActiveForNotificationOpen() {
        switch shell.viewModel.state.session.phase {
        case .stopped, .failed:
            if !shell.viewModel.state.busy { shell.send(.retry) }
        default:
            break
        }
    }
    func startPreferences() {
        preferenceTask?.cancel()
        preferenceTask = Task { [weak self, preferences = repositories.preferences] in
            let mode = await preferences.appearance(); guard !Task.isCancelled else { return }; self?.appearance = mode
        }
    }
    deinit { preferenceTask?.cancel(); networkTask?.cancel(); networkBinding?.cancel(); sessionEventsTask?.cancel() }
    convenience init() { self.init(repositories: AppDataFactory.repositories(), installsSystemHooks: true) }
    /// `installsSystemHooks` false builds the composition without taking over the process-wide hooks (notification
    /// delegate and categories, remote wakes, push token changes, the window covers), for a composition that is not the app's.
    init(repositories: AppRepositories, permissionsRepository: (any DevicePermissionsRepository)? = nil, installsSystemHooks: Bool) {
        _ = DesignFonts.registered
        self.repositories = repositories
        self.devicePermissions = permissionsRepository ?? NativeDevicePermissionsRepository()
        shell = AppShellCoordinator(repository: repositories.session)
        shell.interceptRoute = { [weak self] route in
            guard let self else { return false }
            switch route {
            case .calls(let conversation?):
                guard let account = self.shell.viewModel.state.session.activeAccountID else { return false }
                self.openCall(account: account, conversation: conversation, video: false)
                return true
            case .videoCall(let conversation):
                guard let account = self.shell.viewModel.state.session.activeAccountID else { return false }
                self.openCall(account: account, conversation: conversation, video: true)
                return true
            default:
                return false
            }
        }
        registerLifecycle()
        startSessionEventObservation()
        Task { [weak self, session = repositories.session] in
            await session.setActiveCallCheck { [weak self] in
                await MainActor.run { self?.callService.hasActiveCall ?? false }
            }
        }
        guard installsSystemHooks else { return }
        let delegate = MessageNotificationDelegate(
            open: { [weak self] token in self?.openNotification(token) },
            openRouteTag: { [weak self] tag in self?.openRemoteNotification(routeTag: tag) }
        )
        notificationDelegate = delegate; UNUserNotificationCenter.current().delegate = delegate
        UNUserNotificationCenter.current().setNotificationCategories(MessageNotificationSlot.categories())
        AppDelegate.remoteWake = { [weak self] userInfo in await self?.handleRemoteWake(userInfo) ?? .noData }
        #if canImport(PushKit) && os(iOS)
        voipPushController = VoipPushController { [weak self] payload, completion in
            guard let self else { completion(); return }
            self.handleVoipPush(payload, completion: completion)
        }
        #endif
        #if RAMFLUX_DEBUG_WAKE
        if let mode = DebugWakeInjector.launchMode() { Task { [weak self] in await self?.runDebugWake(mode, payload: WakePayload(userInfo: ["rf": ["v": 1, "c": mode == .voip ? "call" : (mode == .remote ? "x" : (mode == .test ? "t" : "m")), "t": RouteRegistry()?.anyTag() ?? "AAAAAAAAAAAAAAAAAAAAAA", "w": "debug-launch"]])) } }
        #endif
        #if RAMFLUX_DEBUG_WAKE
        if DebugWakeInjector.launchRoute() == "delivery" {
            Task { @MainActor [weak self] in
                for _ in 0..<80 {
                    if let account = self?.shell.viewModel.state.session.activeAccountID { self?.shell.send(.openWhenReady(.delivery, account: account)); return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        #endif
        ApnsTokenSource.shared.onChange { [weak self] in Task { await self?.routeRegistrar.tokenChanged() } }
        ApnsVoipTokenSource.shared.onChange { [weak self] in Task { await self?.routeRegistrar.voipTokenChanged() } }
        startNetworkMonitoring()
        PrivacyCover.install(appearance: { [weak self] in self?.appearance.rawValue ?? "system" }, resigning: { [weak self] in self?.sceneResigning() },
                             activated: { [weak self] in self?.bannerFeed.setForeground(true) },
                             holdsForAppLock: { [weak self] in
                                 guard let session = self?.shell.viewModel.state.session else { return false }
                                 return !session.accounts.isEmpty && session.appLockEnabled != false
                             })
    }
}
/// Calls ask for the microphone and camera through the shared explanation flow.
extension AppComposition: CallPermissionRequesting {}
