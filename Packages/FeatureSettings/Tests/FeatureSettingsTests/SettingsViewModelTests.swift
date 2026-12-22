// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureSettings

private actor SettingsFake: SettingsRepository {
    private(set) var revoked: [String] = []
    private(set) var snapshotCalls = 0
    private var devices: [DeviceRecord]
    private var revokeFailure: AppFailure?
    private var pendingMutationValue: PendingSettingsMutation?
    let unknown: Bool
    let allowSignOut: Bool
    init(unknown: Bool = false, allowSignOut: Bool = false, devices: [DeviceRecord] = [], revokeFailure: AppFailure? = nil, pendingMutation: PendingSettingsMutation? = nil) {
        self.unknown = unknown
        self.allowSignOut = allowSignOut
        self.devices = devices
        self.revokeFailure = revokeFailure
        self.pendingMutationValue = pendingMutation
    }
    func setRevokeFailure(_ failure: AppFailure?) { revokeFailure = failure }
    func setDevices(_ devices: [DeviceRecord]) { self.devices = devices }
    func pending(account: String?) -> PendingSettingsMutation? { pendingMutationValue }
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> {
        switch change {
        case .signOut where allowSignOut: return .success(())
        case .revoke(let device): guard let account else { return .failure(.invalidInput) }; return revoke(account: account, device: device, operationID: operationID)
        case .lock: guard let account else { return .failure(.invalidInput) }; return lock(account: account)
        default: return .failure(.unsupported)
        }
    }
    func snapshot(account: String?) -> RepositoryResult<SettingsSnapshot> {
        snapshotCalls += 1
        let localPrimary = devices.contains(where: { $0.isLocal && $0.isPrimary })
        return .success(SettingsSnapshot(accountID: account, devices: devices, localDeviceIsPrimary: localPrimary))
    }
    func revoke(account: String, device: DeviceRecord, operationID: String) -> RepositoryResult<Void> {
        revoked.append(device.id)
        if let revokeFailure { return .failure(revokeFailure) }
        if unknown { return .failure(.outcomeUnknown) }
        pendingMutationValue = nil
        devices.removeAll { $0.id == device.id }
        return .success(())
    }
    private(set) var locks = 0
    private(set) var alwaysRelay = false
    private(set) var failAlwaysRelaySet = false
    private var diagnosticResult: RepositoryResult<URL>?
    private var diagnosticCalls = 0
    private var lastDiagnosticAccount: String?
    func lock(account: String) -> RepositoryResult<Void> { locks += 1; return .success(()) }
    func callAlwaysRelay(account: String) -> RepositoryResult<Bool> { .success(alwaysRelay) }
    func setCallAlwaysRelay(account: String, alwaysRelay: Bool, operationID: String) -> RepositoryResult<Bool> {
        if failAlwaysRelaySet { return .failure(.outcomeUnknown) }
        self.alwaysRelay = alwaysRelay
        return .success(alwaysRelay)
    }
    func setFailAlwaysRelaySet(_ value: Bool) { failAlwaysRelaySet = value }
    func setDiagnosticResult(_ value: RepositoryResult<URL>?) { diagnosticResult = value }
    func exportDiagnosticCalls() -> (count: Int, account: String?) { (diagnosticCalls, lastDiagnosticAccount) }
    func exportSanitizedDiagnostics(account: String?) async -> RepositoryResult<URL> {
        diagnosticCalls += 1
        lastDiagnosticAccount = account
        return diagnosticResult ?? .failure(unavailable(.diagnosticExport))
    }
    func retention(account: String, seconds: Int64, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) -> RepositoryResult<Void> { .success(()) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) -> RepositoryResult<Void> { credentials.erase(); return .success(()) }
    func observe(account: String) -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
    nonisolated func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .unsupported }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct SettingsViewModelTests {
    private func model(_ repository: SettingsFake, state: SettingsState = SettingsState()) -> SettingsViewModel {
        SettingsViewModel(repository: repository, nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "account", state: state, emit: { _ in })
    }
    @Test func revocationRequiresSelectedNonlocalDeviceAndExactConfirmation() async {
        let fake = SettingsFake(); var state = SettingsState()
        state.snapshot = SettingsSnapshot(devices: [
            DeviceRecord(id: "local", isLocal: true, capabilities: [], isPrimary: true),
            DeviceRecord(id: "peer", isLocal: false, capabilities: []),
        ], localDeviceIsPrimary: true)
        let vm = model(fake, state: state)
        vm.send(.requestRevoke("local")); #expect(vm.state.pendingRevoke == nil)
        vm.send(.confirmRevoke("peer")); await vm.settle(); #expect(await fake.revoked.isEmpty)
        vm.send(.requestRevoke("peer")); vm.send(.confirmRevoke("other")); await vm.settle(); #expect(await fake.revoked.isEmpty)
        vm.send(.confirmRevoke("peer")); await vm.settle(); #expect(await fake.revoked == ["peer"])
        vm.send(.disappeared); #expect(vm.state.pendingRevoke == nil)
    }
    /// Decision 10.8: a node whose key changed (or a disabled one) is never made the default from Settings.
    @Test func aKeyChangedOrDisabledNodeIsNeverMadeTheDefault() async {
        var state = SettingsState()
        state.snapshot = SettingsSnapshot(nodes: [
            NodeRecord(id: "changed", origin: "https://changed.example", publicKey: "key", isConfirmed: true, pinSource: "tofu", safetyWarnings: ["key_changed"]),
            NodeRecord(id: "disabled", origin: "https://disabled.example", publicKey: "key", enabled: false, isConfirmed: true, pinSource: "operator"),
            NodeRecord(id: "usable", origin: "https://usable.example", publicKey: "key", isConfirmed: true, pinSource: "operator"),
        ])
        let vm = model(SettingsFake(), state: state)
        for id in ["changed", "disabled"] { vm.send(.setDefault(id)); await vm.settle(); #expect(!vm.state.busy); #expect(vm.state.failure == nil) }
        // The usable node reaches the repository (the fake refuses the change, which proves it was dispatched).
        vm.send(.setDefault("usable")); await vm.settle(); #expect(vm.state.failure == .unsupported)
        // The disabled "Use as default" carries its reason (D-15): a changed key says where the operator key is entered.
        let nodes = state.snapshot.nodes
        #expect(SettingsScreen.useAsDefaultReason(nodes[0]) == "settings.nodes.useAsDefault.keyChanged")
        #expect(SettingsScreen.useAsDefaultReason(nodes[1]) == "settings.nodes.useAsDefault.disabled")
        #expect(SettingsScreen.useAsDefaultReason(nodes[2]) == nil)
        let english = Locale(identifier: "en")
        #expect(FeatureSettingsStrings.text("settings.nodes.keyChanged.row", locale: english) == "Key changed")
        #expect(FeatureSettingsStrings.text("settings.nodes.useAsDefault.keyChanged", locale: english).contains("Add node"))
    }
    /// Decision 10.12: the one manual lock is "Lock now" (`account.app_lock.lock`), sent only while the app lock is on.
    @Test func lockNowNeedsTheAppLockOn() async {
        let fake = SettingsFake()
        var events: [SettingsEvent] = []
        var state = SettingsState(route: .appLock)
        let vm = SettingsViewModel(repository: fake, nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                                   account: "account", state: state, emit: { events.append($0) })
        vm.send(.lock); await vm.settle(); #expect(await fake.locks == 0)
        state.appLock = AppLockRecord(enabled: false, timeoutMilliseconds: 0, state: .unlocked, remainingMilliseconds: nil)
        let off = SettingsViewModel(repository: fake, nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                                    account: "account", state: state, emit: { events.append($0) })
        off.send(.lock); await off.settle(); #expect(await fake.locks == 0); #expect(events.isEmpty)
        state.appLock = AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .unlocked, remainingMilliseconds: nil)
        let on = SettingsViewModel(repository: fake, nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                                   account: "account", state: state, emit: { events.append($0) })
        on.send(.lock); await on.settle(); #expect(await fake.locks == 1); #expect(events == [.locked])
        // Account and security no longer offers a separate "Lock account".
        #expect(FeatureSettingsStrings.text("settings.account.lock", locale: Locale(identifier: "en")) == "settings.account.lock")
        #expect(FeatureSettingsStrings.text("settings.appLock.lockNow", locale: Locale(identifier: "en")) == "Lock now")
    }
    @Test func removingTheAccountNeedsTheAcknowledgement() async {
        let vm = model(SettingsFake())
        vm.send(.acknowledgeRemoveLocal(true)); #expect(!vm.state.removalAcknowledged)
        vm.send(.requestRemoveLocal); #expect(vm.state.confirmingRemoval); #expect(!vm.state.removalAcknowledged)
        vm.send(.confirmRemoveLocal); await vm.settle(); #expect(vm.state.pendingMutation == nil); #expect(vm.state.confirmingRemoval)
        vm.send(.acknowledgeRemoveLocal(true)); #expect(vm.state.removalAcknowledged)
        vm.send(.dismissModal); #expect(!vm.state.confirmingRemoval); #expect(!vm.state.removalAcknowledged)
        vm.send(.requestRemoveLocal); #expect(!vm.state.removalAcknowledged)
    }
    /// Decision 15: signing out asks first; nothing is sent until the confirmation's Sign out button.
    @Test func signingOutNeedsTheConfirmation() async {
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(repository: SettingsFake(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                                   account: "account", state: SettingsState(), emit: { events.append($0) })
        vm.send(.signOut); await vm.settle(); #expect(!vm.state.busy); #expect(vm.state.failure == nil); #expect(events.isEmpty)
        vm.send(.requestSignOut); #expect(vm.state.confirmingSignOut); #expect(events.isEmpty)
        vm.send(.dismissModal); #expect(!vm.state.confirmingSignOut)
        vm.send(.signOut); await vm.settle(); #expect(vm.state.failure == nil); #expect(events.isEmpty)
        // Confirmed: the change reaches the repository (the fake refuses it, which proves it was dispatched).
        vm.send(.requestSignOut); vm.send(.signOut); await vm.settle(); #expect(vm.state.failure == .unsupported)

        // Successful sign out closes the confirmation sheet and emits `.locked`.
        var successEvents: [SettingsEvent] = []
        let okVM = SettingsViewModel(repository: SettingsFake(allowSignOut: true), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                                     account: "account", state: SettingsState(), emit: { successEvents.append($0) })
        okVM.updateAccount(AccountRecord(id: "account", displayName: "E2EUserA", isLocked: false))
        #expect(okVM.state.account?.displayName == "E2EUserA")
        okVM.send(.requestSignOut); #expect(okVM.state.confirmingSignOut)
        okVM.send(.signOut); await okVM.settle()
        #expect(!okVM.state.confirmingSignOut)
        #expect(successEvents == [.locked])
        let english = Locale(identifier: "en")
        #expect(FeatureSettingsStrings.text("settings.account.signOut.confirm.title", locale: english) == "Sign out of this account?")
    }
    @Test func unknownMutationSurvivesConcealmentAndPreventsAnotherRevocation() async {
        let fake = SettingsFake(unknown: true); var state = SettingsState()
        state.snapshot = SettingsSnapshot(devices: [
            DeviceRecord(id: "local", isLocal: true, capabilities: [], isPrimary: true),
            DeviceRecord(id: "peer", isLocal: false, capabilities: []),
        ], localDeviceIsPrimary: true)
        let vm = model(fake, state: state)
        vm.send(.requestRevoke("peer")); vm.send(.confirmRevoke("peer")); await vm.settle()
        #expect(vm.state.unknownMutation); vm.send(.confirmRevoke("peer")); await vm.settle()
        #expect(await fake.revoked == ["peer"]); vm.send(.disappeared); #expect(vm.state.unknownMutation)
    }
    @Test func changeCodeChecksLocallyThenClosesTheSheet() async {
        let vm = model(SettingsFake())
        vm.send(.submitChangeCode(SensitiveSubmission(values: ["oldPassphrase": "274915", "passphrase": "592714", "passphraseRepeat": "592714"], accountCode: .new)))
        #expect(!vm.state.codeChanged)
        vm.send(.startChangeCode); #expect(vm.state.changingCode)
        vm.send(.submitChangeCode(SensitiveSubmission(values: ["oldPassphrase": "274915", "passphrase": "592714", "passphraseRepeat": "592715"], accountCode: .new)))
        #expect(vm.state.failure == .accountCode(.mismatch)); #expect(vm.state.changingCode)
        vm.send(.submitChangeCode(SensitiveSubmission(values: ["oldPassphrase": "274915", "passphrase": "592714", "passphraseRepeat": "592714"], accountCode: .new))); await vm.settle()
        #expect(!vm.state.changingCode); #expect(vm.state.codeChanged); vm.send(.disappeared)
    }
    @Test func systemLanguageIsOpenedThroughTheHostAndLaunchLanguagesAreListed() {
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(repository: SettingsFake(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "account", emit: { events.append($0) })
        vm.send(.openSystemLanguage); #expect(events == [.openSystemSettings])
        #expect(SettingsLanguages.launch.count == 15); #expect(SettingsLanguages.translated == ["en", "zh-Hans", "zh-Hant", "ja", "ko", "es"])
        #expect(SettingsLanguages.isCurrent("zh-Hans", locale: Locale(identifier: "zh-CN"))); #expect(SettingsLanguages.isCurrent("zh-Hant", locale: Locale(identifier: "zh-TW")))
        #expect(!SettingsLanguages.isCurrent("zh-Hans", locale: Locale(identifier: "zh-Hant-HK"))); #expect(SettingsLanguages.isCurrent("pt-BR", locale: Locale(identifier: "pt-BR")))
    }
    /// Only a restored account (networking pending, this device not yet authorized) offers the recovery that reconnects it.
    @Test func recoverNetworkingIsOfferedOnlyForARestoredPendingAccount() {
        #expect(SettingsSnapshot(accountID: "a", networking: .networkingPending, localDeviceAuthorized: false).needsNetworkingRecovery)
        #expect(!SettingsSnapshot(accountID: "a", networking: .networkingPending, localDeviceAuthorized: true).needsNetworkingRecovery)
        #expect(!SettingsSnapshot(accountID: "a", networking: .networkingPending).needsNetworkingRecovery)
        #expect(!SettingsSnapshot(accountID: "a", networking: .live, localDeviceAuthorized: false).needsNetworkingRecovery)
        var events: [SettingsEvent] = []
        var state = SettingsState(route: .account); state.snapshot = SettingsSnapshot(accountID: "a", networking: .live, localDeviceAuthorized: false)
        let vm = SettingsViewModel(repository: SettingsFake(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "a", state: state, emit: { events.append($0) })
        vm.send(.recoverNetworking); #expect(!vm.state.confirmingNetworkingRecovery)
        vm.send(.confirmRecoverNetworking); #expect(events.isEmpty)
        var pending = SettingsState(route: .account); pending.snapshot = SettingsSnapshot(accountID: "a", networking: .networkingPending, localDeviceAuthorized: false)
        let restored = SettingsViewModel(repository: SettingsFake(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "a", state: pending, emit: { events.append($0) })
        // The recovery may sign out the account's other devices: it starts only from its confirmation.
        restored.send(.confirmRecoverNetworking); #expect(events.isEmpty)
        restored.send(.recoverNetworking); #expect(restored.state.confirmingNetworkingRecovery); #expect(events.isEmpty)
        restored.send(.dismissModal); #expect(!restored.state.confirmingNetworkingRecovery)
        restored.send(.confirmRecoverNetworking); #expect(events.isEmpty)
        restored.send(.recoverNetworking); restored.send(.confirmRecoverNetworking)
        #expect(events == [.recoverNetworking("a")]); #expect(!restored.state.confirmingNetworkingRecovery)
    }
    @Test func unavailableSettingsNeverInventDevices() async {
        let vm = SettingsViewModel(repository: UnavailableSettingsRepository(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "account", state: SettingsState(route: .devices), emit: { _ in })
        vm.send(.refresh); await vm.settle()
        #expect(vm.state.failure == .sdkUnavailable); #expect(vm.state.snapshot.devices.isEmpty); vm.send(.disappeared)
    }
    @Test func privacyAlwaysRelayReadsTogglesAndRecoversOnFailure() async {
        let fake = SettingsFake()
        let vm = model(fake, state: SettingsState(route: .privacy))
        vm.send(.appeared)
        for _ in 0..<20 where vm.state.callAlwaysRelay == nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(vm.state.callAlwaysRelay == false)
        vm.send(.setCallAlwaysRelay(true))
        for _ in 0..<20 where vm.state.callAlwaysRelay != true || vm.state.callAlwaysRelayBusy { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(vm.state.callAlwaysRelay == true); #expect(vm.state.callAlwaysRelayFailure == nil)
        await fake.setFailAlwaysRelaySet(true)
        vm.send(.setCallAlwaysRelay(false))
        for _ in 0..<20 where vm.state.callAlwaysRelayFailure == nil || vm.state.callAlwaysRelayBusy { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(vm.state.callAlwaysRelayFailure == .outcomeUnknown)
        #expect(vm.state.callAlwaysRelay == true)
        vm.send(.disappeared)
    }
    @Test func myCardActionNavigatesAndLocalizesAcrossAllSixBetaLocales() {
        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(repository: SettingsFake(), nodes: UnavailableNodeRepository(), preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString), account: "account", state: SettingsState(route: .account), emit: { events.append($0) })
        vm.send(.open(.myCard))
        #expect(events == [.navigate(.myCard)])
        for localeID in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let locale = Locale(identifier: localeID)
            for key in ["settings.account.myCard", "settings.account.myCard.detail"] {
                let value = FeatureSettingsStrings.text(key, locale: locale)
                #expect(!value.isEmpty && value != key, "Missing \(key) for \(localeID)")
            }
        }
    }
    @Test func diagnosticExportPresentsTemporaryURLDismissesCleanlyAndSurfacesFailure() async {
        let fake = SettingsFake()
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("ramflux-diagnostics-ios-test.json")
        await fake.setDiagnosticResult(.success(tempURL))
        let vm = model(fake, state: SettingsState(route: .about))

        vm.send(.exportDiagnostics)
        #expect(vm.state.exportingDiagnostics)
        await vm.settle()
        #expect(!vm.state.exportingDiagnostics)
        #expect(vm.state.diagnosticExportURL == tempURL)
        #expect(vm.state.failure == nil)
        let recorded = await fake.exportDiagnosticCalls()
        #expect(recorded.count == 1)
        #expect(recorded.account == "account")

        // System share sheet can momentarily move the scene to `.inactive` (`.conceal`): URL must remain presented.
        vm.send(.conceal)
        #expect(vm.state.diagnosticExportURL == tempURL)

        // Dismissing the share sheet clears the presented URL.
        vm.send(.dismissDiagnosticExport)
        #expect(vm.state.diagnosticExportURL == nil)

        // Negative control: repository refusal surfaces failure and never presents a stale URL.
        await fake.setDiagnosticResult(.failure(.unavailableResource("settings.unavailable.diagnosticExport")))
        vm.send(.exportDiagnostics)
        await vm.settle()
        #expect(!vm.state.exportingDiagnostics)
        #expect(vm.state.diagnosticExportURL == nil)
        #expect(vm.state.failure == .unavailableResource("settings.unavailable.diagnosticExport"))

        // Verify localization key exists across all 6 shipped beta locales.
        for localeID in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let value = FeatureSettingsStrings.text("settings.about.exportDiagnostics", locale: Locale(identifier: localeID))
            #expect(!value.isEmpty && value != "settings.about.exportDiagnostics", "Missing settings.about.exportDiagnostics for \(localeID)")
        }
        vm.send(.disappeared)
    }

    @Test func myDevicesShowsRealDeviceLabelAndFallsBackCleanlyWhenUnlabeled() {
        let en = Locale(identifier: "en")
        let desktop = DeviceRecord(id: "dev-desk", isLocal: false, capabilities: [], label: "Workstation", platform: "macos")
        let localLabeled = DeviceRecord(id: "dev-ios", isLocal: true, capabilities: [], label: "Alice Phone", platform: "ios")
        let remoteUnlabeled = DeviceRecord(id: "dev-other", isLocal: false, capabilities: [], label: nil)
        let remoteBlank = DeviceRecord(id: "dev-blank", isLocal: false, capabilities: [], label: "  \n ")
        let localUnlabeled = DeviceRecord(id: "dev-local", isLocal: true, capabilities: [], label: nil)
        let remoteBidi = DeviceRecord(id: "dev-bidi", isLocal: false, capabilities: [], label: "Work\u{202E}station")

        #expect(SettingsScreen.deviceLabel(desktop, locale: en) == "Workstation")
        #expect(SettingsScreen.deviceSubtitle(desktop, locale: en) == nil)
        #expect(SettingsScreen.deviceLabel(localLabeled, locale: en) == "Alice Phone")
        #expect(SettingsScreen.deviceSubtitle(localLabeled, locale: en) == "This device")

        // Negative controls: unlabeled or whitespace-only devices fall back cleanly; bidi control chars are stripped.
        #expect(SettingsScreen.deviceLabel(remoteUnlabeled, locale: en) == "Other device")
        #expect(SettingsScreen.deviceLabel(remoteBlank, locale: en) == "Other device")
        #expect(SettingsScreen.deviceLabel(localUnlabeled, locale: en) == "This device")
        #expect(SettingsScreen.deviceSubtitle(localUnlabeled, locale: en) == nil)
        #expect(!SettingsScreen.deviceLabel(remoteBidi, locale: en).contains("\u{202E}"))
    }

    @Test func primaryLocalDeviceRevokesOnlyNonPrimaryPeers() async {
        let localPrimary = DeviceRecord(id: "local-primary", isLocal: true, capabilities: [], isPrimary: true, label: "Primary Phone")
        let otherPrimary = DeviceRecord(id: "other-primary", isLocal: false, capabilities: [], isPrimary: true, label: "Unexpected Primary")
        let secondaryPeer = DeviceRecord(id: "peer-secondary", isLocal: false, capabilities: [], isPrimary: false, label: "Desktop")
        let fake = SettingsFake(devices: [localPrimary, otherPrimary, secondaryPeer])
        var state = SettingsState(route: .device(secondaryPeer.id))
        state.snapshot = SettingsSnapshot(accountID: "account", devices: [localPrimary, otherPrimary, secondaryPeer], localDeviceIsPrimary: true)

        #expect(state.localIsPrimary)
        #expect(!state.canRevoke(localPrimary))
        #expect(!state.canRevoke(otherPrimary))
        #expect(state.canRevoke(secondaryPeer))

        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: fake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: state,
            emit: { events.append($0) }
        )

        // Local and primary devices cannot be requested or confirmed for revocation.
        vm.send(.requestRevoke(localPrimary.id))
        #expect(vm.state.pendingRevoke == nil)
        vm.send(.requestRevoke(otherPrimary.id))
        #expect(vm.state.pendingRevoke == nil)

        // Forged pendingRevoke on a primary device is rejected and cleared on confirm.
        var forgedState = state
        forgedState.pendingRevoke = otherPrimary
        let forgedVM = model(fake, state: forgedState)
        forgedVM.send(.confirmRevoke(otherPrimary.id)); await forgedVM.settle()
        #expect(forgedVM.state.pendingRevoke == nil)
        #expect(await fake.revoked.isEmpty)

        // Secondary peer can be requested and confirmed by the primary local device.
        vm.send(.requestRevoke(secondaryPeer.id))
        #expect(vm.state.pendingRevoke == secondaryPeer)
        vm.send(.confirmRevoke(secondaryPeer.id))
        await vm.settle()
        #expect(await fake.revoked == [secondaryPeer.id])
        #expect(vm.state.pendingRevoke == nil)
        #expect(vm.state.failure == nil)
        #expect(events == [.deviceRevoked(secondaryPeer.id)])
        vm.send(.disappeared)
    }

    @Test func secondaryLocalDeviceCannotRevokeAnyDevice() async {
        let localSecondary = DeviceRecord(id: "local-sec", isLocal: true, capabilities: [], isPrimary: false, label: "iPad")
        let primaryPeer = DeviceRecord(id: "peer-primary", isLocal: false, capabilities: [], isPrimary: true, label: "Primary Phone")
        let secondaryPeer = DeviceRecord(id: "peer-sec", isLocal: false, capabilities: [], isPrimary: false, label: "Desktop")
        let devices = [localSecondary, primaryPeer, secondaryPeer]
        let fake = SettingsFake(devices: devices)
        var state = SettingsState(route: .device(secondaryPeer.id))
        state.snapshot = SettingsSnapshot(accountID: "account", devices: devices, localDeviceIsPrimary: false)

        #expect(!state.localIsPrimary)
        #expect(!state.canRevoke(localSecondary))
        #expect(!state.canRevoke(primaryPeer))
        #expect(!state.canRevoke(secondaryPeer))

        var events: [SettingsEvent] = []
        let vm = SettingsViewModel(
            repository: fake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: state,
            emit: { events.append($0) }
        )

        for target in devices {
            vm.send(.requestRevoke(target.id))
            #expect(vm.state.pendingRevoke == nil)
            vm.send(.confirmRevoke(target.id))
            await vm.settle()
        }

        // Negative control: even with a pre-populated pendingRevoke, confirmRevoke refuses on a secondary device.
        for target in [primaryPeer, secondaryPeer] {
            var forged = state
            forged.pendingRevoke = target
            let forgedVM = SettingsViewModel(
                repository: fake,
                nodes: UnavailableNodeRepository(),
                preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
                account: "account",
                state: forged,
                emit: { events.append($0) }
            )
            forgedVM.send(.confirmRevoke(target.id))
            await forgedVM.settle()
            #expect(forgedVM.state.pendingRevoke == nil)
            forgedVM.send(.disappeared)
        }

        #expect(await fake.revoked.isEmpty)
        #expect(events.isEmpty)
        vm.send(.disappeared)
    }

    @Test func revokeNavigationEventFiresOnSuccessAndStaysPutOnFailure() async {
        let localPrimary = DeviceRecord(id: "local", isLocal: true, capabilities: [], isPrimary: true)
        let peer = DeviceRecord(id: "peer", isLocal: false, capabilities: [], isPrimary: false)
        let devices = [localPrimary, peer]

        // 1. Failure on `.device(peer.id)` stays on the screen, displays error, and never emits `.deviceRevoked`.
        let failingFake = SettingsFake(devices: devices, revokeFailure: .offline)
        var failState = SettingsState(route: .device(peer.id))
        failState.snapshot = SettingsSnapshot(accountID: "account", devices: devices, localDeviceIsPrimary: true)
        var failEvents: [SettingsEvent] = []
        let failVM = SettingsViewModel(
            repository: failingFake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: failState,
            emit: { failEvents.append($0) }
        )
        failVM.send(.requestRevoke(peer.id))
        failVM.send(.confirmRevoke(peer.id))
        await failVM.settle()
        #expect(failVM.state.failure == .offline)
        #expect(failEvents.isEmpty)
        failVM.send(.disappeared)

        // 2. Success on `.device(peer.id)` emits `.deviceRevoked(peer.id)` and avoids refreshing the popping detail route.
        let okFake = SettingsFake(devices: devices)
        var okState = SettingsState(route: .device(peer.id))
        okState.snapshot = SettingsSnapshot(accountID: "account", devices: devices, localDeviceIsPrimary: true)
        var okEvents: [SettingsEvent] = []
        let okVM = SettingsViewModel(
            repository: okFake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: okState,
            emit: { okEvents.append($0) }
        )
        okVM.send(.requestRevoke(peer.id))
        okVM.send(.confirmRevoke(peer.id))
        await okVM.settle()
        #expect(okEvents == [.deviceRevoked(peer.id)])
        #expect(okVM.state.pendingRevoke == nil)
        #expect(okVM.state.failure == nil)
        #expect(await okFake.snapshotCalls == 0, "Popping device detail view should not flash missing-device state via refresh")
        okVM.send(.disappeared)

        // 3. Reconciling a pending revoke on `.deviceDetails(peer.id)` also emits `.deviceRevoked(peer.id)` without flashing missing state.
        let pending = PendingSettingsMutation(change: .revoke(peer), operationID: "op-reconcile-details")
        let detailsFake = SettingsFake(devices: devices, pendingMutation: pending)
        var detailsState = SettingsState(route: .deviceDetails(peer.id))
        detailsState.snapshot = SettingsSnapshot(accountID: "account", devices: devices, localDeviceIsPrimary: true)
        detailsState.pendingMutation = pending
        detailsState.unknownMutation = true
        var detailsEvents: [SettingsEvent] = []
        let detailsVM = SettingsViewModel(
            repository: detailsFake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: detailsState,
            emit: { detailsEvents.append($0) }
        )
        detailsVM.send(.reconcileOriginal(pending.operationID))
        await detailsVM.settle()
        #expect(detailsEvents == [.deviceRevoked(peer.id)])
        #expect(detailsVM.state.pendingMutation == nil)
        #expect(!detailsVM.state.unknownMutation)
        #expect(await detailsFake.snapshotCalls == 0)
        detailsVM.send(.disappeared)

        // 4. Reconciling a pending revoke from `.devices` refreshes the staying `.devices` screen.
        let stayPending = PendingSettingsMutation(change: .revoke(peer), operationID: "op-reconcile-list")
        let stayFake = SettingsFake(devices: devices, pendingMutation: stayPending)
        var stayState = SettingsState(route: .devices)
        stayState.snapshot = SettingsSnapshot(accountID: "account", devices: devices, localDeviceIsPrimary: true)
        stayState.pendingMutation = stayPending
        stayState.unknownMutation = true
        var stayEvents: [SettingsEvent] = []
        let stayVM = SettingsViewModel(
            repository: stayFake,
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(suite: "settings-tests-" + UUID().uuidString),
            account: "account",
            state: stayState,
            emit: { stayEvents.append($0) }
        )
        stayVM.send(.reconcileOriginal(stayPending.operationID))
        await stayVM.settle()
        #expect(stayEvents == [.deviceRevoked(peer.id)])
        #expect(await stayFake.snapshotCalls == 1)
        #expect(stayVM.state.snapshot.devices.map(\.id) == [localPrimary.id])
        stayVM.send(.disappeared)
    }
}
