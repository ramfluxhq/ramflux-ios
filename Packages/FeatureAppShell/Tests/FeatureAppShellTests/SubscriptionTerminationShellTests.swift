// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAppShell

/// A session whose live-update subscription the core can close for good, and whose lock the test engages.
private actor TerminatingSession: SessionRepository {
    private let snapshotsPair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let closes = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(8))
    private(set) var activations = 0
    private var locked: Set<String> = []
    func lock(_ account: String) { locked.insert(account) }
    func close(_ account: String) { closes.continuation.yield(account) }
    func snapshots() -> AsyncStream<SessionSnapshot> { snapshotsPair.stream }
    func subscriptionTerminations() -> AsyncStream<String> { closes.stream }
    func activate() async -> RepositoryResult<SessionSnapshot> {
        activations += 1
        let value = SessionSnapshot(phase: .ready, accounts: [AccountRecord(id: "a", displayName: "A", isLocked: false), AccountRecord(id: "b", displayName: "B", isLocked: false)],
                                    activeAccountID: "a", appLocked: locked.contains("a"), appLockEnabled: true)
        snapshotsPair.continuation.yield(value)
        return .success(value)
    }
    func suspend() -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
    deinit { snapshotsPair.continuation.finish(); closes.continuation.finish() }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct SubscriptionTerminationShellTests {
    private func settle(_ model: AppShellViewModel, until condition: () async -> Bool) async {
        for _ in 0..<400 { await model.settle(); if await condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    }
    @Test func terminalCloseOfTheShownAccountRaisesItsLockScreen() async {
        let session = TerminatingSession()
        let model = AppShellViewModel(repository: session, emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(!model.state.appLocked && model.state.session.activeAccountID == "a")
        await session.lock("a")
        await session.close("a")
        await settle(model) { await session.activations == 2 }
        #expect(await session.activations == 2)
        #expect(model.state.appLocked && model.state.privacyShield)
        #expect(model.state.session.activeAccountID == "a")
        model.send(.disappeared); await model.settle()
    }
    @Test func terminalCloseOfAnotherAccountLeavesTheShownAccountAlone() async {
        let session = TerminatingSession()
        let model = AppShellViewModel(repository: session, emit: { _ in })
        model.send(.appeared); await model.settle()
        await session.lock("b")
        await session.close("b")
        try? await Task.sleep(for: .milliseconds(100)); await model.settle()
        #expect(await session.activations == 1)
        #expect(!model.state.appLocked && !model.state.privacyShield)
        #expect(model.state.session.activeAccountID == "a")
        model.send(.disappeared); await model.settle()
    }
}
