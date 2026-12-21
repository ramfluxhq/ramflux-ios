// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
public struct OnboardingHost: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    public let coordinator: OnboardingCoordinator
    public let canDismiss: Bool
    public init(coordinator: OnboardingCoordinator, canDismiss: Bool = false) { self.coordinator = coordinator; self.canDismiss = canDismiss }
    private var securePresentation: AnyView? {
        #if os(iOS)
        if let id = coordinator.viewModel.state.displayID, let display = coordinator.secureSlot.presentation(for: id) {
            return AnyView(RecoveryPhraseView(display: display))
        }
        if coordinator.viewModel.state.stage == .savePhrase, coordinator.viewModel.state.hasPhraseSnapshot, coordinator.secureSlot.hasVolatileSnapshot {
            return AnyView(RecoveryPhraseView(slot: coordinator.secureSlot))
        }
        #endif
        return nil
    }
    public var body: some View {
        OnboardingScreen(state: coordinator.viewModel.state, onAction: coordinator.send, securePresentation: securePresentation, secureSlot: coordinator.secureSlot, canDismiss: canDismiss)
            .onAppear { coordinator.send(.appeared) }.onDisappear { coordinator.send(.disappeared) }
            .onChange(of: phase) { _, phase in
                switch phase {
                case .inactive: coordinator.send(.sceneInactive)
                case .background: coordinator.send(.conceal)
                default: break
                }
            }
    }
}
