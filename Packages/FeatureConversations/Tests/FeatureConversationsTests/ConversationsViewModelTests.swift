// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureConversations
private actor DirectoryFake: ConversationsRepository {
    var failure: AppFailure?
    var unread: UInt? = nil
    func fail() { failure = .offline }
    func setUnread(_ value: UInt?) { unread = value }
    func page(account: String, cursor: String?, limit: Int) -> RepositoryResult<ConversationPage> { if let failure { return .failure(failure) }; return .success(ConversationPage(rows: [ConversationRecord(id: "thread", title: "Thread", preview: "", unreadCount: unread), ConversationRecord(id: "team-thread", title: "Team", preview: "", kind: "group", groupID: "team")], nextCursor: nil)) }
    func pendingRequests(account: String) -> RepositoryResult<UInt> { .success(2) }
    func search(account: String, query: String) -> RepositoryResult<[ConversationRecord]> { .failure(.notAvailable("Search unavailable")) }
    func observe(account: String) -> RepositoryObservation { {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1)); pair.continuation.yield(.invalidated)
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }() }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct ConversationsViewModelTests {
    @Test func listsOnlyRepositoryRecordsAndNavigationChecksIdentity() async {
        let repository = DirectoryFake(); var events: [ConversationsEvent] = []
        let model = ConversationsViewModel(repository: repository, account: "a", emit: { events.append($0) })
        model.send(.refresh); await model.settle()
        #expect(model.state.rows.map(\.id) == ["team-thread", "thread"])
        model.send(.open("unknown")); #expect(events.isEmpty)
        model.send(.open("thread")); #expect(events == [.navigate(.conversation("thread"))])
        model.send(.open("team-thread")); #expect(events.last == .navigate(.groupConversation("team-thread", group: "team", title: "Team")))
        model.send(.disappeared); #expect(model.state.rows.isEmpty)
    }
    @Test func offlineRefreshPreservesConfirmedRowsAndSearchAsksNothingOfTheAccount() async {
        let repository = DirectoryFake(); let model = ConversationsViewModel(repository: repository, account: "a", emit: { _ in })
        model.send(.refresh); await model.settle()
        await repository.fail(); model.send(.refresh); await model.settle()
        #expect(model.state.failure == .offline); #expect(model.state.rows.count == 2)
        model.send(.queryChanged("text")); model.send(.search); await model.settle()
        // The search field filters the loaded chats on the screen: submitting it changes nothing in the model.
        #expect(model.state.failure == .offline); #expect(model.state.rows.count == 2)
        model.send(.disappeared)
    }
    @Test func screenContentFollowsTheBoardStates() {
        func content(_ state: ConversationsState) -> ConversationsScreen.Content { ConversationsScreen(state: state, onAction: { _ in }).content }
        #expect(content(ConversationsState(loading: true)) == .loading)
        #expect(content(ConversationsState(loading: true, failure: .offline)) == .failure(.offline))
        #expect(content(ConversationsState()) == .empty)
        var strangers = ConversationsState(); strangers.strangersUnread = 2
        #expect(content(strangers) == .list)
        let rows = [ConversationRecord(id: "thread", title: "Thread", preview: "")]
        #expect(content(ConversationsState(rows: rows, loading: true, failure: .offline)) == .list)
    }
    @Test func addContactOpensContacts() {
        var events: [ConversationsEvent] = []
        let model = ConversationsViewModel(repository: DirectoryFake(), account: "a", emit: { events.append($0) })
        model.send(.addContact); #expect(events == [.navigate(.contacts)])
    }
    @Test func singleHeaderEllipsisActionNavigatesDirectlyWithoutPopupMenu() {
        var actions: [ConversationsAction] = []
        var events: [ConversationsEvent] = []
        let model = ConversationsViewModel(repository: DirectoryFake(), account: "a", emit: { events.append($0) })
        let screen = ConversationsScreen(state: ConversationsState()) { action in
            actions.append(action)
            model.send(action)
        }
        let en = Locale(identifier: "en")
        let zh = Locale(identifier: "zh-CN")
        let headerActions = screen.headerActions(locale: en)
        #expect(headerActions.count == 1)
        let primary = headerActions[0]
        #expect(primary.icon == "ellipsis")
        #expect(primary.menuItems == nil)
        #expect(primary.tag == "messages-header-new")
        #expect(primary.label == FeatureConversationsStrings.text("conversations.action.new", locale: en))
        #expect(screen.headerActions(locale: zh).first?.label == FeatureConversationsStrings.text("conversations.action.new", locale: zh))

        primary.action()
        #expect(actions == [.newConversation])
        #expect(events == [.navigate(.contacts)])
    }
    @Test func forwardPickerListsOtherConversationsWithTheirGroupIDs() async {
        let model = ForwardTargetsViewModel(repository: DirectoryFake(), account: "a", excluding: "thread")
        model.appeared(locale: .init(identifier: "en")); await model.settle()
        #expect(model.state.rows.map(\.id) == ["team-thread"])
        #expect(model.target("team-thread") == ForwardTarget(conversation: "team-thread", groupID: "team"))
        #expect(model.target("thread") == nil)
        model.disappeared(); #expect(model.state.rows.isEmpty)
    }
    @Test func unavailableHasNoRecords() async {
        let model = ConversationsViewModel(repository: UnavailableConversationsRepository(), account: "a", emit: { _ in })
        model.send(.refresh); await model.settle()
        #expect(model.state.rows.isEmpty); #expect(model.state.failure == .sdkUnavailable)
        model.send(.disappeared)
    }
    @Test func reappearingWhileObservingReloadsClearedUnreadCount() async {
        let repository = DirectoryFake()
        await repository.setUnread(2)
        let model = ConversationsViewModel(repository: repository, account: "a", emit: { _ in })
        model.send(.appeared); await model.settle()
        #expect(model.isObserving)
        #expect(model.state.rows.first(where: { $0.id == "thread" })?.unreadCount == 2)
        await repository.setUnread(0)
        model.send(.appeared); await model.settle()
        #expect(model.state.rows.first(where: { $0.id == "thread" })?.unreadCount == 0)
        model.send(.disappeared); model.send(.disappeared)
        #expect(!model.isObserving)
    }
    @Test func tabHiddenPreservesCachedRowsAndAvatarsWhileDisappearedClearsThem() async {
        actor CountingAvatarRepo: AvatarRepository {
            var fetches = 0
            func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.unsupported) }
            func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord> {
                fetches += 1
                return .success(ContactAvatarRecord(contact: contact, revision: AvatarRevision(writerEpoch: "1", seq: "1"), hasAvatar: true, availability: .ready, pngData: Data([0x89, 0x50, 0x4e, 0x47])))
            }
            func observe(account: String) async -> RepositoryObservation { RepositoryObservation(stream: AsyncStream { $0.finish() }) }
        }
        actor PeerDirectoryFake: ConversationsRepository {
            func page(account: String, cursor: String?, limit: Int) -> RepositoryResult<ConversationPage> {
                .success(ConversationPage(rows: [
                    ConversationRecord(id: "dm-1", title: "Alice", preview: "Hi", peer: "peer-alice"),
                    ConversationRecord(id: "dm-2", title: "Bob", preview: "Yo", peer: "peer-bob"),
                ], nextCursor: nil))
            }
            func pendingRequests(account: String) -> RepositoryResult<UInt> { .success(0) }
            func search(account: String, query: String) -> RepositoryResult<[ConversationRecord]> { .success([]) }
            func observe(account: String) -> RepositoryObservation {
                let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
                return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
            }
        }
        let avatars = CountingAvatarRepo()
        let model = ConversationsViewModel(repository: PeerDirectoryFake(), avatars: avatars, account: "a", emit: { _ in })
        model.send(.appeared); await model.settle()
        for _ in 0..<50 where model.state.avatars.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.state.rows.count == 2)
        #expect(model.state.avatars.count == 2)
        let initialFetches = await avatars.fetches
        #expect(initialFetches == 2)

        // Switching tabs sends .tabHidden: rows, avatars, and observer remain warm with zero skeleton flash.
        model.send(.tabHidden)
        #expect(model.isObserving)
        #expect(model.state.rows.count == 2)
        #expect(model.state.avatars.count == 2)

        // Switching back to Messages sends .appeared: already-fetched peer avatars are not re-fetched.
        model.send(.appeared); await model.settle()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.state.rows.count == 2)
        #expect(await avatars.fetches == initialFetches)

        // Account lock / switch sends .disappeared: clears rows and avatars cleanly.
        model.send(.disappeared)
        #expect(!model.isObserving)
        #expect(model.state.rows.isEmpty)
        #expect(model.state.avatars.isEmpty)
    }
}
