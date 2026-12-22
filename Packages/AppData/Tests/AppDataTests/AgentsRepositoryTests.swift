// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData
struct AgentsRepositoryTests {
    private let wire: JSONValue = .object(["agentAnchor": .string("anchor"), "persona": .object(["name": .string("Nova"), "avatar": .string("orbit"), "responsibility": .string("Weekly")]),
        "lifecycle": .string("active"), "role": .string("assistant"), "access": .object(["dm": .string("contacts"), "groupInviters": .string("owner"), "allowedHumans": .array([.string("h1")])])])
    @Test func listGetEditDeleteAndPendingMapProtocolJSON() async {
        let wire = wire
        let transport = ProxyTransport { request in
            switch request.method {
            case "agent.list", "agent.watch": return .object(["page": .object(["records": .array([wire]), "next": .string("c2"), "journalCursor": .string("j9")])])
            case "agent.operation.get": return .object(["custody": .object(["requestId": .string("r1"), "state": .string("authorization_pending"), "expiresAt": .string("1800000000"), "requestHash": .string("h1")])])
            case "agent.creation.decide":
                let approved = request.body["approved"]?.bool ?? false
                return .object(["custody": .object(["requestId": .string("r1"), "state": .string(approved ? "authorized" : "refused"), "requestHash": .string("h1")])])
            default: return .object(["record": wire])
            }
        }
        let repo = NativeAgentsRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)))
        guard case .success(let page) = await repo.page(account: "a", cursor: "c1", limit: 50) else { Issue.record("page"); return }
        #expect(page.page.rows.first?.persona.name == "Nova"); #expect(page.page.nextCursor == "c2"); #expect(page.journalCursor == "j9")
        #expect(page.page.rows.first?.access.allowedHumans == ["h1"])
        guard case .success(let pending) = await repo.pendingCreation(account: "a") else { Issue.record("pending"); return }
        #expect(pending?.id == "r1"); #expect(pending?.expiresAt == 1_800_000_000); #expect(pending?.requestHash == "h1")
        #expect(pending?.displayName == nil); #expect(pending?.provider == nil); #expect(pending?.model == nil)
        #expect(pending?.responsibility == nil); #expect(pending?.desktopDeviceID == nil)
        guard case .success(let approved) = await repo.decideCreation(account: "a", requestID: "r1", requestHash: "h1", approved: true) else { Issue.record("decide approve"); return }
        #expect(approved.id == "r1"); #expect(approved.state == "authorized"); #expect(approved.requestHash == "h1")
        guard case .success(let declined) = await repo.decideCreation(account: "a", requestID: "r1", requestHash: "h1", approved: false) else { Issue.record("decide decline"); return }
        #expect(declined.state == "refused")
        guard case .success = await repo.editPersona(account: "a", agent: "anchor", persona: AgentPersona(name: "Nova", avatar: "orbit", responsibility: "")) else { Issue.record("edit"); return }
        guard case .success = await repo.delete(account: "a", agent: "anchor") else { Issue.record("delete"); return }
        let calls = transport.calls.withLock { $0 }
        #expect(calls.map(\.method) == ["agent.list", "agent.operation.get", "agent.creation.decide", "agent.creation.decide", "agent.persona.edit", "agent.delete"])
        #expect(calls[0].body == .object(["limit": .number(50), "cursor": .string("c1")]))
        #expect(calls[1].body == .object(["operation_id": .string("")]))
        #expect(calls[2].body == .object(["request_id": .string("r1"), "request_hash": .string("h1"), "approved": .bool(true)]))
        #expect(calls[3].body == .object(["request_id": .string("r1"), "request_hash": .string("h1"), "approved": .bool(false)]))
        #expect(calls[4].body["confirmed"] == .bool(true)); #expect(calls[5].body == .object(["agent_anchor": .string("anchor"), "confirmed": .bool(true)]))
        #expect(calls.allSatisfy { $0.operationID == nil })
        guard case .failure(.invalidInput) = await repo.decideCreation(account: "a", requestID: " ", requestHash: "h1", approved: true) else { Issue.record("blank id accepted"); return }
        guard case .failure(.invalidInput) = await repo.decideCreation(account: "a", requestID: "r1", requestHash: " ", approved: true) else { Issue.record("blank hash accepted"); return }
        guard case .failure(.invalidInput) = await repo.editPersona(account: "a", agent: "anchor", persona: AgentPersona(name: " ", avatar: "", responsibility: "")) else { Issue.record("blank name accepted"); return }
    }

    @Test func creationRequestDecodesStandardAndBase64URLAndFailsClosed() throws {
        let standardJSON = #"{"display_name":"  Nova  ","profile":{"provider":" openai ","model":"gpt-5.4","responsibility":"  Weekly triage  "},"desktop":{"account_anchor":"acc-1","device_id":" desk-01 ","device_epoch":3}}"#
        let standardEncoded = Data(standardJSON.utf8).base64EncodedString()
        let standard = try NativeAgentsRepository.creationRequest(.object([
            "requestId": .string("req-std"),
            "state": .string("authorization_pending"),
            "requestHash": .string("hash-std"),
            "requestJson": .string(standardEncoded),
        ]))
        #expect(standard.id == "req-std")
        #expect(standard.displayName == "Nova")
        #expect(standard.provider == "openai")
        #expect(standard.model == "gpt-5.4")
        #expect(standard.responsibility == "Weekly triage")
        #expect(standard.desktopDeviceID == "desk-01")

        // Craft a payload whose standard base64 contains '+', '/', and '=' padding, then encode as unpadded base64url.
        let urlJSON = #"{"display_name":"Atlas??>","profile":{"provider":"acme-ai","model":"reasoner-v2","responsibility":"Review PRs??>"},"desktop":{"account_anchor":"acc-2","device_id":"desk-02","device_epoch":7}}"#
        let urlStandard = Data(urlJSON.utf8).base64EncodedString()
        #expect(urlStandard.contains("+") || urlStandard.contains("/") || urlStandard.contains("="))
        let urlEncoded = urlStandard
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let fromURL = try NativeAgentsRepository.creationRequest(.object([
            "requestId": .string("req-url"),
            "state": .string("authorization_pending"),
            "request_hash": .string("hash-url"),
            "request_json": .string(urlEncoded),
        ]))
        #expect(fromURL.requestHash == "hash-url")
        #expect(fromURL.displayName == "Atlas??>")
        #expect(fromURL.provider == "acme-ai")
        #expect(fromURL.model == "reasoner-v2")
        #expect(fromURL.responsibility == "Review PRs??>")
        #expect(fromURL.desktopDeviceID == "desk-02")

        // Exact 16 KiB boundary succeeds; 16 KiB + 1 byte fails closed without failing the creation request.
        let prefix = #"{"display_name":"Edge","profile":{"responsibility":""#
        let suffix = #""}}"#
        let exactFillerCount = (16 * 1024) - prefix.utf8.count - suffix.utf8.count
        let exactData = Data((prefix + String(repeating: "a", count: exactFillerCount) + suffix).utf8)
        #expect(exactData.count == 16 * 1024)
        let exact = try NativeAgentsRepository.creationRequest(.object([
            "requestId": .string("req-exact"),
            "state": .string("authorization_pending"),
            "requestJson": .string(exactData.base64EncodedString()),
        ]))
        #expect(exact.displayName == "Edge")
        #expect(exact.responsibility?.count == exactFillerCount)

        let overByOneData = Data((prefix + String(repeating: "a", count: exactFillerCount + 1) + suffix).utf8)
        #expect(overByOneData.count == 16 * 1024 + 1)
        let overByOne = try NativeAgentsRepository.creationRequest(.object([
            "requestId": .string("req-over-1"),
            "state": .string("authorization_pending"),
            "requestJson": .string(overByOneData.base64EncodedString()),
        ]))
        #expect(overByOne.id == "req-over-1")
        #expect(overByOne.displayName == nil)
        #expect(overByOne.responsibility == nil)

        // Negative controls: oversized, invalid base64, mixed alphabet, invalid JSON, non-object JSON all fail closed.
        let oversized = Data((prefix + String(repeating: "b", count: 20_000) + suffix).utf8).base64EncodedString()
        let invalidPayloads = [
            oversized,
            "!!!not-base64!!!",
            "abcde",
            "ab+c-d==",
            Data("{bad json".utf8).base64EncodedString(),
            Data("[1,2,3]".utf8).base64EncodedString(),
        ]
        for (index, payload) in invalidPayloads.enumerated() {
            let parsed = try NativeAgentsRepository.creationRequest(.object([
                "requestId": .string("req-bad-\(index)"),
                "state": .string("authorization_pending"),
                "requestHash": .string("h-\(index)"),
                "requestJson": .string(payload),
            ]))
            #expect(parsed.id == "req-bad-\(index)")
            #expect(parsed.requestHash == "h-\(index)")
            #expect(parsed.displayName == nil)
            #expect(parsed.provider == nil)
            #expect(parsed.model == nil)
            #expect(parsed.responsibility == nil)
            #expect(parsed.desktopDeviceID == nil)
        }

        // Blank fields normalize to nil while sibling non-empty fields remain populated.
        let partialJSON = #"{"display_name":"   ","profile":{"provider":"openai","model":"  ","responsibility":""},"desktop":{"device_id":"desk-03"}}"#
        let partial = try NativeAgentsRepository.creationRequest(.object([
            "requestId": .string("req-partial"),
            "state": .string("authorization_pending"),
            "requestJson": .string(Data(partialJSON.utf8).base64EncodedString()),
        ]))
        #expect(partial.displayName == nil)
        #expect(partial.provider == "openai")
        #expect(partial.model == nil)
        #expect(partial.responsibility == nil)
        #expect(partial.desktopDeviceID == "desk-03")
    }

    @Test func recordRefusalMapsAgentNotFoundAndPreservesOtherFailures() async {
        let failures: [CoreFailure] = [
            CoreFailure(code: 1, effect: .refused, reasonCode: "agent_not_found"),
            CoreFailure(code: 1, effect: .refused, reason: "agent_not_found"),
            CoreFailure(code: 16, effect: .refused, response: .object(["error": .object(["code": .string("agent_not_found")])])),
            CoreFailure(code: 16, effect: .refused, response: .object(["error": .object(["reason_code": .string("agent_not_found")])])),
        ]
        for failure in failures {
            let transport = ProxyTransport { _ in throw failure }
            let repo = NativeAgentsRepository(client: RamfluxClient(transport: transport), updates: NativeUpdateSource(client: RamfluxClient(transport: transport)))
            guard case .failure(let mapped) = await repo.record(account: "a", agent: "stub-1") else { Issue.record("expected failure"); return }
            #expect(mapped == .sdkReason("agent_not_found"))
        }

        // Negative control: authentication failures stay `.locked`.
        let lockedTransport = ProxyTransport { _ in throw CoreFailure(code: CoreErrorCode.authenticationFailed.rawValue, effect: .refused) }
        let lockedRepo = NativeAgentsRepository(client: RamfluxClient(transport: lockedTransport), updates: NativeUpdateSource(client: RamfluxClient(transport: lockedTransport)))
        guard case .failure(let locked) = await lockedRepo.record(account: "a", agent: "stub-1") else { Issue.record("expected locked"); return }
        #expect(locked == .locked)
    }
}
