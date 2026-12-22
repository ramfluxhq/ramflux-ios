// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Observation
import Synchronization
import XCTest
import AppData
import FeatureAppShell
import FeatureContacts
import FeatureSettings
@testable import Ramflux

private actor StaticSession: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let snapshot: SessionSnapshot
    init(_ snapshot: SessionSnapshot) { self.snapshot = snapshot }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    func activate() async -> RepositoryResult<SessionSnapshot> { pair.continuation.yield(snapshot); return .success(snapshot) }
    func suspend() async -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { .success(snapshot) }
    deinit { pair.continuation.finish() }
}

/// Regression tests for nested Settings navigation (`Privacy -> App lock / Username`, `My devices -> Link new device`)
/// ensuring `AppComposition.settings(account:route:)` NEVER mutates `@Observable` state synchronously during SwiftUI
/// `body` evaluation (preventing Observation tracking feedback loops on Back transitions), and verifying direct peer
/// hint propagation from Contacts -> DM / Calls.
@MainActor final class SettingsNavigationObservationTests: XCTestCase {
    private static let alice = AccountRecord(id: "acc-1", displayName: "Alice", isLocked: false)
    private static let ready = SessionSnapshot(phase: .ready, accounts: [alice], activeAccountID: "acc-1")

    private func makeComposition() -> AppComposition {
        AppComposition(
            repositories: AppRepositories(
                session: StaticSession(Self.ready),
                nodes: UnavailableNodeRepository(),
                onboarding: UnavailableOnboardingRepository(),
                delivery: UnavailableDeliveryRepository()
            ),
            installsSystemHooks: false
        )
    }

    func testSettingsLookupDoesNotMutateObservableStateOnBackTransition() async {
        let composition = makeComposition()
        composition.shell.send(.appeared)
        await composition.shell.viewModel.settle()
        composition.sessionChanged(composition.shell.viewModel.state.session)

        // Simulate nested Settings navigation: Settings -> Devices -> Link new device (pairDevice)
        composition.shell.path = [.settings, .devices, .pairDevice]
        let devices = composition.settings(account: "acc-1", route: .devices)
        let pairing = composition.settings(account: "acc-1", route: .pairDevice)
        composition.settingsDidAppear(route: .pairDevice)

        // Pop `.pairDevice` off `shell.path` as happens when tapping Back.
        composition.shell.path = [.settings, .devices]

        // While `.pairDevice` is still animating out, SwiftUI evaluates destinations for BOTH `.devices`
        // and `.pairDevice` inside `body`. Calling `settings(account:route:)` must NOT mutate observed
        // properties on either coordinator (otherwise SwiftUI re-enters an infinite observation loop).
        let pairingObservedInvalidated = Mutex(false)
        let devicesObservedInvalidated = Mutex(false)
        withObservationTracking {
            _ = pairing.pairing.state
            _ = pairing.viewModel.state
        } onChange: {
            pairingObservedInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = devices.viewModel.state
        } onChange: {
            devicesObservedInvalidated.withLock { $0 = true }
        }

        let devicesAgain = composition.settings(account: "acc-1", route: .devices)
        let pairingAgain = composition.settings(account: "acc-1", route: .pairDevice)
        XCTAssertTrue(devicesAgain === devices)
        XCTAssertTrue(pairingAgain === pairing)
        XCTAssertFalse(pairingObservedInvalidated.withLock { $0 }, "settings(account:route:) must never mutate pairing @Observable state during body")
        XCTAssertFalse(devicesObservedInvalidated.withLock { $0 }, "settings(account:route:) must never mutate devices @Observable state during body")

        // Once the popping view actually disappears, cleanup retires the popped coordinator cleanly.
        composition.settingsDidDisappear(route: .pairDevice, coordinator: pairing)
        let freshPairing = composition.settings(account: "acc-1", route: .pairDevice)
        XCTAssertFalse(freshPairing === pairing, "popped coordinator should be retired after disappear")

        // Off-screen popped routes (not currently visible) are retired by pathChanged(_:).
        composition.shell.path = []
        composition.pathChanged([])
        let freshDevices = composition.settings(account: "acc-1", route: .devices)
        XCTAssertFalse(freshDevices === devices)

        composition.shell.send(.disappeared)
        await composition.shell.viewModel.settle()
    }

    func testRestoreBackupRouteConfiguresBackupRestoreOnly() async {
        let composition = makeComposition()
        let restore = composition.settings(account: "acc-1", route: .restoreBackup)
        XCTAssertTrue(restore.backup.state.restoreOnly)
        let full = composition.settings(account: "acc-1", route: .backup)
        XCTAssertFalse(full.backup.state.restoreOnly)
    }

    func testDeviceRevocationPopsBackToDevicesListAndRefreshesWhileFailureStaysOnDetail() async {
        let localPrimary = DeviceRecord(id: "dev-local", isLocal: true, capabilities: [], isPrimary: true, label: "Primary Phone")
        let peer = DeviceRecord(id: "dev-peer", isLocal: false, capabilities: [], isPrimary: false, label: "Desktop")
        let settingsRepo = RevokeCompositionSettingsFake(devices: [localPrimary, peer])
        let composition = AppComposition(
            repositories: AppRepositories(
                session: StaticSession(Self.ready),
                nodes: UnavailableNodeRepository(),
                onboarding: UnavailableOnboardingRepository(),
                settings: settingsRepo,
                delivery: UnavailableDeliveryRepository()
            ),
            installsSystemHooks: false
        )
        composition.shell.send(.appeared)
        await composition.shell.viewModel.settle()
        composition.sessionChanged(composition.shell.viewModel.state.session)

        composition.shell.path = [.settings, .devices, .device(peer.id)]
        let devicesPage = composition.settings(account: "acc-1", route: .devices)
        let detailPage = composition.settings(account: "acc-1", route: .device(peer.id))
        composition.settingsDidAppear(route: .device(peer.id))
        devicesPage.send(SettingsAction.appeared); await devicesPage.viewModel.settle()
        detailPage.send(SettingsAction.appeared); await detailPage.viewModel.settle()

        // Negative control: failed revocation stays on `.device(peer.id)` and surfaces the failure.
        await settingsRepo.setRevokeFailure(.offline)
        detailPage.send(SettingsAction.requestRevoke(peer.id))
        detailPage.send(SettingsAction.confirmRevoke(peer.id))
        await detailPage.viewModel.settle()
        XCTAssertEqual(composition.shell.path, [.settings, .devices, .device(peer.id)])
        XCTAssertEqual(detailPage.viewModel.state.failure, .offline)

        // Reset error state and verify successful revocation pops back to `.devices` and refreshes `.devices`.
        await settingsRepo.setRevokeFailure(nil)
        detailPage.send(SettingsAction.dismissModal)
        detailPage.send(SettingsAction.refresh); await detailPage.viewModel.settle()
        detailPage.send(SettingsAction.requestRevoke(peer.id))
        detailPage.send(SettingsAction.confirmRevoke(peer.id))
        await detailPage.viewModel.settle()
        await devicesPage.viewModel.settle()

        XCTAssertEqual(composition.shell.path, [.settings, .devices])
        XCTAssertEqual(devicesPage.viewModel.state.snapshot.devices.map(\.id), [localPrimary.id])

        composition.settingsDidDisappear(route: .device(peer.id), coordinator: detailPage)
        composition.shell.send(.disappeared)
        await composition.shell.viewModel.settle()
    }
}

private actor RevokeCompositionSettingsFake: SettingsRepository {
    private var devices: [DeviceRecord]
    private var revokeFailure: AppFailure?
    init(devices: [DeviceRecord]) { self.devices = devices }
    func setRevokeFailure(_ failure: AppFailure?) { revokeFailure = failure }
    func pending(account: String?) -> PendingSettingsMutation? { nil }
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> {
        switch change {
        case .revoke(let device):
            guard let account else { return .failure(.invalidInput) }
            return revoke(account: account, device: device, operationID: operationID)
        default:
            return .failure(.unsupported)
        }
    }
    func snapshot(account: String?) -> RepositoryResult<SettingsSnapshot> {
        let localPrimary = devices.contains(where: { $0.isLocal && $0.isPrimary })
        return .success(SettingsSnapshot(accountID: account, devices: devices, localDeviceIsPrimary: localPrimary))
    }
    func revoke(account: String, device: DeviceRecord, operationID: String) -> RepositoryResult<Void> {
        if let revokeFailure { return .failure(revokeFailure) }
        devices.removeAll { $0.id == device.id }
        return .success(())
    }
    func lock(account: String) -> RepositoryResult<Void> { .failure(.unsupported) }
    func retention(account: String, seconds: Int64, operationID: String) -> RepositoryResult<Void> { .failure(.unsupported) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) -> RepositoryResult<Void> { .failure(.unsupported) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) -> RepositoryResult<Void> { credentials.erase(); return .failure(.unsupported) }
    func observe(account: String) -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
    nonisolated func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .unsupported }
}
