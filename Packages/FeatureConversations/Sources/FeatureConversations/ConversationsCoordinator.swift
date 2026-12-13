// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
@MainActor public final class ConversationsCoordinator {
    public let viewModel: ConversationsViewModel
    public init(repository: any ConversationsRepository, identity: any ContactIdentityRepository = UnavailableContactIdentityRepository(), avatars: any AvatarRepository = UnavailableAvatarRepository(), mlsGroups: (any MlsGroupRepository)? = nil, account: String, accountTitle: String = "", navigate: @escaping (AppRoute) -> Void) {
        viewModel = ConversationsViewModel(repository: repository, identity: identity, avatars: avatars, mlsGroups: mlsGroups, account: account, accountTitle: accountTitle) { event in if case .navigate(let route) = event { navigate(route) } }
    }
    public func send(_ action: ConversationsAction) { viewModel.send(action) }
}
