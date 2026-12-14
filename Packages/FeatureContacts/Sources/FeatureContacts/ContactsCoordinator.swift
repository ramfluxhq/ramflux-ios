// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
@MainActor public final class ContactsCoordinator {
    public let viewModel: ContactsViewModel
    public init(repository: any ContactsRepository, identity: any ContactIdentityRepository = UnavailableContactIdentityRepository(), avatars: any AvatarRepository = UnavailableAvatarRepository(), settings: (any SettingsRepository)? = nil, account: String, ownDisplayName: String? = nil, mode: ContactsMode = .contacts, onDirectContact: ((String, ContactRecord) -> Void)? = nil, navigate: @escaping (AppRoute) -> Void) {
        viewModel = ContactsViewModel(repository: repository, identity: identity, avatars: avatars, settings: settings, account: account, ownDisplayName: ownDisplayName, state: ContactsState(mode: mode), onDirectContact: onDirectContact) { event in if case .navigate(let route) = event { navigate(route) } }
    }
    public func send(_ action: ContactsAction) { viewModel.send(action) }
}
