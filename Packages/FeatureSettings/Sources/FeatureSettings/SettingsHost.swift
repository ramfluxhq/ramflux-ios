// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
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
    private let onHostAppear: (() -> Void)?
    private let onHostDisappear: (() -> Void)?
    public init(coordinator: SettingsCoordinator, onHostAppear: (() -> Void)? = nil, onHostDisappear: (() -> Void)? = nil) {
        self.coordinator = coordinator; self.onHostAppear = onHostAppear; self.onHostDisappear = onHostDisappear
    }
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
        if coordinator.viewModel.state.route == .backup || coordinator.viewModel.state.route == .restoreBackup {
            BackupScreen(state: coordinator.backup.state, onAction: { coordinator.send($0) })
                .onAppear { onHostAppear?(); coordinator.send(BackupAction.appeared) }
                .onDisappear { coordinator.send(BackupAction.disappeared); onHostDisappear?() }
        } else if coordinator.viewModel.state.route == .pairDevice {
            // Leaving the app or capturing the screen covers the invitation; only leaving the screen ends the ceremony.
            PairingScreen(state: coordinator.pairing.state, onAction: { coordinator.send($0) })
                .onAppear { onHostAppear?(); screenCaptured = Self.isScreenCaptured; updatePairingCover(); coordinator.send(PairingAction.appeared) }
                .onDisappear { coordinator.send(PairingAction.disappeared); coordinator.send(SettingsAction.refresh); onHostDisappear?() }
                .onChange(of: phase) { _, _ in updatePairingCover() }
                #if canImport(UIKit)
                .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                    screenCaptured = Self.isScreenCaptured; updatePairingCover()
                }
                #endif
        } else {
            SettingsScreen(state: coordinator.viewModel.state, onAction: { coordinator.send($0) })
                .onAppear { onHostAppear?(); coordinator.send(SettingsAction.appeared) }
                .onDisappear { coordinator.send(SettingsAction.disappeared); onHostDisappear?() }
                .onChange(of: phase) { _, value in if value != .active { coordinator.send(SettingsAction.conceal) } else { coordinator.send(SettingsAction.refresh) } }
        }
    }
}
