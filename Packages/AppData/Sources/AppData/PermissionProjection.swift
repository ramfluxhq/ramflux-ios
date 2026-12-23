// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
/// SDK grant state and compact approval receipts are separate wire shapes.
enum PermissionProjection {
    private static let prxBridgeServerID = "ramflux-prx-bridge"
    private static let prxPendingApprovalTool = "prx_pending_approval"
    private static let prxFallbackServer = "agent"
    private static let prxFallbackTool = "tool"
    private static let maxPendingToolLength = 64

    static func grant(_ row: JSONValue) throws -> PermissionRecord {
        guard let state = row["state"], case .bool(let revoked) = state["revoked"], case .bool(let full) = state["full_delegation"] else { throw AppFailure.invalidData }
        let capabilities = try ProxyGateway.rows(state, "allowed_capabilities").map { value -> String in guard let text = value.string else { throw AppFailure.invalidData }; return text }
        let rawServer = try ProxyGateway.text(state, "server_id")
        let rawTool = try ProxyGateway.text(state, "tool_name")
        let rawScope = state["tool_scope"]?.string
        let display = unwrapBridgeDisplay(server: rawServer, tool: rawTool, scope: rawScope, fallbackCapability: capabilities.first, details: row["details"] ?? row["signing_body"]?["details"])
        return .grant(PermissionGrant(referenceID: try ProxyGateway.text(row, "grant_id"), state: PermissionGrantState(
            server: display.server, tool: display.tool, scope: display.scope,
            registryHash: try ProxyGateway.text(state, "registry_hash"), manifestHash: try ProxyGateway.text(state, "tool_manifest_set_hash"), fullDelegation: full,
            allowedCapabilities: capabilities, revoked: revoked, expiresAt: try expiry(state)), argumentsHash: row["signing_body"]?["arguments_hash"]?.string))
    }
    static func approval(_ row: JSONValue) throws -> PermissionRecord {
        let reference = try ProxyGateway.text(row, "approval_id"), status = try ProxyGateway.text(row, "status"), expires = try expiry(row)
        if row["delivery_state"] != nil {
            guard let binding = row["task_binding"], let revision = unsigned(binding["opening_revision"]) else { throw AppFailure.invalidData }
            return .receipt(PermissionReceipt(referenceID: reference, decisionID: try ProxyGateway.text(row, "decision_id"), grantID: try ProxyGateway.text(row, "grant_id"),
                binding: PermissionTaskBinding(conversationID: try ProxyGateway.text(binding, "conversation_id"), taskID: try ProxyGateway.text(binding, "task_id"), stepID: try ProxyGateway.text(binding, "step_id"), openingRevision: revision,
                    requester: try ProxyGateway.text(binding, "requester"), assignee: try ProxyGateway.text(binding, "assignee"), executorDeviceID: try ProxyGateway.text(binding, "executor_device_id")),
                status: status, deliveryState: try ProxyGateway.text(row, "delivery_state"), reasonCode: row["reason_code"]?.string, expiresAt: expires))
        }
        let rawServer = try ProxyGateway.text(row, "server_id")
        let rawTool = try ProxyGateway.text(row, "tool_name")
        let rawScope = row["tool_scope"]?.string
        let capability = try ProxyGateway.text(row, "capability")
        let display = unwrapBridgeDisplay(server: rawServer, tool: rawTool, scope: rawScope, fallbackCapability: capability, details: row["details"])
        return .approval(PermissionApproval(referenceID: reference, server: display.server, tool: display.tool, capability: capability, status: status, expiresAt: expires, scope: display.scope, argumentsHash: row["details"]?["arguments_hash"]?.string, confirmationMode: row["confirmation_mode"]?.string))
    }

    private static func unwrapBridgeDisplay(server: String, tool: String, scope: String?, fallbackCapability: String?, details: JSONValue?) -> (server: String, tool: String, scope: String?) {
        guard server == prxBridgeServerID && tool == prxPendingApprovalTool else {
            return (server, tool, scope)
        }
        let pending = extractPendingTool(from: details)
            ?? sanitizeBridgeToken(fallbackCapability)
            ?? prxFallbackTool
        let cleanScope = scope == prxPendingApprovalTool ? nil : sanitizeBridgeToken(scope)
        return (prxFallbackServer, pending, cleanScope)
    }

    private static func extractPendingTool(from details: JSONValue?) -> String? {
        let candidates: [String?] = [
            details?["arguments"]?["pending_tool"]?.string,
            details?["arguments"]?["arguments_summary"]?["pending_tool"]?.string,
            details?["pending_tool"]?.string,
            details?["arguments_summary"]?["pending_tool"]?.string,
        ]
        for candidate in candidates {
            if let clean = sanitizeBridgeToken(candidate) { return clean }
        }
        return nil
    }

    private static func sanitizeBridgeToken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && !(0x202A...0x202E).contains(scalar.value)
                && !(0x2066...0x2069).contains(scalar.value)
                && scalar.value != 0x200E && scalar.value != 0x200F && scalar.value != 0x061C
        }
        let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let bounded = String(trimmed.prefix(maxPendingToolLength))
        guard bounded != prxPendingApprovalTool, bounded != prxBridgeServerID else { return nil }
        return bounded
    }

    private static func unsigned(_ value: JSONValue?) -> UInt64? { switch value { case .unsigned(let value): value; case .number(let value): UInt64(exactly: value); default: nil } }
    private static func expiry(_ row: JSONValue) throws -> Int64 {
        guard let value = ProxyGateway.integer(row["expires_at"]), (0...253402300799).contains(value) else { throw AppFailure.invalidData }; return value
    }
}
