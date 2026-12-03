// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Testing
import RamfluxCore
@testable import AppData
@Suite(.timeLimit(.minutes(1))) struct GroupsRepositoryTests {
    private static let status: JSONValue = .object(["principal_id": .string("owner"), "principal_commitment": .string("root-owner"), "device_id": .string("phone"), "local_device_authorized": .bool(true), "authority_blocked": .bool(false)])
    private static func info(role: String = "owner", state: String? = nil) -> JSONValue {
        var row: [String: JSONValue] = ["group_id": .string("g"), "name": .string("Group"), "tier": .number(1000), "members": .number(2), "my_role": .string(role), "last_log_seq": .unsigned(41)]
        if let state { row["state"] = .string(state) }
        return .object(row)
    }
    private static let members: JSONValue = .object(["rows": .array([
        .object(["anchor": .string("anchor-owner"), "display": .string("Me"), "display_source": .string("self"), "role": .string("owner"), "ai_flag": .bool(false), "devices": .array([.string("phone")]), "is_me": .bool(true)]),
        .object(["anchor": .string("anchor-peer"), "display": .string("Peer"), "display_source": .string("contact"), "role": .string("member"), "ai_flag": .bool(true), "devices": .array([.string("peer-phone")]), "is_me": .bool(false)]),
    ]), "cursor": .null])
    private func repository(_ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) -> (NativeGroupsRepository, ProxyTransport) {
        let transport = ProxyTransport(handler), client = RamfluxClient(transport: transport)
        return (NativeGroupsRepository(client: client, updates: NativeUpdateSource(client: client)), transport)
    }
    @Test func listReadsMLSInfoRowsAcrossPages() async {
        let (repository, transport) = repository { request in
            #expect(request.method == "group.list")
            if request.body["cursor"] == nil { return .object(["groups": .array([Self.info()]), "cursor": .string("next")]) }
            return .object(["groups": .array([.object(["group_id": .string("g2"), "name": .string(""), "last_log_seq": .unsigned(3)])]), "cursor": .null])
        }
        #expect(await repository.list(account: "a") == .success([GroupRecord(id: "g", name: "Group", epoch: 41, members: []), GroupRecord(id: "g2", name: nil, epoch: 3, members: [])]))
        #expect(transport.calls.withLock { $0.count } == 2)
    }
    /// The chat reads a group through its group conversation id; no SDK call is needed to name it.
    @Test func groupConversationIsTheGroupID() async {
        let (repository, transport) = repository { _ in Issue.record("no call expected"); return .object([:]) }
        #expect(await repository.conversation(account: "a", group: "g") == .success("mls-group:g"))
        #expect(GroupConversationID.group(of: "mls-group:g") == "g")
        #expect(GroupConversationID.group(of: "direct-thread") == nil)
        #expect(transport.calls.withLock { $0.isEmpty })
    }
    @Test func detailMapsAnchorsRolesAndTheOwnMember() async {
        let (repository, _) = repository { request in
            switch request.method {
            case "account.status": return Self.status
            case "group.info": return Self.info()
            case "group.members": return Self.members
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        guard case .success(let detail) = await repository.detail(account: "a", group: "g") else { Issue.record("Detail mapping failed"); return }
        #expect(detail.ownRole == "owner"); #expect(detail.canManage); #expect(detail.group.epoch == 41)
        let peer = detail.roster.first { $0.principal == "anchor-peer" }
        #expect(peer?.displayName == "Peer"); #expect(peer?.classification == .aiAgent); #expect(peer?.role == "member")
    }
    @Test func createSendsTheMLSRequestAndOpensTheGroupConversation() async {
        let (repository, _) = repository { request in
            switch request.method {
            case "account.status": return Self.status
            case "group.create":
                #expect(request.body["name"] == .string("Team")); #expect(request.body["tier"] == .number(1000)); #expect(request.body["approval"] == .bool(false))
                #expect(request.body["group_id"] == nil); #expect(request.operationID?.rawValue == "create")
                return .object(["group_id": .string("new-group"), "invite": .object(["invite_id": .string("i"), "link": .string("ramflux://group/join?l=x")])])
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        #expect(await repository.mutate(account: "a", mutation: .create(id: "local", name: "Team"), operationID: "create") == .success(GroupMutationOutcome(groupID: "new-group", waitingForOwner: false, conversationID: "mls-group:new-group")))
    }
    @Test func roleAndRemoveAddressTheMemberAnchor() async {
        let (repository, transport) = repository { request in
            switch request.method {
            case "account.status": return Self.status
            case "group.info": return Self.info()
            case "group.members": return Self.members
            case "group.role.set":
                #expect(request.body["anchor"] == .string("anchor-peer")); #expect(request.body["role"] == .string("admin"))
                return .object(["state": .string("committed"), "log_seq": .unsigned(42)])
            case "group.member.remove":
                #expect(request.body["anchor"] == .string("anchor-peer"))
                return .object(["state": .string("committed"), "log_seq": .unsigned(43)])
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        guard case .success(let detail) = await repository.detail(account: "a", group: "g"), let peer = detail.roster.first(where: { $0.principal == "anchor-peer" }) else { Issue.record("Detail mapping failed"); return }
        #expect(await repository.mutate(account: "a", mutation: .role(group: "g", epoch: 0, member: peer, role: "admin"), operationID: "role") == .success(GroupMutationOutcome(groupID: "g", waitingForOwner: false)))
        #expect(await repository.mutate(account: "a", mutation: .remove(group: "g", epoch: 0, member: peer), operationID: "remove") == .success(GroupMutationOutcome(groupID: "g", waitingForOwner: false)))
        guard let own = detail.roster.first(where: { $0.principal == "anchor-owner" }) else { Issue.record("Own row absent"); return }
        #expect(await repository.mutate(account: "a", mutation: .remove(group: "g", epoch: 0, member: own), operationID: "self") == .failure(.invalidInput))
        #expect(transport.calls.withLock { $0.filter { $0.method == "group.member.remove" }.count } == 1)
    }
    /// Rename, add and the invitation calls are gone from the SDK: refused locally as not in this build, with no call.
    @Test func removedCallsAreRefusedWithoutReachingTheSDK() async {
        let (repository, transport) = repository { request in Issue.record("unexpected \(request.method)"); return .object([:]) }
        let refusal = AppFailure.unavailableResource("groups.unavailable.build")
        #expect(await repository.mutate(account: "a", mutation: .rename(group: "g", epoch: 0, name: "New"), operationID: "rename") == .failure(refusal))
        #expect(await repository.mutate(account: "a", mutation: .add(group: "g", epoch: 0, principal: "p", root: "r"), operationID: "add") == .failure(refusal))
        #expect(await repository.invitations(account: "a") == .success([]))
        #expect(repository.unavailable(.notInThisBuild) == refusal)
        #expect(transport.calls.withLock { $0.isEmpty })
    }
    /// A paced leave (`rate_limited`) is a leave in progress, shown as "Leaving…", not an error.
    @Test func rateLimitedLeaveIsPending() async {
        let (repository, _) = repository { request in
            switch request.method {
            case "account.status": return Self.status
            case "group.info": return Self.info(role: "member")
            case "group.members": return Self.members
            case "group.leave": throw CoreFailure(code: 9, effect: .refused, reasonCode: "rate_limited")
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        // The roster says the own member is the owner; the leave check reads the role from the roster.
        let left = await repository.mutate(account: "a", mutation: .leave(group: "g", epoch: 0), operationID: "leave")
        #expect(left == .failure(.unavailableResource("groups.unavailable.transfer")))
        let (memberRepository, _) = self.repository { request in
            switch request.method {
            case "account.status": return Self.status
            case "group.info": return Self.info(role: "member")
            case "group.members": return .object(["rows": .array([.object(["anchor": .string("me"), "role": .string("member"), "is_me": .bool(true)])])])
            case "group.leave": throw CoreFailure(code: 9, effect: .refused, reasonCode: "rate_limited")
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        #expect(await memberRepository.mutate(account: "a", mutation: .leave(group: "g", epoch: 0), operationID: "leave") == .success(GroupMutationOutcome(groupID: "g", waitingForOwner: false, leaving: true)))
    }
    @Test func requestsAreAdminOnlyJoinRequests() async {
        let (repository, _) = repository { request in
            #expect(request.method == "group.requests.list")
            if request.body["group_id"] == .string("member-group") { throw CoreFailure(code: 9, effect: .refused, reasonCode: "not_admin") }
            return .object(["requests": .array([.object(["request_id": .string("r1"), "anchor": .string("x"), "requested_at": .unsigned(1_000), "expires_at": .unsigned(9_000_000)])])])
        }
        #expect(await repository.requests(account: "a", group: "g") == .success([GroupRequestRecord(id: "r1", groupID: "g", status: "pending", waitingForOwner: true, expiresAt: 9_000)]))
        #expect(await repository.requests(account: "a", group: "member-group") == .success([]))
    }
}
