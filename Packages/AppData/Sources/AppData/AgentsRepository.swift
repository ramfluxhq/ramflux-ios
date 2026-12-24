// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public protocol AgentsRepository: Sendable {
    /// One page of this account's agents (`agent.list`, cursor `next`).
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage>
    func record(account: String, agent: String) async -> RepositoryResult<AgentRecord>
    /// Records changed since `journalCursor` (`agent.watch`), for patching a held window by id.
    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage>
    func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord>
    func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord>
    /// The pending desktop-started creation, if any (`agent.operation.get` with an empty id).
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?>
    /// Approves or declines a pending desktop-started agent creation (`agent.creation.decide`).
    func decideCreation(account: String, requestID: String, requestHash: String, approved: Bool) async -> RepositoryResult<AgentCreationRequest>
    /// Approves or denies an agent runtime approval (`agent.approval.decide`), minting `presence_proof` when required.
    func decideApproval(account: String, approvalID: String, approved: Bool) async -> RepositoryResult<JSONValue>
    /// The direct conversation with an agent: the SDK's DM scope of this account's root
    /// (`account.status` `principal_commitment`) and the agent anchor, not the anchor itself.
    func chatConversation(account: String, agent: String) async -> RepositoryResult<String>
    /// Asks the agent host to stop one running turn in `conversation` (`agent.turn.stop`).
    /// Returns `true` when the stop request was accepted, `false` when no turn was running.
    func stopTurn(account: String, agentAccountID: String, conversation: String, turnID: String?) async -> RepositoryResult<Bool>
    func observe(account: String) async -> RepositoryObservation
    func unavailable(_ capability: AgentUnavailable) -> AppFailure
}
public extension AgentsRepository {
    func decideCreation(account: String, requestID: String, requestHash: String, approved: Bool) async -> RepositoryResult<AgentCreationRequest> {
        .failure(.unsupported)
    }
    func decideApproval(account: String, approvalID: String, approved: Bool) async -> RepositoryResult<JSONValue> {
        .failure(.unsupported)
    }
    func stopTurn(account: String, agentAccountID: String, conversation: String, turnID: String?) async -> RepositoryResult<Bool> {
        .failure(.unsupported)
    }
}
public struct NativeAgentsRepository: AgentsRepository {
    private let gateway: ProxyGateway
    private let updates: NativeUpdateSource
    public init(client: RamfluxClient, updates: NativeUpdateSource) { gateway = ProxyGateway(proxy: SDKProxy(client: client)); self.updates = updates }
    public func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        var fields: [String: JSONValue] = ["limit": .number(Double(min(max(limit, 1), 100)))]
        if let cursor { fields["cursor"] = .string(cursor) }
        let body = JSONValue.object(fields)
        return await read { try Self.page(await gateway.call(.agentList, account: account, body: body)) }
    }
    public func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> {
        do {
            return .success(try Self.record(await gateway.call(.agentGet, account: account, body: .object(["agent_anchor": .string(agent)]))["record"]))
        } catch {
            return .failure(Self.recordFailure(error))
        }
    }
    static func recordFailure(_ error: any Error) -> AppFailure {
        if let failure = error as? CoreFailure {
            let errorObject = failure.response?["error"]
            let tokens = [
                failure.reasonCode,
                failure.typedName,
                failure.reason,
                errorObject?["reason_code"]?.string,
                errorObject?["code"]?.string,
                errorObject?["name"]?.string,
            ].compactMap { $0 }
            if tokens.contains("agent_not_found") {
                return .sdkReason("agent_not_found")
            }
        }
        return AppFailure.map(error)
    }
    public func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> {
        await read { try Self.page(await gateway.call(.agentWatch, account: account, body: .object(["journal_cursor": .string(journalCursor)]))) }
    }
    public func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> {
        let name = persona.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 256, persona.responsibility.utf8.count <= 4096, persona.avatar.utf8.count <= 2048 else { return .failure(.invalidInput) }
        let body: JSONValue = .object(["agent_anchor": .string(agent), "confirmed": .bool(true),
            "persona": .object(["name": .string(name), "avatar": .string(persona.avatar), "responsibility": .string(persona.responsibility)])])
        do { return .success(try Self.record(await gateway.call(.agentPersonaEdit, account: account, body: body)["record"])) }
        catch { return .failure(Self.personaFailure(error)) }
    }
    /// PRX refuses a profile value with `field_invalid` and an English message naming only the config key. A known key
    /// becomes that field's localized "was not accepted"; anything else the generic sentence. The raw message or key is
    /// never shown.
    static func personaFailure(_ error: any Error) -> AppFailure {
        guard let failure = error as? CoreFailure else { return AppFailure.map(error) }
        let response = failure.response?["error"]
        let code = failure.reasonCode ?? failure.typedName ?? failure.reason ?? response?["code"]?.string
        guard code == "field_invalid" else { return AppFailure.map(error) }
        let text = [response?["message"]?.string, response?["details"]?["field"]?.string, response?["details"]?["message"]?.string, response?["details"]?["detail"]?.string].compactMap { $0 }.joined(separator: " ")
        // Longest keys first, so `profile.display_name` is not read as another key it contains.
        let fields: [(key: String, refusal: String)] = [("profile.display_name", "prx_field_invalid_name"), ("profile.description", "prx_field_invalid_description"),
                                                        ("profile.avatar", "prx_field_invalid_avatar"), ("system_prompt", "prx_field_invalid_system_prompt")]
        return .typedRefusal(fields.first { text.contains($0.key) }?.refusal ?? "prx_field_invalid")
    }
    public func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> {
        await read { try Self.record(await gateway.call(.agentDelete, account: account, body: .object(["agent_anchor": .string(agent), "confirmed": .bool(true)]))["record"]) }
    }
    public func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> {
        await read {
            guard let status = try await gateway.call(.agentOperationGet, account: account, body: .object(["operation_id": .string("")]))["custody"] else { return nil }
            return try Self.creationRequest(status)
        }
    }
    public func decideCreation(account: String, requestID: String, requestHash: String, approved: Bool) async -> RepositoryResult<AgentCreationRequest> {
        let trimmedID = requestID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHash = requestHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedHash.isEmpty else { return .failure(.invalidInput) }
        let body: JSONValue = .object([
            "request_id": .string(trimmedID),
            "request_hash": .string(trimmedHash),
            "approved": .bool(approved),
        ])
        return await read {
            guard let status = try await gateway.call(.agentCreationDecide, account: account, body: body)["custody"] else {
                throw AppFailure.invalidData
            }
            return try Self.creationRequest(status)
        }
    }
    private static let maxRequestJSONBytes = 16 * 1024

    private struct RequestPlanMetadata {
        let displayName: String?
        let provider: String?
        let model: String?
        let responsibility: String?
        let desktopDeviceID: String?
    }

    static func creationRequest(_ status: JSONValue) throws -> AgentCreationRequest {
        let rawRequestJSON = [status["requestJson"]?.string, status["request_json"]?.string]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        let plan = rawRequestJSON.flatMap(decodeRequestPlan)
        return AgentCreationRequest(
            id: try ProxyGateway.text(status, "requestId"),
            state: try ProxyGateway.text(status, "state"),
            agentAnchor: status["agentAnchor"]?.string,
            expiresAt: ProxyGateway.integer(status["expiresAt"]),
            failureReason: status["error"]?["reasonCode"]?.string,
            requestHash: status["requestHash"]?.string ?? status["request_hash"]?.string ?? "",
            displayName: plan?.displayName,
            provider: plan?.provider,
            model: plan?.model,
            responsibility: plan?.responsibility,
            desktopDeviceID: plan?.desktopDeviceID
        )
    }

    private static func decodeRequestPlan(_ raw: String) -> RequestPlanMetadata? {
        guard let data = decodeBase64Payload(raw, maxDecodedBytes: maxRequestJSONBytes),
              let plan = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object = plan else {
            return nil
        }
        let profile = plan["profile"]
        return RequestPlanMetadata(
            displayName: trimmedString(plan["display_name"]),
            provider: trimmedString(profile?["provider"]),
            model: trimmedString(profile?["model"]),
            responsibility: trimmedString(profile?["responsibility"]),
            desktopDeviceID: trimmedString(plan["desktop"]?["device_id"])
        )
    }

    private static func decodeBase64Payload(_ raw: String, maxDecodedBytes: Int) -> Data? {
        guard !raw.isEmpty else { return nil }
        let maxEncodedBytes = ((maxDecodedBytes + 2) / 3) * 4
        guard raw.utf8.count <= maxEncodedBytes else { return nil }
        var hasStandard = false
        var hasURLSafe = false
        for byte in raw.utf8 {
            if byte == 43 || byte == 47 { hasStandard = true }
            else if byte == 45 || byte == 95 { hasURLSafe = true }
            else if !(byte == 61 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)) {
                return nil
            }
        }
        guard !(hasStandard && hasURLSafe) else { return nil }
        var normalized = hasURLSafe
            ? raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            : raw
        if normalized.contains("=") {
            guard normalized.count % 4 == 0 else { return nil }
        } else {
            let remainder = normalized.count % 4
            guard remainder != 1 else { return nil }
            if remainder == 2 { normalized += "==" }
            else if remainder == 3 { normalized += "=" }
        }
        guard let data = Data(base64Encoded: normalized), data.count <= maxDecodedBytes else { return nil }
        return data
    }

    private static func trimmedString(_ value: JSONValue?) -> String? {
        guard let raw = value?.string else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }
    public func chatConversation(account: String, agent: String) async -> RepositoryResult<String> {
        do {
            guard let id = try await DirectConversationID.resolve(gateway, account: account, peer: agent) else { return .failure(unavailable(.chat)) }
            return .success(id)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func stopTurn(account: String, agentAccountID: String, conversation: String, turnID: String?) async -> RepositoryResult<Bool> {
        let trimmedAgent = agentAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedConversation = conversation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAgent.isEmpty, !trimmedConversation.isEmpty else { return .failure(.invalidInput) }
        var fields: [String: JSONValue] = [
            "agent_account_id": .string(trimmedAgent),
            "conversation_id": .string(trimmedConversation),
        ]
        if let turnID, !turnID.isEmpty { fields["turn_id"] = .string(turnID) }
        let body = JSONValue.object(fields)
        return await read {
            let reply = try await gateway.call(.agentTurnStop, account: account, body: body)
            return reply["stopped"]?.bool ?? true
        }
    }
    public func decideApproval(account: String, approvalID: String, approved: Bool) async -> RepositoryResult<JSONValue> {
        let trimmed = approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256 else { return .failure(.invalidInput) }
        let fields: [String: JSONValue] = [
            "approval_id": .string(trimmed),
            "decision": .string(approved ? "approved" : "denied"),
        ]
        return await read {
            if approved {
                return try await gateway.callWithPresenceProof(.agentApprovalDecide, account: account, reference: trimmed, body: fields)
            }
            return try await gateway.call(.agentApprovalDecide, account: account, body: .object(fields))
        }
    }
    public func observe(account: String) async -> RepositoryObservation {
        await updates.observe(account: account, filter: ObservationFilter(domains: [.agents, .tasks, .contacts, .account]))
    }
    public func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unavailableResource("agents.unavailable." + capability.rawValue) }
    private func read<Value: Sendable>(_ body: @Sendable () async throws -> Value) async -> RepositoryResult<Value> {
        do { return .success(try await body()) } catch { return .failure(AppFailure.map(error)) }
    }
    /// Maps `{"page": AgentPage}`; the SDK writes protocol JSON names (lower camel case).
    static func page(_ body: JSONValue) throws -> AgentPage {
        guard let page = body["page"] else { throw AppFailure.invalidData }
        let rows: [AgentRecord]
        if page["records"] == nil { rows = [] } else { rows = try ProxyGateway.rows(page, "records").map { try record($0) } }
        guard Set(rows.map(\.id)).count == rows.count else { throw AppFailure.invalidData }
        return AgentPage(page: RowPage(rows: rows, nextCursor: page["next"]?.string), journalCursor: page["journalCursor"]?.string ?? "")
    }
    static func record(_ value: JSONValue?) throws -> AgentRecord {
        guard let value else { throw AppFailure.invalidData }
        let persona = value["persona"], access = value["access"]
        let humans: [String] = if case .array(let items) = access?["allowedHumans"] { items.compactMap(\.string) } else { [] }
        return AgentRecord(id: try ProxyGateway.text(value, "agentAnchor"),
                           persona: AgentPersona(name: persona?["name"]?.string ?? "", avatar: persona?["avatar"]?.string ?? "", responsibility: persona?["responsibility"]?.string ?? ""),
                           lifecycle: value["lifecycle"]?.string ?? "", role: value["role"]?.string ?? "",
                           access: AgentAccess(dm: access?["dm"]?.string ?? "", groupInviters: access?["groupInviters"]?.string ?? "", allowedHumans: humans))
    }
}
public struct UnavailableAgentsRepository: AgentsRepository {
    public init() {}
    public func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .failure(.sdkUnavailable) }
    public func stopTurn(account: String, agentAccountID: String, conversation: String, turnID: String?) async -> RepositoryResult<Bool> { .failure(.sdkUnavailable) }
    public func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> { .failure(.sdkUnavailable) }
    public func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.sdkUnavailable) }
    public func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> { .failure(.sdkUnavailable) }
    public func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> { .failure(.sdkUnavailable) }
    public func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.sdkUnavailable) }
    public func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .failure(.sdkUnavailable) }
    public func decideCreation(account: String, requestID: String, requestHash: String, approved: Bool) async -> RepositoryResult<AgentCreationRequest> { .failure(.sdkUnavailable) }
    public func decideApproval(account: String, approvalID: String, approved: Bool) async -> RepositoryResult<JSONValue> { .failure(.sdkUnavailable) }
    public func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
    public func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unavailableResource("agents.unavailable." + capability.rawValue) }
}
