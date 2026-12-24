// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureSettings

private actor PairingGateSettingsRepo: SettingsRepository {
    var currentSnapshot: SettingsSnapshot
    init(snapshot: SettingsSnapshot) { self.currentSnapshot = snapshot }

    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { .success(currentSnapshot) }
    func pending(account: String?) async -> PendingSettingsMutation? { nil }
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func lock(account: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> {
        credentials.erase()
        return .failure(.unsupported)
    }
    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
    nonisolated func unavailable(_ capability: SettingsUnavailable) -> AppFailure {
        .unavailableResource("settings.unavailable.pairing")
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AdversarialPairingAndSyncTests {
    @Test func secondaryDeviceDisablesLinkDeviceShowsGuidanceAndFailsClosedWithPrimaryRequired() async {
        let primaryDesktop = DeviceRecord(id: "dev-primary", isLocal: false, capabilities: ["Messages"], isPrimary: true, label: "MacBook Pro")
        let localSecondary = DeviceRecord(id: "dev-secondary", isLocal: true, capabilities: ["Messages"], isPrimary: false, label: "iPhone Secondary")
        let secondarySnapshot = SettingsSnapshot(
            accountID: "acc-sec",
            devices: [primaryDesktop, localSecondary],
            localDeviceAuthorized: true,
            localDeviceIsPrimary: false
        )
        let repo = PairingGateSettingsRepo(snapshot: secondarySnapshot)
        let prefs = NativePreferencesRepository(suite: "rf-pairing-gate-sec-" + UUID().uuidString)
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: prefs,
            account: "acc-sec",
            state: SettingsState(route: .devices),
            emit: { events.append($0) }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(!vm.state.localIsPrimary)
        #expect(!vm.state.canLinkNewDevice)
        #expect(vm.state.showsPrimaryRequiredForLinking)
        #expect(!vm.state.canRevoke(primaryDesktop))

        // Fail-closed ViewModel guard: even a direct `.open(.pairDevice)` action refuses navigation with `.pairing(.primaryRequired)`!
        vm.send(.open(.pairDevice))
        #expect(events.isEmpty)
        #expect(vm.state.failure == AppFailure.pairing(.primaryRequired))
        vm.send(.disappeared)
    }

    @Test func primaryDeviceEnablesLinkDeviceHidesSecondaryWarningAndNavigatesToPairDevice() async {
        let localPrimary = DeviceRecord(id: "dev-primary", isLocal: true, capabilities: ["Messages"], isPrimary: true, label: "iPhone Primary")
        let peerSecondary = DeviceRecord(id: "dev-peer", isLocal: false, capabilities: ["Messages"], isPrimary: false, label: "Desktop")
        let primarySnapshot = SettingsSnapshot(
            accountID: "acc-pri",
            devices: [localPrimary, peerSecondary],
            localDeviceAuthorized: true,
            localDeviceIsPrimary: true
        )
        let repo = PairingGateSettingsRepo(snapshot: primarySnapshot)
        let prefs = NativePreferencesRepository(suite: "rf-pairing-gate-pri-" + UUID().uuidString)
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: prefs,
            account: "acc-pri",
            state: SettingsState(route: .devices),
            emit: { events.append($0) }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(vm.state.localIsPrimary)
        #expect(vm.state.canLinkNewDevice)
        #expect(!vm.state.showsPrimaryRequiredForLinking)
        #expect(vm.state.canRevoke(peerSecondary))

        vm.send(.open(.pairDevice))
        #expect(events == [.navigate(.pairDevice)])
        #expect(vm.state.failure == nil)
        vm.send(.disappeared)
    }

    @Test func signedOutDevicesPageDisablesLinkDeviceWithoutPrimaryRequiredBanner() async {
        let repo = PairingGateSettingsRepo(snapshot: SettingsSnapshot(accountID: nil, devices: [], localDeviceIsPrimary: false))
        let prefs = NativePreferencesRepository(suite: "rf-pairing-gate-nil-" + UUID().uuidString)
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: repo,
            nodes: UnavailableNodeRepository(),
            preferences: prefs,
            account: nil,
            state: SettingsState(route: .devices),
            emit: { events.append($0) }
        )

        vm.send(.appeared)
        await vm.settle()

        #expect(!vm.state.canLinkNewDevice)
        #expect(!vm.state.showsPrimaryRequiredForLinking)
        vm.send(.open(.pairDevice))
        #expect(events.isEmpty)
        #expect(vm.state.failure == AppFailure.unavailableResource("settings.unavailable.pairing"))
        vm.send(.disappeared)
    }
}
