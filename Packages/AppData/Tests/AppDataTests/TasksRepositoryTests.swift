// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import RamfluxCore
@testable import AppData
@Suite(.timeLimit(.minutes(1))) struct TasksRepositoryTests {
    @Test func approvalDecisionsRereadTheApprovalAndRefuseAppSignedApprovals() async {
        let pending: JSONValue = .object(["approval_id": .string("ap"), "server_id": .string("service"), "tool_name": .string("email"), "capability": .string("email_send"), "confirmation_mode": .string("explicit"), "expires_at": .number(1_900_000_000), "status": .string("pending")])
        let transport = ProxyTransport { request in request.method == "grant.list" ? .object(["grants": .array([]), "approvals": .array([pending])]) : .object(["status": .string("denied")]) }
        let client = RamfluxClient(transport: transport), repository = NativeTasksRepository(client: client, updates: NativeUpdateSource(client: client))
        guard case .success(let page) = await repository.permissionsPage(account: "a", cursor: nil, limit: 10), case .approval(let approval)? = page.rows.first else { Issue.record("no approval"); return }
        #expect(approval.confirmationMode == "explicit"); #expect(!approval.needsAppSignature)
        let remote = PermissionApproval(referenceID: "ap", server: "service", tool: "email", capability: "email_send", status: "pending", expiresAt: 1_900_000_000, confirmationMode: "remote_app")
        let before = transport.calls.withLock { $0.count }
        guard case .failure(.unavailableResource("tasks.approval.appSignature")) = await repository.decideApproval(account: "a", approval: remote, approve: true, operationID: "x") else { Issue.record("app-signed approval approved"); return }
        #expect(transport.calls.withLock { $0.count } == before)
        guard case .failure(.busy) = await repository.decideApproval(account: "a", approval: remote, approve: false, operationID: "y") else { Issue.record("changed approval decided"); return }
        guard case .success = await repository.decideApproval(account: "a", approval: approval, approve: false, operationID: "z") else { Issue.record("deny refused"); return }
        #expect(transport.calls.withLock { $0.last?.method } == "grant.deny"); #expect(transport.calls.withLock { $0.last?.body["approval_id"] } == .string("ap"))
    }
    private func row(_ version: UInt64 = 1) -> JSONValue {
        .object(["task_id": .string("t"), "conversation_id": .string("thread"), "version": .unsigned(version), "title": .string("Review"), "state": .string("proposed"), "requester": .null, "assignee": .string("agent"), "steps": .array([.object(["id": .string("step"), "title": .string("Review sources"), "state": .string("proposed"), "needs_me": .null])]), "pending_resolution": .null])
    }
    private func repository(_ fixture: ProxyTransport) -> NativeTasksRepository { let client = RamfluxClient(transport: fixture); return NativeTasksRepository(client: client, updates: NativeUpdateSource(client: client)) }
    @Test func readsAreConversationScopedAndPreserveCursorAndExactRevision() async {
        let fixture = ProxyTransport { request in
            #expect(request.body["conversation_id"] == .string("thread")); #expect(request.body["limit"] == .number(50)); #expect(request.body["cursor"] == .string("task/view/next"))
            return .object(["tasks": .array([row(UInt64.max)]), "next_cursor": .string("task/view/later")])
        }
        guard case .success(let page) = await repository(fixture).page(account: "a", conversation: "thread", cursor: "task/view/next") else { Issue.record("Page failed"); return }
        #expect(page.rows.first?.version == UInt64.max); #expect(page.nextCursor == "task/view/later")
    }
    @Test func taskAcceptanceUsesNextVersionAndFrozenMessageKeyAndKeepsPendingDistinct() async {
        let fixture = ProxyTransport { request in
            if request.method == "task.get" { return row() }
            #expect(request.method == "task.accept"); #expect(request.body["version"] == .unsigned(2)); #expect(request.body["message_id"] == .string("original")); #expect(request.operationID?.rawValue == "original")
            return .object(["task_id": .string("t"), "accepted": .bool(false), "pending": .bool(true), "delivery_state": .string("submitted")])
        }
        let repo = repository(fixture)
        guard case .success(let task) = await repo.detail(account: "a", conversation: "thread", task: "t") else { Issue.record("Task absent"); return }
        #expect(await repo.mutate(account: "a", attempt: PendingTaskMutation(arguments: TaskMutationArguments(task: task, kind: .accept), operationID: "original")) == .success(TaskMutationOutcome(taskID: "t", pending: true)))
    }
    @Test func changedTaskAndOverflowRejectBeforeAuthoringAndMalformedAckRetainsKey() async {
        let fixture = ProxyTransport { request in request.method == "task.get" ? row() : .null }, repo = repository(ProxyTransport { _ in row(UInt64.max) })
        guard case .success(let task) = await repo.detail(account: "a", conversation: "thread", task: "t") else { Issue.record("No max revision"); return }
        #expect(await repo.mutate(account: "a", attempt: PendingTaskMutation(arguments: TaskMutationArguments(task: task, kind: .accept), operationID: "overflow")) == .failure(.invalidInput))
        let native = repository(fixture)
        #expect(await native.mutate(account: "a", attempt: PendingTaskMutation(arguments: TaskMutationArguments(task: task, kind: .cancel), operationID: "stale")) == .failure(.busy))
        guard case .success(let actual) = await native.detail(account: "a", conversation: "thread", task: "t") else { Issue.record("No current task"); return }
        let attempt = PendingTaskMutation(arguments: TaskMutationArguments(task: actual, kind: .decline), operationID: "unknown")
        #expect(await native.mutate(account: "a", attempt: attempt) == .failure(.outcomeUnknown)); #expect(await native.pending(account: "a") == attempt)
    }
    @Test func structuredGrantAndMixedPendingDecisionReceiptsPreserveTheirDistinctFacts() async {
        let fixture = ProxyTransport { request in
            #expect(request.method == "grant.list")
            let state: JSONValue = .object(["server_id": .string("service"), "tool_name": .string("email"), "tool_scope": .string("outbox"), "registry_hash": .string("registry"), "tool_manifest_set_hash": .string("manifest"), "full_delegation": .bool(false), "allowed_capabilities": .array([.string("email_send")]), "revoked": .bool(true), "expires_at": .number(1_900_000_000)])
            let signing: JSONValue = .object(["approval_id": .string("same"), "grant_id": .string("same"), "server_id": .string("service"), "tool_name": .string("email"), "tool_scope": .string("outbox"), "capability": .string("email_send"), "registry_hash": .string("registry"), "tool_manifest_set_hash": .string("manifest"), "full_delegation": .bool(false), "single_use": .bool(true), "arguments_hash": .string("hash"), "expires_at": .number(1_900_000_000)])
            let grant: JSONValue = .object(["grant_id": .string("same"), "state": state, "signed_by_device_id": .string("phone"), "signer_public_key": .string("key"), "signature": .string("signature"), "signing_body": signing, "confirmation_mode": .string("explicit")])
            let pending: JSONValue = .object(["approval_id": .string("same"), "server_id": .string("service"), "tool_name": .string("email"), "capability": .string("email_send"), "risk_level": .string("high"), "tool_scope": .string("outbox"), "confirmation_mode": .string("explicit"), "expires_at": .number(1_900_000_000), "status": .string("pending"), "details": .object(["arguments_hash": .string("bound-hash")])])
            let binding: JSONValue = .object(["conversation_id": .string("thread"), "task_id": .string("t"), "step_id": .string("step"), "opening_revision": .unsigned(UInt64.max), "requester": .string("requester"), "assignee": .string("agent"), "executor_device_id": .string("executor")])
            let receipt: JSONValue = .object(["approval_id": .string("task_approval_request"), "decision_id": .string("decision"), "grant_id": .string("grant"), "task_binding": binding, "status": .string("denied"), "delivery_state": .string("failed"), "reason_code": .string("retry_exhausted"), "expires_at": .number(1_900_000_001)])
            return .object(["grants": .array([grant]), "approvals": .array([pending, receipt])])
        }
        guard case .success(let rows) = await repository(fixture).permissions(account: "a") else { Issue.record("Valid mixed SDK permission page was refused"); return }
        #expect(rows.count == 3); #expect(Set(rows.map(\.id)).count == 3)
        guard case .grant(let grant)? = rows.first, case .approval(let approval)? = rows.dropFirst().first, case .receipt(let receipt)? = rows.last else { Issue.record("Permission variants were conflated"); return }
        #expect(grant.referenceID == "same"); #expect(grant.state.revoked); #expect(grant.state.allowedCapabilities == ["email_send"]); #expect(grant.state.expiresAt == 1_900_000_000); #expect(grant.argumentsHash == "hash")
        #expect(approval.status == "pending"); #expect(approval.argumentsHash == "bound-hash")
        #expect(receipt.referenceID == "task_approval_request"); #expect(receipt.decisionID == "decision"); #expect(receipt.grantID == "grant"); #expect(receipt.status == "denied"); #expect(receipt.deliveryState == "failed"); #expect(receipt.reasonCode == "retry_exhausted"); #expect(receipt.binding.openingRevision == UInt64.max); #expect(receipt.expiresAt == 1_900_000_001)
        #expect(fixture.calls.withLock { $0.count == 1 })
    }

    @Test func prxBridgeApprovalsUnwrapPendingToolAndNonBridgeServersRemainUnchanged() async {
        let directPending: JSONValue = .object([
            "approval_id": .string("ap-prx-1"),
            "server_id": .string("ramflux-prx-bridge"),
            "tool_name": .string("prx_pending_approval"),
            "tool_scope": .string("prx_pending_approval"),
            "capability": .string("prx_pending_approval"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
            "details": .object([
                "arguments_hash": .string("hash-1"),
                "arguments": .object(["pending_tool": .string("shell")]),
            ]),
        ])
        let summaryPending: JSONValue = .object([
            "approval_id": .string("ap-prx-2"),
            "server_id": .string("ramflux-prx-bridge"),
            "tool_name": .string("prx_pending_approval"),
            "tool_scope": .string("prx_pending_approval"),
            "capability": .string("prx_pending_approval"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
            "details": .object([
                "arguments": .object([
                    "arguments_summary": .object(["pending_tool": .string("\u{202E}web_search\n" + String(repeating: "x", count: 100))]),
                ]),
            ]),
        ])
        let missingToolPending: JSONValue = .object([
            "approval_id": .string("ap-prx-3"),
            "server_id": .string("ramflux-prx-bridge"),
            "tool_name": .string("prx_pending_approval"),
            "tool_scope": .string("prx_pending_approval"),
            "capability": .string("prx_pending_approval"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
            "details": .object([:]),
        ])
        let ordinaryServer: JSONValue = .object([
            "approval_id": .string("ap-mcp-1"),
            "server_id": .string("calendar-mcp"),
            "tool_name": .string("create_event"),
            "tool_scope": .string("calendar.write"),
            "capability": .string("calendar_write"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
            "details": .object([
                "arguments": .object(["pending_tool": .string("should_not_override")]),
            ]),
        ])

        let fixture = ProxyTransport { request in
            if request.method == "grant.list" {
                return .object(["grants": .array([]), "approvals": .array([directPending, summaryPending, missingToolPending, ordinaryServer])])
            }
            return .object(["status": .string("approved")])
        }
        let repo = repository(fixture)
        guard case .success(let rows) = await repo.permissions(account: "a") else { Issue.record("Expected permissions"); return }
        let approvals: [PermissionApproval] = rows.compactMap { if case .approval(let a) = $0 { a } else { nil } }
        #expect(approvals.count == 4)

        // Positive control 1: direct details.arguments.pending_tool unwraps cleanly without leaking bridge identifiers.
        let first = approvals[0]
        #expect(first.tool == "shell")
        #expect(first.server != "ramflux-prx-bridge")
        #expect(first.scope == nil)
        #expect(first.argumentsHash == "hash-1")
        // Decision round-trip still works using the unwrapped PermissionApproval.
        guard case .success = await repo.decideApproval(account: "a", approval: first, approve: true, operationID: "op-approve") else {
            Issue.record("Expected PRX bridge approval decision to succeed")
            return
        }

        // Positive control 2: fallback details.arguments.arguments_summary.pending_tool strips bidi/control chars and bounds length.
        let second = approvals[1]
        #expect(second.tool.hasPrefix("web_search"))
        #expect(!second.tool.contains("\u{202E}") && !second.tool.contains("\n"))
        #expect(second.tool.count <= 64)
        #expect(second.server != "ramflux-prx-bridge")
        #expect(second.scope == nil)

        // Positive control 3: missing pending_tool never leaks raw ramflux-prx-bridge or prx_pending_approval.
        let third = approvals[2]
        #expect(third.server != "ramflux-prx-bridge")
        #expect(third.tool != "prx_pending_approval" && !third.tool.isEmpty)
        #expect(third.scope == nil)

        // Negative control: ordinary non-bridge MCP server preserves exact server / tool / scope unchanged.
        let fourth = approvals[3]
        #expect(fourth.server == "calendar-mcp")
        #expect(fourth.tool == "create_event")
        #expect(fourth.scope == "calendar.write")
    }
}
