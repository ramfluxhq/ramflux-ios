// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
@MainActor public final class SettingsCoordinator {
    public let viewModel: SettingsViewModel
    public let backup: BackupViewModel
    public let pairing: PairingViewModel
    public init(repository: any SettingsRepository, backup: any BackupRepository, pairing: any PairingRepository = UnavailablePairingRepository(), nodes: any NodeRepository, preferences: any PreferencesRepository, avatars: any AvatarRepository = UnavailableAvatarRepository(), credentials: any SystemCredentialStoring = UnavailableSystemCredentialStore(), beforeDestructiveAccountAction: @escaping @MainActor () async -> Void = {}, account: String?, accountRecord: AccountRecord? = nil, route: AppRoute = .settings, onEvent: @escaping (SettingsEvent) -> Void) {
        var initial = SettingsState(route: route); initial.account = accountRecord
        viewModel = SettingsViewModel(repository: repository, nodes: nodes, preferences: preferences, avatars: avatars, credentials: credentials, beforeDestructiveAccountAction: beforeDestructiveAccountAction, account: account, state: initial, emit: onEvent)
        self.backup = BackupViewModel(repository: backup, account: account, restoreOnly: route == .restoreBackup, emit: onEvent)
        self.pairing = PairingViewModel(repository: pairing, account: account)
    }
    public func send(_ action: BackupAction) { backup.send(action) }
    public func send(_ action: PairingAction) { pairing.send(action) }
    public func send(_ action: SettingsAction) { viewModel.send(action) }
}
