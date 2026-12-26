// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

private func json(_ text: String) -> JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null }

struct MlsGroupParsingTests {
    @Test func listAndInfoShapesParse() {
        let page = MlsGroupParsing.list(json(#"{"groups":[{"group_id":"g1","name":"Design","tier":1000,"members":12,"leaves":12,"agents":1,"approval":true,"my_role":"owner","host_node":"node.example","push":"mentions_replies","catch_up":{"state":"running","done":40,"total":120},"privacy_delay":{"send_after":null},"quota":{"post":{"limit":20,"remaining":3,"first_day":true,"resets_at":99},"commit":{"limit":5,"remaining":5,"first_day":false}},"last_log_seq":260,"warnings":[{"code":"host_ip_visible","params":{"host_node":"node.example"}}],"last_activity_at":1700,"unread":3,"unread_mentions":1,"read_log_seq":257,"last_post":{"log_seq":260,"kind":"text","author":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false},"snippet":"hi","appended_at":1700}}],"cursor":"l2"}"#))
        #expect(page.cursor == "l2")
        let row = page.groups[0]
        #expect(row.name == "Design" && row.myRole == .owner && row.agents == 1 && row.catchUp == MlsCatchUp(state: .running, done: 40, total: 120))
        #expect(row.privacyDelay == .armed && row.postQuota?.remaining == 3 && row.visibleHost == "node.example")
        #expect(row.unread == 3 && row.unreadMentions == 1 && row.readLogSeq == 257 && row.lastPost?.snippet == "hi")
        #expect(MlsGroupParsing.info(json(#"{"group_id":"g2","name":"x","privacy_delay":null,"my_role":"banana","push":"all"}"#))?.privacyDelay == MlsPrivacyDelay.none)
        #expect(MlsGroupParsing.info(json(#"{"group_id":"g2","name":"x","my_role":"banana"}"#))?.myRole == .unknown("banana"))
        #expect(MlsGroupParsing.info(json(#"{"group_id":"g2","privacy_delay":{"send_after":1234}}"#))?.privacyDelay == .waiting(sendAfter: 1234))
        #expect(MlsGroupParsing.info(json(#"{"name":"no id"}"#)) == nil)
    }
    @Test func aGroupNameOver64CharactersIsTruncated() {
        let long = String(repeating: "x", count: 80)
        #expect(MlsGroupParsing.info(json(#"{"group_id":"g","name":"\#(long)"}"#))?.name.count == 64)
    }
    @Test func createAndInviteShapesParse() throws {
        let created = try #require(MlsGroupParsing.created(json(#"{"group_id":"g","invite":{"invite_id":"i1","link":"rfinv-x","max_uses":100,"uses_left":100,"expires_at":5}}"#)))
        #expect(created.invite.usesLeft == 100 && created.invite.link == "rfinv-x")
        let listed = MlsGroupParsing.invites(json(#"{"invites":[{"invite_id":"i1","link":"rfinv-x","max_uses":10,"uses_left":null,"expires_at":5,"revoked":true}]}"#))
        #expect(listed.count == 1 && listed[0].usesLeft == nil && listed[0].revoked)
    }
    @Test func aLinkIsNeverPrinted() throws {
        let created = try #require(MlsGroupParsing.created(json(#"{"group_id":"g","invite":{"invite_id":"i1","link":"rfinv-secret-token","max_uses":1,"expires_at":5}}"#)))
        for text in [String(describing: created), String(reflecting: created), "\(created.invite)", String(reflecting: created.invite)] { #expect(!text.contains("rfinv-secret-token")); #expect(text.contains("link=<redacted>")) }
    }
    @Test func joinResultsAndEveryRefusalParse() {
        #expect(MlsGroupParsing.join(json(#"{"state":"joined","group_id":"g"}"#)) == .joined(groupID: "g"))
        #expect(MlsGroupParsing.join(json(#"{"state":"pending","request_id":"r","reason":"awaiting_admin","expires_at":9}"#)) == .pending(requestID: "r", reason: .awaitingAdmin, expiresAt: 9))
        #expect(MlsGroupParsing.join(json(#"{"state":"pending","request_id":"r","reason":"awaiting_member_online","expires_at":9}"#)) == .pending(requestID: "r", reason: .awaitingMemberOnline, expiresAt: 9))
        let cases: [(String, String, MlsJoinRefusal)] = [
            ("link_invalid", "{}", .linkInvalid), ("invite_invalid", "{}", .inviteInvalid), ("queue_full", "{}", .queueFull),
            ("invite_expired", #"{"expired_at":7}"#, .inviteExpired(expiredAt: 7)), ("group_full", #"{"leaf_cap":3000}"#, .groupFull),
            ("request_expired", #"{"expired_at":8}"#, .requestExpired(expiredAt: 8)), ("already_member", #"{"group_id":"g"}"#, .alreadyMember(groupID: "g")),
            ("rate_limited", #"{"retry_after_s":10}"#, .rateLimited(retryAfterSeconds: 10)), ("banana", "{}", .unknown("banana")),
            // The reasons r4 removed are unknown now.
            ("invite_unknown", "{}", .unknown("invite_unknown")), ("invite_used_up", "{}", .unknown("invite_used_up")), ("invite_revoked", "{}", .unknown("invite_revoked")),
        ]
        for (reason, params, expected) in cases {
            #expect(MlsGroupParsing.join(json(#"{"state":"refused","reason":"\#(reason)","params":\#(params)}"#)) == .refused(expected))
        }
        #expect(MlsGroupParsing.join(json(#"{"state":"weird"}"#)) == nil)
    }
    @Test func membersParseWithTheNullNameRule() {
        let page = MlsGroupParsing.members(json(#"{"rows":[{"anchor":"a1","display":null,"role":"admin","ai_flag":true,"devices":2,"is_me":false},{"anchor":"a2","display":"Ben","role":"member","ai_flag":false,"devices":1,"is_me":true}],"cursor":"p2"}"#))
        #expect(page.cursor == "p2" && page.rows.count == 2)
        #expect(page.rows[0].display == nil && page.rows[0].aiFlag && page.rows[0].role == .admin && page.rows[0].devices == 2)
        #expect(page.rows[1].isMe)
    }
    @Test func historyRowsOfEveryKindParse() {
        let page = MlsGroupParsing.history(json(#"""
        {"posts":[
          {"log_seq":1,"post_id":"p1","author":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false},"appended_at":10,"kind":"text","body":"hello","mentions":["a2"],"state":"sent"},
          {"log_seq":2,"post_id":"p2","author":{"anchor":"a1","display":null,"ai_flag":true,"is_me":false},"kind":"text","body":"gone","state":"deleted"},
          {"log_seq":3,"post_id":"p3","kind":"membership","body":{"changes":[{"change":"joined","anchor":"a3","display":"Chen","ai_flag":false,"is_me":false},{"change":"removed","anchor":"a4","display":null,"ai_flag":false,"is_me":true}],"by":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false}},"state":"sent"},
          {"log_seq":4,"post_id":"p4","kind":"settings","body":{"name":"New","approval":false,"by":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false}},"state":"sent"},
          {"log_seq":5,"post_id":"p5","kind":"void","body":{"voided_log_seq":4,"epoch":3,"by":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false}},"state":"sent"},
          {"log_seq":6,"post_id":"p6","author":{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false},"kind":"poll","body":{},"state":"sent"},
          {"log_seq":null,"post_id":"p7","author":{"anchor":"a9","display":"Me","ai_flag":false,"is_me":true},"appended_at":null,"kind":"text","body":"unsent","state":"pending","send":{"state":"delayed_privacy","params":{"send_after":99,"delay_s":5}}}
        ],"floor_log_seq":1,"last_log_seq":6,"more":true}
        """#))
        #expect(page.posts.count == 7 && page.floorLogSeq == 1 && page.lastLogSeq == 6 && page.more)
        #expect(page.posts[0].body == .text("hello") && page.posts[0].mentions == ["a2"])
        #expect(page.posts[1].state == .deleted)
        if case .membership(let changes, let by) = page.posts[2].body { #expect(changes.count == 2 && changes[1].isMe && by?.display == "Ana") } else { Issue.record("membership") }
        #expect(page.posts[2].author == nil)
        #expect(page.posts[3].body == .settings(name: "New", approval: false, by: MlsAuthor(anchor: "a1", display: "Ana")))
        if case .void(let voided, _) = page.posts[4].body { #expect(voided == 4) } else { Issue.record("void") }
        #expect(page.posts[5].kind == .unknown("poll"))
        #expect(page.posts[6].logSeq == nil && page.posts[6].state == .pending(.delayed(sendAfter: 99, delaySeconds: 5)))
    }
    @Test func sendStatesParse() {
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"sent","params":{"log_seq":4}}"#))?.state == .sent(logSeq: 4))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"queued","params":{"reason":"catching_up"}}"#))?.state == .queued(.catchingUp))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"queued","params":{"reason":"host_unreachable"}}"#))?.state == .queued(.hostUnreachable))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"queued","params":{"reason":"fetching_tokens"}}"#))?.state == .queued(.fetchingTokens))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"delayed_privacy","params":{"send_after":5000,"delay_s":90}}"#))?.state == .delayed(sendAfter: 5000, delaySeconds: 90))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"rate_limited","params":{"bucket":"post","limit":20,"remaining":0,"first_day":true,"resets_at":8}}"#))?.state == .rateLimited(MlsQuota(bucket: "post", limit: 20, remaining: 0, firstDay: true, resetsAt: 8)))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p","state":"parked"}"#))?.state == .unknown("parked"))
        #expect(MlsGroupParsing.send(json(#"{"state":"sent"}"#)) == nil)
    }
    @Test func deleteLeaveRefreshReadAndPendingShapesParse() {
        #expect(MlsGroupParsing.deleteOutcome(json(#"{"post_id":"p","state":"deleted","log_seq":9}"#)) == .deleted(logSeq: 9))
        #expect(MlsGroupParsing.deleteOutcome(json(#"{"post_id":"p","state":"queued","params":{"reason":"catching_up"}}"#)) == .queued(.catchingUp))
        #expect(MlsGroupParsing.deleteOutcome(json(#"{"post_id":"p","state":"delayed_privacy","params":{"send_after":7,"delay_s":1}}"#)) == .delayed(sendAfter: 7))
        #expect(MlsGroupParsing.commit(json(#"{"state":"committed","log_seq":3}"#)) == MlsCommit(logSeq: 3))
        #expect(MlsGroupParsing.commit(json(#"{"state":"other"}"#)) == nil)
        #expect(MlsGroupParsing.refresh(json(#"{"groups":[{"group_id":"g","last_log_seq":5,"new_posts":2}]}"#)) == [MlsRefreshRow(groupID: "g", lastLogSeq: 5, newPosts: 2)])
        #expect(MlsGroupParsing.readState(json(#"{"read_log_seq":5,"unread":0,"unread_mentions":0}"#)) == MlsReadState(readLogSeq: 5, unread: 0, unreadMentions: 0))
        let pending = MlsGroupParsing.pendingJoins(json(#"{"requests":[{"request_id":"r","group_id":"g","host_node":"node.example","reason":"awaiting_admin","requested_at":1,"expires_at":2}]}"#))
        #expect(pending.count == 1 && pending[0].reason == .awaitingAdmin && pending[0].groupID == "g")
    }
    @Test func everyEventKindParses() {
        let author = #"{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false}"#
        if case .post(let group, let seq, _, let post) = MlsGroupParsing.event(json(#"{"seq":7,"at":1,"group_id":"g","kind":"post","log_seq":3,"post":{"log_seq":3,"post_id":"p","author":\#(author),"kind":"text","body":"x","state":"sent"}}"#)) { #expect(group == "g" && seq == 7 && post.logSeq == 3) } else { Issue.record("post") }
        if case .postState(_, let id, let state, let seq) = MlsGroupParsing.event(json(#"{"seq":8,"group_id":"g","kind":"post_state","post_id":"p","state":"sent","params":{"log_seq":4},"log_seq":4}"#)) { #expect(id == "p" && state == .sent && seq == 4) } else { Issue.record("post_state") }
        if case .postDeleted(_, let id, let postSeq, let seq) = MlsGroupParsing.event(json(#"{"seq":9,"group_id":"g","kind":"post_deleted","post_id":"p","post_log_seq":3,"log_seq":5}"#)) { #expect(id == "p" && postSeq == 3 && seq == 5) } else { Issue.record("post_deleted") }
        if case .membership(_, _, _, let post) = MlsGroupParsing.event(json(#"{"seq":10,"group_id":"g","kind":"membership","log_seq":6,"changes":[{"change":"left","anchor":"a2","display":null,"ai_flag":false,"is_me":true}]}"#)) {
            if case .membership(let changes, _) = post.body { #expect(changes.first?.isMe == true && changes.first?.change == .left) } else { Issue.record("body") }
        } else { Issue.record("membership") }
        if case .settings = MlsGroupParsing.event(json(#"{"seq":11,"group_id":"g","kind":"settings","log_seq":7,"approval":true,"by":\#(author)}"#)) {} else { Issue.record("settings") }
        #expect(MlsGroupParsing.event(json(#"{"seq":12,"group_id":"g","kind":"join_result","request_id":"r","state":"refused","reason":"request_expired","params":{"expired_at":3}}"#)) == .joinResult(MlsJoinEvent(requestID: "r", groupID: "g", outcome: .refused(.requestExpired(expiredAt: 3)))))
        #expect(MlsGroupParsing.event(json(#"{"seq":13,"group_id":"g","kind":"join_result","request_id":"r","state":"joined"}"#)) == .joinResult(MlsJoinEvent(requestID: "r", groupID: "g", outcome: .joined)))
        #expect(MlsGroupParsing.event(json(#"{"seq":14,"group_id":"g","kind":"read","read_log_seq":4,"unread":2,"unread_mentions":1}"#)) == .read(groupID: "g", readLogSeq: 4, unread: 2, unreadMentions: 1))
        for skipped in ["pending_join", "catch_up", "warning", "void", "banana"] { #expect(MlsGroupParsing.event(json(#"{"seq":1,"group_id":"g","kind":"\#(skipped)"}"#)) == .ignored) }
    }
    @Test func everyErrorCodeMaps() {
        let codes: [(String, MlsGroupError)] = [("not_member", .notMember), ("not_admin", .notAdmin), ("owner_protected", .ownerProtected), ("tier_unavailable", .tierUnavailable), ("group_full", .groupFull), ("paced", .paced(retryAt: nil)), ("rate_limited", .rateLimited), ("rejoin_needed", .rejoinNeeded), ("too_large", .tooLarge(maxBytes: nil)), ("host_unreachable", .hostUnreachable), ("unknown_invite", .unknownInvite), ("request_not_found", .requestNotFound), ("message_not_found", .messageNotFound), ("not_author", .notAuthor), ("void_not_head", .voidNotHead(headLogSeq: nil))]
        for (code, expected) in codes { #expect(MlsGroupParsing.error(code: code) == expected) }
        #expect(MlsGroupParsing.error(code: "paced", details: json(#"{"retry_at":5}"#)) == .paced(retryAt: 5))
        #expect(MlsGroupParsing.error(code: "too_large", details: json(#"{"max_bytes":65536}"#)) == .tooLarge(maxBytes: 65_536))
        #expect(MlsGroupParsing.error(code: "banana") == nil)
        let frame = CoreFailure(code: 3, typedName: nil, response: json(#"{"error":{"code":"too_large","details":{"max_bytes":10}}}"#))
        #expect(MlsGroupParsing.error(frame) == .tooLarge(maxBytes: 10))
        #expect(MlsGroupParsing.error(CoreFailure(code: 3, response: json(#"{"error":{"code":"banana"}}"#))) == .generic("banana"))
    }
    @Test func theLinkCheckTrimsOnlyAndRejectsTheRest() {
        #expect(MlsLinkCheck.trimmed("  rfinv-x\n") == "rfinv-x")
        #expect(MlsLinkCheck.trimmed("") == nil)
        #expect(MlsLinkCheck.trimmed("with space") == nil)
        #expect(MlsLinkCheck.trimmed(String(repeating: "a", count: 512)) != nil)
        #expect(MlsLinkCheck.trimmed(String(repeating: "a", count: 513)) == nil)
        #expect(MlsLinkCheck.trimmed("caf\u{E9}") == nil)
    }

    // MARK: M3 shapes (common 2.2 to 2.7, assumptions Q1 to Q9)
    @Test func requestsPageParsesRowsAndTheCursor() {
        let page = MlsGroupParsing.requests(json(#"{"requests":[{"request_id":"rq-1","anchor":"a1","display":"Ana","ai_flag":false,"requested_at":10,"expires_at":20},{"request_id":"rq-2","anchor":"a2","display":null,"ai_flag":true,"requested_at":11,"expires_at":21},{"anchor":"no-id"}],"cursor":"r2"}"#))
        #expect(page.rows.count == 2 && page.cursor == "r2")
        #expect(page.rows[0].display == "Ana" && page.rows[1].display == nil && page.rows[1].aiFlag && page.rows[0].expiresAt == 20)
        #expect(MlsGroupParsing.requests(json(#"{}"#)).rows.isEmpty)
    }
    @Test func requestTypesNeverPrintTheirIdentifiers() {
        let row = MlsJoinRequest(requestID: "rq-secret", anchor: "anchor-secret", display: "Name")
        for text in [String(describing: row), String(reflecting: row), { var out = ""; dump(row, to: &out); return out }(), String(describing: MlsAdminTarget.request("rq-secret")), { var out = ""; dump(MlsAdminTarget.member("anchor-secret"), to: &out); return out }()] {
            #expect(!text.contains("rq-secret") && !text.contains("anchor-secret") && !text.contains("Name"))
        }
    }
    @Test func adminOutcomesAndPushAndCatchUpResultsParse() {
        #expect(MlsGroupParsing.adminOutcome(json(#"{"state":"committed","log_seq":301}"#)) == .committed(logSeq: 301))
        #expect(MlsGroupParsing.adminOutcome(json(#"{"state":"declined"}"#)) == .declined)
        #expect(MlsGroupParsing.adminOutcome(json(#"{"state":"banana"}"#)) == nil)
        #expect(MlsGroupParsing.pushResult(json(#"{"push":"all"}"#)) == .all)
        #expect(MlsGroupParsing.pushResult(json(#"{}"#)) == nil)
        #expect(MlsGroupParsing.catchUpResult(json(#"{"state":"rejoining"}"#)) == .rejoining)
        #expect(MlsGroupParsing.catchUpResult(json(#"{"state":"running","done":4,"total":9}"#)) == .running(done: 4, total: 9))
        #expect(MlsGroupParsing.catchUpResult(json(#"{"state":"idle"}"#)) == .idle)
        #expect(MlsGroupParsing.catchUpResult(json(#"{"state":"x"}"#)) == nil)
    }
    @Test func m3ErrorsCarryTheirDetails() {
        #expect(MlsGroupParsing.error(code: "not_admin", details: json(#"{"required":"owner"}"#)) == .notOwner)
        #expect(MlsGroupParsing.error(code: "not_admin", details: json(#"{"required":"admin"}"#)) == .notAdmin)
        #expect(MlsGroupParsing.error(code: "not_admin") == .notAdmin)
        #expect(MlsGroupParsing.error(code: "paced", details: json(#"{"retry_at":99}"#)) == .paced(retryAt: 99))
        #expect(MlsGroupParsing.error(code: "void_not_head", details: json(#"{"head_log_seq":252}"#)) == .voidNotHead(headLogSeq: 252))
        let frame = CoreFailure(code: 3, response: json(#"{"error":{"code":"not_admin","details":{"required":"owner"}}}"#))
        #expect(MlsGroupParsing.error(frame) == .notOwner)
    }
    @Test func everyWarningCodeParsesWithItsParams() {
        func code(_ text: String) -> MlsWarningCode? { MlsGroupParsing.warning(json(text))?.code }
        #expect(code(#"{"code":"fork_alarm","params":{"head_n":2}}"#) == .forkAlarm(headN: 2))
        for (raw, reason) in [("pruned", MlsRejoinReason.pruned), ("gate_rejected", .gateRejected), ("apply_failed", .applyFailed), ("welcome_expired", .welcomeExpired), ("state_lost", .stateLost), ("banana", .unknown("banana"))] {
            #expect(code(#"{"code":"rejoin_needed","params":{"reason":"\#(raw)"}}"#) == .rejoinNeeded(reason))
        }
        #expect(code(#"{"code":"undecryptable","params":{"count":12,"from_log_seq":140}}"#) == .undecryptable(count: 12, fromLogSeq: 140))
        #expect(code(#"{"code":"admission_needs_online"}"#) == .admissionNeedsOnline)
        #expect(code(#"{"code":"host_unusual","params":{"kind":"late_roll"}}"#) == .hostUnusual(.lateRoll))
        #expect(code(#"{"code":"host_unusual","params":{"kind":"late_reply"}}"#) == .hostUnusual(.lateReply))
        #expect(code(#"{"code":"head_commit_rejected","params":{"log_seq":250}}"#) == .headCommitRejected(logSeq: 250))
        #expect(code(#"{"code":"membership_unconfirmed"}"#) == .membershipUnconfirmed)
        #expect(code(#"{"code":"host_ip_visible","params":{"host_node":"node.example"}}"#) == .hostIpVisible(hostNode: "node.example"))
        #expect(code(#"{"code":"weird"}"#) == .unknown("weird"))
        #expect(MlsGroupParsing.warning(json(#"{"code":"fork_alarm","params":{"head_n":1},"cleared":true}"#))?.cleared == true)
        #expect(MlsGroupParsing.warning(json(#"{"params":{}}"#)) == nil)
    }
    @Test func m3EventsParseWithTheBodyNesting() {
        if case .pendingJoin(let group, let seq, let request) = MlsGroupParsing.event(json(#"{"seq":20,"group_id":"g","kind":"pending_join","body":{"request_id":"rq-9","anchor":"a9","display":"Fay","ai_flag":false,"requested_at":1,"expires_at":2}}"#)) { #expect(group == "g" && seq == 20 && request.requestID == "rq-9" && request.display == "Fay") } else { Issue.record("pending_join") }
        if case .pendingJoin(_, _, let request) = MlsGroupParsing.event(json(#"{"seq":21,"group_id":"g","kind":"pending_join","request_id":"rq-flat","anchor":"a8"}"#)) { #expect(request.requestID == "rq-flat") } else { Issue.record("flat pending_join") }
        #expect(MlsGroupParsing.event(json(#"{"seq":22,"group_id":"g","kind":"catch_up","body":{"state":"running","done":10,"total":120}}"#)) == .catchUp(groupID: "g", seq: 22, state: MlsCatchUp(state: .running, done: 10, total: 120)))
        #expect(MlsGroupParsing.event(json(#"{"seq":23,"group_id":"g","kind":"catch_up","body":{"state":"idle"}}"#)) == .catchUp(groupID: "g", seq: 23, state: MlsCatchUp(state: .idle)))
        #expect(MlsGroupParsing.event(json(#"{"seq":24,"group_id":"g","kind":"warning","body":{"code":"fork_alarm","params":{"head_n":2},"cleared":false}}"#)) == .warning(groupID: "g", seq: 24, warning: MlsWarning(code: .forkAlarm(headN: 2))))
        #expect(MlsGroupParsing.event(json(#"{"seq":25,"group_id":"g","kind":"warning","body":{"code":"fork_alarm","cleared":true}}"#)) == .warning(groupID: "g", seq: 25, warning: MlsWarning(code: .forkAlarm(headN: nil), cleared: true)))
    }
    @Test func aVoidParsesToTheSameRowAsAKindVoidEventAndAsAPostVoid() {
        let author = #"{"anchor":"a1","display":"Ana","ai_flag":false,"is_me":false}"#
        let asKind = MlsGroupParsing.event(json(#"{"seq":30,"group_id":"g","kind":"void","log_seq":251,"body":{"voided_log_seq":250,"epoch":4,"by":\#(author)}}"#))
        let asPost = MlsGroupParsing.event(json(#"{"seq":31,"group_id":"g","kind":"post","post":{"log_seq":251,"kind":"void","body":{"voided_log_seq":250,"epoch":4,"by":\#(author)}}}"#))
        guard case .post(_, _, _, let first) = asKind, case .post(_, _, _, let second) = asPost else { Issue.record("void events"); return }
        #expect(first == second)
        #expect(first.kind == .void && first.logSeq == 251 && first.postID == "log:251")
        if case .void(let voided, let by) = first.body { #expect(voided == 250 && by?.display == "Ana") } else { Issue.record("body") }
    }
    @Test func infoWarningsKeepTheirParams() {
        let info = MlsGroupParsing.info(json(#"{"group_id":"g","name":"G","warnings":[{"code":"host_ip_visible","params":{"host_node":"node.example"}},{"code":"undecryptable","params":{"count":3,"from_log_seq":7}}]}"#))
        #expect(info?.visibleHost == "node.example")
        #expect(info?.warnings.map(\.code) == [.hostIpVisible(hostNode: "node.example"), .undecryptable(count: 3, fromLogSeq: 7)])
    }
    @Test func readinessAndRosterReadyParseOnInfoAndList() {
        let pendingRowText = #"{"group_id":"g-sync","name":"Syncing","state":"active","owner":null,"roster_ready":false,"readiness":{"ready":false,"reasons":["snapshot_pending","catching_up","rejoin_pending","outbox_pending","owner_unknown"]}}"#
        let parsed = MlsGroupParsing.info(json(pendingRowText))
        #expect(parsed?.owner == nil)
        #expect(parsed?.rosterReady == false)
        #expect(parsed?.readiness == MlsGroupReadiness(ready: false, reasons: [.snapshotPending, .catchingUp, .rejoinPending, .outboxPending, .ownerUnknown]))
        #expect(parsed?.isSyncing == true)

        let readyRowText = #"{"group_id":"g-ready","name":"Ready","state":"active","owner":{"anchor":"a1","display":"Owner"},"roster_ready":true,"readiness":{"ready":true,"reasons":[]}}"#
        let page = MlsGroupParsing.list(json(#"{"groups":[\#(pendingRowText),\#(readyRowText)]}"#))
        #expect(page.groups.count == 2)
        #expect(page.groups[0].isSyncing == true)
        #expect(page.groups[1].isSyncing == false)
        #expect(page.groups[1].rosterReady == true)
        #expect(page.groups[1].owner?.anchor == "a1")
    }
    @Test func readinessRefusalsParseRetryableAndRetryAfterSecondsWithoutRetryAfterMs() {
        for (code, expected) in [
            ("not_ready", MlsGroupError.notReady(retryable: true, retryAfterSeconds: 2)),
            ("policy_not_ready", MlsGroupError.policyNotReady(retryable: true, retryAfterSeconds: 2)),
            ("catch_up_running", MlsGroupError.catchUpRunning(retryable: true, retryAfterSeconds: 2)),
        ] {
            let frame = CoreFailure(code: 3, response: json(#"{"reason_code":"\#(code)","retry_after_ms":null,"details":{"detail":"waiting","retryable":true,"retry_after_s":2}}"#))
            let mapped = MlsGroupParsing.error(frame)
            #expect(mapped == expected)
            #expect(mapped.isReadinessRefusal == true)
            #expect(mapped.isRetryableReadiness == true)
            #expect(mapped.retryAfterSeconds == 2)
        }
    }
    @Test func queuedEditReactAndMutationRefusedEventParseCleanly() {
        let queuedEdit = MlsGroupParsing.editOutcome(json(#"{"post_id":"p1","state":"queued","params":{"reason":"catching_up"}}"#))
        #expect(queuedEdit?.postID == "p1" && queuedEdit?.queued == true)

        let queuedReact = MlsGroupParsing.reactOutcome(json(#"{"post_id":"p1","state":"queued","params":{"reason":"catching_up"}}"#), fallbackToken: "👍", fallbackRemove: false)
        #expect(queuedReact?.postID == "p1" && queuedReact?.token == "👍" && queuedReact?.queued == true)

        let refused = MlsGroupParsing.event(json(#"{"seq":42,"group_id":"g","kind":"mutation_refused","body":{"post_id":"p1","operation_id":"op-1","reason":"edit_conflict"}}"#))
        #expect(refused == .mutationRefused(groupID: "g", seq: 42, postID: "p1", operationID: "op-1", reason: "edit_conflict"))
    }

    @Test func memberDeviceIDsAndJoinRequestDeviceFieldsParseAndRedactSecretIDs() {
        let member = MlsGroupParsing.member(json(#"{"anchor":"a-me","display":"Alice","role":"owner","ai_flag":false,"devices":["dev-ios","dev-desk"],"is_me":true}"#))
        #expect(member?.devices == 2)
        #expect(member?.deviceIDs == ["dev-ios", "dev-desk"])

        let withLabel = MlsGroupParsing.joinRequest(json(#"{"request_id":"req-secret","anchor":"anchor-secret","display":"Alice","device_label":"Workstation","device_id":"dev-secret","ai_flag":false,"requested_at":100,"expires_at":200}"#))
        #expect(withLabel?.deviceLabel == "Workstation")
        #expect(withLabel?.deviceID == "dev-secret")
        let mirrored = String(reflecting: withLabel!)
        #expect(!mirrored.contains("req-secret"))
        #expect(!mirrored.contains("anchor-secret"))
        #expect(!mirrored.contains("dev-secret"))

        // Negative control: whitespace-only device_label parses as nil.
        let blankLabel = MlsGroupParsing.joinRequest(json(#"{"request_id":"req-2","anchor":"a2","display":"Bob","device_label":"   ","ai_flag":false}"#))
        #expect(blankLabel?.deviceLabel == nil)
        #expect(blankLabel?.deviceID == nil)
    }

    @Test func attachmentAndSealedErrorsMapCleanly() throws {
        func sealed(_ text: String) throws -> SecretBytes {
            let data = Data(text.utf8)
            return try data.withUnsafeBytes { try SecretBytes(copying: $0) }
        }

        #expect(MlsGroupParsing.error(code: "authority_unavailable") == .offline)
        #expect(MlsGroupParsing.error(code: "stream_closed") == .offline)
        #expect(MlsGroupParsing.error(code: "file_too_large", details: json(#"{"max_bytes":4096}"#)) == .attachmentTooLarge(maxBytes: 4096))

        let sealedAuthority = CoreFailure(code: 1, effect: .refused, response: nil, sealedResponse: try sealed(#"{"code":1,"response":{"ok":false,"error":{"code":"authority_unavailable"}}}"#))
        #expect(MlsGroupParsing.error(sealedAuthority) == .offline)

        let sealedTooLarge = CoreFailure(code: 1, effect: .refused, response: nil, sealedResponse: try sealed(#"{"code":1,"response":{"ok":false,"error":{"code":"file_too_large","details":{"max_bytes":8192}}}}"#))
        #expect(MlsGroupParsing.error(sealedTooLarge) == .attachmentTooLarge(maxBytes: 8192))

        let sealedUnknown = CoreFailure(code: 1, effect: .refused, response: nil, sealedResponse: try sealed(#"{"code":1,"response":{"ok":false,"error":{"code":"custom_attachment_error"}}}"#))
        #expect(MlsGroupParsing.error(sealedUnknown) == .generic("custom_attachment_error"))

        // Transport-level failures without a named error code still surface as .offline.
        #expect(MlsGroupParsing.error(CoreFailure(code: CoreErrorCode.transportUnavailable.rawValue)) == .offline)
    }

    @Test func groupInfoListAndSendDecodeResilientlyWhenQuotaIsOmittedNullEmptyOrLegacy() throws {
        // group.info without "quota" field at all (new Core payload).
        let omitted = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-omitted","name":"Alpha","tier":1000,"members":5,"leaves":5,"agents":0,"approval":true,"my_role":"owner","host_node":"node.example","push":"all","privacy_delay":{"send_after":9000},"last_log_seq":12,"warnings":[],"last_activity_at":1700}"#)))
        #expect(omitted.groupID == "g-omitted" && omitted.name == "Alpha" && omitted.myRole == .owner)
        #expect(omitted.postQuota == nil && omitted.commitQuota == nil)
        #expect(omitted.privacyDelay == .waiting(sendAfter: 9000))

        // group.info with explicit "quota": null.
        let nullQuota = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-null","name":"Beta","quota":null,"my_role":"member","members":4}"#)))
        #expect(nullQuota.groupID == "g-null" && nullQuota.name == "Beta" && nullQuota.members == 4)
        #expect(nullQuota.postQuota == nil && nullQuota.commitQuota == nil)

        // group.info with empty / null-member / malformed quota shapes.
        let emptyQuota = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-empty","name":"Gamma","quota":{}}"#)))
        #expect(emptyQuota.postQuota == nil && emptyQuota.commitQuota == nil)

        let nullFields = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-null-fields","name":"Delta","quota":{"post":null,"commit":null}}"#)))
        #expect(nullFields.postQuota == nil && nullFields.commitQuota == nil)

        let emptyObjects = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-empty-obj","name":"Epsilon","quota":{"post":{},"commit":{}}}"#)))
        #expect(emptyObjects.postQuota == nil && emptyObjects.commitQuota == nil)

        let wrongType = try #require(MlsGroupParsing.info(json(#"{"group_id":"g-bad-type","name":"Zeta","quota":"unexpected"}"#)))
        #expect(wrongType.postQuota == nil && wrongType.commitQuota == nil)

        // group.list mixing omitted, null, empty, and legacy quota rows.
        let page = MlsGroupParsing.list(json(#"""
        {"groups":[
          {"group_id":"g1","name":"Omitted","members":2},
          {"group_id":"g2","name":"NullQuota","members":3,"quota":null},
          {"group_id":"g3","name":"EmptyQuota","members":4,"quota":{}},
          {"group_id":"g4","name":"LegacyQuota","members":5,"quota":{"post":{"limit":500,"remaining":60,"first_day":true,"resets_at":999},"commit":{"limit":20,"remaining":2,"first_day":false}}}
        ]}
        """#))
        #expect(page.groups.map(\.groupID) == ["g1", "g2", "g3", "g4"])
        #expect(page.groups[0].postQuota == nil && page.groups[0].commitQuota == nil)
        #expect(page.groups[1].postQuota == nil && page.groups[1].commitQuota == nil)
        #expect(page.groups[2].postQuota == nil && page.groups[2].commitQuota == nil)
        #expect(page.groups[3].postQuota == MlsQuota(limit: 500, remaining: 60, firstDay: true, resetsAt: 999))
        #expect(page.groups[3].commitQuota == MlsQuota(limit: 20, remaining: 2, firstDay: false))

        // group.send with rate_limited and omitted, null, empty, reset-only, or legacy params.
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p1","state":"rate_limited"}"#))?.state == .rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false)))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p2","state":"rate_limited","params":null}"#))?.state == .rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false)))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p3","state":"rate_limited","params":{}}"#))?.state == .rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false)))
        #expect(MlsGroupParsing.send(json(#"{"post_id":"p4","state":"rate_limited","params":{"resets_at":42000}}"#))?.state == .rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false, resetsAt: 42_000)))
        #expect(MlsGroupParsing.postState(json(#""rate_limited""#), params: json(#"{"resets_at":42000}"#)) == .rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false, resetsAt: 42_000)))
        #expect(MlsGroupParsing.postState(json(#""rate_limited""#), params: nil) == .rateLimited(nil))
    }

    @Test func cardPostsParseSurfaceRefAndSurfaceIDAcrossHistoryAndEventsAndNeverMapToMedia() throws {
        let author = #"{"anchor":"a-agent","display":"Nova","ai_flag":true,"is_me":false}"#
        let oversized = String(repeating: "r", count: 513)
        let rawCardBody = #"{\"surfaceId\":\"qa_form_1\",\"catalogId\":\"urn:ramflux:catalog:rf-card:1.0\",\"fallbackText\":\"Incident Form\"}"#
        let page = MlsGroupParsing.history(json(#"""
        {"posts":[
          {"log_seq":1,"post_id":"c-valid","author":\#(author),"appended_at":1735000001000,"kind":"card","body":"\#(rawCardBody)","surface_ref":"surf-ref-1","surface_id":"qa_form_1","state":"sent"},
          {"log_seq":2,"post_id":"c-null","author":\#(author),"appended_at":1735000002000,"kind":"card","body":"{\"broken\":true","surface_ref":null,"surface_id":null,"state":"sent"},
          {"log_seq":3,"post_id":"c-empty","author":\#(author),"appended_at":1735000003000,"kind":"card","body":"{}","surface_ref":"","surface_id":"","state":"sent"},
          {"log_seq":4,"post_id":"c-whitespace","author":\#(author),"appended_at":1735000004000,"kind":"card","body":"{}","surface_ref":"   \n\t ","surface_id":"  ","state":"sent"},
          {"log_seq":5,"post_id":"c-omitted","author":\#(author),"appended_at":1735000005000,"kind":"card","body":"{}","state":"sent"},
          {"log_seq":6,"post_id":"c-oversized","author":\#(author),"appended_at":1735000006000,"kind":"card","body":"{}","surface_ref":"\#(oversized)","surface_id":"\#(oversized)","state":"sent"},
          {"log_seq":7,"post_id":"a-media","author":\#(author),"appended_at":1735000007000,"kind":"attachment","body":{"caption":"Specs"},"state":"sent"}
        ],"floor_log_seq":1,"last_log_seq":7,"more":false}
        """#))

        #expect(page.posts.count == 7)
        #expect(page.posts[0].kind == .card)
        #expect(page.posts[0].body == .card(surfaceRef: "surf-ref-1", surfaceID: "qa_form_1"))
        #expect(page.posts[1].body == .card(surfaceRef: nil, surfaceID: nil))
        #expect(page.posts[2].body == .card(surfaceRef: nil, surfaceID: nil))
        #expect(page.posts[3].body == .card(surfaceRef: nil, surfaceID: nil))
        #expect(page.posts[4].body == .card(surfaceRef: nil, surfaceID: nil))
        #expect(page.posts[5].body == .card(surfaceRef: nil, surfaceID: nil))
        // Negative control: attachment rows still map to `.media(caption:)`, whereas none of the `.card` rows do.
        #expect(page.posts[6].kind == .attachment)
        #expect(page.posts[6].body == .media(caption: "Specs"))
        for post in page.posts.prefix(6) {
            if case .media = post.body { Issue.record("card post \(post.postID) must never map to .media") }
            #expect(!String(describing: post.body).contains("Incident Form"))
            #expect(!String(describing: post.body).contains("surf-ref-1"))
        }

        // Live `group.event` nested `post` frame with present `surface_ref` and `surface_id`.
        if case .post(let group, let seq, _, let post) = MlsGroupParsing.event(json(#"{"seq":50,"at":1735000010000,"group_id":"g1","kind":"post","post":{"log_seq":10,"post_id":"evt-card-1","author":\#(author),"appended_at":1735000010000,"kind":"card","body":"{}","surface_ref":"surf-evt-1","surface_id":"qa_chart_1","state":"sent"}}"#)) {
            #expect(group == "g1" && seq == 50 && post.kind == .card)
            #expect(post.body == .card(surfaceRef: "surf-evt-1", surfaceID: "qa_chart_1"))
        } else {
            Issue.record("expected nested card post event")
        }

        // Live `group.event` nested `post` frame with null `surface_ref`.
        if case .post(_, _, _, let post) = MlsGroupParsing.event(json(#"{"seq":51,"at":1735000011000,"group_id":"g1","kind":"post","post":{"log_seq":11,"post_id":"evt-card-null","author":\#(author),"appended_at":1735000011000,"kind":"card","body":"{}","surface_ref":null,"surface_id":null,"state":"sent"}}"#)) {
            #expect(post.kind == .card)
            #expect(post.body == .card(surfaceRef: nil, surfaceID: nil))
        } else {
            Issue.record("expected nested null-ref card post event")
        }

        // Flattened `group.event` `post` frame with `post_kind == "card"`.
        if case .post(_, _, _, let post) = MlsGroupParsing.event(json(#"{"seq":52,"at":1735000012000,"group_id":"g1","kind":"post","post_kind":"card","log_seq":12,"post_id":"evt-card-flat","author":\#(author),"body":"{}","surface_ref":"surf-flat-1","surface_id":"qa_flat_1","state":"sent"}"#)) {
            #expect(post.kind == .card)
            #expect(post.body == .card(surfaceRef: "surf-flat-1", surfaceID: "qa_flat_1"))
        } else {
            Issue.record("expected flattened card post event")
        }

        // Timeline store upgrades an unprojected card slot when a projected `surface_ref` arrives, while deletions still win.
        var store = MlsTimelineStore()
        store.groupID = "g1"
        let agent = MlsAuthor(anchor: "a-agent", display: "Nova", aiFlag: true, isMe: false)
        store.insert(MlsPost(logSeq: 20, postID: "heal-1", author: agent, appendedAt: 1735000020000, kind: .card, body: .card(surfaceRef: nil, surfaceID: nil)))
        #expect(store.posts[20]?.body == .card(surfaceRef: nil, surfaceID: nil))
        store.insert(MlsPost(logSeq: 20, postID: "heal-1", author: agent, appendedAt: 1735000020000, kind: .card, body: .card(surfaceRef: "surf-healed", surfaceID: "s20")))
        #expect(store.posts[20]?.body == .card(surfaceRef: "surf-healed", surfaceID: "s20"))
        store.insert(MlsPost(logSeq: 20, postID: "heal-1", author: agent, appendedAt: 1735000020000, kind: .card, body: .card(surfaceRef: nil, surfaceID: nil), state: .deleted))
        #expect(store.posts[20]?.state == .deleted)
    }

    @Test func attachmentPostsParseJsonStringAndObjectCaptionsAcrossHistoryEventsAndLastPost() throws {
        let author = #"{"anchor":"a-peer","display":"Desktop","ai_flag":false,"is_me":false}"#
        let oversized = String(repeating: "c", count: 70_000)
        let page = MlsGroupParsing.history(json(#"""
        {"posts":[
          {"log_seq":254,"post_id":"p-png","author":\#(author),"appended_at":1798237992000,"kind":"attachment","body":"R15-MLS-PNG-CAP-1798237992","attachments":[{"attachment_id":"att-png","name":"shot.png","mime":"image/png","size":2048,"width":640,"height":480}],"state":"sent"},
          {"log_seq":255,"post_id":"p-mp4","author":\#(author),"appended_at":1798237993000,"kind":"attachment","body":"R15-MLS-MP4-CAP-1798237992","attachments":[{"attachment_id":"att-mp4","name":"clip.mp4","mime":"video/mp4","size":8192,"duration_ms":4000}],"state":"sent"},
          {"log_seq":256,"post_id":"p-obj-cap","author":\#(author),"appended_at":1798237994000,"kind":"attachment","body":{"caption":"Object caption"},"attachments":[{"attachment_id":"att-pdf","name":"doc.pdf","mime":"application/pdf","size":1024}],"state":"sent"},
          {"log_seq":257,"post_id":"p-obj-txt","author":\#(author),"appended_at":1798237995000,"kind":"attachment","body":{"text":"Object text"},"attachments":[{"attachment_id":"att-pdf2","name":"doc2.pdf","mime":"application/pdf","size":1024}],"state":"sent"},
          {"log_seq":258,"post_id":"p-long","author":\#(author),"appended_at":1798237996000,"kind":"attachment","body":"\#(oversized)","attachments":[{"attachment_id":"att-long","name":"big.png","mime":"image/png","size":512}],"state":"sent"},
          {"log_seq":259,"post_id":"p-empty-str","author":\#(author),"appended_at":1798237997000,"kind":"attachment","body":"","attachments":[{"attachment_id":"att-nocap1","name":"nocap.png","mime":"image/png","size":512}],"state":"sent"},
          {"log_seq":260,"post_id":"p-empty-obj","author":\#(author),"appended_at":1798237998000,"kind":"attachment","body":{"caption":"","text":""},"attachments":[{"attachment_id":"att-nocap2","name":"nocap.pdf","mime":"application/pdf","size":512}],"state":"sent"},
          {"log_seq":261,"post_id":"p-null","author":\#(author),"appended_at":1798237999000,"kind":"attachment","body":null,"attachments":[{"attachment_id":"att-nocap3","name":"nocap3.pdf","mime":"application/pdf","size":512}],"state":"sent"}
        ],"floor_log_seq":254,"last_log_seq":261,"more":false}
        """#))

        #expect(page.posts.count == 8)
        // Positive controls: JSON-string body, object caption/text, and maxText bound.
        #expect(page.posts[0].body == .media(caption: "R15-MLS-PNG-CAP-1798237992"))
        #expect(page.posts[1].body == .media(caption: "R15-MLS-MP4-CAP-1798237992"))
        #expect(page.posts[2].body == .media(caption: "Object caption"))
        #expect(page.posts[3].body == .media(caption: "Object text"))
        if case .media(let clipped?) = page.posts[4].body {
            #expect(clipped.count == 65_536)
        } else {
            Issue.record("Expected bounded maxText caption on p-long")
        }
        // Negative controls: empty string, empty object fields, and null body never produce an empty-string caption.
        #expect(page.posts[5].body == .media(caption: nil))
        #expect(page.posts[6].body == .media(caption: nil))
        #expect(page.posts[7].body == .media(caption: nil))

        // Live `group.event` nested & flattened `post` frames + `post_edited` caption frame.
        if case .post(_, _, _, let liveNested) = MlsGroupParsing.event(json(#"{"seq":70,"at":1798238000000,"group_id":"g1","kind":"post","post":{"log_seq":262,"post_id":"evt-att-1","author":\#(author),"appended_at":1798238000000,"kind":"attachment","body":"Live PNG caption","attachments":[{"attachment_id":"att-live","name":"live.png","mime":"image/png","size":1024}],"state":"sent"}}"#)) {
            #expect(liveNested.kind == .attachment)
            #expect(liveNested.body == .media(caption: "Live PNG caption"))
        } else {
            Issue.record("Expected nested attachment post event")
        }

        if case .post(_, _, _, let liveFlatEmpty) = MlsGroupParsing.event(json(#"{"seq":71,"at":1798238001000,"group_id":"g1","kind":"post","post_kind":"attachment","log_seq":263,"post_id":"evt-att-empty","author":\#(author),"body":"","attachments":[{"attachment_id":"att-live2","name":"live2.png","mime":"image/png","size":1024}],"state":"sent"}"#)) {
            #expect(liveFlatEmpty.kind == .attachment)
            #expect(liveFlatEmpty.body == .media(caption: nil))
        } else {
            Issue.record("Expected flattened empty-caption attachment post event")
        }

        if case .postEdited(_, _, let editedID, let editedText, let rev, _, _) = MlsGroupParsing.event(json(#"{"seq":72,"group_id":"g1","kind":"post_edited","body":{"post_id":"evt-att-1","caption":"Updated PNG caption","revision":2,"edited_at":1798238002000,"log_seq":264}}"#)) {
            #expect(editedID == "evt-att-1" && editedText == "Updated PNG caption" && rev == 2)
        } else {
            Issue.record("Expected post_edited caption event")
        }

        // `last_post` snippet falls back to non-empty `body` on attachment rows, and stays nil when empty.
        let infoWithBodySnippet = try #require(MlsGroupParsing.info(json(#"{"group_id":"g1","name":"QA","last_post":{"log_seq":254,"kind":"attachment","author":\#(author),"body":"R15-MLS-PNG-CAP-1798237992","appended_at":1798237992000}}"#)))
        #expect(infoWithBodySnippet.lastPost?.snippet == "R15-MLS-PNG-CAP-1798237992")

        let infoEmptyBodySnippet = try #require(MlsGroupParsing.info(json(#"{"group_id":"g1","name":"QA","last_post":{"log_seq":259,"kind":"attachment","author":\#(author),"body":"","appended_at":1798237997000}}"#)))
        #expect(infoEmptyBodySnippet.lastPost?.snippet == nil)
    }
}
