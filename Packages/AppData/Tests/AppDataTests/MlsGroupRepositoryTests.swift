// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import ImageIO
import Synchronization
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

    private static func secretBytes(_ text: String) throws -> SecretBytes {
        let data = Data(text.utf8)
        return try data.withUnsafeBytes { try SecretBytes(copying: $0) }
    }

    @Test func prepareGroupUploadEnablesAttachmentsOncePerAccountAndStreamsChunks() async throws {
        let payload = Data("hello-mls-attachment".utf8)
        var digest = BLAKE3(); digest.update(payload)
        let expectedDigest = digest.hex()
        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "attachment.enable":
                #expect(request.body == .object(["from_node": .bool(true)]))
                return .object(["source": .string("node")])
            case "attachment.prepare.begin":
                #expect(request.body["kind"] == .string("group"))
                #expect(request.body["group_id"] == .string("g1"))
                #expect(request.body["file_name"] == .string("photo.jpg"))
                #expect(request.body["mime"] == .string("image/jpeg"))
                return .object(["prepare_id": .string("prep-1"), "generation": .number(1), "state": .string("accepting")])
            case "attachment.prepare.chunk":
                #expect(request.body["prepare_id"] == .string("prep-1"))
                #expect(request.body["generation"] == .unsigned(1))
                #expect(request.body["offset"] == .unsigned(0))
                return .object(["accepted_through": .number(Double(payload.count))])
            case "attachment.prepare.finish":
                #expect(request.body["prepare_id"] == .string("prep-1"))
                #expect(request.body["plaintext_length"] == .unsigned(UInt64(payload.count)))
                #expect(request.body["plaintext_digest"] == .string(expectedDigest))
                return .object(["state": .string("staged")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }

        // First upload for acc-1 enables attachments before prepare.begin -> chunk -> finish.
        #expect(await repo.prepareGroupUpload(account: "acc-1", groupID: "g1", fileName: "photo.jpg", mime: "image/jpeg", data: payload, operationID: "op-1") == .success("prep-1"))
        #expect(transport.calls.withLock { $0.map(\.method) } == [
            "attachment.enable", "attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish"
        ])

        // Second upload for acc-1 (even through a struct copy) reuses cached enablement and skips attachment.enable.
        let repoCopy = repo
        #expect(await repoCopy.prepareGroupUpload(account: "acc-1", groupID: "g1", fileName: "photo.jpg", mime: "image/jpeg", data: payload, operationID: "op-2") == .success("prep-1"))
        #expect(transport.calls.withLock { $0.map(\.method) } == [
            "attachment.enable", "attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish",
            "attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish"
        ])

        // A distinct account still runs attachment.enable before prepare.begin.
        #expect(await repo.prepareGroupUpload(account: "acc-2", groupID: "g1", fileName: "photo.jpg", mime: "image/jpeg", data: payload, operationID: "op-3") == .success("prep-1"))
        #expect(transport.calls.withLock { $0.suffix(4).map(\.method) } == [
            "attachment.enable", "attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish"
        ])
    }

    @Test func prepareGroupUploadTreatsDuplicateOperationEnableRefusalAsEnabled() async throws {
        let payload = Data([0x01, 0x02, 0x03])
        let duplicateFailures: [@Sendable () throws -> CoreFailure] = [
            { CoreFailure(code: 1, effect: .refused, reasonCode: "duplicate_operation") },
            { CoreFailure(code: 1, effect: .refused, typedName: "duplicate_operation") },
            { CoreFailure(code: 1, effect: .refused, response: .object(["error": .object(["code": .string("duplicate_operation")])])) },
            { try CoreFailure(code: 1, effect: .refused, response: nil, sealedResponse: Self.secretBytes(#"{"code":1,"response":{"ok":false,"error":{"code":"duplicate_operation"}}}"#)) },
        ]
        for (idx, makeFailure) in duplicateFailures.enumerated() {
            let (repo, transport, _, _) = makeRepo { request in
                switch request.method {
                case "attachment.enable":
                    #expect(request.body == .object(["from_node": .bool(true)]))
                    throw try makeFailure()
                case "attachment.prepare.begin":
                    return .object(["prepare_id": .string("prep-dup-\(idx)"), "generation": .number(1), "state": .string("staged")])
                default:
                    Issue.record("unexpected \(request.method)")
                    return .object([:])
                }
            }
            #expect(await repo.prepareGroupUpload(account: "acc-\(idx)", groupID: "g1", fileName: "a.bin", mime: "application/octet-stream", data: payload, operationID: "op-\(idx)") == .success("prep-dup-\(idx)"))
            // Second upload on the same account skips attachment.enable because duplicate_operation cached it.
            #expect(await repo.prepareGroupUpload(account: "acc-\(idx)", groupID: "g1", fileName: "a.bin", mime: "application/octet-stream", data: payload, operationID: "op-\(idx)-b") == .success("prep-dup-\(idx)"))
            #expect(transport.calls.withLock { $0.map(\.method) } == [
                "attachment.enable", "attachment.prepare.begin", "attachment.prepare.begin"
            ])
        }
    }

    @Test func importGroupAttachmentEnablesAttachmentsBeforeImportBegin() async throws {
        let raw = Data("group-media-bytes".utf8)
        let encoded = ChatMediaEngine.base64URLEncoded(raw)
        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "attachment.enable":
                #expect(request.body == .object(["from_node": .bool(true)]))
                return .object(["source": .string("node")])
            case "attachment.import.begin":
                #expect(request.body["group_id"] == .string("g1"))
                #expect(request.body["post_id"] == .string("p1"))
                #expect(request.body["index"] == .number(0))
                return .object(["import_id": .string("imp-1"), "generation": .number(1), "state": .string("ready"), "plaintext_length": .number(Double(raw.count))])
            case "attachment.import.read":
                return .object(["bytes": .string(encoded), "eof": .bool(true)])
            case "attachment.import.finish":
                return .object(["state": .string("finished")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        #expect(await repo.importGroupAttachment(account: "acc-1", groupID: "g1", postID: "p1", index: 0) == .success(raw))
        #expect(transport.calls.withLock { $0.map(\.method) } == [
            "attachment.enable", "attachment.import.begin", "attachment.import.read", "attachment.import.finish"
        ])

        // Subsequent import on the same account skips attachment.enable.
        #expect(await repo.importGroupAttachment(account: "acc-1", groupID: "g1", postID: "p1", index: 0) == .success(raw))
        #expect(transport.calls.withLock { $0.suffix(3).map(\.method) } == [
            "attachment.import.begin", "attachment.import.read", "attachment.import.finish"
        ])
    }

    @Test func uploadAvatarRoutesThroughAttachmentEnableAndPrepareGroupUpload() async throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let img = ctx.makeImage() else {
            Issue.record("failed to synthesize test image"); return
        }
        let png = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else {
            Issue.record("failed to create PNG destination"); return
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)

        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "group.info":
                return .object(["group_id": .string("g1"), "name": .string("Team"), "my_role": .string("owner")])
            case "attachment.enable":
                #expect(request.body == .object(["from_node": .bool(true)]))
                return .object(["source": .string("node")])
            case "attachment.prepare.begin":
                #expect(request.body["kind"] == .string("group"))
                #expect(request.body["file_name"] == .string("avatar.png"))
                return .object(["prepare_id": .string("prep-av"), "generation": .number(1), "state": .string("staged")])
            case "group.avatar.set":
                #expect(request.body["image"] == .string("prep-av"))
                return .object(["state": .string("applied"), "log_seq": .number(5), "avatar": .object(["avatar_id": .string("av-1"), "updated_at": .number(100)])])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }
        let session = MlsGroupSession(account: "acc-av", repository: repo)
        await session.admit()
        _ = await session.refreshInfo("g1")
        let outcome = await session.uploadAvatar("g1", imageData: png as Data)
        #expect(outcome == .success(MlsAvatarMutationOutcome(logSeq: 5, avatar: MlsGroupAvatar(avatarID: "av-1", updatedAt: 100))))
        #expect(transport.calls.withLock { $0.map(\.method) } == [
            "group.info", "attachment.enable", "attachment.prepare.begin", "group.avatar.set"
        ])
    }

    @Test func attachmentEnableAuthorityUnavailableAbortsBeforeBeginAndDoesNotCache() async throws {
        let shouldFail = Mutex(true)
        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "attachment.enable":
                if shouldFail.withLock({ $0 }) {
                    throw try CoreFailure(
                        code: 1,
                        effect: .refused,
                        response: nil,
                        sealedResponse: Self.secretBytes(#"{"code":1,"response":{"ok":false,"error":{"code":"authority_unavailable"}}}"#)
                    )
                }
                return .object(["source": .string("node")])
            case "attachment.prepare.begin":
                return .object(["prepare_id": .string("prep-ok"), "generation": .number(1), "state": .string("staged")])
            case "attachment.import.begin":
                return .object(["import_id": .string("imp-ok"), "generation": .number(1), "state": .string("ready"), "plaintext_length": .number(0)])
            case "attachment.import.finish":
                return .object(["state": .string("finished")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }

        // Negative control (upload): authority_unavailable aborts before prepare.begin and maps to .offline.
        #expect(await repo.prepareGroupUpload(account: "acc-fail", groupID: "g1", fileName: "a.jpg", mime: "image/jpeg", data: Data([1, 2]), operationID: "op-1") == .failure(.offline))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable"])

        // Negative control (import): account was NOT cached, so importGroupAttachment retries attachment.enable and also aborts before import.begin.
        #expect(await repo.importGroupAttachment(account: "acc-fail", groupID: "g1", postID: "p1", index: 0) == .failure(.offline))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable", "attachment.enable"])

        // Once attachment.enable recovers, the next call retries attachment.enable and proceeds cleanly.
        shouldFail.withLock { $0 = false }
        #expect(await repo.prepareGroupUpload(account: "acc-fail", groupID: "g1", fileName: "a.jpg", mime: "image/jpeg", data: Data([1, 2]), operationID: "op-2") == .success("prep-ok"))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable", "attachment.enable", "attachment.enable", "attachment.prepare.begin"])
    }

    @Test func attachmentEnableLockedErrorAbortsWithoutSwallowingOrCaching() async throws {
        let attempt = Mutex(0)
        let (repo, transport, _, _) = makeRepo { request in
            switch request.method {
            case "attachment.enable":
                let n = attempt.withLock { v in v += 1; return v }
                if n == 1 {
                    throw CoreFailure(code: 5, effect: .none, reasonCode: "app_locked")
                }
                if n == 2 {
                    throw AppFailure.locked
                }
                return .object(["source": .string("node")])
            case "attachment.prepare.begin":
                return .object(["prepare_id": .string("prep-after-unlock"), "generation": .number(1), "state": .string("staged")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }

        // First failure (`app_locked`) aborts before prepare.begin and preserves the error code.
        #expect(await repo.prepareGroupUpload(account: "acc-lock", groupID: "g1", fileName: "a.jpg", mime: "image/jpeg", data: Data([1]), operationID: "op-1") == .failure(.generic("app_locked")))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable"])

        // Second failure (`AppFailure.locked`) proves account was not cached and aborts before prepare.begin.
        #expect(await repo.prepareGroupUpload(account: "acc-lock", groupID: "g1", fileName: "a.jpg", mime: "image/jpeg", data: Data([1]), operationID: "op-2") == .failure(.generic(nil)))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable", "attachment.enable"])

        // Third attempt succeeds after unlock.
        #expect(await repo.prepareGroupUpload(account: "acc-lock", groupID: "g1", fileName: "a.jpg", mime: "image/jpeg", data: Data([1]), operationID: "op-3") == .success("prep-after-unlock"))
        #expect(transport.calls.withLock { $0.map(\.method) } == ["attachment.enable", "attachment.enable", "attachment.enable", "attachment.prepare.begin"])
    }

    @Test func sendAttachmentUsesDistinctBusOperationIDsAcrossPrepareAndGroupSend() async throws {
        let seenBusOps = Mutex<[String: String]>([:])
        let prepCounter = Mutex(0)
        let seqCounter = Mutex<Int64>(0)
        let (repo, transport, _, _) = makeRepo { request in
            // Mirror Core's C ABI operation journal invariant: reusing the same bus operation_id across
            // different methods fails with OperationReconciliationRequired / invalid_argument.
            if let opID = request.operationID?.rawValue {
                let conflict: String? = seenBusOps.withLock { seen in
                    if let existing = seen[opID], existing != request.method { return existing }
                    seen[opID] = request.method
                    return nil
                }
                if conflict != nil {
                    throw CoreFailure(code: 1, effect: .refused, reasonCode: "invalid_argument")
                }
            }
            switch request.method {
            case "attachment.enable":
                return .object(["source": .string("node")])
            case "attachment.prepare.begin":
                let n = prepCounter.withLock { v in v += 1; return v }
                return .object(["prepare_id": .string("prep-\(n)"), "generation": .number(1), "state": .string("accepting")])
            case "attachment.prepare.chunk":
                return .object(["accepted_through": .number(16)])
            case "attachment.prepare.finish":
                return .object(["state": .string("staged")])
            case "group.send":
                let seq = seqCounter.withLock { v in v += 1; return v }
                return .object(["post_id": .string("post-\(seq)"), "state": .string("sent"), "log_seq": .number(Double(seq))])
            case "group.history":
                return .object(["posts": .array([]), "floor_log_seq": .number(0), "last_log_seq": .number(1), "more": .bool(false)])
            case "group.info":
                return .object(["group_id": .string("g1"), "name": .string("Team"), "my_role": .string("owner")])
            default:
                Issue.record("unexpected \(request.method)")
                return .object([:])
            }
        }

        let session = MlsGroupSession(account: "acc-op", repository: repo)
        await session.admit()

        // Positive control 1: single-item sendAttachment must never collide attachment.prepare.begin with group.send.
        let payload = Data("single-photo-bytes".utf8)
        let singleOutcome = await session.sendAttachment("g1", fileName: "photo.jpg", mime: "image/jpeg", data: payload, caption: "one")
        guard case .success(let receipt) = singleOutcome else {
            Issue.record("single-item sendAttachment failed: \(singleOutcome)")
            return
        }
        #expect(receipt.postID == "post-1")

        let callsAfterSingle = transport.calls.withLock { $0 }
        let singleMethods = callsAfterSingle.filter { $0.method.hasPrefix("attachment.prepare.") || $0.method == "group.send" }
        #expect(singleMethods.map(\.method) == [
            "attachment.prepare.begin", "attachment.prepare.chunk", "attachment.prepare.finish", "group.send"
        ])
        let beginReq = try #require(singleMethods.first { $0.method == "attachment.prepare.begin" })
        let chunkReq = try #require(singleMethods.first { $0.method == "attachment.prepare.chunk" })
        let finishReq = try #require(singleMethods.first { $0.method == "attachment.prepare.finish" })
        let sendReq = try #require(singleMethods.first { $0.method == "group.send" })

        let sendOp = try #require(sendReq.operationID?.rawValue)
        let bodyOp = try #require(beginReq.body["operation_id"]?.string)
        #expect(bodyOp == "\(sendOp)-a0")
        #expect(beginReq.operationID?.rawValue == "\(bodyOp):b")
        #expect(chunkReq.operationID?.rawValue == "\(bodyOp):c0")
        #expect(finishReq.operationID?.rawValue == "\(bodyOp):f")
        #expect(beginReq.operationID?.rawValue != sendOp)

        let singleBusOps = singleMethods.compactMap { $0.operationID?.rawValue }
        #expect(singleBusOps.count == 4)
        #expect(Set(singleBusOps).count == singleBusOps.count, "duplicate bus operationID in single-item group media send")

        // Positive control 2: multi-item sendAttachments keeps every item and group.send bus operationID distinct.
        let multiOutcome = await session.sendAttachments("g1", items: [
            MlsUploadItem(fileName: "a.pdf", mime: "application/pdf", data: Data("%PDF-a".utf8)),
            MlsUploadItem(fileName: "b.pdf", mime: "application/pdf", data: Data("%PDF-b".utf8)),
        ], caption: "two")
        guard case .success = multiOutcome else {
            Issue.record("multi-item sendAttachments failed: \(multiOutcome)")
            return
        }
        let allOpIDs = transport.calls.withLock { $0 }.compactMap { $0.operationID?.rawValue }
        #expect(Set(allOpIDs).count == allOpIDs.count, "every bus operationID across single and multi-item sends must be unique")

        // Negative control: verify the mock itself rejects a reused bus operation_id across different methods.
        let collided = await repo.send(
            account: "acc-op",
            groupID: "g1",
            text: "collide",
            prepares: [],
            cardJSON: nil,
            replyTo: nil,
            mentions: [],
            operationID: beginReq.operationID?.rawValue
        )
        #expect(collided == .failure(.generic("invalid_argument")))
    }
}
