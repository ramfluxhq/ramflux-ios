// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import SwiftUI
import Testing
import AppData
import FeatureChat
@testable import FeatureMlsGroups

/// Minimal in-memory MLS repository for testing that sending a message updates `coordinator.list`
/// without causing `MlsGroupShellHost` to recreate `MlsGroupChatModel` or freeze on `loading == true`.
private final class StubMlsSendRepository: MlsGroupRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var group: MlsGroupInfo
    private var posts: [MlsPost] = []
    private var nextSeq: Int64 = 1
    private var continuation: AsyncStream<MlsGroupEvent>.Continuation?

    init(groupID: String, name: String) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: 2, myRole: .owner, lastLogSeq: 0, lastActivityAt: 1_000)
    }

    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        lock.withLock { .success(MlsGroupPage(groups: [group], cursor: nil)) }
    }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        lock.withLock { .success(group) }
    }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> {
        .success(MlsMemberPage(rows: [], cursor: nil))
    }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        let (seq, postID, cont): (Int64, String, AsyncStream<MlsGroupEvent>.Continuation?) = lock.withLock {
            let seq = nextSeq
            nextSeq += 1
            let postID = "post-\(seq)"
            let author = MlsAuthor(anchor: "me", display: "Me", aiFlag: false, isMe: true)
            let post = MlsPost(
                logSeq: seq,
                postID: postID,
                author: author,
                appendedAt: 2_000 + seq,
                kind: .text,
                body: .text(text),
                replyTo: replyTo,
                mentions: mentions,
                state: .sent
            )
            posts.append(post)
            group = MlsGroupInfo(
                groupID: group.groupID,
                name: group.name,
                members: group.members,
                myRole: group.myRole,
                lastLogSeq: seq,
                lastActivityAt: 2_000 + seq,
                lastPost: MlsLastPost(logSeq: seq, kind: .text, author: author, snippet: text, appendedAt: 2_000 + seq)
            )
            return (seq, postID, continuation)
        }
        let sentPost = MlsPost(
            logSeq: seq,
            postID: postID,
            author: MlsAuthor(anchor: "me", display: "Me", aiFlag: false, isMe: true),
            appendedAt: 2_000 + seq,
            kind: .text,
            body: .text(text),
            replyTo: replyTo,
            mentions: mentions,
            state: .sent
        )
        cont?.yield(.post(groupID: groupID, seq: seq, at: 2_000 + seq, post: sentPost))
        return .success(MlsSendReceipt(postID: postID, state: .sent(logSeq: seq)))
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        lock.withLock { .success(MlsHistoryPage(posts: posts, floorLogSeq: 0, lastLogSeq: max(0, nextSeq - 1), more: false)) }
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> {
        .success(MlsRequestsPage(rows: [], cursor: nil))
    }
    func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .success(push) }
    func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> {
        .success(MlsGroupAvatarResult(avatar: nil, path: nil))
    }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> { .failure(.unavailable) }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> { .failure(.unavailable) }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> {
        AsyncStream { cont in
            self.lock.withLock { self.continuation = cont }
        }
    }
}

struct MlsShellHostRegressionTests {
    @MainActor private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test @MainActor func shellHostDoesNotObserveCoordinatorListOrResetChatModelOnSend() async {
        let repo = StubMlsSendRepository(groupID: "grp-1", name: "Core Team")
        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let coordinator = MlsGroupsCoordinator(session: session, account: "acc-1")
        coordinator.start()
        defer { coordinator.stop() }
        await waitUntil { !coordinator.list.rows.isEmpty }
        #expect(coordinator.list.rows.first?.name == "Core Team")

        let host = MlsGroupShellHost(coordinator: coordinator, groupID: "grp-1")
        // Verify MlsGroupShellHost.body does NOT subscribe to coordinator.list (the root cause
        // of recreating MlsGroupChatModel with loading == true whenever a message is sent).
        final class AtomicFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.withLock { value = true } }
            func get() -> Bool { lock.withLock { value } }
        }
        let invalidated = AtomicFlag()
        withObservationTracking {
            _ = host.body
        } onChange: {
            invalidated.set()
        }

        // Also drive a live MlsGroupChatModel through appear + send while coordinator.list updates.
        let model = MlsGroupChatModel(session: session, groupID: "grp-1", title: "Core Team", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { !model.state.loading }
        #expect(!model.state.loading)

        model.send(.draftChanged("Hello MLS group"))
        model.send(.send)

        await waitUntil {
            coordinator.list.rows.first?.lastActivityAt == 2_001 &&
            (model.state.mls?.entries.contains(where: {
                if case .post(let row) = $0, case .text(let body) = row.post.body { return body == "Hello MLS group" }
                return false
            }) ?? false)
        }

        #expect(!invalidated.get(), "MlsGroupShellHost.body must not observe coordinator.list")
        #expect(!model.state.loading, "Sending a group message must never revert loading to true")
        #expect(coordinator.list.rows.first?.lastActivityAt == 2_001)
    }
}
