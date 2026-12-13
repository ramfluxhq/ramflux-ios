// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct AppRepositories: Sendable {
    public let cards: any CardsRepository
    public let tasks: any TasksRepository
    public let agents: any AgentsRepository
    /// Account lifecycle handlers (lock, removal) for account-scoped stores; shared with the repositories that trigger them.
    public let lifecycle: AccountLifecycleHooks
    public let pushRoutes: any PushRouteRepository
    public let delivery: any DeliveryRepository
    public let calls: any CallsRepository
    public let microphone: any MicrophoneRepository
    public let settings: any SettingsRepository
    public let backup: any BackupRepository
    public let pairing: any PairingRepository
    public let preferences: any PreferencesRepository
    public let contacts: any ContactsRepository
    /// Direct-chat identity (MLS): state, pending change, accept, conversation security.
    public let identity: any ContactIdentityRepository
    /// MLS groups: account-scoped group operations.
    public let mlsGroups: any MlsGroupRepository
    /// Own profile and contact avatars (`profile.avatar.*`, `contact.avatar.get`).
    public let avatars: any AvatarRepository
    public let chat: any ChatRepository
    public let conversations: any ConversationsRepository
    public let session: any SessionRepository
    public let nodes: any NodeRepository
    public let onboarding: any OnboardingRepository
    /// OS credential store (iCloud Keychain recovery backup & hardware biometric local unlock).
    public let credentials: any SystemCredentialStoring
    /// Accounts created or restored on this device (public facts only), for unlock and account switch.
    public init(session: any SessionRepository, nodes: any NodeRepository, onboarding: any OnboardingRepository, conversations: any ConversationsRepository = UnavailableConversationsRepository(), chat: any ChatRepository = UnavailableChatRepository(), contacts: any ContactsRepository = UnavailableContactsRepository(), settings: any SettingsRepository = UnavailableSettingsRepository(), backup: any BackupRepository = UnavailableBackupRepository(), pairing: any PairingRepository = UnavailablePairingRepository(), preferences: any PreferencesRepository = NativePreferencesRepository(), calls: any CallsRepository = UnavailableCallsRepository(), microphone: any MicrophoneRepository = NativeMicrophoneRepository(), agents: any AgentsRepository = UnavailableAgentsRepository(), tasks: any TasksRepository = UnavailableTasksRepository(), cards: any CardsRepository = UnavailableCardsRepository(), lifecycle: AccountLifecycleHooks = AccountLifecycleHooks(), pushRoutes: any PushRouteRepository = UnavailablePushRouteRepository(), identity: any ContactIdentityRepository = UnavailableContactIdentityRepository(), delivery: any DeliveryRepository = NativeDeliverySignalsRepository(), mlsGroups: any MlsGroupRepository = UnavailableMlsGroupRepository(), avatars: any AvatarRepository = UnavailableAvatarRepository(), credentials: any SystemCredentialStoring = UnavailableSystemCredentialStore()) {
        self.mlsGroups = mlsGroups
        self.avatars = avatars
        self.credentials = credentials
        self.lifecycle = lifecycle; self.pushRoutes = pushRoutes; self.delivery = delivery; self.identity = identity
        self.session = session; self.nodes = nodes; self.onboarding = onboarding; self.conversations = conversations; self.chat = chat; self.contacts = contacts; self.settings = settings; self.backup = backup; self.pairing = pairing; self.preferences = preferences; self.calls = calls; self.microphone = microphone; self.agents = agents; self.tasks = tasks; self.cards = cards
    }
}
