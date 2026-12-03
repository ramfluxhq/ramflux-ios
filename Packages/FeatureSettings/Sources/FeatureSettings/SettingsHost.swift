// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import SwiftUI
import UniformTypeIdentifiers
import AppData
import RFDesign
#if canImport(UIKit)
import UIKit
#endif
public struct SettingsHost: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var screenCaptured = Self.isScreenCaptured
    public let coordinator: SettingsCoordinator
    public init(coordinator: SettingsCoordinator) { self.coordinator = coordinator }
    private static var isScreenCaptured: Bool {
        #if canImport(UIKit)
        return UIScreen.main.isCaptured
        #else
        return false
        #endif
    }
    private func updatePairingCover() {
        coordinator.send(PairingAction.covered(phase != .active || screenCaptured))
    }
    public var body: some View {
        if coordinator.viewModel.state.route == .backup {
            BackupScreen(state: coordinator.backup.state, onAction: { coordinator.send($0) })
                .onAppear { coordinator.send(BackupAction.appeared) }.onDisappear { coordinator.send(BackupAction.disappeared) }
        } else if coordinator.viewModel.state.route == .pairDevice {
            // Leaving the app or capturing the screen covers the invitation; only leaving the screen ends the ceremony.
            PairingScreen(state: coordinator.pairing.state, onAction: { coordinator.send($0) })
                .onAppear { screenCaptured = Self.isScreenCaptured; updatePairingCover(); coordinator.send(PairingAction.appeared) }
                .onDisappear { coordinator.send(PairingAction.disappeared); coordinator.send(SettingsAction.refresh) }
                .onChange(of: phase) { _, _ in updatePairingCover() }
                #if canImport(UIKit)
                .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                    screenCaptured = Self.isScreenCaptured; updatePairingCover()
                }
                #endif
        } else {
            SettingsScreen(state: coordinator.viewModel.state, onAction: { coordinator.send($0) }).onAppear { coordinator.send(SettingsAction.appeared) }.onDisappear { coordinator.send(SettingsAction.disappeared) }
                .onChange(of: phase) { _, value in if value != .active { coordinator.send(SettingsAction.conceal) } else { coordinator.send(SettingsAction.refresh) } }
        }
    }
}
