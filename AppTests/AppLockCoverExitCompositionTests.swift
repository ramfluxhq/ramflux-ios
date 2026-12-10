// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest
import AppData
import FeatureAppShell
@testable import Ramflux

/// A session that answers each activation with the next scripted snapshot (the last one repeats), and the leave of the
/// app-lock cover with the covered account as a locked row and no account open, as the session repository does.
private actor ScriptedSession: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var script: [SessionSnapshot]
    init(_ script: [SessionSnapshot]) { self.script = script }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    func activate() async -> RepositoryResult<SessionSnapshot> {
        let value = script.count > 1 ? script.removeFirst() : script[0]
        pair.continuation.yield(value); return .success(value)
    }
    func suspend() async -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> {
        let value = SessionSnapshot(phase: .ready, accounts: [AccountRecord(id: account, displayName: "", isLocked: true), AccountRecord(id: "b", displayName: "B", isLocked: false)], activeAccountID: nil)
        pair.continuation.yield(value); return .success(value)
    }
    deinit { pair.continuation.finish() }
}

/// Records the account of every directory read and observation.
private actor ConversationReads {
    private(set) var accounts: [String] = []
    func add(_ account: String) { accounts.append(account) }
}
private struct RecordingConversations: ConversationsRepository {
    let reads: ConversationReads
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<ConversationPage> { await reads.add(account); return .failure(.locked) }
    func pendingRequests(account: String) async -> RepositoryResult<UInt> { await reads.add(account); return .failure(.locked) }
    func search(account: String, query: String) async -> RepositoryResult<[ConversationRecord]> { await reads.add(account); return .failure(.locked) }
    func observe(account: String) async -> RepositoryObservation { await reads.add(account); return RepositoryObservation(failure: .locked) }
}

/// Leaving the app-lock cover ("Back to accounts") builds, keeps and reads nothing of the locked account until its code is
/// entered. The composition is driven as the app drives it: the shell host asks for the tab content with the account the
/// state allows, and the session changes reach `sessionChanged`.
@MainActor final class AppLockCoverExitCompositionTests: XCTestCase {
    private static let accounts = [AccountRecord(id: "a", displayName: "A", isLocked: false), AccountRecord(id: "b", displayName: "B", isLocked: false)]
    private static let covered = SessionSnapshot(phase: .ready, accounts: accounts, activeAccountID: "a", appLocked: true, appLockEnabled: true)

    private func composition(_ reads: ConversationReads) -> AppComposition {
        AppComposition(repositories: AppRepositories(session: ScriptedSession([Self.covered]), nodes: UnavailableNodeRepository(),
                                                     onboarding: UnavailableOnboardingRepository(), conversations: RecordingConversations(reads: reads),
                                                     delivery: UnavailableDeliveryRepository()),
                       installsSystemHooks: false)
    }
    /// What the shell host does on a render of the current state.
    private func render(_ composition: AppComposition) {
        let state = composition.shell.viewModel.state
        _ = composition.tabContent(state.tab, account: state.featureAccount)
    }
    /// What the app does when the shell's session changes.
    private func settle(_ composition: AppComposition) async {
        await composition.shell.viewModel.settle()
        composition.sessionChanged(composition.shell.viewModel.state.session)
    }
    /// Account "a" held by its app lock on the Messages tab, with the inbox it had while open still kept (an unlock brings it
    /// back as it was).
    private func coveredWithInboxKept(_ composition: AppComposition) async {
        _ = composition.conversations(account: "a")
        composition.shell.send(.appeared); await settle(composition)
        XCTAssertTrue(composition.shell.viewModel.state.appLocked && composition.shell.viewModel.state.privacyShield)
        XCTAssertEqual(composition.accountsWithScreens, ["a"])
        render(composition)
        XCTAssertEqual(composition.accountsWithScreens, ["a"])
    }

    func testTheShieldBuildsNoTabContent() async {
        let reads = ConversationReads()
        let composition = composition(reads)
        await coveredWithInboxKept(composition)
        composition.leaveLockCover(.backToAccounts)
        XCTAssertTrue(composition.accountsWithScreens.isEmpty)
        // The leave is still on its way: a render now sees "a" active under the shield and must build nothing of it.
        XCTAssertTrue(composition.shell.viewModel.state.privacyShield)
        XCTAssertEqual(composition.shell.viewModel.state.session.activeAccountID, "a")
        for tab in [AppTab.messages, .groups, .agents] {
            composition.shell.send(.selectTab(tab)); render(composition)
        }
        composition.shell.send(.selectTab(.messages))
        XCTAssertTrue(composition.accountsWithScreens.isEmpty)
        await settle(composition)
        let state = composition.shell.viewModel.state
        XCTAssertFalse(state.appLocked || state.privacyShield)
        XCTAssertNil(state.session.activeAccountID)
        XCTAssertEqual(state.session.accounts.first { $0.id == "a" }?.isLocked, true)
        render(composition)
        XCTAssertTrue(composition.accountsWithScreens.isEmpty)
        let accounts = await reads.accounts
        XCTAssertTrue(accounts.isEmpty, "reads after the exit: \(accounts)")
        composition.shell.send(.disappeared); await composition.shell.viewModel.settle()
    }

    func testAScreenBuiltWhileTheCoverIsLeftIsRetiredAndNeverRead() async {
        let reads = ConversationReads()
        let composition = composition(reads)
        await coveredWithInboxKept(composition)
        composition.leaveLockCover(.backToAccounts)
        // Anything that builds a screen of "a" before the leave is answered (it still names "a" active).
        let raced = composition.conversations(account: "a")
        await settle(composition)
        XCTAssertNil(composition.shell.viewModel.state.session.activeAccountID)
        // The lock ended with no account open: that screen is dropped, not read again as after an unlock.
        XCTAssertTrue(composition.accountsWithScreens.isEmpty)
        await raced.viewModel.joinObservation()
        let accounts = await reads.accounts
        XCTAssertTrue(accounts.isEmpty, "reads after the exit: \(accounts)")
        composition.shell.send(.disappeared); await composition.shell.viewModel.settle()
    }
}
