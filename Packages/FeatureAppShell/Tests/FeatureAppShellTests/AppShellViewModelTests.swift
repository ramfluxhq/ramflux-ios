// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAppShell

private actor SessionFake: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var blocked: CheckedContinuation<RepositoryResult<SessionSnapshot>, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    private var activated = false
    private let delay: Bool
    private(set) var selected: [String] = []
    private(set) var suspensions = 0
    init(delay: Bool = false) { self.delay = delay }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    /// After a background close the SDK reopens with every account locked.
    private var lockedOnActivate = false
    func lockOnNextActivation() { lockedOnActivate = true }
    /// The unlock step finished: the session reports the account active (no activation of its own).
    func unlockFromElsewhere() { lockedOnActivate = false; pair.continuation.yield(Self.ready) }
    static var locked: SessionSnapshot { SessionSnapshot(phase: .ready, accounts: [AccountRecord(id: "a", displayName: "Account", isLocked: true)], activeAccountID: nil) }
    func activate() async -> RepositoryResult<SessionSnapshot> {
        if lockedOnActivate { pair.continuation.yield(Self.locked); return .success(Self.locked) }
        if delay {
            return await withCheckedContinuation { blocked = $0; activated = true; entered?.resume(); entered = nil }
        }
        let value = Self.ready
        pair.continuation.yield(value)
        return .success(value)
    }
    func waitForActivation() async {
        if activated { return }
        await withCheckedContinuation { entered = $0 }
    }
    func releaseActivation() { blocked?.resume(returning: .success(Self.ready)); blocked = nil }
    func suspend() -> RepositoryResult<Void> { suspensions += 1; return .success(()) }
    func selectAccount(_ id: String) -> RepositoryResult<SessionSnapshot> { selected.append(id); return .success(Self.ready) }
    static var ready: SessionSnapshot { SessionSnapshot(phase: .ready, accounts: [AccountRecord(id: "a", displayName: "Account", isLocked: false)], activeAccountID: "a") }
    deinit { pair.continuation.finish() }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct AppShellViewModelTests {
    @Test func unavailableIsTypedAndNeverInventsAnAccount() async {
        let model = AppShellViewModel(repository: UnavailableSessionRepository(), emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(model.state.session.phase == .unavailable(.nativeCoreMissing))
        #expect(model.state.session.accounts.isEmpty)
        #expect(!model.state.privacyShield)
        model.send(.disappeared); await model.settle()
    }
    @Test func navigationEventsAreOneShotAndLinksCannotApprove() async throws {
        var events: [AppShellEvent] = []
        let model = AppShellViewModel(repository: SessionFake(), emit: { events.append($0) })
        model.send(.appeared); await model.settle()
        model.send(.deepLink(try #require(URL(string: "ramflux://conversation/thread"))))
        model.send(.deepLink(try #require(URL(string: "ramflux://settings?approve=true"))))
        #expect(events == [.navigate(.conversation("thread"))])
        #expect(model.state.session.activeAccountID == "a")
        model.send(.disappeared); await model.settle()
    }
    @Test func notificationRouteWaitsForTheUnlockedAccountAndIsOneShot() async {
        var events: [AppShellEvent] = []
        let model = AppShellViewModel(repository: SessionFake(), emit: { events.append($0) })
        model.send(.sceneInactive)
        model.send(.openWhenReady(.conversation("c1"), account: "a"))
        #expect(!events.contains(.navigate(.conversation("c1"))), "opened behind the privacy shield")
        model.send(.sceneActive); await model.settle()
        #expect(events.filter { $0 == .navigate(.conversation("c1")) }.count == 1)
        model.send(.sceneActive); await model.settle()
        #expect(events.filter { $0 == .navigate(.conversation("c1")) }.count == 1)
        model.send(.openWhenReady(.conversation("c2"), account: "other"))
        #expect(!events.contains(.navigate(.conversation("c2"))), "opened in another account")
        model.send(.disappeared); await model.settle()
    }
    @Test func unknownAccountCannotReachRepository() async {
        let repository = SessionFake()
        let model = AppShellViewModel(repository: repository, emit: { _ in })
        model.send(.appeared); await model.settle()
        model.send(.selectAccount("untrusted")); await model.settle()
        #expect(await repository.selected.isEmpty)
        model.send(.selectAccount("a")); await model.settle()
        #expect(await repository.selected == ["a"])
        model.send(.disappeared); await model.settle()
    }
    @Test func lockedKnownAccountOpensItsUnlockAndOpenAccountsDoNot() async {
        let locked = SessionSnapshot(phase: .ready, accounts: [AccountRecord(id: "a", displayName: "Account", isLocked: false), AccountRecord(id: "b", displayName: "Bo", isLocked: true)], activeAccountID: nil)
        var events: [AppShellEvent] = []
        let model = AppShellViewModel(repository: SessionFake(), state: AppShellState(session: locked, privacyShield: false), emit: { events.append($0) })
        model.send(.unlockAccount("a")); model.send(.unlockAccount("unknown"))
        #expect(events.isEmpty)
        model.send(.unlockAccount("b"))
        #expect(events == [.navigate(.unlockAccount("b"))])
    }
    /// P1-1: the lock page names its account with the short id line, so two locked accounts that both read "Account" (no name
    /// known) differ; the full id is never the name.
    @Test func lockPageRecordFallsBackToAccountWithTheShortID() {
        let english = Locale(identifier: "en")
        let first = AppLockModel(repository: UnavailableOnboardingRepository(), settings: UnavailableSettingsRepository(), account: "account-abcd1234efgh", onUnlocked: {}, onRestore: {})
        let second = AppLockModel(repository: UnavailableOnboardingRepository(), settings: UnavailableSettingsRepository(), account: "account-wxyz9876qrst", onUnlocked: {}, onRestore: {})
        #expect(first.record.title(locale: english) == "Account"); #expect(second.record.title(locale: english) == "Account")
        #expect(first.record.shortID == "abcd 1234"); #expect(second.record.shortID == "wxyz 9876")
        #expect(first.record.shortID != second.record.shortID)
        #expect(!first.record.title(locale: english).contains("abcd"))
        let named = AppLockModel(repository: UnavailableOnboardingRepository(), settings: UnavailableSettingsRepository(), account: "account-abcd1234efgh",
                                 record: AccountRecord(id: "account-abcd1234efgh", displayName: "Lena", isLocked: true), onUnlocked: {}, onRestore: {})
        #expect(named.record.title(locale: english) == "Lena"); #expect(named.record.shortID == "abcd 1234")
    }
    @Test func addAccountDismissesPickerBeforeOpeningOnboarding() async {
        let coordinator = AppShellCoordinator(repository: SessionFake())
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        coordinator.send(.openAccounts); #expect(coordinator.sheet == .accounts)
        coordinator.send(.open(.onboarding)); #expect(coordinator.sheet == nil)
        #expect(coordinator.path == [.onboarding])
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }
    @Test func immutableStateAndAllPreviewStatesAreDistinct() {
        #expect(Set(AppShellPreviews.cases.map(\.id)).count == 6)
        let before = AppShellState()
        var after = before; after.tab = .agents
        #expect(before.tab == .messages); #expect(before != after)
    }
    @Test func tabBadgeFormatsCountsAndHidesZero() {
        let english = Locale(identifier: "en")
        #expect(AppShellState().messagesUnread == 0)
        #expect(AppShellState().groupsUnread == 0)
        #expect(AppShellScreen.tabBadge(0, locale: english) == nil)
        #expect(AppShellScreen.tabBadge(1, locale: english) == "1")
        #expect(AppShellScreen.tabBadge(99, locale: english) == "99")
        #expect(AppShellScreen.tabBadge(100, locale: english) == "99+")
    }
    @Test func sceneActiveWithNoAccountsNeverRaisesPrivacyShield() async {
        let fresh = SessionSnapshot(phase: .ready, accounts: [], activeAccountID: nil, appLocked: false, appLockEnabled: nil)
        let model = AppShellViewModel(
            repository: UnavailableSessionRepository(),
            state: AppShellState(session: fresh, privacyShield: false),
            emit: { _ in }
        )
        model.send(.sceneActive)
        // Must stay false immediately on return from Face ID during fresh-install onboarding.
        #expect(!model.state.privacyShield)
        await model.settle()
        #expect(!model.state.privacyShield)
        model.send(.disappeared); await model.settle()
    }
    @Test func popRevokedDeviceUnwindsDetailRoutesToDevicesAndLeavesUnrelatedPathsIntact() {
        let coordinator = AppShellCoordinator(repository: SessionFake())

        // Standard Settings -> Devices -> Device
        coordinator.path = [.settings, .devices, .device("peer-1")]
        #expect(coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.settings, .devices])

        // Nested Settings -> Devices -> Device -> Device details
        coordinator.path = [.settings, .devices, .device("peer-1"), .deviceDetails("peer-1")]
        #expect(coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.settings, .devices])

        // Direct Devices -> Device (without Settings root)
        coordinator.path = [.devices, .device("peer-1")]
        #expect(coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.devices])

        // Deep-linked device route without `.devices` underneath lands on `.devices`
        coordinator.path = [.settings, .device("peer-1")]
        #expect(coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.settings, .devices])

        coordinator.path = [.device("peer-1")]
        #expect(coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.devices])

        // Negative controls: unrelated device ID or route is never mutated
        coordinator.path = [.settings, .devices, .device("peer-2")]
        #expect(!coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.settings, .devices, .device("peer-2")])

        coordinator.path = [.settings, .account]
        #expect(!coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path == [.settings, .account])

        coordinator.path = []
        #expect(!coordinator.popRevokedDevice("peer-1"))
        #expect(coordinator.path.isEmpty)
    }

    @Test func nonTransientActivateFailureHoldsFailClosedPrivacyCover() async {
        actor FailingResumeRepo: SessionRepository {
            var failNext = false
            func setFailNext(_ value: Bool) { failNext = value }
            func snapshots() async -> AsyncStream<SessionSnapshot> { AsyncStream { $0.finish() } }
            func activate() async -> RepositoryResult<SessionSnapshot> {
                if failNext { return .failure(.invalidInput) }
                return .success(SessionSnapshot(
                    phase: .ready,
                    accounts: [AccountRecord(id: "a", displayName: "Alice", isLocked: false)],
                    activeAccountID: "a",
                    appLocked: false,
                    appLockEnabled: true
                ))
            }
            func suspend() async -> RepositoryResult<Void> { .success(()) }
            func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { .failure(.busy) }
            func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
        }

        let repo = FailingResumeRepo()
        let model = AppShellViewModel(repository: repo, emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(model.state.session.phase == .ready)
        #expect(model.state.session.appLockEnabled == true)
        #expect(!model.state.privacyShield)

        // Background suspend keeps session parked cleanly without failing.
        model.send(.sceneBackground); await model.settle()
        #expect(model.state.failure == nil)
        #expect(model.state.session.phase == .ready)

        // Non-transient failure on foreground resume fails closed with privacyShield held.
        await repo.setFailNext(true)
        model.send(.sceneActive)
        #expect(model.state.privacyShield)
        await model.settle()
        #expect(model.state.privacyShield)
        #expect(model.state.session.phase == .failed(.invalidInput))
        #expect(model.state.session.appLockEnabled == true)
        model.send(.disappeared); await model.settle()
    }
}
