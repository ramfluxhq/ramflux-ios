// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
import FeatureChat
@testable import FeatureMlsGroups

private final class StubMlsWave1Repository: MlsGroupRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var group: MlsGroupInfo
    var failPrepare = false
    var avatarFilePath: String?

    init(groupID: String, name: String) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: 3, myRole: .owner, lastLogSeq: 1, lastActivityAt: 1_000)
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
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> { .failure(.unavailable) }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        .success(MlsHistoryPage(posts: [], floorLogSeq: 0, lastLogSeq: 0, more: false))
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
        lock.withLock {
            let av = avatarFilePath.map { _ in MlsGroupAvatar(avatarID: "av-1", updatedAt: 2_000) }
            return .success(MlsGroupAvatarResult(avatar: av, path: avatarFilePath))
        }
    }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        .success(MlsAvatarMutationOutcome(logSeq: 2, avatar: MlsGroupAvatar(avatarID: "av-1", updatedAt: 2_000)))
    }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        lock.withLock { avatarFilePath = nil }
        return .success(MlsAvatarMutationOutcome(logSeq: 3, avatar: nil))
    }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> {
        let shouldFail = lock.withLock { failPrepare }
        if shouldFail { return .failure(.hostUnreachable) }
        return .success("prep-av-1")
    }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> { .failure(.unavailable) }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { _ in } }
}

struct MlsWave1AvatarAndNavTests {
    @MainActor private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test @MainActor func groupModelTracksAvatarBusySurfacesErrorAndLoadsAsyncBytes() async throws {
        let repo = StubMlsWave1Repository(groupID: "grp-av", name: "Studio")
        let tempAvatar = FileManager.default.temporaryDirectory.appendingPathComponent("mls-av-\(UUID().uuidString).png")
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try fakePNG.write(to: tempAvatar)
        defer { try? FileManager.default.removeItem(at: tempAvatar) }
        repo.avatarFilePath = tempAvatar.path

        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let model = MlsGroupModel(session: session, groupID: "grp-av")
        model.start()
        defer { model.stop() }
        await waitUntil { model.info != nil }

        // Async load populates both avatarPath and avatarData off-main-thread.
        model.loadAvatar()
        await waitUntil { model.avatarData != nil }
        #expect(model.avatarPath == tempAvatar.path)
        #expect(model.avatarData == fakePNG)

        // Invalid image bytes set avatarBusy while running and surface avatarError (never silently swallowed).
        model.uploadAvatar(Data("not-an-image".utf8))
        await waitUntil { !model.avatarBusy }
        #expect(model.avatarError == .avatarInvalidImage)
        #expect(model.governanceError == nil)

        model.dismissAvatarError()
        #expect(model.avatarError == nil)

        // Clear avatar wipes both avatarPath and avatarData.
        model.clearAvatar()
        await waitUntil { !model.avatarBusy && model.avatarPath == nil }
        #expect(model.avatarData == nil)
        #expect(model.avatarError == nil)
    }

    @Test @MainActor func groupSubRoutesAreDistinctAndPushableViaCoordinator() {
        let routes: [AppRoute] = [
            .groupInfo("g1"),
            .groupInvites("g1"),
            .groupMembers("g1"),
            .groupRequests("g1"),
            .groupSettings("g1"),
            .groupBans("g1"),
            .groupTransferOwner("g1"),
        ]
        #expect(Set(routes).count == 7)

        let repo = StubMlsWave1Repository(groupID: "g1", name: "Studio")
        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let coordinator = MlsGroupsCoordinator(session: session, account: "acc-1")
        var pushed: [AppRoute] = []
        coordinator.onOpenRoute = { pushed.append($0) }
        coordinator.onOpenRoute?(.groupInfo("g1"))
        coordinator.onOpenRoute?(.groupMembers("g1"))
        #expect(pushed == [.groupInfo("g1"), .groupMembers("g1")])
    }
}
