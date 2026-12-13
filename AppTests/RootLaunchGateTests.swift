// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest
import AppData
import FeatureAppShell
import FeatureOnboarding
@testable import Ramflux

private actor EmptyReadySession: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var current: SessionSnapshot
    init(_ initial: SessionSnapshot) { self.current = initial }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    func activate() async -> RepositoryResult<SessionSnapshot> {
        pair.continuation.yield(current)
        return .success(current)
    }
    func suspend() async -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
    deinit { pair.continuation.finish() }
}

@MainActor final class RootLaunchGateTests: XCTestCase {
    func testFreshInstallDoesNotPushOnboardingOntoShellPathAndRoutesRestoreBackupToRootStack() async {
        let fresh = SessionSnapshot(phase: .ready, accounts: [], activeAccountID: nil)
        let composition = AppComposition(
            repositories: AppRepositories(
                session: EmptyReadySession(fresh),
                nodes: UnavailableNodeRepository(),
                onboarding: UnavailableOnboardingRepository(),
                delivery: UnavailableDeliveryRepository()
            ),
            installsSystemHooks: false
        )
        composition.shell.send(.appeared)
        await composition.shell.viewModel.settle()
        composition.sessionChanged(composition.shell.viewModel.state.session)

        // Fresh install uses the dedicated root onboarding gate; shell.path stays empty.
        XCTAssertTrue(composition.shell.path.isEmpty)
        XCTAssertTrue(composition.rootOnboardingPath.isEmpty)

        // Restore Backup from root onboarding navigates inside the root onboarding NavigationStack.
        composition.onboarding.send(.restoreBackup)
        XCTAssertEqual(composition.rootOnboardingPath, [.restoreBackup])
        XCTAssertTrue(composition.shell.path.isEmpty)

        // Once an account becomes active, rootOnboardingPath clears cleanly.
        let unlocked = SessionSnapshot(
            phase: .ready,
            accounts: [AccountRecord(id: "acct-1", displayName: "Ada", isLocked: false)],
            activeAccountID: "acct-1"
        )
        composition.sessionChanged(unlocked)
        XCTAssertTrue(composition.rootOnboardingPath.isEmpty)
        composition.shell.send(.disappeared)
        await composition.shell.viewModel.settle()
    }
}
