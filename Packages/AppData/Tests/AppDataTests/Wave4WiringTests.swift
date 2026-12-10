// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct Wave4WiringTests {
    @Test func agentTurnStopSendsExpectedBodyAndValidatesInput() async throws {
        let transport = ProxyTransport { request in
            #expect(request.method == "agent.turn.stop")
            if request.body["turn_id"] == .string("turn-2") {
                return .object(["stopped": .bool(false), "reason": .string("no_running_turn")])
            }
            return .object(["stopped": .bool(true), "conversation_id": .string("conv-1")])
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeAgentsRepository(client: client, updates: NativeUpdateSource(client: client))

        guard case .failure(.invalidInput) = await repo.stopTurn(account: "acc", agentAccountID: " ", conversation: "conv-1", turnID: nil) else {
            Issue.record("blank agent id accepted"); return
        }
        guard case .success(true) = await repo.stopTurn(account: "acc", agentAccountID: "agent-1", conversation: "conv-1", turnID: nil) else {
            Issue.record("stopTurn failed"); return
        }
        let first = try #require(transport.calls.withLock { $0.last })
        #expect(first.body["agent_account_id"] == .string("agent-1"))
        #expect(first.body["conversation_id"] == .string("conv-1"))
        #expect(first.body["turn_id"] == nil)

        guard case .success(false) = await repo.stopTurn(account: "acc", agentAccountID: "agent-1", conversation: "conv-1", turnID: "turn-2") else {
            Issue.record("no_running_turn not mapped to false"); return
        }
    }

    @Test func homeUnpinnedMapsToLocalizedTypedRefusal() {
        let failure = MediaRefusal.sendFailure("home_unpinned", failure: .failed)
        #expect(failure == .typedRefusal("home_unpinned"))
        #expect(ChatMediaEngine.refusedBeforeDelivery.contains("home_unpinned"))
        let en = Locale(identifier: "en")
        let title = failure.title(locale: en)
        let message = failure.message(locale: en)
        #expect(!title.isEmpty && !title.contains("home_unpinned") && !title.contains("refusal."))
        #expect(!message.isEmpty && !message.contains("home_unpinned") && !message.contains("refusal."))
    }

    @Test func sendStatusAndPendingSendsReconcileDeliveredEntryOnUnlock() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("w4-reconcile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let staged = dir.appendingPathComponent("staged.bin")
        try Data("hello".utf8).write(to: staged)

        let transport = ProxyTransport { request in
            switch request.method {
            case "attachment.transfer.list":
                return .object(["transfers": .array([])])
            case "conversation.send.pending":
                return .object(["sends": .array([]), "next_cursor": .null])
            case "conversation.send.status":
                #expect(request.body["operation_id"] == .string("op-delivered"))
                return .object(["phase": .string("completed"), "delivered": .bool(true), "message_id": .string("msg-reconciled")])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: dir)

        var entry = OutboxEntry(
            operationID: "op-delivered",
            text: "caption",
            created: 1_700_000_000,
            state: .queued,
            media: [MediaUpload(file: staged, fileName: "staged.bin", mime: "application/octet-stream")],
            prepareIDs: ["prep-1"],
            prepareGenerations: [1]
        )
        entry.sendBody = JSONValue.object(["conversation_id": .string("conv-1")])
        let epoch = try #require(await repo.openForUnlock(account: "acc"))
        await repo.queue.enqueue("acc", "conv-1", entry: entry)

        let outcomes = await repo.continueUnlock(account: "acc", epoch: epoch)
        #expect(outcomes == [SendOutcome(messageID: "msg-reconciled", state: .submitted)])
        #expect(await repo.outbox(account: "acc", conversation: "conv-1").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }
}
