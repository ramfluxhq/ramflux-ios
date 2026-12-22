// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import AppData
@testable import FeatureAgents
/// 50,000 agents paged by the SDK cursor, plus recorded mutations.
private final class SyntheticAgents: AgentsRepository, Sendable {
    let calls = Mutex<[String]>([])
    let pending: Mutex<AgentCreationRequest?>
    let decideFailure = Mutex<AppFailure?>(nil)
    let total: Int
    init(total: Int = 50_000, pending: AgentCreationRequest? = AgentCreationRequest(id: "req", state: "authorization_pending", agentAnchor: nil, expiresAt: 1, failureReason: nil, requestHash: "hash-1")) {
        self.total = total
        self.pending = Mutex(pending)
    }
    private func agent(_ index: Int, name: String? = nil) -> AgentRecord {
        AgentRecord(id: String(format: "a%05d", index), persona: AgentPersona(name: name ?? "Agent \(index)", avatar: "orbit", responsibility: "r\(index)"), lifecycle: "active", role: "assistant",
                    access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: []))
    }
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        let start = cursor.flatMap(Int.init) ?? 0, end = min(start + limit, total)
        return .success(AgentPage(page: RowPage(rows: (start..<end).map { agent($0) }, nextCursor: end < total ? String(end) : nil), journalCursor: "j1"))
    }
    func record(account: String, agent id: String) async -> RepositoryResult<AgentRecord> { .success(agent(Int(id.dropFirst()) ?? 0)) }
    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> {
        calls.withLock { $0.append("watch:" + journalCursor) }
        return .success(AgentPage(page: RowPage(rows: [agent(1, name: "Renamed")], nextCursor: nil), journalCursor: "j2"))
    }
    func editPersona(account: String, agent id: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> {
        calls.withLock { $0.append("edit:" + id + ":" + persona.name) }
        return .success(AgentRecord(id: id, persona: persona, lifecycle: "active", role: "assistant", access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])))
    }
    func delete(account: String, agent id: String) async -> RepositoryResult<AgentRecord> { calls.withLock { $0.append("delete:" + id) }; return .success(agent(Int(id.dropFirst()) ?? 0)) }
    func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .success("dm:" + agent) }
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .success(pending.withLock { $0 }) }
    func decideCreation(account: String, requestID: String, requestHash: String, approved: Bool) async -> RepositoryResult<AgentCreationRequest> {
        calls.withLock { $0.append("decide:" + requestID + ":" + requestHash + ":" + (approved ? "approve" : "decline")) }
        if let failure = decideFailure.withLock({ $0 }) { return .failure(failure) }
        pending.withLock { $0 = nil }
        return .success(AgentCreationRequest(id: requestID, state: approved ? "authorized" : "refused", agentAnchor: nil, expiresAt: 1, failureReason: nil, requestHash: requestHash))
    }
    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
    func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unavailableResource("agents.unavailable." + capability.rawValue) }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentsViewModelTests {
    @Test func fiftyThousandAgentsPageThroughABoundedWindow() async {
        let source = SyntheticAgents(), model = AgentsViewModel(repository: source, account: "a", emit: { _ in })
        let clock = ContinuousClock()
        let first = await clock.measure { model.send(.retry); await model.settle() }
        #expect(model.state.entries.count == 50); #expect(model.state.canLoadMore); #expect(model.state.creation?.id == "req")
        var scroll = Duration.zero
        while model.state.canLoadMore { scroll += await clock.measure { model.send(.loadMore); await model.settle() }; #expect(model.state.entries.count <= 300) }
        #expect(model.state.entries.last?.id == "a49999")
        model.send(.query("Agent 4999")); #expect(model.state.entries.allSatisfy { $0.name.contains("Agent 4999") })
        print("AGENTS_50K first=\(first) scrollToEnd=\(scroll)")
        model.send(.disappeared)
    }
    @Test func editAndDeleteNeedConfirmationAndChatOpensTheConversation() async {
        let source = SyntheticAgents(total: 10); var events: [AgentsEvent] = []
        let model = AgentsViewModel(repository: source, account: "a", emit: { events.append($0) })
        model.send(.retry); await model.settle()
        model.send(.mode(.edit("a00002"))); await model.settle()
        #expect(model.state.draft.name == "Agent 2")
        model.send(.draftName("Nova")); model.send(.save); #expect(model.state.confirmingEdit); #expect(source.calls.withLock { $0 }.isEmpty)
        model.send(.confirmSave); await model.settle()
        #expect(source.calls.withLock { $0 } == ["edit:a00002:Nova"]); #expect(model.state.mode == .profile("a00002")); #expect(model.state.entries[2].name == "Nova")
        model.send(.delete); model.send(.cancelConfirmation); #expect(!model.state.confirmingDelete)
        model.send(.delete); model.send(.confirmDelete); await model.settle()
        #expect(source.calls.withLock { $0 }.last == "delete:a00002"); #expect(model.state.mode == .directory); #expect(!model.state.entries.contains { $0.id == "a00002" })
        model.send(.chat("a00001")); await model.settle(); #expect(events == [.navigate(.conversation("dm:a00001"))])
        model.send(.draftName("  ")); model.send(.mode(.edit("a00001"))); await model.settle(); model.send(.draftName(" ")); model.send(.save)
        #expect(model.state.failure == .invalidInput); #expect(!model.state.confirmingEdit)
        model.send(.disappeared)
    }
    @Test func creationDecisionApprovesDeclinesHandlesErrorsAndRefreshes() async {
        let source = SyntheticAgents(total: 2)
        let model = AgentsViewModel(repository: source, account: "a", emit: { _ in })
        model.send(.retry); await model.settle()
        #expect(model.state.creation?.id == "req")
        #expect(model.state.creation?.requestHash == "hash-1")

        // Failure keeps the creation card visible and surfaces the error.
        source.decideFailure.withLock { $0 = .typedRefusal("creation_plan_changed") }
        model.send(.decideCreation(approved: true)); await model.settle()
        #expect(source.calls.withLock { $0 } == ["decide:req:hash-1:approve"])
        #expect(model.state.failure == .typedRefusal("creation_plan_changed"))
        #expect(model.state.creation?.id == "req")
        #expect(!model.state.busy)

        // Approval clears the card, clears failure, and reloads the directory.
        source.decideFailure.withLock { $0 = nil }
        model.send(.decideCreation(approved: true)); await model.settle()
        #expect(source.calls.withLock { $0 } == ["decide:req:hash-1:approve", "decide:req:hash-1:approve"])
        #expect(model.state.failure == nil)
        #expect(model.state.creation == nil)
        #expect(model.state.entries.count == 2)

        // Decline sends approved: false and clears the card.
        source.pending.withLock { $0 = AgentCreationRequest(id: "req-2", state: "authorization_pending", agentAnchor: nil, expiresAt: 2, failureReason: nil, requestHash: "hash-2") }
        model.send(.retry); await model.settle()
        #expect(model.state.creation?.id == "req-2")
        model.send(.decideCreation(approved: false)); await model.settle()
        #expect(source.calls.withLock { $0 }.last == "decide:req-2:hash-2:decline")
        #expect(model.state.creation == nil)

        // Missing requestHash refuses locally with typed unavailable reason.
        source.pending.withLock { $0 = AgentCreationRequest(id: "req-3", state: "authorization_pending", agentAnchor: nil, expiresAt: 3, failureReason: nil, requestHash: "") }
        model.send(.retry); await model.settle()
        model.send(.decideCreation(approved: true)); await model.settle()
        #expect(model.state.failure == .unavailableResource("agents.unavailable.creationDecision"))
        #expect(model.state.creation?.id == "req-3")
        model.send(.disappeared)
    }
    @Test func missingSDKCapabilitiesAreTypedUnavailable() async {
        let model = AgentsViewModel(repository: SyntheticAgents(total: 1), account: "a", emit: { _ in })
        for capability in AgentUnavailable.allCases { model.send(.unavailable(capability)); #expect(model.state.failure == .unavailableResource("agents.unavailable." + capability.rawValue)) }
        let unavailable = AgentsViewModel(repository: UnavailableAgentsRepository(), account: "a", emit: { _ in })
        unavailable.send(.retry); await unavailable.settle(); #expect(unavailable.state.entries.isEmpty); #expect(unavailable.state.failure == .sdkUnavailable)
    }

    @Test func unnamedHostedStubNeverExposesAnchorAsNameAndSearchMatchesNameOrID() async {
        let anchor = "8RhfVrE9rW-hosted-stub"
        let stub = AgentRecord(
            id: anchor,
            persona: AgentPersona(name: "", avatar: "", responsibility: ""),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])
        )
        let whitespaceStub = AgentRecord(
            id: "ws-anchor-2",
            persona: AgentPersona(name: "   ", avatar: "", responsibility: ""),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])
        )
        let named = AgentRecord(
            id: "named-anchor-3",
            persona: AgentPersona(name: "Nova", avatar: "orbit", responsibility: "Triage"),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])
        )
        let source = HostedStubAgents(rows: [stub, whitespaceStub, named], journalCursor: "")
        let model = AgentsViewModel(repository: source, account: "a", emit: { _ in })
        model.send(.retry); await model.settle()

        #expect(model.state.entries.count == 3)
        #expect(model.state.entries[0].id == anchor)
        #expect(model.state.entries[0].name.isEmpty)
        #expect(model.state.entries[1].id == "ws-anchor-2")
        #expect(model.state.entries[1].name.isEmpty)
        #expect(model.state.entries[2].name == "Nova")

        // Search matches anchor ID even when persona name is empty, and matches persona name as before.
        model.send(.query("8RhfVrE9"))
        #expect(model.state.entries.map(\.id) == [anchor])
        model.send(.query("Nova"))
        #expect(model.state.entries.map(\.id) == ["named-anchor-3"])
        model.send(.query("no-such-agent"))
        #expect(model.state.entries.isEmpty)
        model.send(.disappeared)
    }

    @Test func loadRecordHandlesAgentNotFoundGracefullyAndPreservesOtherFailures() async {
        let stub = AgentRecord(
            id: "stub-1",
            persona: AgentPersona(name: "", avatar: "", responsibility: ""),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])
        )
        let source = HostedStubAgents(rows: [stub], journalCursor: "")
        source.recordResult.withLock { $0 = .failure(.sdkReason("agent_not_found")) }
        var events: [AgentsEvent] = []
        let model = AgentsViewModel(repository: source, account: "a", emit: { events.append($0) })
        model.send(.retry); await model.settle()

        // Hosted stub + agent_not_found preserves selected, avoids failure, marks syncingDetails.
        model.send(.mode(.profile("stub-1"))); await model.settle()
        #expect(model.state.selected == stub)
        #expect(model.state.failure == nil)
        #expect(model.state.syncingDetails)

        // Message and Remove remain usable while syncingDetails is true.
        model.send(.chat("stub-1")); await model.settle()
        #expect(events == [.navigate(.conversation("dm:stub-1"))])
        model.send(.delete)
        #expect(model.state.confirmingDelete)
        model.send(.cancelConfirmation)
        #expect(!model.state.confirmingDelete)

        // typedRefusal("agent_not_found") is also handled identically.
        source.recordResult.withLock { $0 = .failure(.typedRefusal("agent_not_found")) }
        model.send(.mode(.profile("stub-1"))); await model.settle()
        #expect(model.state.selected == stub)
        #expect(model.state.failure == nil)
        #expect(model.state.syncingDetails)

        // Switching mode resets syncingDetails.
        model.send(.mode(.directory))
        #expect(!model.state.syncingDetails)

        // Negative control 1: `.locked` still surfaces failure and clears selected.
        source.recordResult.withLock { $0 = .failure(.locked) }
        model.send(.mode(.profile("stub-1"))); await model.settle()
        #expect(model.state.failure == .locked)
        #expect(model.state.selected == nil)
        #expect(!model.state.syncingDetails)

        // Negative control 2: `.sdkUnavailable` still surfaces failure and clears selected.
        source.recordResult.withLock { $0 = .failure(.sdkUnavailable) }
        model.send(.mode(.profile("stub-1"))); await model.settle()
        #expect(model.state.failure == .sdkUnavailable)
        #expect(model.state.selected == nil)
        #expect(!model.state.syncingDetails)

        // Negative control 3: `agent_not_found` when `selected == nil` (not in window) still surfaces failure.
        source.recordResult.withLock { $0 = .failure(.sdkReason("agent_not_found")) }
        model.send(.mode(.profile("unknown-agent"))); await model.settle()
        #expect(model.state.failure == .sdkReason("agent_not_found"))
        #expect(model.state.selected == nil)
        #expect(!model.state.syncingDetails)

        model.send(.disappeared)
    }

    @Test func observeUpgradesSelectedHostedStubFromWatchChanges() async {
        let stub = AgentRecord(
            id: "stub-watch",
            persona: AgentPersona(name: "", avatar: "", responsibility: ""),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])
        )
        let synced = AgentRecord(
            id: "stub-watch",
            persona: AgentPersona(name: "Nova", avatar: "orbit", responsibility: "Daily summary"),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])
        )
        let source = HostedStubAgents(rows: [stub], journalCursor: "j1")
        source.recordResult.withLock { $0 = .failure(.sdkReason("agent_not_found")) }
        source.changesPage.withLock { $0 = AgentPage(page: RowPage(rows: [synced], nextCursor: nil), journalCursor: "j2") }
        let model = AgentsViewModel(repository: source, account: "a", emit: { _ in })
        model.send(.appeared); await model.settle()
        model.send(.mode(.profile("stub-watch"))); await model.settle()
        #expect(model.state.selected == stub)
        #expect(model.state.syncingDetails)

        await source.waitForObserver()
        source.invalidate()
        let upgraded = await waitUntil { model.state.selected == synced && !model.state.syncingDetails }
        #expect(upgraded)
        #expect(model.state.entries.first?.name == "Nova")
        #expect(model.state.entries.first?.detail == "Daily summary")
        model.send(.disappeared)
    }

    @Test func observeRefreshesPageWhenJournalIsEmptyAndUpgradesHostedStub() async {
        let stub = AgentRecord(
            id: "stub-empty-journal",
            persona: AgentPersona(name: "", avatar: "", responsibility: ""),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])
        )
        let synced = AgentRecord(
            id: "stub-empty-journal",
            persona: AgentPersona(name: "Atlas", avatar: "gem", responsibility: "Ops assistant"),
            lifecycle: "active",
            role: "assistant",
            access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])
        )
        let source = HostedStubAgents(rows: [stub], journalCursor: "")
        source.recordResult.withLock { $0 = .failure(.sdkReason("agent_not_found")) }
        let model = AgentsViewModel(repository: source, account: "a", emit: { _ in })
        model.send(.appeared); await model.settle()
        model.send(.mode(.profile("stub-empty-journal"))); await model.settle()
        #expect(model.state.selected == stub)
        #expect(model.state.syncingDetails)

        // First invalidation while metadata has still not arrived keeps syncingDetails true.
        await source.waitForObserver()
        let pageCallsBefore = source.pageCalls.withLock { $0 }
        source.invalidate()
        let polledOnce = await waitUntil { source.pageCalls.withLock { $0 } > pageCallsBefore }
        #expect(polledOnce)
        #expect(model.state.syncingDetails)
        #expect(model.state.selected == stub)

        // Once AgentMetadata arrives on page refresh, selected upgrades and syncingDetails clears.
        source.rows.withLock { $0 = [synced] }
        source.journalCursor.withLock { $0 = "j5" }
        source.invalidate()
        let upgraded = await waitUntil { model.state.selected == synced && !model.state.syncingDetails }
        #expect(upgraded)
        #expect(model.state.entries.first?.name == "Atlas")
        model.send(.disappeared)
    }

    @Test func creationModelSummaryFormatsProviderAndModelSafely() {
        let both = AgentCreationRequest(id: "r1", state: "pending", agentAnchor: nil, expiresAt: nil, failureReason: nil, requestHash: "h", provider: "acme-ai", model: "reasoner-v2")
        #expect(AgentsScreen.creationModelSummary(both) == "acme-ai / reasoner-v2")
        let onlyProvider = AgentCreationRequest(id: "r2", state: "pending", agentAnchor: nil, expiresAt: nil, failureReason: nil, requestHash: "h", provider: "acme-ai")
        #expect(AgentsScreen.creationModelSummary(onlyProvider) == "acme-ai")
        let onlyModel = AgentCreationRequest(id: "r3", state: "pending", agentAnchor: nil, expiresAt: nil, failureReason: nil, requestHash: "h", model: "reasoner-v2")
        #expect(AgentsScreen.creationModelSummary(onlyModel) == "reasoner-v2")
        let neither = AgentCreationRequest(id: "r4", state: "pending", agentAnchor: nil, expiresAt: nil, failureReason: nil, requestHash: "h")
        #expect(AgentsScreen.creationModelSummary(neither) == nil)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private final class HostedStubAgents: AgentsRepository, Sendable {
    let rows: Mutex<[AgentRecord]>
    let journalCursor: Mutex<String>
    let recordResult: Mutex<RepositoryResult<AgentRecord>>
    let changesPage: Mutex<AgentPage>
    let pageCalls = Mutex<Int>(0)
    private let continuation = Mutex<AsyncStream<RepositoryUpdate>.Continuation?>(nil)

    init(rows: [AgentRecord], journalCursor: String) {
        self.rows = Mutex(rows)
        self.journalCursor = Mutex(journalCursor)
        self.recordResult = Mutex(.failure(.sdkReason("agent_not_found")))
        self.changesPage = Mutex(AgentPage(page: RowPage(rows: [], nextCursor: nil), journalCursor: journalCursor))
    }

    func invalidate() {
        continuation.withLock { $0 }?.yield(.invalidated)
    }

    func waitForObserver() async {
        for _ in 0..<200 {
            if continuation.withLock({ $0 != nil }) { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        pageCalls.withLock { $0 += 1 }
        return .success(AgentPage(page: RowPage(rows: rows.withLock { $0 }, nextCursor: nil), journalCursor: journalCursor.withLock { $0 }))
    }

    func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> {
        recordResult.withLock { $0 }
    }

    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> {
        .success(changesPage.withLock { $0 })
    }

    func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> {
        .success(AgentRecord(id: agent, persona: persona, lifecycle: "active", role: "assistant", access: AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])))
    }

    func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> {
        .success(AgentRecord(id: agent, persona: AgentPersona(name: "", avatar: "", responsibility: ""), lifecycle: "retired", role: "assistant", access: AgentAccess(dm: "", groupInviters: "", allowedHumans: [])))
    }

    func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .success("dm:" + agent) }
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .success(nil) }

    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(4))
        continuation.withLock { $0 = pair.continuation }
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }

    func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unavailableResource("agents.unavailable." + capability.rawValue) }
}
