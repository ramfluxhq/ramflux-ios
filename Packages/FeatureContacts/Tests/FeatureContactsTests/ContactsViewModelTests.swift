// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureContacts
private actor ContactsFake: ContactsRepository {
    let journal = RetainedMutation<ContactMutationArguments, Void>()
    let gate: MutationGate?
    private(set) var attempts: [(String, String)] = []
    init(gate: MutationGate? = nil) { self.gate = gate }
    func ownCard(account: String) async -> RepositoryResult<ContactCardExport> { .success(ContactCardExport(card: "ramflux-card:v3:" + account, link: "ramflux://contact/v3/" + account)) }
    func directConversation(account: String, contact: ContactRecord) async -> RepositoryResult<String> { .success("dm:" + contact.id) }
    func pendingMutation(account: String) async -> PendingContactMutation? {
        guard let row = await journal.snapshot(scope: account), row.unresolved else { return nil }
        return PendingContactMutation(arguments: row.arguments, operationID: row.operationID)
    }
    private(set) var decisions: [String] = []
    func contacts(account: String) -> RepositoryResult<[ContactRecord]> { .success([]) }
    func requests(account: String) -> RepositoryResult<[ContactRequestRecord]> { .success([
        ContactRequestRecord(id: "incoming", principal: "peer", name: "Peer", direction: "inbound", state: "pending"),
        ContactRequestRecord(id: "outgoing", principal: "peer", name: "Peer", direction: "outbound", state: "pending"),
    ]) }
    func add(account: String, principal: String, operationID: String) async -> RepositoryResult<Void> {
        await journal.run(scope: account, arguments: .add(principal), operationID: operationID) { await self.perform(principal: principal, operationID: operationID) }
    }
    private func perform(principal: String, operationID: String) async -> RepositoryResult<Void> {
        attempts.append((operationID, principal)); if let gate { await gate.wait() }; return .failure(.outcomeUnknown)
    }
    func decide(account: String, request: String, decision: ContactDecision, operationID: String) -> RepositoryResult<Void> { decisions.append(request + ":" + decision.rawValue); return .success(()) }
    func observe(account: String) -> RepositoryObservation { {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1)); pair.continuation.yield(.invalidated)
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }() }
    nonisolated func unavailable(_ capability: ContactUnavailable) -> AppFailure { .unsupported }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct ContactsViewModelTests {
    @Test func myCardModeReadsThisAccountsCard() async {
        let coordinator = ContactsCoordinator(repository: ContactsFake(), account: "a", ownDisplayName: "Alice", mode: .contacts, navigate: { _ in })
        coordinator.send(.mode(.myCard)); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.ownCard == ContactCardExport(card: "ramflux-card:v3:a", link: "ramflux://contact/v3/a"))
        #expect(coordinator.viewModel.state.ownDisplayName == "Alice")
        #expect(coordinator.viewModel.state.entryMode == .contacts)
        #expect(coordinator.viewModel.state.failure == nil)
        coordinator.send(.disappeared)
    }
    @Test func myCardEntryModePreservesEntryModeAndLoadsCommittedUsername() async {
        actor UsernameFakeSettings: SettingsRepository {
            func pending(account: String?) async -> PendingSettingsMutation? { nil }
            func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { .success(SettingsSnapshot(accountID: account)) }
            func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func lock(account: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { credentials.erase(); return .failure(.unsupported) }
            func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
            nonisolated func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .unsupported }
            func username(account: String, operationID: String?) async -> RepositoryResult<UsernameStatus> { .success(UsernameStatus(state: .committed, name: "alice")) }
        }
        let coordinator = ContactsCoordinator(repository: ContactsFake(), settings: UsernameFakeSettings(), account: "a", ownDisplayName: "Alice", mode: .myCard, navigate: { _ in })
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.mode == .myCard)
        #expect(coordinator.viewModel.state.entryMode == .myCard)
        #expect(coordinator.viewModel.state.ownUsername == "alice")
        #expect(coordinator.viewModel.state.ownDisplayName == "Alice")
        coordinator.send(.disappeared)
        #expect(coordinator.viewModel.state.entryMode == .myCard)
    }
    @Test func accountFenceAndOriginalArgumentsSurviveCancelledWaiterAndCoordinatorReplacement() async {
        let gate = MutationGate(), fake = ContactsFake(gate: gate)
        defer { gate.release() }
        let first = ContactsCoordinator(repository: fake, account: "a", mode: .contacts, navigate: { _ in })
        first.send(.principal("peer")); first.send(.add)
        var entered = gate.entered.stream.makeAsyncIterator(); _ = await entered.next()
        first.send(.disappeared); gate.release(); await first.viewModel.settle()
        let next = ContactsCoordinator(repository: fake, account: "a", mode: .profile("peer"), navigate: { _ in })
        next.send(.refresh); await next.viewModel.settle()
        #expect(next.viewModel.state.unknownMutation)
        #expect(next.viewModel.state.pendingMutation?.arguments == .add("peer"))
        #expect(next.viewModel.state.pendingMutation?.operationID == (await fake.attempts).first?.0)
        next.send(.principal("different")); next.send(.add); await next.viewModel.settle(); #expect(await fake.attempts.count == 1)
        next.send(.disappeared)
    }
    @Test func onlyIncomingPendingRequestsCanBeSelectedAndNoDecisionBeforeConfirm() async {
        let fake = ContactsFake(); let model = ContactsViewModel(repository: fake, account: "a", emit: { _ in })
        model.send(.mode(.strangers)); await model.settle()
        model.send(.requestDecision("outgoing", .accept)); #expect(model.state.pending == nil)
        model.send(.requestDecision("incoming", .decline)); #expect(model.state.pending?.request.id == "incoming"); #expect(await fake.decisions.isEmpty)
        model.send(.confirmDecision); await model.settle(); #expect(await fake.decisions == ["incoming:decline"])
        model.send(.disappeared); #expect(model.state.requests.isEmpty)
    }
    @Test func acceptingRequestInDetailModeReturnsToStrangers() async {
        let fake = ContactsFake(); let model = ContactsViewModel(repository: fake, account: "a", emit: { _ in })
        model.send(.mode(.strangers)); await model.settle()
        model.send(.mode(.request("incoming")))
        #expect(model.state.mode == .request("incoming") && model.state.selectedRequest?.id == "incoming")
        model.send(.requestDecision("incoming", .accept))
        model.send(.confirmDecision); await model.settle()
        #expect(await fake.decisions == ["incoming:accept"])
        #expect(model.state.mode == .strangers && model.state.selectedRequest == nil)
        model.send(.disappeared)
    }
    @Test func unknownMutationPreventsFreshMutationAndUnsupportedReplyNeverAccepts() async {
        let fake = ContactsFake(); let model = ContactsViewModel(repository: fake, account: "a", emit: { _ in })
        model.send(.refresh); await model.settle(); model.send(.unavailable(.replyWithoutAcceptance)); #expect(await fake.decisions.isEmpty)
        model.send(.principal("peer")); model.send(.add); await model.settle()
        #expect(model.state.unknownMutation)
        model.send(.requestDecision("incoming", .accept)); #expect(model.state.pending == nil)
        model.send(.disappeared)
    }
    @Test func reopeningContactsRestoresItsEntryRouteAfterRequestDetails() async {
        let model = ContactsViewModel(repository: ContactsFake(), account: "a", emit: { _ in })
        model.send(.mode(.strangers)); model.send(.mode(.request("incoming")))
        model.send(.disappeared); model.send(.appeared); await model.settle()
        #expect(model.state.mode == .contacts)
        model.send(.disappeared)
    }
    @Test func unavailableRepositoryDoesNotFabricateContacts() async {
        let model = ContactsViewModel(repository: UnavailableContactsRepository(), account: "a", emit: { _ in })
        model.send(.refresh); await model.settle()
        #expect(model.state.contacts.isEmpty); #expect(model.state.failure == .sdkUnavailable)
        model.send(.disappeared)
    }
    @Test func messageAndCallActionsNavigateToDirectConversation() async {
        var routes: [AppRoute] = []
        let coordinator = ContactsCoordinator(repository: ContactsFake(), account: "a", mode: .profile("peer-1")) { routes.append($0) }
        let contact = ContactRecord(id: "peer-1", displayName: "Peer One", subtitle: "peer-1", linkID: "link-1")
        coordinator.send(.message(contact))
        await coordinator.viewModel.settle()
        #expect(routes == [.conversation("dm:peer-1")])
        coordinator.send(.call(contact))
        await coordinator.viewModel.settle()
        #expect(routes == [.conversation("dm:peer-1"), .calls("dm:peer-1")])
        coordinator.send(.disappeared)
    }
    @Test func pendingOutgoingContactBlocksMessageAndCallWhileAcceptedContactNavigates() async {
        var routes: [AppRoute] = []
        let coordinator = ContactsCoordinator(repository: ContactsFake(), account: "a", mode: .profile("peer-pending")) { routes.append($0) }
        let pendingContact = ContactRecord(id: "peer-pending", displayName: "Pending Peer", subtitle: "peer-pending", linkID: "link-p", requestState: "pending", requestID: "req-p")
        #expect(pendingContact.isPendingOutgoingRequest == true)
        coordinator.send(.message(pendingContact))
        await coordinator.viewModel.settle()
        #expect(routes.isEmpty)
        #expect(coordinator.viewModel.state.failure == .typedRefusal("contact_request_pending"))

        coordinator.send(.call(pendingContact))
        await coordinator.viewModel.settle()
        #expect(routes.isEmpty)
        #expect(coordinator.viewModel.state.failure == .typedRefusal("contact_request_pending"))

        // Positive control: once accepted (`requestState == "accepted"`), Message & Call navigate normally.
        let acceptedContact = ContactRecord(id: "peer-accepted", displayName: "Accepted Peer", subtitle: "peer-accepted", linkID: "link-a", requestState: "accepted", requestID: "req-p")
        #expect(acceptedContact.isPendingOutgoingRequest == false)
        coordinator.send(.message(acceptedContact))
        await coordinator.viewModel.settle()
        #expect(routes == [.conversation("dm:peer-accepted")])

        for code in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let locale = Locale(identifier: code)
            let notice = FeatureContactsStrings.text("contacts.profile.requestPending", locale: locale)
            let badge = FeatureContactsStrings.format("request.sentStatus", AppDataStrings.status("pending", locale: locale), locale: locale)
            #expect(!notice.isEmpty && notice != "contacts.profile.requestPending")
            #expect(!badge.isEmpty && !badge.contains("%@"))
        }
        coordinator.send(.disappeared)
    }
    @Test func myCardFailureSurfacesDedicatedStaleProfileErrorAndRecoversOnRetryRefresh() async {
        actor FlakyCardRepo: ContactsRepository {
            var shouldFail = true
            func setShouldFail(_ value: Bool) { shouldFail = value }
            func contacts(account: String) async -> RepositoryResult<[ContactRecord]> { .success([]) }
            func requests(account: String) async -> RepositoryResult<[ContactRequestRecord]> { .success([]) }
            func add(account: String, principal: String, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func decide(account: String, request: String, decision: ContactDecision, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
            func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
            nonisolated func unavailable(_ capability: ContactUnavailable) -> AppFailure { .unsupported }
            func ownCard(account: String) async -> RepositoryResult<ContactCardExport> {
                if shouldFail { return .failure(.typedRefusal("home_profile_stale")) }
                return .success(ContactCardExport(card: "ramflux-card:v3:recovered", link: "ramflux://contact/v3/recovered"))
            }
        }
        let repo = FlakyCardRepo()
        let coordinator = ContactsCoordinator(repository: repo, account: "a", ownDisplayName: "Alice", mode: .myCard, navigate: { _ in })
        coordinator.send(.appeared); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.ownCard == nil)
        #expect(coordinator.viewModel.state.failure == .typedRefusal("home_profile_stale"))
        #expect(coordinator.viewModel.state.failure != .outcomeUnknown)
        #expect(coordinator.viewModel.state.failure?.canRetry == true)

        // Tapping Retry on My Card dispatches `.refresh`, clearing the error and loading the card.
        await repo.setShouldFail(false)
        coordinator.send(.refresh); await coordinator.viewModel.settle()
        #expect(coordinator.viewModel.state.failure == nil)
        #expect(coordinator.viewModel.state.ownCard == ContactCardExport(card: "ramflux-card:v3:recovered", link: "ramflux://contact/v3/recovered"))
        coordinator.send(.disappeared)
    }
}
