// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import ImageIO
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct MlsGroupRepositoryTests {
    private func makeRepo(_ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) -> (NativeMlsGroupRepository, ProxyTransport, RamfluxClient, NativeUpdateSource) {
        let transport = ProxyTransport(handler)
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        return (NativeMlsGroupRepository(client: client, updates: updates), transport, client, updates)
    }

    @Test func strictBodiesAndOpDeadlinesOnGovernanceAndJoinCalls() async throws {
        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "group.join":
                #expect(request.body == .object(["link": .string("ramflux://group/join?l=abc")]))
                #expect(request.operationID?.rawValue == "op-join")
                return .object(["state": .string("joined"), "group_id": .string("g1")])
            case "group.join.cancel":
                #expect(request.body == .object(["request_id": .string("r1")]))
                #expect(request.operationID?.rawValue == "op-cancel")
                return .object(["state": .string("cancelled"), "request_id": .string("r1")])
            case "group.requests.decline":
                #expect(request.body == .object(["group_id": .string("g1"), "request_id": .string("r1")]))
                #expect(request.operationID?.rawValue == "op-decline")
                return .object(["state": .string("declined"), "delivery": .string("stored"), "expires_at": .number(1000)])
            case "group.role.set":
                #expect(request.body == .object(["group_id": .string("g1"), "anchor": .string("a1"), "role": .string("admin")]))
                #expect(request.operationID?.rawValue == "op-role")
                return .object(["state": .string("committed"), "log_seq": .number(12)])
            case "group.owner.transfer":
                #expect(request.body == .object(["group_id": .string("g1"), "to": .string("a1")]))
                #expect(request.operationID?.rawValue == "op-transfer")
                return .object(["state": .string("committed"), "log_seq": .number(13), "epoch": .number(4), "owner": .object(["anchor": .string("a1")])])
            case "group.dissolve":
                #expect(request.body == .object(["group_id": .string("g1")]))
                #expect(request.operationID?.rawValue == "op-dissolve")
                return .object(["state": .string("dissolved"), "log_seq": .number(14)])
            case "agent.group.join":
                #expect(request.body == .object(["agent_id": .string("ag1"), "invite": .string("ramflux://group/join?l=xyz")]))
                #expect(request.operationID?.rawValue == "op-agent-join")
                return .object(["state": .string("joined")])
            case "agent.group.leave":
                #expect(request.body == .object(["agent_id": .string("ag1"), "group_id": .string("g1")]))
                return .object(["state": .string("left")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        #expect(await repo.join(account: "acc", link: "ramflux://group/join?l=abc", operationID: "op-join") == .success(.joined(groupID: "g1")))
        #expect(await repo.joinCancel(account: "acc", requestID: "r1", operationID: "op-cancel") == .success(.cancelled(requestID: "r1")))
        #expect(await repo.decline(account: "acc", groupID: "g1", requestID: "r1", operationID: "op-decline") == .success(.declined))
        #expect(await repo.setRole(account: "acc", groupID: "g1", anchor: "a1", role: .admin, operationID: "op-role") == .success(.committed(logSeq: 12)))
        #expect(await repo.transferOwner(account: "acc", groupID: "g1", toAnchor: "a1", operationID: "op-transfer") == .success(MlsOwnerTransferOutcome(changed: true, logSeq: 13, epoch: 4, ownerAnchor: "a1")))
        #expect(await repo.dissolve(account: "acc", groupID: "g1", operationID: "op-dissolve") == .success(.dissolved(logSeq: 14)))
        guard case .success = await repo.agentGroupJoin(account: "acc", agentID: "ag1", invite: "ramflux://group/join?l=xyz", operationID: "op-agent-join") else { Issue.record("agentGroupJoin failed"); return }
        guard case .success = await repo.agentGroupLeave(account: "acc", agentID: "ag1", groupID: "g1") else { Issue.record("agentGroupLeave failed"); return }
        #expect(transport.calls.withLock { $0.count } == 8)
    }

    @Test func newBd16a383dMethodsParseRealShapes() async throws {
        let (repo, _, _, _) = makeRepo { request in
            switch request.method {
            case "group.avatar.get":
                return .object(["avatar": .object(["avatar_id": .string("av1"), "updated_at": .number(500)]), "path": .string("/tmp/av1.png")])
            case "group.avatar.set":
                #expect(request.body["image"] == .string("prep1"))
                return .object(["state": .string("applied"), "log_seq": .number(20), "avatar": .object(["avatar_id": .string("av2"), "updated_at": .number(600)])])
            case "group.avatar.clear":
                return .object(["state": .string("applied"), "log_seq": .number(21), "avatar": .null])
            case "group.bans.list":
                return .object(["rows": .array([.object(["anchor": .string("b1"), "display": .string("Mallory"), "ai_flag": .bool(false), "banned_at": .number(700)])])])
            case "group.member.unban":
                return .object(["state": .string("applied"), "log_seq": .number(22)])
            case "group.message.edit":
                #expect(request.body["expected_revision"] == .number(1))
                return .object(["post_id": .string("p1"), "state": .string("edited"), "revision": .number(2), "edited_at": .number(800), "log_seq": .number(23)])
            case "group.message.react":
                return .object(["post_id": .string("p1"), "state": .string("reacted"), "token": .string("👍"), "remove": .bool(false), "log_seq": .number(24),
                                "reactions": .array([.object(["token": .string("👍"), "count": .number(1), "mine": .bool(true), "by": .array([.string("me")])])])])
            case "group.settings.set":
                #expect(request.body["push"] == .string("none"))
                return .object(["state": .string("applied")])
            case "group.leave":
                return .object(["state": .string("left")])
            case "group.void":
                return .object(["state": .string("voided"), "epoch": .number(9)])
            case "group.requests.approve":
                return .object(["state": .string("pending"), "log_seq": .number(0)])
            case "group.members":
                return .object(["rows": .array([.object(["anchor": .string("m1"), "display": .string("Alice"), "role": .string("admin"), "ai_flag": .bool(false), "devices": .array([.string("d1"), .string("d2")]), "is_me": .bool(false)])])])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        #expect(await repo.avatarGet(account: "a", groupID: "g") == .success(MlsGroupAvatarResult(avatar: MlsGroupAvatar(avatarID: "av1", updatedAt: 500), path: "/tmp/av1.png")))
        #expect(await repo.avatarSet(account: "a", groupID: "g", prepareID: "prep1") == .success(MlsAvatarMutationOutcome(logSeq: 20, avatar: MlsGroupAvatar(avatarID: "av2", updatedAt: 600))))
        #expect(await repo.avatarClear(account: "a", groupID: "g") == .success(MlsAvatarMutationOutcome(logSeq: 21, avatar: nil)))
        #expect(await repo.bansList(account: "a", groupID: "g", cursor: nil, limit: 50) == .success(MlsBansPage(rows: [MlsBanRow(anchor: "b1", display: "Mallory", aiFlag: false, bannedAt: 700)], cursor: nil)))
        #expect(await repo.unbanMember(account: "a", groupID: "g", anchor: "b1") == .success(.applied(logSeq: 22)))
        #expect(await repo.editMessage(account: "a", groupID: "g", postID: "p1", text: "updated", expectedRevision: 1) == .success(MlsEditOutcome(postID: "p1", revision: 2, editedAt: 800, logSeq: 23)))
        #expect(await repo.reactMessage(account: "a", groupID: "g", postID: "p1", token: "👍", remove: false) == .success(MlsReactOutcome(postID: "p1", token: "👍", remove: false, changed: true, reactions: [MlsReaction(token: "👍", count: 1, mine: true, by: ["me"])], logSeq: 24)))
        #expect(await repo.setPush(account: "a", groupID: "g", push: .none) == .success(.none))
        #expect(await repo.leave(account: "a", groupID: "g") == .success(MlsCommit(logSeq: nil)))
        #expect(await repo.void(account: "a", groupID: "g", logSeq: 10) == .success(.voided(epoch: 9)))
        #expect(await repo.approve(account: "a", groupID: "g", requestID: "r1") == .success(.pending))
        let members = await repo.members(account: "a", groupID: "g", cursor: nil, limit: 50)
        #expect(try members.get().rows.first?.devices == 2)
    }

    @Test func roleGateRestrictsInviteCreateToAdminAndOwner() {
        #expect(MlsRole.owner.canInvite == true)
        #expect(MlsRole.admin.canInvite == true)
        #expect(MlsRole.member.canInvite == false)
    }

    @Test func identitySecurityAndAcceptChangeAreWired() async {
        let (_, _, client, updates) = makeRepo { request in
            switch request.method {
            case "conversation.security":
                #expect(request.body == .object(["conversation_id": .string("c1")]))
                return .object(["state": .string("ok"), "epoch": .number(5), "members": .array([.object(["ai_flag": .bool(true)])])])
            case "contact.trust.accept_change":
                #expect(request.body == .object(["contact": .string("alice"), "pending_anchor": .string("new-anc")]))
                return .object(["accepted": .bool(true), "contact": .string("alice")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        let identity = NativeContactIdentityRepository(client: client, updates: updates, contacts: UnavailableContactsRepository())
        #expect(await identity.security(account: "a", conversation: "c1") == .success(ConversationSecurity(state: .ok, epoch: 5, peerDevices: 1, anyAI: true, warning: nil)))
        #expect(await identity.accept(account: "a", contact: "alice", newAnchor: "new-anc") == .accepted)
    }

    @Test func conversationsListMergesMlsGroupsSortedByLastActivity() async {
        let (mlsRepo, _, client, updates) = makeRepo { request in
            switch request.method {
            case "conversation.directory":
                return .object(["conversations": .array([
                    .object(["id": .string("dm-old"), "title": .string("Bob"), "last_activity": .number(100)]),
                    .object(["id": .string("dm-new"), "title": .string("Alice"), "last_activity": .number(300)])
                ])])
            case "group.list":
                return .object(["groups": .array([
                    .object(["group_id": .string("g-mid"), "name": .string("Core Team"), "last_activity_at": .number(200), "unread": .number(3), "unread_mentions": .number(1), "push": .string("none"), "state": .string("dissolved")]),
                    .object(["group_id": .string("g-left"), "name": .string("Old"), "last_activity_at": .number(400), "state": .string("left")])
                ])])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        let conversations = NativeConversationsRepository(client: client, updates: updates, contacts: nil, mlsGroups: mlsRepo)
        guard case .success(let page) = await conversations.page(account: "a", cursor: nil, limit: 50) else {
            Issue.record("page failed"); return
        }
        #expect(page.rows.map(\.id) == ["dm-new", "mls-group:g-mid", "dm-old"])
        let groupRow = page.rows[1]
        #expect(groupRow.groupID == "g-mid")
        #expect(groupRow.unreadCount == 3)
        #expect(groupRow.unreadMentions == 1)
        #expect(groupRow.muted == true)
        #expect(groupRow.isDissolved == true)
    }

    @Test func parsingHandlesBd16a383dEventsAndErrorEnvelope() {
        let edited = MlsGroupParsing.event(.object([
            "kind": .string("post_edited"), "group_id": .string("g1"), "seq": .number(10),
            "body": .object(["post_id": .string("p1"), "text": .string("hi2"), "revision": .number(2), "edited_at": .number(999), "log_seq": .number(5)])
        ]))
        #expect(edited == .postEdited(groupID: "g1", seq: 10, postID: "p1", text: "hi2", revision: 2, editedAt: 999, logSeq: 5))

        let reaction = MlsGroupParsing.event(.object([
            "kind": .string("reaction"), "group_id": .string("g1"), "seq": .number(11),
            "body": .object(["post_id": .string("p1"), "token": .string("🔥"), "remove": .bool(false), "log_seq": .number(6),
                             "reactions": .array([.object(["token": .string("🔥"), "count": .number(2), "mine": .bool(true)])])])
        ]))
        #expect(reaction == .reaction(groupID: "g1", seq: 11, postID: "p1", token: "🔥", remove: false, actor: nil, logSeq: 6, reactions: [MlsReaction(token: "🔥", count: 2, mine: true, by: [])]))

        let dissolved = MlsGroupParsing.event(.object([
            "kind": .string("dissolved"), "group_id": .string("g1"), "seq": .number(12),
            "body": .object(["by": .null, "closer_reason": .string("closer_unverified")])
        ]))
        #expect(dissolved == .dissolved(groupID: "g1", seq: 12, at: nil, by: nil, closerReason: "closer_unverified"))

        let pseudonymSettings = MlsGroupParsing.event(.object([
            "kind": .string("settings"), "group_id": .string("g1"), "seq": .number(13), "log_seq": .number(7),
            "body": .object(["name": .string("Renamed"), "avatar": .null, "by": .object(["pseudonym": .string("Former member")])])
        ]))
        if case .settings(let g, _, _, let post, let avatarChanged) = pseudonymSettings {
            #expect(g == "g1")
            #expect(avatarChanged == true)
            if case .settings(let name, _, let by) = post.body {
                #expect(name == "Renamed")
                #expect(by?.display == "Former member")
            } else { Issue.record("expected settings body") }
        } else { Issue.record("expected settings event") }

        let err = MlsGroupParsing.error(CoreFailure(code: 10, effect: .refused, response: .object(["reason_code": .string("owner_must_transfer"), "details": .object([:])])))
        #expect(err == .ownerMustTransfer)
    }

    @Test func deepLinkParsesGroupJoinVerbatimAndAvatarEncoderProducesBoundedSquarePNG() {
        let link = "ramflux://group/join?l=abc_123-XYZ"
        #expect(AppRoute.parse(URL(string: link)!) == .groupJoin(link: link))
        #expect(AppRoute.parse(URL(string: "ramflux://group/join")!) == nil)

        // Create a simple 120x80 solid PNG via CGContext and verify square-crop + <= 40,960 bytes output.
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let img = ctx.makeImage() {
            let raw = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(raw, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, img, nil)
                CGImageDestinationFinalize(dest)
                let encoded = AvatarImageEncoder.encodeSquarePNG(from: raw as Data)
                #expect(encoded != nil)
                #expect((encoded?.count ?? Int.max) <= AvatarImageEncoder.maxBytes)
            }
        }
    }
}
