// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import Testing
import RamfluxCore
@testable import AppData

/// Behaviour that changed with the MLS core: group chats on `group.*`, PRX history erase, typed refusals, built-in nodes.
@Suite(.timeLimit(.minutes(1))) struct RepinB651Tests {
    /// `RepositoryResult<Void>` is not Equatable: its failure, or nil for a success.
    private func failure(_ result: RepositoryResult<Void>) -> AppFailure? { if case .failure(let failure) = result { failure } else { nil } }
    private func chat(_ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) -> (NativeChatRepository, ProxyTransport) {
        let transport = ProxyTransport(handler), client = RamfluxClient(transport: transport)
        return (NativeChatRepository(client: client, updates: NativeUpdateSource(client: client), mediaRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pause: { _ in }), transport)
    }
    private static func post(_ sequence: UInt64?, _ id: String, text: String, own: Bool = false, state: String = "visible") -> JSONValue {
        .object(["log_seq": sequence.map(JSONValue.unsigned) ?? .null, "appended_at": sequence.map { .unsigned(1_700_000_000_000 + $0) } ?? .null, "kind": .string("text"), "post_id": .string(id),
                 "author": .object(["anchor": .string(own ? "me" : "peer"), "display": own ? .null : .string("Peer"), "is_me": .bool(own)]), "body": .string(text), "mentions": .array([]), "state": .string(state)])
    }
    @Test func groupChatReadsHistoryNewestFirstAndPagesByLogPosition() async throws {
        let (repository, transport) = chat { request in
            #expect(request.method == "group.history"); #expect(request.body["group_id"] == .string("g"))
            if request.body["before_log_seq"] == .unsigned(5) { return .object(["posts": .array([Self.post(4, "p4", text: "older")]), "more": .bool(false)]) }
            return .object(["posts": .array([Self.post(5, "p5", text: "first"),
                                             .object(["log_seq": .unsigned(6), "kind": .string("membership"), "changes": .array([])]),
                                             Self.post(7, "p7", text: "gone", state: "deleted"), Self.post(nil, "p8", text: "unsent", own: true, state: "pending")]),
                            "floor_log_seq": .unsigned(1), "last_log_seq": .unsigned(7), "more": .bool(true)])
        }
        guard case .success(let page) = await repository.messages(account: "a", conversation: "mls-group:g", before: nil) else { Issue.record("page failed"); return }
        #expect(page.records.map(\.id) == ["p8", "p7", "p5"]); #expect(page.snapshotSequence == nil)
        #expect(page.records[0].isOwn == true); #expect(page.records[1].kind == .deleted); #expect(page.records[2].kind == .text("first")); #expect(page.records[2].sender == "Peer")
        guard case .success(let older) = await repository.messages(account: "a", conversation: "mls-group:g", before: page.nextBefore) else { Issue.record("older failed"); return }
        #expect(older.records.map(\.id) == ["p4"]); #expect(older.nextBefore == nil)
        #expect(await repository.changes(account: "a", conversation: "mls-group:g", after: 0) == .failure(.resyncRequired))
        #expect(transport.calls.withLock { $0.allSatisfy { $0.method == "group.history" } })
    }
    @Test func groupChatSendsWithGroupSendAndMarksReadByLogPosition() async {
        let (repository, transport) = chat { request in
            switch request.method {
            case "group.send":
                #expect(request.body["group_id"] == .string("g")); #expect(request.body["text"] == .string("hello")); #expect(request.operationID?.rawValue == "op")
                return .object(["post_id": .string("p9"), "state": .string("queued"), "params": .object(["reason": .string("catching_up")])])
            case "group.history": return .object(["posts": .array([Self.post(5, "p5", text: "hi")]), "more": .bool(false)])
            case "group.mark_read":
                #expect(request.body["log_seq"] == .unsigned(5))
                return .object(["read_log_seq": .unsigned(5), "unread": .number(0), "unread_mentions": .number(0)])
            default: Issue.record("unexpected \(request.method)"); return .object([:])
            }
        }
        #expect(await repository.send(account: "a", conversation: "mls-group:g", text: "hello", operationID: "op") == .success(SendOutcome(messageID: "p9", state: .submitted)))
        _ = await repository.messages(account: "a", conversation: "mls-group:g", before: nil)
        #expect(failure(await repository.markRead(account: "a", conversation: "mls-group:g", message: "p5")) == nil)
        #expect(failure(await repository.edit(account: "a", conversation: "mls-group:g", message: "p5", text: "x", expectedRevision: 0, operationID: "edit")) == .unavailableResource("groups.unavailable.build"))
        #expect(!transport.calls.withLock { $0.contains { $0.method.hasPrefix("conversation.") || $0.method.hasPrefix("message.") } })
    }
    @Test func historyEraseEventsParseAndAggregate() {
        let body: JSONValue = .object(["conversation_id": .string("c"), "agent_id": .null, "attempt": .number(2), "state": .string("in_progress")])
        #expect(HistoryEraseUpdate.parse(body) == HistoryEraseUpdate(conversationID: "c", agentID: nil, attempt: 2, state: .inProgress))
        #expect(HistoryEraseUpdate.parse(.object(["conversation_id": .string("c"), "attempt": .number(9), "state": .string("completed")])) == nil)
        #expect(HistoryEraseUpdate.parse(.object(["conversation_id": .string("c"), "attempt": .number(1), "state": .string("done")])) == nil)
        #expect(HistoryEraseStatus.aggregate([HistoryEraseUpdate.State]()) == nil)
        #expect(HistoryEraseStatus.aggregate([.completed, .inProgress]) == .erasing)
        #expect(HistoryEraseStatus.aggregate([.completed, .completed]) == .erased)
        #expect(HistoryEraseStatus.aggregate([.inProgress, .failedFinal]) == .failed)
    }
    /// Retry issues the conversation's last delete for everyone again, under its own key; without one it is unsupported.
    @Test func historyEraseRetryReissuesTheLastDeleteForEveryone() async {
        let (repository, transport) = chat { request in
            #expect(request.method == "conversation.delete"); #expect(request.body["scope"] == .string("everyone")); #expect(request.operationID?.rawValue == "del")
            return .object(["conversation_id": .string("c"), "message_id": .string("m"), "delivery_state": .string("submitted")])
        }
        #expect(failure(await repository.retryHistoryErase(account: "a", conversation: "c")) == .unsupported)
        #expect(failure(await repository.delete(account: "a", conversation: "c", message: "m", scope: .everyone, operationID: "del")) == nil)
        #expect(failure(await repository.retryHistoryErase(account: "a", conversation: "c")) == nil)
        #expect(transport.calls.withLock { $0.count } == 2)
    }
    @Test func credentialInputRefusedIsATypedPairingIssue() {
        let byReason = CoreFailure(code: 16, effect: .refused, reasonCode: "credential_input_refused")
        let byDetail = CoreFailure(code: 16, effect: .refused, response: .object(["error": .object(["code": .string("PairingCode"), "details": .object(["pairing": .string("credential_input_refused")])])]))
        #expect(AppFailure.map(byReason) == .pairing(.credentialInputRefused))
        #expect(AppFailure.map(byDetail) == .pairing(.credentialInputRefused))
        #expect(NativePairingRepository.failure(byDetail) == .pairing(.credentialInputRefused))
        #expect(AppFailure.pairing(.credentialInputRefused).message(locale: Locale(identifier: "en")) == "Input was cancelled or refused; try again.")
    }
    @Test func personaFieldInvalidNamesOnlyKnownFields() {
        func refusal(_ message: String) -> AppFailure { NativeAgentsRepository.personaFailure(CoreFailure(code: 9, effect: .refused, reasonCode: "field_invalid", response: .object(["error": .object(["code": .string("field_invalid"), "message": .string("field_invalid"), "details": .object(["cause": .string("field_invalid"), "message": .string(message)])])]))) }
        #expect(refusal("profile.display_name must not look like a key") == .typedRefusal("prx_field_invalid_name"))
        #expect(refusal("system_prompt rejected") == .typedRefusal("prx_field_invalid_system_prompt"))
        #expect(refusal("profile.description") == .typedRefusal("prx_field_invalid_description"))
        #expect(refusal("profile.avatar") == .typedRefusal("prx_field_invalid_avatar"))
        let unknown = refusal("tools.allowed")
        #expect(unknown == .typedRefusal("prx_field_invalid"))
        let en = Locale(identifier: "en")
        #expect(unknown.message(locale: en) == "PRX rejected one of the values.")
        #expect(refusal("profile.display_name").message(locale: en) == "Name was not accepted.")
        #expect(!unknown.message(locale: en).contains("tools"))
    }
    @Test func builtinNodesComeFromTheCheckedInFile() {
        #expect(BuiltinNodes.bundled == [BuiltinNode(address: "https://vd1-rf.sylvode.org:8443", operatorPin: "n0QpZFmaNczXoxvQMui02h-em8L4ofmTW2As0mH3epw", label: "Ramflux test node")])
        let malformed = Data(#"{"version":1,"nodes":[{"address":"http://plain.example","operator_pin":"n0QpZFmaNczXoxvQMui02h-em8L4ofmTW2As0mH3epw","label":"x"},{"address":"https://ok.example","operator_pin":"short","label":"y"}]}"#.utf8)
        #expect(BuiltinNodes.parse(malformed).isEmpty)
        #expect(BuiltinNodes.parse(Data(#"{"version":2,"nodes":[]}"#.utf8)).isEmpty)
    }
}
