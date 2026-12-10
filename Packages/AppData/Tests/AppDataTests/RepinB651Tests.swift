// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

/// Behaviour that landed with the b651 core pin: PRX history erase, typed refusals, built-in nodes.
@Suite(.timeLimit(.minutes(1))) struct RepinB651Tests {
    /// `RepositoryResult<Void>` is not Equatable: its failure, or nil for a success.
    private func failure(_ result: RepositoryResult<Void>) -> AppFailure? { if case .failure(let failure) = result { failure } else { nil } }
    private func chat(_ handler: @escaping @Sendable (CoreRequest) throws -> JSONValue) -> (NativeChatRepository, ProxyTransport) {
        let transport = ProxyTransport(handler), client = RamfluxClient(transport: transport)
        return (NativeChatRepository(client: client, updates: NativeUpdateSource(client: client), mediaRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pause: { _ in }), transport)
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
        #expect(BuiltinNodes.bundled == [BuiltinNode(address: "https://vd2-rf.sylvode.org:8443", operatorPin: "MyS7G13m4mteXpSg4ch0F4Cf7vxTv2UgXOSL8NBdMHY", label: "Ramflux test node")])
        let malformed = Data(#"{"version":1,"nodes":[{"address":"http://plain.example","operator_pin":"MyS7G13m4mteXpSg4ch0F4Cf7vxTv2UgXOSL8NBdMHY","label":"x"},{"address":"https://ok.example","operator_pin":"short","label":"y"}]}"#.utf8)
        #expect(BuiltinNodes.parse(malformed).isEmpty)
        #expect(BuiltinNodes.parse(Data(#"{"version":2,"nodes":[]}"#.utf8)).isEmpty)
    }
}
