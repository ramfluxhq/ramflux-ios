// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAppShell

/// A session whose activation reports account "a" held by its app lock, with `accounts` listed. Leaving the cover answers the
/// account list with "a" as a locked row and no account open; nothing else is asked of the session. Once `next` is set, the
/// activations that follow answer it instead (another account opened, or "a" unlocked).
private actor CoverSession: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let accounts: [String]
    let refuseLeave: Bool
    private(set) var left: [String] = []
    private(set) var selected: [String] = []
    private var next: SessionSnapshot?
    func answer(_ snapshot: SessionSnapshot) { next = snapshot }
    init(accounts: [String], refuseLeave: Bool = false) { self.accounts = accounts; self.refuseLeave = refuseLeave }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    var covered: SessionSnapshot {
        SessionSnapshot(phase: .ready, accounts: accounts.map { AccountRecord(id: $0, displayName: $0.uppercased(), isLocked: false) }, activeAccountID: "a", appLocked: true, appLockEnabled: true)
    }
    func activate() async -> RepositoryResult<SessionSnapshot> { let value = next ?? covered; pair.continuation.yield(value); return .success(value) }
    func suspend() async -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { selected.append(id); return .failure(.locked) }
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> {
        left.append(account)
        if refuseLeave { return .failure(.locked) }
        let value = SessionSnapshot(phase: .ready, accounts: accounts.map { AccountRecord(id: $0, displayName: $0.uppercased(), isLocked: $0 == account) }, activeAccountID: nil)
        pair.continuation.yield(value); return .success(value)
    }
    deinit { pair.continuation.finish() }
}

/// The app lock as the SDK double reports it on every read: a running wait, the exhausted state, or neither.
private struct LockStateSettings: SettingsRepository {
    let record: AppLockRecord
    let reads: ReadCounter
    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { .failure(.sdkUnavailable) }
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func lock(account: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { credentials.erase(); return .failure(.sdkUnavailable) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
    func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .sdkUnavailable }
    func appLock(account: String) async -> RepositoryResult<AppLockRecord> { await reads.add(); return .success(record) }
}
private actor ReadCounter { private(set) var count = 0; func add() { count += 1 } }

/// An onboarding repository that must never be asked to unlock in these tests.
private struct NoUnlockRepository: OnboardingRepository {
    func confirmationUnresolved() async -> Bool { false }
    func begin(name: String, nodeID: String?) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func showPhrase() async -> RepositoryResult<RecoveryDisplay> { .failure(.sdkUnavailable) }
    func hideAndChallenge() async -> RepositoryResult<[Int]> { .failure(.sdkUnavailable) }
    func confirm(_ submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func beginRecovery(accountID: String) async -> RepositoryResult<CeremonyMetadata> { .failure(.sdkUnavailable) }
    func confirmRecovery(anchor: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> { submission.erase(); return .failure(.sdkUnavailable) }
    func unlock(accountID: String, submission: SensitiveSubmission) async -> RepositoryResult<AccountRecord> {
        submission.erase(); Issue.record("the lock was asked to unlock"); return .failure(.sdkUnavailable)
    }
    func cancel() async -> RepositoryResult<Void> { .success(()) }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AppLockCoverExitTests {
    private static let waiting = AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .locked, remainingMilliseconds: nil, codeRetryAfterSeconds: 240)
    private static let exhausted = AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .locked, remainingMilliseconds: nil, codeAttemptsExhausted: true)
    private static let entry = AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .locked, remainingMilliseconds: nil)

    private func lock(_ record: AppLockRecord, reads: ReadCounter = ReadCounter()) async -> AppLockModel {
        let model = AppLockModel(repository: NoUnlockRepository(), settings: LockStateSettings(record: record, reads: reads), account: "a", onUnlocked: {}, onRestore: {})
        await model.refresh()
        return model
    }
    private func covered(_ accounts: [String]) -> AppShellState {
        AppShellState(session: SessionSnapshot(phase: .ready, accounts: accounts.map { AccountRecord(id: $0, displayName: "", isLocked: false) }, activeAccountID: "a", appLocked: true),
                      privacyShield: true, appLocked: true)
    }

    @Test func theExitFollowsTheNumberOfAccountsOnThePhone() {
        #expect(AppLockCoverExit(accountCount: 2) == .backToAccounts)
        #expect(AppLockCoverExit(accountCount: 5) == .backToAccounts)
        #expect(AppLockCoverExit(accountCount: 1) == .addAccount)
        #expect(AppLockCoverExit.backToAccounts.titleKey == "shell.accounts.backToAccounts")
        #expect(AppLockCoverExit.addAccount.titleKey == "account.addAnother")
        #expect(AppLockCoverExit.backToAccounts.action == .leaveAppLock(then: nil))
        #expect(AppLockCoverExit.addAccount.action == .leaveAppLock(then: .onboarding))
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(FeatureAppShellStrings.text(AppLockCoverExit.backToAccounts.titleKey, locale: en) == "Back to accounts")
        #expect(FeatureAppShellStrings.text(AppLockCoverExit.backToAccounts.titleKey, locale: zh) == "返回账户列表")
        #expect(FeatureAppShellStrings.text(AppLockCoverExit.addAccount.titleKey, locale: en) == "Add another account")
        #expect(FeatureAppShellStrings.text(AppLockCoverExit.addAccount.titleKey, locale: zh) == "添加其他账户")
    }

    @Test func withTwoAccountsTheCoverOffersBackToAccountsInEveryState() async {
        let entry = await lock(Self.entry)
        #expect(!entry.waiting && !entry.exhausted)
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: entry, handled: true) == .backToAccounts)
        let waiting = await lock(Self.waiting)
        #expect(waiting.waiting)
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: waiting, handled: true) == .backToAccounts)
        let exhausted = await lock(Self.exhausted)
        #expect(exhausted.exhausted)
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: exhausted, handled: true) == .backToAccounts)
    }

    @Test func withOneAccountTheCoverOffersAddAnotherAccountInEveryState() async {
        for record in [Self.entry, Self.waiting, Self.exhausted] {
            let model = await lock(record)
            #expect(AppShellCover.exit(state: covered(["a"]), lock: model, handled: true) == .addAccount)
        }
    }

    @Test func theRemovalConfirmationAndAnUnlockedShellOfferNoExit() async {
        let model = await lock(Self.exhausted)
        model.requestRemoval()
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: model, handled: true) == nil)
        model.cancelRemoval()
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: model, handled: true) == .backToAccounts)
        var open = covered(["a", "b"]); open.appLocked = false
        #expect(AppShellCover.exit(state: open, lock: model, handled: true) == nil)
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: nil, handled: true) == nil)
        #expect(AppShellCover.exit(state: covered(["a", "b"]), lock: model, handled: false) == nil)
    }

    @Test func backToAccountsLandsOnTheListWithTheAccountStillLockedAndNoSessionOpened() async {
        let session = CoverSession(accounts: ["a", "b"])
        let coordinator = AppShellCoordinator(repository: session)
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.appLocked && coordinator.viewModel.state.privacyShield)
        // Screens of the locked account kept under the cover, and a sheet.
        coordinator.path = [.conversation("thread"), .settings]
        coordinator.sheet = .accounts
        coordinator.send(AppLockCoverExit(accountCount: coordinator.viewModel.state.session.accounts.count).action)
        await coordinator.viewModel.settle()
        let state = coordinator.viewModel.state
        #expect(!state.appLocked && !state.privacyShield)
        #expect(state.session.activeAccountID == nil && state.session.phase == .ready)
        #expect(state.session.accounts.first { $0.id == "a" }?.isLocked == true)
        #expect(state.session.accounts.first { $0.id == "a" }?.displayName == "A")
        // Nothing of the locked account stays reachable: the path and the sheet are gone.
        #expect(coordinator.path.isEmpty && coordinator.sheet == nil)
        #expect(await session.left == ["a"])
        #expect(await session.selected.isEmpty)
        // A link cannot reach a screen of any account while none is open.
        coordinator.send(.deepLink(URL(string: "ramflux://conversation/thread")!))
        #expect(coordinator.path.isEmpty)
        // A notification for the locked account waits for its unlock.
        coordinator.send(.openWhenReady(.conversation("thread"), account: "a"))
        #expect(coordinator.path.isEmpty)
        // Choosing the locked row again opens its own lock page.
        coordinator.send(.unlockAccount("a"))
        #expect(coordinator.path == [.unlockAccount("a")])
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }

    @Test func theShieldGivesTheTabsNoAccount() {
        // The shield draws no tab content; building it would create screens of the account held by its app lock.
        #expect(covered(["a", "b"]).featureAccount == nil)
        var shielded = covered(["a", "b"]); shielded.appLocked = false
        #expect(shielded.featureAccount == nil)
        var open = covered(["a", "b"]); open.appLocked = false; open.privacyShield = false
        #expect(open.featureAccount == "a")
    }

    private func opened(_ account: String, of accounts: [String]) -> SessionSnapshot {
        SessionSnapshot(phase: .ready, accounts: accounts.map { AccountRecord(id: $0, displayName: $0.uppercased(), isLocked: false) }, activeAccountID: account)
    }

    @Test func aTapQueuedUnderTheCoverOpensNothingOnLeavingOrInAnotherAccount() async {
        let session = CoverSession(accounts: ["a", "b"])
        let coordinator = AppShellCoordinator(repository: session)
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        // A notification for the locked account tapped while its cover is up waits for the unlock.
        coordinator.send(.openWhenReady(.conversation("thread"), account: "a"))
        #expect(coordinator.path.isEmpty)
        coordinator.send(.leaveAppLock(then: nil)); await coordinator.viewModel.settle()
        #expect(!coordinator.viewModel.state.privacyShield && coordinator.viewModel.state.session.activeAccountID == nil)
        #expect(coordinator.path.isEmpty)
        // Another account opens: the tap is not for it, so it is dropped and nothing opens.
        await session.answer(opened("b", of: ["a", "b"]))
        coordinator.send(.retry); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.session.activeAccountID == "b")
        #expect(coordinator.path.isEmpty)
        // It was dropped: the later unlock of "a" opens nothing either.
        await session.answer(opened("a", of: ["a", "b"]))
        coordinator.send(.retry); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.session.activeAccountID == "a")
        #expect(coordinator.path.isEmpty)
        #expect(await session.selected.isEmpty)
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }

    @Test func aTapQueuedUnderTheCoverOpensOnceWhenItsAccountIsUnlocked() async {
        let session = CoverSession(accounts: ["a", "b"])
        let coordinator = AppShellCoordinator(repository: session)
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        coordinator.send(.openWhenReady(.conversation("thread"), account: "a"))
        coordinator.send(.leaveAppLock(then: nil)); await coordinator.viewModel.settle()
        #expect(coordinator.path.isEmpty)
        // The account's own code opens it again: the waiting tap opens its conversation, once.
        await session.answer(opened("a", of: ["a", "b"]))
        coordinator.send(.retry); await coordinator.viewModel.settle()
        #expect(coordinator.path == [.conversation("thread")])
        coordinator.send(.retry); await coordinator.viewModel.settle()
        #expect(coordinator.path == [.conversation("thread")])
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }

    @Test func addAnotherAccountLeavesTheCoverForOnboarding() async {
        let session = CoverSession(accounts: ["a"])
        let coordinator = AppShellCoordinator(repository: session)
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        coordinator.path = [.conversation("thread")]
        coordinator.send(AppLockCoverExit(accountCount: coordinator.viewModel.state.session.accounts.count).action)
        await coordinator.viewModel.settle()
        #expect(!coordinator.viewModel.state.appLocked)
        #expect(coordinator.viewModel.state.session.accounts == [AccountRecord(id: "a", displayName: "A", isLocked: true)])
        #expect(coordinator.path == [.onboarding])
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }

    @Test func aRefusedLeaveKeepsTheCoverAndTheScreensUnderIt() async {
        let session = CoverSession(accounts: ["a", "b"], refuseLeave: true)
        let coordinator = AppShellCoordinator(repository: session)
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        coordinator.send(.leaveAppLock(then: nil)); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.appLocked && coordinator.viewModel.state.privacyShield)
        #expect(coordinator.viewModel.state.session.activeAccountID == "a")
        coordinator.send(.disappeared); await coordinator.viewModel.settle()
    }

    @Test func leavingIsIgnoredWhenNoCoverIsUp() async {
        let session = CoverSession(accounts: ["a", "b"])
        let model = AppShellViewModel(repository: session, emit: { _ in })
        model.send(.leaveAppLock(then: nil)); await model.settle()
        #expect(await session.left.isEmpty)
    }

    @Test func theLockPageReachedAgainShowsTheWaitAndExhaustionTheSDKReports() async {
        // The same model serves the cover and the row's lock page; every show reads the SDK again and nothing is reset here.
        let reads = ReadCounter()
        let waiting = await lock(Self.waiting, reads: reads)
        #expect(waiting.waiting)
        waiting.conceal()
        await waiting.refresh()
        #expect(waiting.waiting && !waiting.exhausted)
        #expect(await reads.count == 2)
        let exhausted = await lock(Self.exhausted)
        exhausted.conceal()
        await exhausted.refresh()
        #expect(exhausted.exhausted && !exhausted.waiting)
    }
}
