// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
import Push
public enum AppDataFactory {
    /// Source-only builds explicitly refuse account operations. No fixture is linked into the app.
    public static func sessionRepository() -> any SessionRepository { repositories().session }
    public static func repositories() -> AppRepositories {
        #if RF_NATIVE_SDK
        do {
            // The SDK data root is shared with the notification extension: `ramflux/` in the App Group container.
            guard let shared = SharedContainer.containerURL() else { return unavailable() }
            let root = shared.appendingPathComponent("ramflux", isDirectory: true)
            let client = RamfluxClient(transport: try NativeCore(dataRoot: root, custody: HostCustodyProvider(), usernameDirectory: AppOpenConfiguration.usernameDirectory(info: Bundle.main.infoDictionary), diagnostics: AppOpenConfiguration.diagnostics))
            let updates = NativeUpdateSource(client: client)
            let cardSessions = CardSessionRegistry(client: client)
            let nodes = NativeNodeRepository(client: client), lifecycle = AccountLifecycleHooks()
            // Sign-out and removal: the SDK drops the account's card sessions itself, so the handles are forgotten here with no
            // bus call and the pool is released. A lock forgets them too; the cards keep their last tree until the next tap.
            lifecycle.register { event in if case .willLeave(let account) = event { await cardSessions.closeAccount(account) } }
            lifecycle.register { event in
                switch event {
                case .willLock(let account), .willAppLock(let account), .didDeleteOrUnlink(let account): await cardSessions.forgetAccount(account)
                default: break
                }
            }
            let contacts = NativeContactsRepository(client: client, updates: updates)
            let mlsGroups = NativeMlsGroupRepository(client: client, updates: updates)
            let microphone = NativeMicrophoneRepository()
            let callEngine = NativeCallMediaEngine(client: client, updates: updates, microphone: microphone)
            let avatars = NativeAvatarRepository(client: client, updates: updates, cacheRoot: root.appendingPathComponent("avatar-cache", isDirectory: true), lifecycle: lifecycle)
            return AppRepositories(session: NativeSessionRepository(client: client, dataRoot: root, updates: updates, cards: cardSessions, hasActiveCall: { await callEngine.hasActiveSession() }, networkSnapshot: { preferChanged, requireObserved in NetworkReachability.shared.coreNetworkSnapshot(preferChanged: preferChanged, requireObserved: requireObserved) }), nodes: nodes, onboarding: NativeOnboardingRepository(client: client), conversations: NativeConversationsRepository(client: client, updates: updates, contacts: contacts, mlsGroups: mlsGroups), chat: NativeChatRepository(client: client, updates: updates, transients: UpdateSourceChatTransients(updates: updates)), contacts: contacts, settings: NativeSettingsRepository(client: client, nodes: nodes, updates: updates, lifecycle: lifecycle, usernameConfigured: AppOpenConfiguration.usernameDirectory(info: Bundle.main.infoDictionary) != nil, dataRoot: root), backup: NativeBackupRepository(client: client, directory: root.appendingPathComponent("backups", isDirectory: true), updates: updates), pairing: NativePairingRepository(client: client), calls: NativeCallsRepository(client: client, updates: updates, engine: callEngine), microphone: microphone, agents: NativeAgentsRepository(client: client, updates: updates), tasks: NativeTasksRepository(client: client, updates: updates), cards: NativeCardsRepository(client: client, updates: updates, registry: cardSessions), lifecycle: lifecycle, pushRoutes: NativePushRouteRepository(client: client), identity: NativeContactIdentityRepository(client: client, updates: updates, contacts: contacts), mlsGroups: mlsGroups, avatars: avatars, credentials: SystemCredentialStore())
        } catch { return unavailable() }
        #else
        return unavailable()
        #endif
    }
    private static func unavailable() -> AppRepositories {
        AppRepositories(session: UnavailableSessionRepository(), nodes: UnavailableNodeRepository(), onboarding: UnavailableOnboardingRepository(), credentials: SystemCredentialStore())
    }
}
