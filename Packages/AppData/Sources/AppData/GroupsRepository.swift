// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import RamfluxCore
public protocol GroupsRepository: Sendable {
    func list(account: String) async -> RepositoryResult<[GroupRecord]>
    /// One page of groups whose name or id contains `query` (empty matches all).
    func page(account: String, query: String, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<GroupRecord>>
    func conversation(account: String, group: String) async -> RepositoryResult<String>
    func detail(account: String, group: String) async -> RepositoryResult<GroupDetail>
    func invitations(account: String) async -> RepositoryResult<[GroupInvitation]>
    func requests(account: String, group: String) async -> RepositoryResult<[GroupRequestRecord]>
    func pending(account: String) async -> PendingGroupMutation?
    func mutate(account: String, mutation: GroupMutation, operationID: String) async -> RepositoryResult<GroupMutationOutcome>
    func observe(account: String) async -> RepositoryObservation
    func unavailable(_ capability: GroupUnavailable) -> AppFailure
}
public struct NativeGroupsRepository: GroupsRepository {
    private let gateway: ProxyGateway
    private let updates: NativeUpdateSource
    private let creationPins = GroupCreationPins()
    private let mutations = RetainedMutation<GroupMutation, GroupMutationOutcome>()
    /// `group.list` is unpaged in the SDK; this pages its snapshot.
    private let pager = SnapshotPager<GroupRecord>()
    private let peers: PeerClassifications?
    public init(client: RamfluxClient, updates: NativeUpdateSource, contacts: (any ContactsRepository)? = nil) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client)); self.updates = updates; peers = contacts.map(PeerClassifications.init)
    }
    public func page(account: String, query: String, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<GroupRecord>> {
        let query = String(query.prefix(256))
        return await pager.page(cursor: cursor, limit: limit, read: { await self.list(account: account) }, include: { GroupRecord.matches($0, query) })
    }
    public func list(account: String) async -> RepositoryResult<[GroupRecord]> {
        do {
            // `group.list` pages by cursor (at most 200 rows a page); the snapshot pager above pages the whole list.
            var rows: [GroupRecord] = [], cursor: String?
            for _ in 0..<64 {
                var body: [String: JSONValue] = ["limit": .number(200)]
                if let cursor { body["cursor"] = .string(cursor) }
                let page = try await gateway.call(.groupList, account: account, body: .object(body))
                rows += try await ProxyGateway.mapRows(page, "groups", Self.record)
                guard let next = page["cursor"]?.string, !next.isEmpty, next != cursor else { break }
                cursor = next
            }
            guard Set(rows.map(\.id)).count == rows.count else { throw AppFailure.invalidData }; return .success(rows)
        } catch { EventDiagnostics.failed("group.list", error); return .failure(AppFailure.map(error)) }
    }
    /// Every group is an MLS group whose timeline is `group.history`, keyed by the group id itself; the chat reads it
    /// through the group conversation id (`GroupConversationID`), never through the direct-message read model.
    public func conversation(account: String, group: String) async -> RepositoryResult<String> {
        guard !group.isEmpty, group.utf8.count <= GroupConversationID.maxGroupBytes else { return .failure(.invalidInput) }
        return .success(GroupConversationID.make(group))
    }
    public func detail(account: String, group: String) async -> RepositoryResult<GroupDetail> {
        do {
            let status = try await gateway.call(.accountStatus, account: account)
            let info = try await gateway.call(.groupInfo, account: account, body: .object(["group_id": .string(group)]))
            let record = try Self.record(info); guard record.id == group else { throw AppFailure.invalidData }
            var members: [JSONValue] = [], cursor: String?
            for _ in 0..<64 {
                var body: [String: JSONValue] = ["group_id": .string(group), "limit": .number(200)]
                if let cursor { body["cursor"] = .string(cursor) }
                let page = try await gateway.call(.groupMembers, account: account, body: .object(body))
                members += try ProxyGateway.rows(page, "rows")
                guard let next = page["cursor"]?.string, !next.isEmpty, next != cursor else { break }
                cursor = next
            }
            // An MLS member is one account anchor (its devices are leaves of the same member); the anchor names the member.
            var own: String?
            let roster: [GroupMemberRecord] = try members.map { row in
                let anchor = try ProxyGateway.text(row, "anchor"), role = try ProxyGateway.text(row, "role")
                guard ["owner", "admin", "member"].contains(role) else { throw AppFailure.invalidData }
                if row["is_me"] == .bool(true) { own = anchor }
                let display = row["display"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                return GroupMemberRecord(principal: anchor, root: anchor, device: anchor, role: role, isActive: true, displayName: display,
                                         classification: row["ai_flag"] == .bool(true) ? .aiAgent : .unknown)
            }
            guard Set(roster.map(\.id)).count == roster.count else { throw AppFailure.invalidData }
            let left = info["state"]?.string.map { ["left", "removed", "dissolved"].contains($0) } ?? false
            return .success(GroupDetail(group: record, roster: roster, ownRoot: own ?? "", ownDevice: own ?? "",
                                        authorized: !left && status["local_device_authorized"] == .bool(true) && status["authority_blocked"] != .bool(true)))
        } catch { EventDiagnostics.failed("group.info", error); return .failure(AppFailure.map(error)) }
    }
    /// The SDK no longer lists invitations: joining is by invite link (`group.join`), which batch GROUP-MLS-UI brings.
    public func invitations(account: String) async -> RepositoryResult<[GroupInvitation]> { .success([]) }
    public func requests(account: String, group: String) async -> RepositoryResult<[GroupRequestRecord]> {
        do {
            let rows = try ProxyGateway.rows(await gateway.call(.groupRequestsList, account: account, body: .object(["group_id": .string(group)])), "requests").map { row in
                guard let expiry = ProxyGateway.integer(row["expires_at"]) else { throw AppFailure.invalidData }
                // Join requests wait for an admin of the group; times are milliseconds.
                return GroupRequestRecord(id: try ProxyGateway.text(row, "request_id"), groupID: group, status: "pending", waitingForOwner: true, expiresAt: expiry / 1000)
            }
            guard Set(rows.map(\.id)).count == rows.count else { throw AppFailure.invalidData }; return .success(rows)
        } catch {
            // A member that is not an admin sees no requests.
            if Self.refusalCode(error) == "not_admin" { return .success([]) }
            EventDiagnostics.failed("group.requests.list", error); return .failure(AppFailure.map(error))
        }
    }
    public func pending(account: String) async -> PendingGroupMutation? {
        guard let entry = await mutations.snapshot(scope: account), entry.unresolved else { return nil }
        return PendingGroupMutation(mutation: entry.arguments, operationID: entry.operationID)
    }
    public func mutate(account: String, mutation: GroupMutation, operationID: String) async -> RepositoryResult<GroupMutationOutcome> {
        await mutations.run(scope: account, arguments: mutation, operationID: operationID) {
            do {
                let operation: SDKOperation
                var fields: [String: JSONValue] = ["group_id": .string(mutation.groupID)]
                switch mutation {
                case .create(_, let name):
                    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 512 else { return .failure(.invalidInput) }
                    let status = try await gateway.call(.accountStatus, account: account)
                    guard status["local_device_authorized"] == .bool(true), status["authority_blocked"] != .bool(true) else { return .failure(.locked) }
                    let principal = try ProxyGateway.text(status, "principal_id"), root = try ProxyGateway.text(status, "principal_commitment")
                    guard try await creationPins.admit(account: account, operation: operationID, principal: principal, root: root) else { return .failure(.outcomeUnknown) }
                    let body = try await gateway.call(.groupCreate, account: account, body: .object(["name": .string(name), "tier": .number(1000), "approval": .bool(false)]), operationID: operationID)
                    guard let group = body["group_id"]?.string, !group.isEmpty, group.utf8.count <= GroupConversationID.maxGroupBytes else { throw AppFailure.outcomeUnknown }
                    return .success(GroupMutationOutcome(groupID: group, waitingForOwner: false, conversationID: GroupConversationID.make(group)))
                case .rename, .add, .invitation:
                    // `group.name.set`, `group.member.add` and the invitation calls are gone from the SDK; their MLS
                    // replacements (`group.settings.set`, invite links) arrive with batch GROUP-MLS-UI.
                    return .failure(Self.refusal(.notInThisBuild))
                case .leave:
                    let detail: GroupDetail
                    switch await self.detail(account: account, group: mutation.groupID) { case .success(let value): detail = value; case .failure(let failure): return .failure(failure) }
                    guard detail.ownRole != "owner" else { return .failure(Self.refusal(.ownershipTransfer)) }
                    operation = .groupLeave
                case .role(_, _, let member, let role):
                    let detail: GroupDetail
                    switch await self.detail(account: account, group: mutation.groupID) { case .success(let value): detail = value; case .failure(let failure): return .failure(failure) }
                    guard detail.canManage else { return .failure(Self.refusal(.managementPermission)) }
                    guard detail.roster.contains(member), member.root != nil, member.root != detail.ownRoot, member.role != "owner", ["admin","member"].contains(role) else { return .failure(.invalidInput) }
                    fields["anchor"] = .string(member.principal); fields["role"] = .string(role); operation = .groupRoleSet
                case .remove(_, _, let member):
                    let detail: GroupDetail
                    switch await self.detail(account: account, group: mutation.groupID) { case .success(let value): detail = value; case .failure(let failure): return .failure(failure) }
                    guard detail.canManage else { return .failure(Self.refusal(.managementPermission)) }
                    guard detail.roster.contains(member), member.root != nil, member.root != detail.ownRoot, member.role != "owner" else { return .failure(.invalidInput) }
                    fields["anchor"] = .string(member.principal); operation = .groupMemberRemove
                }
                let body: JSONValue
                do { body = try await gateway.call(operation, account: account, body: .object(fields), operationID: operationID) }
                catch where operation == .groupLeave && Self.refusalCode(error) == "rate_limited" {
                    // The host paces leaves; the SDK finishes the leave on its own, so this is a leave in progress, not a failure.
                    return .success(GroupMutationOutcome(groupID: mutation.groupID, waitingForOwner: false, leaving: true))
                }
                // Mutation acknowledgement is not a claim that member devices received state.
                guard let state = body["state"]?.string, ["left", "committed", "pending", "applied", "unchanged"].contains(state) else { throw AppFailure.outcomeUnknown }
                return .success(GroupMutationOutcome(groupID: mutation.groupID, waitingForOwner: false))
            } catch { EventDiagnostics.failed("group mutation", error); return .failure(AppFailure.map(error)) }
        }
    }
    public func observe(account: String) async -> RepositoryObservation { await updates.observe(account: account) }
    public func unavailable(_ capability: GroupUnavailable) -> AppFailure { Self.refusal(capability) }
    static func refusal(_ capability: GroupUnavailable) -> AppFailure {
        let key: String = switch capability { case .managementPermission: "groups.unavailable.permission"; case .threads: "groups.unavailable.threads"; case .ownershipTransfer: "groups.unavailable.transfer"; case .historyPolicy: "groups.unavailable.history"; case .archive: "groups.unavailable.archive"; case .notInThisBuild: "groups.unavailable.build" }
        return .unavailableResource(key)
    }
    /// The SDK's typed group refusal (`reason_code`, also the frame error code), or nil.
    static func refusalCode(_ error: any Error) -> String? {
        guard let failure = error as? CoreFailure else { return nil }
        return failure.reasonCode ?? failure.typedName ?? failure.response?["error"]?["code"]?.string ?? failure.response?["error"]?["body"]?["reason_code"]?.string
    }
    /// One MLS info row. `last_log_seq` stands in for the old epoch: it only marks which snapshot the screen showed.
    private static func record(_ row: JSONValue) throws -> GroupRecord {
        let sequence: UInt64?
        switch row["last_log_seq"] { case .unsigned(let value)?: sequence = value; case .number(let value)?: sequence = UInt64(exactly: value); case .string(let value)?: sequence = UInt64(value); case nil, .null?: sequence = 0; default: sequence = nil }
        guard let sequence else { throw AppFailure.invalidData }
        let name = row["name"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        return GroupRecord(id: try ProxyGateway.text(row, "group_id"), name: name, epoch: sequence, members: [])
    }
}
public struct UnavailableGroupsRepository: GroupsRepository {
    public func conversation(account: String, group: String) async -> RepositoryResult<String> { .failure(.sdkUnavailable) }
    public init() {}
    public func list(account: String) async -> RepositoryResult<[GroupRecord]> { .failure(.sdkUnavailable) }
    public func detail(account: String, group: String) async -> RepositoryResult<GroupDetail> { .failure(.sdkUnavailable) }
    public func invitations(account: String) async -> RepositoryResult<[GroupInvitation]> { .failure(.sdkUnavailable) }
    public func requests(account: String, group: String) async -> RepositoryResult<[GroupRequestRecord]> { .failure(.sdkUnavailable) }
    public func pending(account: String) async -> PendingGroupMutation? { nil }
    public func mutate(account: String, mutation: GroupMutation, operationID: String) async -> RepositoryResult<GroupMutationOutcome> { .failure(.sdkUnavailable) }
    public func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
    public func unavailable(_ capability: GroupUnavailable) -> AppFailure { NativeGroupsRepository.refusal(capability) }
}

public extension GroupsRepository {
    /// Stateless fallback for repositories without a pager: re-reads the list and pages it by offset.
    func page(account: String, query: String, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<GroupRecord>> {
        switch await list(account: account) {
        case .failure(let failure): return .failure(failure)
        case .success(let rows):
            let matching = rows.filter { GroupRecord.matches($0, query) }
            let start = min(cursor.flatMap(Int.init) ?? 0, matching.count), end = min(start + max(1, limit), matching.count)
            return .success(RowPage(rows: Array(matching[start..<end]), nextCursor: end < matching.count ? String(end) : nil))
        }
    }
}
public extension GroupRecord {
    /// Case-insensitive match of the name (or the id of an unnamed group); an empty query matches every group.
    static func matches(_ group: GroupRecord, _ query: String) -> Bool { query.isEmpty || (group.name ?? group.id).localizedCaseInsensitiveContains(query) }
}
