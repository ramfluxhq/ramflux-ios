// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
#if os(iOS)
import UIKit
#endif
@MainActor public final class CallsCoordinator {
    public let viewModel: CallsViewModel
    private var settings: Task<Void, Never>?
    public init(repository: any CallsRepository, microphone: any MicrophoneRepository, avatars: any AvatarRepository = UnavailableAvatarRepository(), account: String, mode: CallsMode = .history, preferVideo: Bool = false, dialPeerName: String? = nil, autoDial: Bool = false,
                permissions: (any CallPermissionRequesting)? = nil, peerNames: (any CallPeerNames)? = nil, onOutgoing: @escaping (CallRecord) -> Void = { _ in }, onMuteChanged: @escaping (String, Bool) -> Void = { _, _ in }) {
        let relay = CallsSettingsRelay()
        viewModel = CallsViewModel(repository: repository, microphone: microphone, avatars: avatars, account: account, state: CallsState(mode: mode, preferVideo: preferVideo, dialPeerName: dialPeerName, autoDial: autoDial), permissions: permissions, peerNames: peerNames) { relay.handle($0) }
        relay.callback = { [weak self] in self?.openSettings() }
        relay.outgoing = onOutgoing
        relay.muteChanged = onMuteChanged
    }
    public func send(_ action: CallsAction) { if action == .disappeared { settings?.cancel() }; viewModel.send(action) }
    private func openSettings() {
        #if os(iOS)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { viewModel.send(.settingsResult(false)); return }
        settings?.cancel()
        settings = Task { [weak self] in
            let opened = await UIApplication.shared.open(url)
            guard !Task.isCancelled else { return }; self?.viewModel.send(.settingsResult(opened))
        }
        #else
        viewModel.send(.settingsResult(false))
        #endif
    }
    deinit { settings?.cancel() }
}
