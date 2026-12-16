// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI

public struct CallsHost: View {
    public let coordinator: CallsCoordinator
    private let retireOnDisappear: Bool
    private let showsHistoryDetailForEnded: Bool
    private let isMinimized: Bool
    private let onMinimize: (() -> Void)?
    private let onClose: (() -> Void)?
    private let onDismissTerminal: (() -> Void)?
    private let onStartCall: ((String, Bool) -> Void)?

    public init(
        coordinator: CallsCoordinator,
        retireOnDisappear: Bool = true,
        showsHistoryDetailForEnded: Bool = false,
        isMinimized: Bool = false,
        onMinimize: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onDismissTerminal: (() -> Void)? = nil,
        onStartCall: ((String, Bool) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.retireOnDisappear = retireOnDisappear
        self.showsHistoryDetailForEnded = showsHistoryDetailForEnded
        self.isMinimized = isMinimized
        self.onMinimize = onMinimize
        self.onClose = onClose
        self.onDismissTerminal = onDismissTerminal
        self.onStartCall = onStartCall
    }

    public var body: some View {
        CallsScreen(
            state: coordinator.viewModel.state,
            onAction: coordinator.send,
            showsHistoryDetailForEnded: showsHistoryDetailForEnded,
            isMinimized: isMinimized,
            onMinimize: onMinimize,
            onClose: onClose,
            onDismissTerminal: onDismissTerminal,
            onStartCall: onStartCall
        )
        .environment(\.callVideoAttacher, CallVideoAttacher { [viewModel = coordinator.viewModel] surface, slot, call in
            viewModel.attachVideo(surface, slot: slot, callID: call)
        })
        .onAppear { coordinator.send(.appeared) }
        .onDisappear {
            if retireOnDisappear {
                coordinator.send(.disappeared)
            }
        }
    }
}
