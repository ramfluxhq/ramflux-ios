// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
@testable import AppData

/// A scriptable repository. `joinResults` are consumed one per call; a gated call waits until `open()`.
private final class FakeMls: MlsGroupRepository, @unchecked Sendable {
    struct State {
        var calls: [String: Int] = [:]
        var joinResults: [Result<MlsJoinResult, MlsGroupError>] = []
        var gates: [CheckedContinuation<Void, Never>] = []
        var gateJoin = false
        var gateSend = false
        var sendGates: [CheckedContinuation<Void, Never>] = []
        var history: [(after: Int64?, before: Int64?)] = []
        var historyPages: [MlsHistoryPage] = []
        var sendResults: [Result<MlsSendReceipt, MlsGroupError>] = []
        var editResults: [Result<MlsEditOutcome, MlsGroupError>] = []
        var reactResults: [Result<MlsReactOutcome, MlsGroupError>] = []
        var markReadResults: [Result<MlsReadState, MlsGroupError>] = []
        var markReadSeqs: [Int64] = []
        var refreshResults: [Result<[MlsRefreshRow], MlsGroupError>] = []
        var listGroups: [MlsGroupInfo] = []
        var infoByGroup: [String: MlsGroupInfo] = [:]
        var attachmentBlobs: [String: Data] = [:]
        var importCalls = 0
    }
    let state = Mutex(State())
    func count(_ name: String) -> Int { state.withLock { $0.calls[name] ?? 0 } }
    private func note(_ name: String) { state.withLock { $0.calls[name, default: 0] += 1 } }
    func openSend() { let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in s.gateSend = false; defer { s.sendGates = [] }; return s.sendGates }; waiting.forEach { $0.resume() } }
    func open() { let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in s.gateJoin = false; defer { s.gates = [] }; return s.gates }; waiting.forEach { $0.resume() } }
    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        note("list")
        return .success(MlsGroupPage(groups: state.withLock { $0.listGroups }, cursor: nil))
    }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        note("info")
        return .success(state.withLock { $0.infoByGroup[groupID] } ?? MlsGroupInfo(groupID: groupID, name: "G"))
    }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { note("create"); return .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { note("inviteCreate"); return .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { note("inviteList"); return .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { note("inviteRevoke"); return .success(()) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> {
        note("join")
        if state.withLock({ $0.gateJoin }) { await withCheckedContinuation { c in state.withLock { $0.gates.append(c) } } }
        return state.withLock { $0.joinResults.isEmpty ? .failure(.generic(nil)) : $0.joinResults.removeFirst() }
    }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { note("joinPending"); return .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> { note("members"); return .success(MlsMemberPage(rows: [], cursor: nil)) }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        note("send")
        if state.withLock({ $0.gateSend }) { await withCheckedContinuation { c in state.withLock { $0.sendGates.append(c) } } }
        return state.withLock { $0.sendResults.isEmpty ? .failure(.generic(nil)) : $0.sendResults.removeFirst() }
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        note("history")
        state.withLock { $0.history.append((afterLogSeq, beforeLogSeq)) }
        // A gap fill is slow enough for a second one to be asked for while it runs.
        if afterLogSeq != nil { try? await Task.sleep(for: .milliseconds(50)) }
        return state.withLock { $0.historyPages.isEmpty ? .success(MlsHistoryPage(posts: [], floorLogSeq: 1, lastLogSeq: 0, more: false)) : .success($0.historyPages.removeFirst()) }
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> {
        note("refresh")
        return state.withLock { $0.refreshResults.isEmpty ? .success([]) : $0.refreshResults.removeFirst() }
    }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        note("markRead")
        return state.withLock { s in
            s.markReadSeqs.append(logSeq)
            return s.markReadResults.isEmpty ? .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0)) : s.markReadResults.removeFirst()
        }
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { note("delete"); return .success(.deleted(logSeq: 99)) }
    func editMessage(account: String, groupID: String, postID: String, text: String, expectedRevision: Int) async -> Result<MlsEditOutcome, MlsGroupError> {
        note("edit")
        return state.withLock { $0.editResults.isEmpty ? .failure(.unavailable) : $0.editResults.removeFirst() }
    }
    func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool) async -> Result<MlsReactOutcome, MlsGroupError> {
        note("react")
        return state.withLock { $0.reactResults.isEmpty ? .failure(.unavailable) : $0.reactResults.removeFirst() }
    }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { note("leave"); return .success(MlsCommit(logSeq: 1)) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { $0.finish() } }
    // M3 methods: scripted by MlsGroupAdminTests through `FakeMls`.
    public func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> { .failure(.unavailable) }
    public func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .failure(.unavailable) }
    public func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    public func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    public func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> {
        state.withLock { s in
            s.importCalls += 1
            guard let blob = s.attachmentBlobs["\(postID)#\(index)"] else { return .failure(.unavailable) }
            return .success(blob)
        }
    }

}

private func author(_ anchor: String, ai: Bool = false, me: Bool = false) -> MlsAuthor { MlsAuthor(anchor: anchor, display: anchor.uppercased(), aiFlag: ai, isMe: me) }
private func text(_ seq: Int64, id: String? = nil, by: MlsAuthor? = nil, state: MlsPostState = .sent) -> MlsPost {
    MlsPost(logSeq: seq, postID: id ?? "p\(seq)", author: by ?? author("a1"), appendedAt: seq, kind: .text, body: .text("m\(seq)"), state: state)
}
private func page(_ posts: [MlsPost], more: Bool = false) -> MlsHistoryPage { MlsHistoryPage(posts: posts, floorLogSeq: 1, lastLogSeq: posts.compactMap(\.logSeq).max() ?? 0, more: more) }
private func session(_ fake: FakeMls) -> MlsGroupSession { MlsGroupSession(account: "acct", repository: fake, makeID: { UUID().uuidString }) }
private func postRows(_ snapshot: MlsTimelineSnapshot) -> [MlsPostRow] { snapshot.entries.compactMap { if case .post(let row) = $0 { row } else { nil } } }
private func pendings(_ snapshot: MlsTimelineSnapshot) -> [MlsPendingPost] { snapshot.entries.compactMap { if case .pending(let row) = $0 { row } else { nil } } }

struct MlsGroupSessionTests {
    @Test func aSecondJoinIsRefusedWhileAnyJoinOfTheAccountIsInFlightEvenAfterTheSheetClosed() async {
        let fake = FakeMls()
        fake.state.withLock { $0.gateJoin = true; $0.joinResults = [.success(.joined(groupID: "g-old"))] }
        let s = session(fake)
        let first = Task { await s.join(link: "rfinv-slow") }
        while fake.count("join") < 1 { await Task.yield() }
        // The sheet closes and opens again: it shows the call in flight, and a tap with any link makes no call.
        await s.dismissJoin()
        let reopened = await s.joinSnapshot()
        #expect(reopened.joining && reopened.outcome == nil)
        #expect(await s.join(link: "rfinv-slow") == nil)
        #expect(await s.join(link: "rfinv-other") == nil)
        #expect(await s.join(link: "bad link") == nil)
        #expect(fake.count("join") == 1)
        fake.open(); _ = await first.value
        // The older Joined is not the outcome of the newer attempt, but the group was recorded (an info read follows).
        let done = await s.joinSnapshot()
        #expect(!done.joining && done.outcome == nil)
        for _ in 0..<50 where fake.count("info") == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.count("info") >= 1)
        // Once it returned, the next tap is accepted.
        #expect(await s.join(link: "rfinv-next") != nil)
        #expect(fake.count("join") == 2)
    }
    @Test func aSecondTapDuringACallIsIgnored() async {
        let fake = FakeMls()
        fake.state.withLock { $0.gateJoin = true; $0.joinResults = [.success(.joined(groupID: "g"))] }
        let s = session(fake)
        let first = Task { await s.join(link: "rfinv-slow") }
        while fake.count("join") < 1 { await Task.yield() }
        #expect(await s.join(link: "rfinv-slow") == nil)
        fake.open(); _ = await first.value
        #expect(fake.count("join") == 1)
    }
    @Test func theLocalLinkChecksMakeNoCall() async {
        let fake = FakeMls(); let s = session(fake)
        await s.join(link: String(repeating: "a", count: 513)); await s.join(link: "has space")
        #expect(fake.count("join") == 0)
        #expect(await s.joinSnapshot().outcome == .refused(.linkInvalid, local: true))
    }
    @Test func noCallFollowsAnyOutcome() async {
        let fake = FakeMls()
        fake.state.withLock { $0.joinResults = [.success(.refused(.rateLimited(retryAfterSeconds: 10))), .failure(.hostUnreachable), .failure(.unavailable), .success(.pending(requestID: "r", reason: .awaitingAdmin, expiresAt: 0))] }
        let s = session(fake)
        for _ in 0..<4 { await s.join(link: "rfinv-a") }
        try? await Task.sleep(for: .milliseconds(100))
        // Exactly one call per tap: nothing retried, nothing scheduled.
        #expect(fake.count("join") == 4)
        #expect(fake.count("joinPending") == 0 && fake.count("list") == 0)
    }
    @Test func aJoinResultMatchesByRequestIdOnlyAndAnUnknownIdRefreshesTheList() async {
        let fake = FakeMls()
        fake.state.withLock { $0.joinResults = [.success(.pending(requestID: "r1", reason: .awaitingMemberOnline, expiresAt: Int64.max))] }
        let s = session(fake)
        await s.join(link: "rfinv-a")
        #expect(await s.listSnapshot().pendingJoins.count == 1)
        await s.handle(.joinResult(MlsJoinEvent(requestID: "other", groupID: "g", outcome: .joined)))
        #expect(await s.listSnapshot().pendingJoins.count == 1)
        for _ in 0..<50 where fake.count("list") == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.count("list") >= 1)
        await s.handle(.joinResult(MlsJoinEvent(requestID: "r1", groupID: "g", outcome: .joined)))
        #expect(await s.listSnapshot().pendingJoins.isEmpty)
    }
    @Test func anEventAndAHistoryRowWithOneLogSeqGiveOneItem() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1), text(2)])] }
        let s = session(fake)
        await s.open("g")
        await s.handle(.post(groupID: "g", seq: 1, at: 5, post: text(2)))
        await s.handle(.post(groupID: "g", seq: 2, at: 5, post: text(3)))
        await s.handle(.post(groupID: "g", seq: 2, at: 5, post: text(3)))
        #expect(postRows(await s.timelineSnapshot("g")).map(\.post.postID) == ["p1", "p2", "p3"])
    }
    @Test func sentAfterAnEventMovesTheItemWithoutDuplicatingIt() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1)])]; $0.sendResults = [.success(MlsSendReceipt(postID: "mine", state: .queued(.catchingUp)))] }
        let s = session(fake)
        await s.open("g")
        await s.send("g", text: "hello")
        var snapshot = await s.timelineSnapshot("g")
        #expect(pendings(snapshot).count == 1 && pendings(snapshot)[0].state == .queued(.catchingUp))
        await s.handle(.postState(groupID: "g", postID: "mine", state: .sent, logSeq: 2))
        snapshot = await s.timelineSnapshot("g")
        #expect(pendings(snapshot).isEmpty)
        #expect(postRows(snapshot).map(\.post.postID) == ["p1", "mine"])
        // The `post` event for the same slot, and a second `post_state`, add nothing.
        await s.handle(.post(groupID: "g", seq: 5, at: 5, post: text(2, id: "mine", by: author("me", me: true))))
        await s.handle(.postState(groupID: "g", postID: "mine", state: .sent, logSeq: 2))
        #expect(postRows(await s.timelineSnapshot("g")).count == 2)
    }
    @Test func aPostThatArrivesBeforeTheReplyIsMergedByPostId() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1)])]; $0.sendResults = [.success(MlsSendReceipt(postID: "mine", state: .sent(logSeq: 2)))] }
        let s = session(fake)
        await s.open("g")
        await s.handle(.post(groupID: "g", seq: 5, at: 5, post: text(2, id: "mine", by: author("me", me: true))))
        await s.send("g", text: "hello")
        let snapshot = await s.timelineSnapshot("g")
        #expect(postRows(snapshot).filter { $0.post.postID == "mine" }.count == 1 && pendings(snapshot).isEmpty)
    }
    @Test func aFailedSendIsKeptAndNeverResentWithoutAnExplicitRetry() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1)])]; $0.sendResults = [.failure(.tooLarge(maxBytes: 10)), .success(MlsSendReceipt(postID: "n", state: .sent(logSeq: 2)))] }
        let s = session(fake)
        await s.open("g")
        await s.send("g", text: "big")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fake.count("send") == 1)
        let failed = pendings(await s.timelineSnapshot("g"))
        #expect(failed.count == 1 && failed[0].state == .notSent(.error(.tooLarge(maxBytes: 10))))
        let retried = await s.retry("g", localID: failed[0].localID)
        #expect(fake.count("send") == 2 && retried != nil && retried != failed[0].localID)
        #expect(pendings(await s.timelineSnapshot("g")).isEmpty)
    }
    @Test func aReadOnlyGroupNeverSends() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1)])] }
        let s = session(fake)
        await s.open("g")
        let refreshesBefore = fake.count("refresh")
        await s.handle(.membership(groupID: "g", seq: 1, at: 1, post: MlsPost(logSeq: 2, postID: "m", author: nil, kind: .membership, body: .membership(changes: [MlsMembershipChange(change: .removed, actor: author("me"), isMe: true)], by: author("a1")))))
        #expect(await s.timelineSnapshot("g").readOnly == .removed)
        #expect(await s.send("g", text: "x") == nil)
        #expect(fake.count("send") == 0)
        await s.refresh("g")
        #expect(fake.count("refresh") == refreshesBefore)
    }
    @Test func oneGapFillRunsAtATime() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1), text(2)])] }
        let s = session(fake)
        await s.open("g")
        fake.state.withLock { $0.history = []; $0.historyPages = [page([text(3), text(4)], more: true), page([text(5)])] }
        async let a: Void = s.fillGap("g")
        async let b: Void = s.fillGap("g")
        _ = await (a, b)
        let calls = fake.state.withLock { $0.history }.filter { $0.after != nil }
        // Two pages for the fill, then one queued round (empty): never two calls at once, and the rounds follow `last`.
        #expect(calls.map { $0.after } == [2, 4, 5])
        #expect(postRows(await s.timelineSnapshot("g")).count == 5)
    }
    @Test func theAIFlagStaysTrueAfterAFalseRow() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1, by: author("bot", ai: true))])] }
        let s = session(fake)
        await s.open("g")
        await s.handle(.post(groupID: "g", seq: 1, at: 1, post: text(2, by: author("bot", ai: false))))
        let rows = postRows(await s.timelineSnapshot("g"))
        #expect(rows.count == 2 && rows.allSatisfy(\.authorIsAgent))
    }
    @Test func aClearRefusesLaterWritesUntilAdmitted() async {
        let fake = FakeMls()
        fake.state.withLock { $0.historyPages = [page([text(1)])]; $0.joinResults = [.success(.joined(groupID: "g"))] }
        let s = session(fake)
        await s.open("g")
        await s.clear()
        #expect(await s.send("g", text: "x") == nil)
        #expect(await s.join(link: "rfinv-a") == nil)
        await s.handle(.post(groupID: "g", seq: 1, at: 1, post: text(9)))
        #expect(await s.timelineSnapshot("g").entries.isEmpty)
        #expect(fake.count("send") == 0 && fake.count("join") == 0)
        await s.admit()
        #expect(await s.join(link: "rfinv-a") != nil)
    }
    @Test func aCallThatReturnsAfterAClearIsDropped() async {
        let fake = FakeMls()
        fake.state.withLock { $0.gateJoin = true; $0.joinResults = [.success(.pending(requestID: "r", reason: .awaitingAdmin, expiresAt: Int64.max))] }
        let s = session(fake)
        let call = Task { await s.join(link: "rfinv-a") }
        while fake.count("join") < 1 { await Task.yield() }
        await s.clear(); await s.admit()
        fake.open(); _ = await call.value
        #expect(await s.listSnapshot().pendingJoins.isEmpty)
        #expect(await s.joinSnapshot().outcome == nil)
    }
    @Test func membershipLinesCollapseAndDeviceChangesAreNeverShown() async {
        let fake = FakeMls()
        func join(_ seq: Int64, _ names: [String]) -> MlsPost { MlsPost(logSeq: seq, postID: "m\(seq)", author: nil, kind: .membership, body: .membership(changes: names.map { MlsMembershipChange(change: .joined, actor: author($0)) }, by: nil)) }
        let devices = MlsPost(logSeq: 4, postID: "m4", author: nil, kind: .membership, body: .membership(changes: [MlsMembershipChange(change: .deviceAdded, actor: author("a1"))], by: nil))
        fake.state.withLock { $0.historyPages = [page([join(1, ["a", "b"]), join(2, ["c"]), devices, text(5)])] }
        let s = session(fake)
        await s.open("g")
        let lines = await s.timelineSnapshot("g").entries.compactMap { entry -> MlsServiceLine? in if case .service(let line) = entry { line } else { nil } }
        #expect(lines.count == 1)
        if case .joined(let names)? = lines.first?.kind { #expect(names.count == 3) } else { Issue.record("joined") }
    }
    @Test func queuedEditAndReactSetPendingAndMutationRefusedClearsWithNotice() async {
        let fake = FakeMls()
        let existing = MlsPost(logSeq: 1, postID: "p1", author: author("me", me: true), appendedAt: 1, kind: .text, body: .text("orig"), state: .sent, revision: 1, reactions: [MlsReaction(token: "🔥", count: 1, mine: true)])
        fake.state.withLock {
            $0.historyPages = [page([existing])]
            $0.editResults = [.success(MlsEditOutcome(postID: "p1", revision: 1, editedAt: nil, logSeq: nil, queued: true))]
            $0.reactResults = [.success(MlsReactOutcome(postID: "p1", token: "👍", remove: false, reactions: [], logSeq: nil, queued: true))]
        }
        let s = session(fake)
        await s.open("g")

        let editOutcome = await s.editPost("g", postID: "p1", text: "updated")
        #expect(editOutcome == .success(MlsEditOutcome(postID: "p1", revision: 1, editedAt: nil, logSeq: nil, queued: true)))
        var snap = await s.timelineSnapshot("g")
        #expect(snap.pendingMutations.contains("p1"))
        #expect(snap.actionError == nil)
        #expect(postRows(snap).first?.post.body == .text("orig"))

        let reactOutcome = await s.reactPost("g", postID: "p1", token: "👍", remove: false)
        #expect(reactOutcome == .success(MlsReactOutcome(postID: "p1", token: "👍", remove: false, reactions: [], logSeq: nil, queued: true)))
        snap = await s.timelineSnapshot("g")
        #expect(snap.pendingMutations.contains("p1"))
        #expect(snap.actionError == nil)
        #expect(postRows(snap).first?.post.reactions == [MlsReaction(token: "🔥", count: 1, mine: true)])

        await s.handle(.mutationRefused(groupID: "g", seq: 2, postID: "p1", operationID: "op-9", reason: "edit_conflict"))
        snap = await s.timelineSnapshot("g")
        #expect(!snap.pendingMutations.contains("p1"))
        #expect(snap.mutationNotice == MlsMutationRefusedNotice(postID: "p1", operationID: "op-9", reason: "edit_conflict"))
        #expect(snap.actionError == nil)

        await s.clearActionError("g")
        snap = await s.timelineSnapshot("g")
        #expect(snap.mutationNotice == nil)
    }
    @Test func olderPendingOrFailedPostStaysBeforeNewerConfirmedPosts() async {
        let fake = FakeMls()
        let first = MlsPost(logSeq: 1, postID: "p1", author: author("a"), appendedAt: 1_000_000, kind: .text, body: .text("first"), state: .sent)
        fake.state.withLock {
            $0.historyPages = [page([first])]
            $0.sendResults = [.failure(.offline)]
        }
        let clock = Mutex<Int64>(1_005_000)
        let s = MlsGroupSession(account: "a", repository: fake, now: { Date(timeIntervalSince1970: TimeInterval(clock.withLock { $0 }) / 1000) })
        await s.open("g")
        let failedID = await s.send("g", text: "older failed")
        #expect(failedID != nil)

        // Newer confirmed message arrives after the older send failed.
        let newer = MlsPost(logSeq: 2, postID: "p2", author: author("me", me: true), appendedAt: 1_010_000, kind: .text, body: .text("newer ok"), state: .sent)
        await s.handle(.post(groupID: "g", seq: 2, at: 1_010_000, post: newer))

        let ids = await s.timelineSnapshot("g").entries.map(\.id)
        #expect(ids == ["floor", "post:p1", "pending:\(failedID!)", "post:p2"])
    }

    @Test func markReadRetriesAfterFailureClearsTailUnreadSuppressesDuplicatesAndSkipsReadOnly() async {
        let fake = FakeMls()
        let groupWithUnread = MlsGroupInfo(groupID: "g", name: "G", lastLogSeq: 12, unread: 3, unreadMentions: 1, readLogSeq: 8)
        fake.state.withLock {
            $0.listGroups = [groupWithUnread]
            $0.infoByGroup["g"] = groupWithUnread
            // store.last is 10 while group.lastLogSeq is 12 (non-post tail entries).
            $0.historyPages = [page([text(9), text(10)])]
            $0.markReadResults = [
                .failure(.offline),
                .success(MlsReadState(readLogSeq: 12, unread: 0, unreadMentions: 0)),
            ]
        }
        let s = session(fake)
        await s.loadList()
        await s.open("g")

        // Positive control 1: first markRead fails -> must NOT latch markedRead; uses target max(10, 12) == 12.
        await s.markRead("g")
        #expect(fake.state.withLock { $0.markReadSeqs } == [12])
        #expect(await s.group("g")?.readLogSeq == 8)

        // Positive control 2: next markRead retries seq 12, succeeds, and clears unread + updates readLogSeq.
        await s.markRead("g")
        #expect(fake.state.withLock { $0.markReadSeqs } == [12, 12])
        #expect(await s.group("g")?.readLogSeq == 12)
        #expect(await s.group("g")?.unread == 0)
        #expect(await s.group("g")?.unreadMentions == 0)

        // Negative control 1: successful markRead at seq 12 suppresses duplicate redundant calls at the same seq.
        await s.markRead("g")
        #expect(fake.state.withLock { $0.markReadSeqs } == [12, 12])

        // Positive control 3: new unread message at seq 13 advances markRead once.
        await s.handle(.post(groupID: "g", seq: 13, at: 13, post: text(13)))
        await s.markRead("g")
        #expect(fake.state.withLock { $0.markReadSeqs } == [12, 12, 13])

        // Negative control 2: read-only group never calls markRead even when new seq arrives.
        await s.handle(.membership(groupID: "g", seq: 14, at: 14, post: MlsPost(logSeq: 14, postID: "m14", author: nil, kind: .membership, body: .membership(changes: [MlsMembershipChange(change: .removed, actor: author("me"), isMe: true)], by: author("a1")))))
        #expect(await s.timelineSnapshot("g").readOnly == .removed)
        await s.markRead("g")
        #expect(fake.state.withLock { $0.markReadSeqs } == [12, 12, 13])
    }
}

private func ownPending(_ seq: Int64?, id: String) -> MlsPost {
    MlsPost(logSeq: seq, postID: id, author: author("me", me: true), appendedAt: 1, kind: .text, body: .text("hello"), state: .pending(.queued(.catchingUp)))
}

struct MlsGroupSessionAuditTests {
    @Test func notSentBubblesSurviveTheEvictionOfTheirTimeline() async {
        let fake = FakeMls()
        fake.state.withLock { $0.sendResults = [.failure(.tooLarge(maxBytes: 10))] }
        let s = session(fake)
        await s.open("g1")
        await s.send("g1", text: "big")
        for group in ["g2", "g3", "g4"] { await s.open(group) }
        await s.open("g1")
        let kept = pendings(await s.timelineSnapshot("g1"))
        #expect(kept.count == 1 && kept[0].text == "big" && kept[0].state == .notSent(.error(.tooLarge(maxBytes: 10))))
    }
    @Test func aSubmitInFlightWhenItsTimelineIsEvictedStillRecordsItsOutcome() async {
        let fake = FakeMls()
        fake.state.withLock { $0.gateSend = true; $0.sendResults = [.failure(.offline)] }
        let s = session(fake)
        await s.open("g1")
        let call = Task { await s.send("g1", text: "slow") }
        while fake.count("send") < 1 { await Task.yield() }
        for group in ["g2", "g3", "g4"] { await s.open(group) }
        fake.openSend(); _ = await call.value
        await s.open("g1")
        let kept = pendings(await s.timelineSnapshot("g1"))
        #expect(kept.count == 1 && kept[0].state == .notSent(.error(.offline)))
    }
    @Test func aClearForgetsTheEvictedSendRecords() async {
        let fake = FakeMls()
        fake.state.withLock { $0.sendResults = [.failure(.offline)] }
        let s = session(fake)
        await s.open("g1"); await s.send("g1", text: "x")
        for group in ["g2", "g3", "g4"] { await s.open(group) }
        await s.clear(); await s.admit()
        await s.open("g1")
        #expect(pendings(await s.timelineSnapshot("g1")).isEmpty)
    }
    @Test func theSdkRowOfAnOwnPostArrivingDuringTheSubmitIsOneBubbleWithTheLatestState() async {
        let fake = FakeMls()
        fake.state.withLock { $0.gateSend = true; $0.sendResults = [.success(MlsSendReceipt(postID: "P1", state: .queued(.catchingUp)))] }
        let s = session(fake)
        await s.open("g")
        let call = Task { await s.send("g", text: "hello") }
        while fake.count("send") < 1 { await Task.yield() }
        await s.handle(.post(groupID: "g", seq: 7, at: 1, post: ownPending(nil, id: "P1")))
        #expect(pendings(await s.timelineSnapshot("g")).count == 2)
        fake.openSend(); _ = await call.value
        let one = pendings(await s.timelineSnapshot("g"))
        #expect(one.count == 1 && one[0].postID == "P1")
        await s.handle(.postState(groupID: "g", postID: "P1", state: .sent, logSeq: 3))
        let after = await s.timelineSnapshot("g")
        #expect(pendings(after).isEmpty && postRows(after).filter { $0.post.postID == "P1" }.count == 1)
    }
    @Test func aRateLimitLiftsAtItsResetTimeWithoutSendingAnything() async {
        let fake = FakeMls()
        let clock = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
        let reset: Int64 = 1_700_000_000_120
        let s = MlsGroupSession(account: "acct", repository: fake, now: { clock.withLock { $0 } }, makeID: { UUID().uuidString })
        await s.open("g")
        let changes = await s.changes()
        fake.state.withLock { $0.sendResults = [.success(MlsSendReceipt(postID: "P1", state: .rateLimited(MlsQuota(limit: 5, remaining: 0, firstDay: false, resetsAt: reset))))] }
        await s.send("g", text: "hello")
        #expect(await s.timelineSnapshot("g").composerOffUntil == reset)
        // While locked neither a new send nor a Retry reaches the SDK.
        #expect(await s.send("g", text: "again") == nil)
        let notSent = pendings(await s.timelineSnapshot("g"))
        #expect(await s.retry("g", localID: notSent[0].localID) == nil)
        // Advance the injected clock past `reset`; the active wake timer publishes a change and lifts the lock.
        clock.withLock { $0 = Date(timeIntervalSince1970: 1_700_000_001) }
        var lifted = false
        let deadline = Date().addingTimeInterval(15)
        for await _ in changes {
            if await s.timelineSnapshot("g").composerOffUntil == nil { lifted = true; break }
            if Date() > deadline { break }
        }
        #expect(lifted)
        #expect(fake.count("send") == 1)
    }
    @Test func aClearCancelsTheResetTimer() async {
        let fake = FakeMls()
        let clock = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
        let reset: Int64 = 1_700_000_000_100
        let s = MlsGroupSession(account: "acct", repository: fake, now: { clock.withLock { $0 } }, makeID: { UUID().uuidString })
        await s.open("g")
        fake.state.withLock { $0.sendResults = [.success(MlsSendReceipt(postID: "P1", state: .rateLimited(MlsQuota(limit: 5, remaining: 0, firstDay: false, resetsAt: reset))))] }
        await s.send("g", text: "x")
        await s.clear()
        clock.withLock { $0 = Date(timeIntervalSince1970: 1_700_000_001) }
        let changes = await s.changes()
        let fired = Mutex(false)
        let watcher = Task { for await _ in changes { fired.withLock { $0 = true } } }
        try? await Task.sleep(for: .milliseconds(300))
        watcher.cancel()
        #expect(!fired.withLock { $0 })
    }
    @Test func theInviteLinkIsNotRevealedByDump() {
        let invite = MlsInvite(inviteID: "i1", link: "rfinv-SECRETLINK", maxUses: 1, expiresAt: 5)
        var out = ""
        dump(invite, to: &out); dump(MlsCreated(groupID: "g", invite: invite), to: &out); var snapshot = MlsInviteSnapshot(); snapshot.invites = [invite]; dump(snapshot, to: &out)
        print(String(describing: Mirror(reflecting: invite).children.map { "\($0.value)" }), to: &out)
        #expect(!out.contains("SECRETLINK") && out.contains("<redacted>"))
    }
    @Test func reopeningRecentGroupRefreshesAndFillsNewTailPostsWhileReadOnlySkipsRefresh() async {
        let fake = FakeMls()
        let nowSec = Mutex<TimeInterval>(1_767_225_600)
        fake.state.withLock {
            $0.historyPages = [
                page([text(77), text(78)]),
                page([text(79)]),
            ]
            $0.refreshResults = [
                .success([]),
                .success([MlsRefreshRow(groupID: "g", lastLogSeq: 79, newPosts: 1)]),
            ]
        }
        let s = MlsGroupSession(account: "a", repository: fake, now: { Date(timeIntervalSince1970: nowSec.withLock { $0 }) })
        await s.open("g")
        #expect(postRows(await s.timelineSnapshot("g")).map(\.post.logSeq) == [77, 78])
        await s.close("g")

        // Advance past the 5s refresh throttle and reopen the cached recent group: must pull seq=79.
        nowSec.withLock { $0 += 10 }
        await s.open("g")
        #expect(postRows(await s.timelineSnapshot("g")).map(\.post.logSeq) == [77, 78, 79])

        // Negative control: once read-only, reopening must not issue group.refresh.
        let refreshesBeforeReadOnly = fake.count("refresh")
        await s.handle(.membership(groupID: "g", seq: 80, at: 80, post: MlsPost(logSeq: 80, postID: "m80", author: nil, kind: .membership, body: .membership(changes: [MlsMembershipChange(change: .removed, actor: author("me"), isMe: true)], by: author("a1")))))
        await s.close("g")
        nowSec.withLock { $0 += 10 }
        await s.open("g")
        #expect(fake.count("refresh") == refreshesBeforeReadOnly)
    }

    @Test func cachedReopenRefreshesInPlaceReactionsEditsAndDeletesWhilePreservingOlderPagesAttachmentsAndMonotonicReadLogSeq() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-reopen-inplace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }

        let fake = FakeMls()
        let nowSec = Mutex<TimeInterval>(1_798_237_992)
        let peer = author("peer-desk")
        let me = author("me-ios", me: true)
        let thumb = AttachmentThumbnail(mime: "image/png", width: 32, height: 32, data: Data([0x89, 0x50, 0x4E, 0x47]))
        let pdfBytes = Data("%PDF-1.7\ncached-on-disk\n%%EOF\n".utf8)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let p249 = MlsPost(
            logSeq: 249,
            postID: "p249",
            author: peer,
            appendedAt: 1_798_237_900_000,
            kind: .attachment,
            body: .media(caption: "To be deleted"),
            state: .sent,
            attachments: [MlsAttachment(attachmentID: "att-249", index: 0, name: "temp.png", mime: "image/png", size: Int64(pngBytes.count))]
        )
        let p250 = MlsPost(
            logSeq: 250,
            postID: "p250",
            author: peer,
            appendedAt: 1_798_237_910_000,
            kind: .text,
            body: .text("Original l250"),
            state: .sent,
            revision: 1
        )
        let p251 = MlsPost(
            logSeq: 251,
            postID: "p251",
            author: me,
            appendedAt: 1_798_237_920_000,
            kind: .attachment,
            body: .media(caption: "R15-MLS-PDF-CAP"),
            state: .sent,
            revision: 1,
            reactions: [],
            attachments: [MlsAttachment(attachmentID: "att-251", index: 0, name: "r15-doc.pdf", mime: "application/pdf", size: Int64(pdfBytes.count), width: 100, height: 140, thumbnail: thumb)]
        )
        let p252 = text(252, id: "p252", by: peer)
        let olderScrolled = [text(198, id: "p198", by: peer), text(199, id: "p199", by: peer)]

        let initialInfo = MlsGroupInfo(groupID: "g", name: "QA-Group-R4", lastLogSeq: 252, lastActivityAt: 1_798_237_920_000, unread: 2, readLogSeq: 250)
        fake.state.withLock {
            $0.listGroups = [initialInfo]
            $0.infoByGroup["g"] = initialInfo
            $0.attachmentBlobs = ["p249#0": pngBytes, "p251#0": pdfBytes]
            $0.historyPages = [
                // 1) Initial loadNewest: 249..252 (with olderMore = true).
                MlsHistoryPage(posts: [p249, p250, p251, p252], floorLogSeq: 198, lastLogSeq: 252, more: true),
                // 2) User scrolls up (`loadOlder`): loads 198..199 and reaches the beginning (`more: false`).
                MlsHistoryPage(posts: olderScrolled, floorLogSeq: 198, lastLogSeq: 252, more: false),
            ]
        }

        let s = MlsGroupSession(account: "acct", repository: fake, mediaRoot: mediaRoot, now: { Date(timeIntervalSince1970: nowSec.withLock { $0 }) })
        await s.loadList()
        await s.open("g")
        await s.loadOlder("g")

        // Download attachments on p249 and p251 into persistent MediaStore cache before leaving the room.
        guard case .success(let cached249URL) = await s.downloadAttachmentToCache("g", postID: "p249", index: 0, declaredMime: "image/png", declaredFileName: "temp.png"),
              case .success(let cached251URL) = await s.downloadAttachmentToCache("g", postID: "p251", index: 0, declaredMime: "application/pdf", declaredFileName: "r15-doc.pdf") else {
            Issue.record("Expected initial attachment downloads to cache cleanly"); return
        }
        #expect(FileManager.default.fileExists(atPath: cached249URL.path))
        #expect(FileManager.default.fileExists(atPath: cached251URL.path))
        #expect(fake.state.withLock { $0.importCalls } == 2)

        for _ in 0..<40 where (fake.state.withLock { $0.markReadSeqs.isEmpty }) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await s.group("g")?.readLogSeq == 252)
        #expect(await s.timelineSnapshot("g").olderAvailable == false)

        // User leaves QA-Group-R4 (`close("g")`, timeline stays cached in `recentGroups = 3` with `loaded == true`).
        await s.close("g")

        // While outside the room (within 2s — inside the 5s `group.refresh` throttle!):
        // - `p251` receives `👍 1` reaction at mutation `log_seq: 253` (and history row omits inline thumbnail to test preservation),
        // - `p250` is edited to `"Edited l250 v2"` (`revision: 2`, `log_seq: 254`),
        // - `p249` is deleted (`state: .deleted`, `log_seq: 255`).
        let p249Deleted = MlsPost(logSeq: 249, postID: "p249", author: peer, appendedAt: 1_798_237_900_000, kind: .attachment, body: .none, state: .deleted)
        let p250Edited = MlsPost(logSeq: 250, postID: "p250", author: peer, appendedAt: 1_798_237_910_000, kind: .text, body: .text("Edited l250 v2"), state: .sent, revision: 2, editedAt: 1_798_237_930_000)
        let p251Reacted = MlsPost(
            logSeq: 251,
            postID: "p251",
            author: me,
            appendedAt: 1_798_237_920_000,
            kind: .attachment,
            body: .media(caption: "R15-MLS-PDF-CAP"),
            state: .sent,
            revision: 1,
            reactions: [MlsReaction(token: "👍", count: 1, mine: false, by: ["peer-desk"])],
            attachments: [MlsAttachment(attachmentID: "att-251", index: 0, name: "r15-doc.pdf", mime: "application/pdf", size: Int64(pdfBytes.count), thumbnail: nil)]
        )
        fake.state.withLock {
            // Newest page returns only 249..252 (`more: true`), with `lastLogSeq: 255` from the 3 mutation commits.
            $0.historyPages = [
                MlsHistoryPage(posts: [p249Deleted, p250Edited, p251Reacted, p252], floorLogSeq: 198, lastLogSeq: 255, more: true),
            ]
        }
        nowSec.withLock { $0 += 2 }

        // Reopen cached group: must refresh newest page in place even inside the 5s refresh throttle!
        await s.open("g")
        for _ in 0..<40 where (fake.state.withLock { !$0.markReadSeqs.contains(255) }) { try? await Task.sleep(for: .milliseconds(5)) }

        let reopenedSnap = await s.timelineSnapshot("g")
        let rows = postRows(reopenedSnap)

        // Positive controls: all 3 missed in-place mutations (`reaction`, `edit`, `deleted`) are reflected!
        #expect(rows.map(\.post.logSeq) == [198, 199, 249, 250, 251, 252])
        let row249 = try #require(rows.first { $0.post.postID == "p249" })
        #expect(row249.isDeleted && row249.post.state == .deleted && row249.post.attachments.isEmpty)
        let row250 = try #require(rows.first { $0.post.postID == "p250" })
        #expect(row250.post.body == .text("Edited l250 v2") && row250.post.revision == 2 && row250.post.editedAt == 1_798_237_930_000)
        let row251 = try #require(rows.first { $0.post.postID == "p251" })
        #expect(row251.post.reactions == [MlsReaction(token: "👍", count: 1, mine: false, by: ["peer-desk"])])

        // Negative control 1: older scrolled pages (`198`, `199`) and `olderAvailable == false` were NOT lost!
        #expect(reopenedSnap.olderAvailable == false)
        #expect(rows[0].post.postID == "p198" && rows[1].post.postID == "p199")

        // Negative control 2: `p251` downloaded PDF file in MediaStore AND inline thumbnail/dimensions stay 100% intact (0 re-imports),
        // while deleted `p249`'s cached file was cleanly purged!
        #expect(await s.cachedAttachmentURL("g", postID: "p251", index: 0) == cached251URL)
        #expect(FileManager.default.fileExists(atPath: cached251URL.path))
        #expect(fake.state.withLock { $0.importCalls } == 2)
        #expect(row251.post.attachments.first?.thumbnail == thumb)
        #expect(row251.post.attachments.first?.width == 100 && row251.post.attachments.first?.height == 140)
        #expect(await s.cachedAttachmentURL("g", postID: "p249", index: 0) == nil)

        // Negative control 3: `readLogSeq` advanced monotonically `252 -> 255` and rejects stale backward `.read` frames.
        #expect(await s.group("g")?.readLogSeq == 255)
        await s.handle(.read(groupID: "g", readLogSeq: 251, unread: 4, unreadMentions: 1))
        #expect(await s.group("g")?.readLogSeq == 255)
        #expect(await s.group("g")?.unread == 0)

        // Negative control 4: if a live reaction advances `store.last` to 256, a stale history page at `lastLogSeq: 255`
        // must NOT roll back `p251`'s newer live reactions.
        let newerLiveReactions = [
            MlsReaction(token: "👍", count: 1, mine: false, by: ["peer-desk"]),
            MlsReaction(token: "🔥", count: 1, mine: true, by: ["me-ios"]),
        ]
        await s.handle(.reaction(groupID: "g", seq: 90, postID: "p251", token: "🔥", remove: false, actor: me, logSeq: 256, reactions: newerLiveReactions))
        fake.state.withLock {
            $0.historyPages = [
                MlsHistoryPage(posts: [p249Deleted, p250Edited, p251Reacted, p252], floorLogSeq: 198, lastLogSeq: 255, more: true),
            ]
        }
        await s.refreshNewestInPlace("g")
        let afterStale = try #require(postRows(await s.timelineSnapshot("g")).first { $0.post.postID == "p251" })
        #expect(afterStale.post.reactions == newerLiveReactions)
    }
}
