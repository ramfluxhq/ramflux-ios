// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore

/// The MLS group calls (Core `bd16a383d`, 34 group methods + 2 hosted-agent-group methods).
/// One async method per call with a typed result. Nothing here retries, and nothing logs a link,
/// a name or a body. Only `MlsGroupSession` calls these, so an outcome never depends on a view.
public protocol MlsGroupRepository: Sendable {
    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError>
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError>
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError>
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError>
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError>
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError>
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError>
    func join(account: String, link: String, operationID: String?) async -> Result<MlsJoinResult, MlsGroupError>
    /// `group.join.pending{}`: the requests still waiting, read from the local account database.
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError>
    func joinCancel(account: String, requestID: String, operationID: String?) async -> Result<MlsJoinCancelResult, MlsGroupError>
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError>
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError>
    func send(account: String, groupID: String, text: String?, prepares: [String], cardJSON: String?, replyTo: String?, mentions: [String], operationID: String?) async -> Result<MlsSendReceipt, MlsGroupError>
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError>
    /// `group.refresh`: fetch from the host now. Results arrive as events; it marks nothing read.
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError>
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError>
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError>
    func editMessage(account: String, groupID: String, postID: String, text: String, expectedRevision: Int) async -> Result<MlsEditOutcome, MlsGroupError>
    func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool) async -> Result<MlsReactOutcome, MlsGroupError>
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError>
    /// Admin and governance methods. Each call is one explicit, confirmed tap of the session; the session never retries one automatically.
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError>
    func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError>
    func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError>
    func decline(account: String, groupID: String, requestID: String, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError>
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError>
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError>
    func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError>
    func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError>
    func unbanMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError>
    func bansList(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsBansPage, MlsGroupError>
    func transferOwner(account: String, groupID: String, toAnchor: String, operationID: String?) async -> Result<MlsOwnerTransferOutcome, MlsGroupError>
    func dissolve(account: String, groupID: String, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError>
    /// Exactly one of `name` and `approval` is non-nil; push is never part of it.
    func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError>
    /// The per-device push mode: local to this device, no commit, no event.
    func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError>
    /// `group.catch_up{skip: true}`: the only way a skip is ever sent.
    func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError>
    func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError>
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError>
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError>
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError>
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError>
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError>
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, metadata: MediaMetadata?, operationID: String?) async -> Result<String, MlsGroupError>
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError>
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError>
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError>
    /// `group.event` frames of the account, parsed. The stream finishes with the hub.
    func events(account: String) -> AsyncStream<MlsGroupEvent>
}

public extension MlsGroupRepository {
    func join(account: String, link: String, operationID: String?) async -> Result<MlsJoinResult, MlsGroupError> {
        await join(account: account, link: link)
    }
    func joinCancel(account: String, requestID: String, operationID: String? = nil) async -> Result<MlsJoinCancelResult, MlsGroupError> {
        .failure(.unavailable)
    }
    func send(account: String, groupID: String, text: String?, prepares: [String] = [], cardJSON: String? = nil, replyTo: String? = nil, mentions: [String] = [], operationID: String? = nil) async -> Result<MlsSendReceipt, MlsGroupError> {
        await send(account: account, groupID: groupID, text: text ?? "", replyTo: replyTo, mentions: mentions)
    }
    func editMessage(account: String, groupID: String, postID: String, text: String, expectedRevision: Int) async -> Result<MlsEditOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool = false) async -> Result<MlsReactOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func decline(account: String, groupID: String, requestID: String, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await decline(account: account, groupID: groupID, requestID: requestID)
    }
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await setRole(account: account, groupID: groupID, anchor: anchor, role: role)
    }
    func unbanMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func bansList(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsBansPage, MlsGroupError> {
        .failure(.unavailable)
    }
    func transferOwner(account: String, groupID: String, toAnchor: String, operationID: String? = nil) async -> Result<MlsOwnerTransferOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func dissolve(account: String, groupID: String, operationID: String? = nil) async -> Result<MlsAdminOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> {
        skip ? await skipCatchUp(account: account, groupID: groupID) : .failure(.unavailable)
    }
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> {
        .failure(.unavailable)
    }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        .failure(.unavailable)
    }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String? = nil) async -> Result<String, MlsGroupError> {
        .failure(.unavailable)
    }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, metadata: MediaMetadata?, operationID: String? = nil) async -> Result<String, MlsGroupError> {
        await prepareGroupUpload(account: account, groupID: groupID, fileName: fileName, mime: mime, data: data, operationID: operationID)
    }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> {
        .failure(.unavailable)
    }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String? = nil) async -> Result<Void, MlsGroupError> {
        .failure(.unavailable)
    }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> {
        .failure(.unavailable)
    }
}

/// The repository of a build that has no group SDK: every call is the typed unavailable outcome.
public struct UnavailableMlsGroupRepository: MlsGroupRepository {
    public init() {}
    public func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> { .failure(.unavailable) }
    public func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> { .failure(.unavailable) }
    public func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    public func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    public func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .failure(.unavailable) }
    public func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    public func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    public func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .failure(.unavailable) }
    public func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> { .failure(.unavailable) }
    public func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> { .failure(.unavailable) }
    public func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> { .failure(.unavailable) }
    public func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .failure(.unavailable) }
    public func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> { .failure(.unavailable) }
    public func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
    public func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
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
    public func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { $0.finish() } }
}

/// Thread-safe per-account attachment enablement cache shared across copies of `NativeMlsGroupRepository`.
private final class EnabledAttachmentsCache: Sendable {
    private let accounts = Mutex<Set<String>>([])
    func contains(_ account: String) -> Bool { accounts.withLock { $0.contains(account) } }
    func insert(_ account: String) { _ = accounts.withLock { $0.insert(account) } }
    func remove(_ account: String) { _ = accounts.withLock { $0.remove(account) } }
}

/// The native MLS group repository backed by `SDKProxy` and `NativeUpdateSource`.
/// When initialized without a client (gallery unavailable fixture), every call returns `.failure(.unavailable)`.
public struct NativeMlsGroupRepository: MlsGroupRepository {
    private let gateway: ProxyGateway?
    private let updates: NativeUpdateSource?
    private let enabledAttachments = EnabledAttachmentsCache()
    /// `client` and `updates` are nil in the gallery's unavailable fixture (F2-11).
    public init(updates: NativeUpdateSource? = nil) {
        self.gateway = nil
        self.updates = updates
    }
    public init(client: RamfluxClient, updates: NativeUpdateSource) {
        self.gateway = ProxyGateway(proxy: SDKProxy(client: client))
        self.updates = updates
    }

    /// Calls `attachment.enable {from_node: true}` once per account before any group attachment prepare
    /// or import. A `"duplicate_operation"` refusal indicates attachments are already pinned and counts
    /// as enabled; any other failure leaves the account uncached and rethrows.
    private func ensureAttachmentsEnabled(account: String, gateway: ProxyGateway) async throws {
        guard !enabledAttachments.contains(account) else { return }
        do {
            _ = try await gateway.call(.attachmentEnable, account: account, body: .object(["from_node": .bool(true)]))
            enabledAttachments.insert(account)
        } catch {
            if let failure = error as? CoreFailure {
                let payload = MlsGroupParsing.extractErrorPayload(failure)
                if Self.hasCode("duplicate_operation", in: payload.codes) {
                    enabledAttachments.insert(account)
                    return
                }
                throw MlsGroupParsing.error(failure, payload: payload)
            }
            throw error
        }
    }

    private static func hasCode(_ target: String, in codes: [String]) -> Bool {
        codes.contains { $0 == target || $0.hasPrefix(target + ":") }
    }

    private func mapAttachmentError(_ error: any Error, account: String) -> MlsGroupError {
        if let failure = error as? CoreFailure {
            let payload = MlsGroupParsing.extractErrorPayload(failure)
            if Self.hasCode("large_attachments", in: payload.codes) {
                enabledAttachments.remove(account)
            }
            return MlsGroupParsing.error(failure, payload: payload)
        }
        return MlsGroupParsing.error(error)
    }

    private func run<T>(_ operation: SDKOperation, account: String, body: JSONValue = .object([:]), operationID: String? = nil, deadline: UInt64 = ProxyGateway.defaultDeadlineMilliseconds, parse: (JSONValue) -> T?) async -> Result<T, MlsGroupError> {
        guard let gateway else { return .failure(.unavailable) }
        do {
            let reply = try await gateway.call(operation, account: account, body: body, operationID: operationID, deadline: deadline)
            guard let parsed = parse(reply) else { return .failure(.generic("invalid_response")) }
            return .success(parsed)
        } catch {
            return .failure(MlsGroupParsing.error(error))
        }
    }

    public func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        var body: [String: JSONValue] = ["limit": .number(Double(min(max(limit, 1), 200)))]
        if let cursor, !cursor.isEmpty { body["cursor"] = .string(cursor) }
        return await run(.groupList, account: account, body: .object(body)) { MlsGroupParsing.list($0) }
    }

    public func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        await run(.groupInfo, account: account, body: .object(["group_id": .string(groupID)])) { MlsGroupParsing.info($0) }
    }

    public func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> {
        await run(.groupCreate, account: account, body: .object(["name": .string(name), "tier": .number(1000), "approval": .bool(approval)])) { MlsGroupParsing.created($0) }
    }

    public func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> {
        await run(.groupInviteCreate, account: account, body: .object(["group_id": .string(groupID), "max_uses": .number(Double(maxUses)), "ttl_s": .number(Double(ttlSeconds))])) { MlsGroupParsing.invite($0) }
    }

    public func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> {
        await run(.groupInviteList, account: account, body: .object(["group_id": .string(groupID)])) { MlsGroupParsing.invites($0) }
    }

    public func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> {
        await run(.groupInviteRevoke, account: account, body: .object(["group_id": .string(groupID), "invite_id": .string(inviteID)])) {
            $0["state"]?.string == "revoked" ? () : nil
        }
    }

    public func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> {
        await join(account: account, link: link, operationID: nil)
    }

    /// Strict body: only `{link}` + frame `operation_id` and `deadline_ms <= now + 30s`.
    public func join(account: String, link: String, operationID: String?) async -> Result<MlsJoinResult, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupJoin, account: account, body: .object(["link": .string(link)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.join($0) }
    }

    public func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> {
        await run(.groupJoinPending, account: account, body: .object([:])) { MlsGroupParsing.pendingJoins($0) }
    }

    /// Strict body: only `{request_id}` + frame `operation_id` and `deadline_ms <= now + 30s`.
    public func joinCancel(account: String, requestID: String, operationID: String?) async -> Result<MlsJoinCancelResult, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupJoinCancel, account: account, body: .object(["request_id": .string(requestID)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.joinCancel($0) }
    }

    public func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID), "limit": .number(Double(min(max(limit, 1), 200)))]
        if let cursor, !cursor.isEmpty { body["cursor"] = .string(cursor) }
        return await run(.groupMembers, account: account, body: .object(body)) { MlsGroupParsing.members($0) }
    }

    public func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        await send(account: account, groupID: groupID, text: text, prepares: [], cardJSON: nil, replyTo: replyTo, mentions: mentions, operationID: nil)
    }

    public func send(account: String, groupID: String, text: String?, prepares: [String], cardJSON: String?, replyTo: String?, mentions: [String], operationID: String?) async -> Result<MlsSendReceipt, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID)]
        if let text, !text.isEmpty { body["text"] = .string(text) }
        if !prepares.isEmpty { body["prepares"] = .array(prepares.prefix(16).map { .object(["prepare_id": .string($0)]) }) }
        if let cardJSON, !cardJSON.isEmpty { body["card_json"] = .string(cardJSON) }
        if let replyTo, !replyTo.isEmpty { body["reply_to"] = .string(replyTo) }
        if !mentions.isEmpty { body["mentions"] = .array(mentions.prefix(50).map(JSONValue.string)) }
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupSend, account: account, body: .object(body), operationID: op) { MlsGroupParsing.send($0) }
    }

    public func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID), "limit": .number(Double(min(max(limit, 1), 200)))]
        if let afterLogSeq { body["after_log_seq"] = .number(Double(afterLogSeq)) }
        else if let beforeLogSeq { body["before_log_seq"] = .number(Double(beforeLogSeq)) }
        return await run(.groupHistory, account: account, body: .object(body)) { MlsGroupParsing.history($0) }
    }

    public func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> {
        var body: [String: JSONValue] = [:]
        if let groupID, !groupID.isEmpty { body["group_id"] = .string(groupID) }
        return await run(.groupRefresh, account: account, body: .object(body)) { MlsGroupParsing.refresh($0) }
    }

    public func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        await run(.groupMarkRead, account: account, body: .object(["group_id": .string(groupID), "log_seq": .number(Double(logSeq))])) { MlsGroupParsing.readState($0) }
    }

    public func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> {
        await run(.groupMessageDelete, account: account, body: .object(["group_id": .string(groupID), "post_id": .string(postID)])) { MlsGroupParsing.deleteOutcome($0) }
    }

    public func editMessage(account: String, groupID: String, postID: String, text: String, expectedRevision: Int) async -> Result<MlsEditOutcome, MlsGroupError> {
        await run(.groupMessageEdit, account: account, body: .object(["group_id": .string(groupID), "post_id": .string(postID), "text": .string(text), "expected_revision": .number(Double(expectedRevision))])) { MlsGroupParsing.editOutcome($0) }
    }

    public func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool) async -> Result<MlsReactOutcome, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID), "post_id": .string(postID), "token": .string(token)]
        if remove { body["remove"] = .bool(true) }
        return await run(.groupMessageReact, account: account, body: .object(body)) { MlsGroupParsing.reactOutcome($0, fallbackToken: token, fallbackRemove: remove) }
    }

    public func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> {
        await run(.groupLeave, account: account, body: .object(["group_id": .string(groupID)])) { MlsGroupParsing.commit($0) }
    }

    public func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID), "limit": .number(Double(min(max(limit, 1), 200)))]
        if let cursor, !cursor.isEmpty { body["cursor"] = .string(cursor) }
        return await run(.groupRequestsList, account: account, body: .object(body)) { MlsGroupParsing.requests($0) }
    }

    public func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await run(.groupRequestsApprove, account: account, body: .object(["group_id": .string(groupID), "request_id": .string(requestID)])) { MlsGroupParsing.adminOutcome($0) }
    }

    public func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await decline(account: account, groupID: groupID, requestID: requestID, operationID: nil)
    }

    /// Strict body: only `{group_id, request_id}` + frame `operation_id` and `deadline_ms <= now + 30s`.
    public func decline(account: String, groupID: String, requestID: String, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupRequestsDecline, account: account, body: .object(["group_id": .string(groupID), "request_id": .string(requestID)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.adminOutcome($0) }
    }

    public func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await setRole(account: account, groupID: groupID, anchor: anchor, role: role, operationID: nil)
    }

    public func setRole(account: String, groupID: String, anchor: String, role: MlsRole, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        let roleString: String
        switch role {
        case .admin: roleString = "admin"
        case .member: roleString = "member"
        default: return .failure(.generic("invalid_role"))
        }
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupRoleSet, account: account, body: .object(["group_id": .string(groupID), "anchor": .string(anchor), "role": .string(roleString)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.adminOutcome($0) }
    }

    public func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await run(.groupMemberRemove, account: account, body: .object(["group_id": .string(groupID), "anchor": .string(anchor)])) { MlsGroupParsing.adminOutcome($0) }
    }

    public func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await run(.groupMemberBan, account: account, body: .object(["group_id": .string(groupID), "anchor": .string(anchor)])) { MlsGroupParsing.adminOutcome($0) }
    }

    public func unbanMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await run(.groupMemberUnban, account: account, body: .object(["group_id": .string(groupID), "anchor": .string(anchor)])) { MlsGroupParsing.adminOutcome($0) }
    }

    public func bansList(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsBansPage, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID), "limit": .number(Double(min(max(limit, 1), 200)))]
        if let cursor, !cursor.isEmpty { body["cursor"] = .string(cursor) }
        return await run(.groupBansList, account: account, body: .object(body)) { MlsGroupParsing.bans($0) }
    }

    public func transferOwner(account: String, groupID: String, toAnchor: String, operationID: String?) async -> Result<MlsOwnerTransferOutcome, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupOwnerTransfer, account: account, body: .object(["group_id": .string(groupID), "to": .string(toAnchor)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.ownerTransfer($0) }
    }

    public func dissolve(account: String, groupID: String, operationID: String?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.groupDissolve, account: account, body: .object(["group_id": .string(groupID)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { MlsGroupParsing.adminOutcome($0) }
    }

    public func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID)]
        if let name { body["name"] = .string(name) }
        if let approval { body["approval"] = .bool(approval) }
        return await run(.groupSettingsSet, account: account, body: .object(body)) { MlsGroupParsing.adminOutcome($0) }
    }

    public func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> {
        let raw: String
        switch push {
        case .mentionsReplies: raw = "mentions_replies"
        case .all: raw = "all"
        case .none: raw = "none"
        case .unknown(let value): raw = value
        }
        return await run(.groupSettingsSet, account: account, body: .object(["group_id": .string(groupID), "push": .string(raw)])) { reply in
            if let parsed = MlsGroupParsing.pushResult(reply) { return parsed }
            return reply["state"]?.string == "applied" ? push : nil
        }
    }

    public func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> {
        await catchUp(account: account, groupID: groupID, skip: true)
    }

    public func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> {
        var body: [String: JSONValue] = ["group_id": .string(groupID)]
        if skip { body["skip"] = .bool(true) }
        return await run(.groupCatchUp, account: account, body: .object(body)) { MlsGroupParsing.catchUpResult($0) }
    }

    public func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> {
        await run(.groupVoid, account: account, body: .object(["group_id": .string(groupID), "log_seq": .number(Double(logSeq))])) { MlsGroupParsing.adminOutcome($0) }
    }

    public func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> {
        await run(.groupAvatarGet, account: account, body: .object(["group_id": .string(groupID)])) { MlsGroupParsing.avatarResult($0) }
    }

    public func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        await run(.groupAvatarSet, account: account, body: .object(["group_id": .string(groupID), "image": .string(prepareID)])) { MlsGroupParsing.avatarMutation($0) }
    }

    public func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> {
        await run(.groupAvatarClear, account: account, body: .object(["group_id": .string(groupID)])) { MlsGroupParsing.avatarMutation($0) }
    }

    public func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> {
        await prepareGroupUpload(account: account, groupID: groupID, fileName: fileName, mime: mime, data: data, metadata: nil, operationID: operationID)
    }

    public func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, metadata: MediaMetadata?, operationID: String?) async -> Result<String, MlsGroupError> {
        guard let gateway else { return .failure(.unavailable) }
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        do {
            try await ensureAttachmentsEnabled(account: account, gateway: gateway)
            let begun = try await gateway.call(.attachmentPrepareBegin, account: account, body: .object([
                "operation_id": .string(op), "kind": .string("group"), "group_id": .string(groupID), "file_name": .string(fileName), "mime": .string(mime)
            ]), operationID: op + ":b")
            guard let prepareID = MlsGroupParsing.text(begun["prepare_id"], limit: 512),
                  let generation = MessagePage.unsigned(begun["generation"]) else { return .failure(.generic("invalid_response")) }
            if begun["state"] == .string("accepting") {
                var digest = BLAKE3()
                let chunkSize = 65_536
                var offset = 0
                while offset < data.count {
                    let end = min(offset + chunkSize, data.count)
                    let slice = data[offset..<end]
                    digest.update(slice)
                    let encoded = slice.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
                    _ = try await gateway.call(.attachmentPrepareChunk, account: account, body: .object([
                        "prepare_id": .string(prepareID), "generation": .unsigned(generation), "offset": .unsigned(UInt64(offset)), "data_base64": .string(encoded)
                    ]), operationID: op + ":c" + String(offset))
                    offset = end
                }
                var finish: [String: JSONValue] = [
                    "prepare_id": .string(prepareID), "generation": .unsigned(generation), "plaintext_length": .unsigned(UInt64(data.count)), "plaintext_digest": .string(digest.hex())
                ]
                finish.merge(ChatMediaEngine.finishMetadata(metadata)) { current, _ in current }
                _ = try await gateway.call(.attachmentPrepareFinish, account: account, body: .object(finish), operationID: op + ":f")
            }
            return .success(prepareID)
        } catch {
            return .failure(mapAttachmentError(error, account: account))
        }
    }

    public func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> {
        guard let gateway else { return .failure(.unavailable) }
        let op = "grp-import:" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        do {
            try await ensureAttachmentsEnabled(account: account, gateway: gateway)
            let begun = try await gateway.call(.attachmentImportBegin, account: account, body: .object([
                "group_id": .string(groupID), "post_id": .string(postID), "index": .number(Double(index)), "operation_id": .string(op)
            ]), operationID: op)
            guard let importID = MlsGroupParsing.text(begun["import_id"], limit: 512) else { return .failure(.generic("invalid_response")) }
            var generation = MessagePage.unsigned(begun["generation"]) ?? 1
            var total = MessagePage.unsigned(begun["plaintext_length"])
            var ready = begun["state"] == .string("ready")
            for _ in 0..<20 where !ready {
                let status = try await gateway.call(.attachmentImportStatus, account: account, body: .object(["import_id": .string(importID)]))
                generation = MessagePage.unsigned(status["generation"]) ?? generation
                total = MessagePage.unsigned(status["plaintext_length"]) ?? total
                if status["state"] == .string("ready") { ready = true; break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard ready else { return .failure(.hostUnreachable) }
            var output = Data()
            var offset: UInt64 = 0
            while total.map({ offset < $0 }) ?? true {
                let read = try await gateway.call(.attachmentImportRead, account: account, body: .object([
                    "import_id": .string(importID), "generation": .unsigned(generation), "offset": .unsigned(offset), "max_bytes": .number(65_536)
                ]))
                guard let encoded = read["bytes"]?.string else { break }
                var padded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while padded.count % 4 != 0 { padded.append("=") }
                guard let chunk = Data(base64Encoded: padded) else { return .failure(.generic("invalid_response")) }
                output.append(chunk)
                offset += UInt64(chunk.count)
                if read["eof"] == .bool(true) || chunk.isEmpty { break }
            }
            _ = try? await gateway.call(.attachmentImportFinish, account: account, body: .object(["import_id": .string(importID), "generation": .unsigned(generation)]))
            return .success(output)
        } catch {
            return .failure(mapAttachmentError(error, account: account))
        }
    }

    public func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> {
        let op = operationID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await run(.agentGroupJoin, account: account, body: .object(["agent_id": .string(agentID), "invite": .string(invite)]), operationID: op, deadline: ProxyGateway.mlsOperationDeadlineMilliseconds) { _ in () }
    }

    public func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> {
        await run(.agentGroupLeave, account: account, body: .object(["agent_id": .string(agentID), "group_id": .string(groupID)])) { _ in () }
    }

    public func events(account: String) -> AsyncStream<MlsGroupEvent> {
        let (stream, continuation) = AsyncStream<MlsGroupEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        guard let updates else { continuation.finish(); return stream }
        let pump = Task {
            let hub = await updates.observe(account: account, filter: ObservationFilter(domains: [.mlsGroups, .account]), eventFrames: true)
            if let events = hub.events {
                for await frame in events where frame.topic == NativeUpdateSource.groupEventTopic {
                    guard let body = try? JSONDecoder().decode(JSONValue.self, from: frame.body) else { continue }
                    let event = MlsGroupParsing.event(body)
                    if event != .ignored { continuation.yield(event) }
                }
            }
            await hub.stop(); continuation.finish()
        }
        continuation.onTermination = { _ in pump.cancel() }
        return stream
    }
}
