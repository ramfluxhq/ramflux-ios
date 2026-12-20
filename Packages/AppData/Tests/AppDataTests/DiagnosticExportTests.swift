// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct DiagnosticExportTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-diag-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func exportProducesValidBundleWithAllowlistedTelemetryAndStripsSensitiveFields() async throws {
        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let dataRoot = sandbox.appendingPathComponent("data", isDirectory: true)
        let diagDir = dataRoot.appendingPathComponent("diag", isDirectory: true)
        let exportDir = sandbox.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        // Seed an older export file to verify cleanup before creating the new one.
        let staleExport = exportDir.appendingPathComponent("ramflux-diagnostics-ios-20250101T000000Z.json")
        try Data("{\"stale\":true}".utf8).write(to: staleExport)

        let line1 = "{\"schema\":\"ramflux.diag.v1\",\"s\":1,\"e\":\"proc.start\"}"
        let line2 = "{\"schema\":\"ramflux.diag.v1\",\"s\":2,\"e\":\"net.connected\"}"
        try Data("\(line1)\n\(line2)\n".utf8).write(to: diagDir.appendingPathComponent("cabi.1766210000000.ndjson"))

        let transport = ProxyTransport { request in
            switch request.method {
            case "diag.snapshot":
                return .object([
                    "process": .string("cabi"),
                    "level": .string("debug"),
                    "sink_dropped": .number(0),
                    "rejected": .number(0),
                    "errors_recorded": .number(1),
                    "files": .number(1),
                    "manifest": .object(["schema": .string("ramflux.diag.bundle.v1"), "log_schema": .string("ramflux.diag.v1")]),
                ])
            case "diag.export":
                return .object([
                    "files": .array([.string("diag/cabi.1766210000000.ndjson")]),
                    "errors": .array([.object(["code": .string("timeout"), "count": .number(1)])]),
                    "manifest": .object(["schema": .string("ramflux.diag.bundle.v1"), "key_epoch": .number(2)]),
                ])
            case "account.status":
                return .object([
                    // Forbidden PII / identity / secret fields that MUST be stripped:
                    "account_id": .string("CANARY_ACCOUNT_ID_9911"),
                    "principal_id": .string("CANARY_PRINCIPAL_ID_8822"),
                    "display_name": .string("CANARY_DISPLAY_NAME_ALICE"),
                    "username": .string("CANARY_USERNAME_ALICE"),
                    "target_delivery_id": .string("CANARY_TARGET_DELIVERY_7733"),
                    "session_id": .string("CANARY_TOP_SESSION_ID_6644"),
                    "device_id": .string("CANARY_DEVICE_ID_5555"),
                    "custodian_account_id": .string("CANARY_CUSTODIAN_4466"),
                    "account_anchor": .string("CANARY_ANCHOR_3377"),
                    "contacts": .array([.string("CANARY_CONTACT_BOB")]),
                    "messages": .array([.string("CANARY_PLAINTEXT_SECRET")]),
                    "keys": .object(["private": .string("CANARY_PRIVATE_KEY")]),
                    // Allowlisted top-level networking fields:
                    "networking": .string("live"),
                    "active_transport_kind": .string("quic"),
                    "session_delivery_mode": .string("push"),
                    "networking_snapshot": .object([
                        "state": .string("live"),
                        "phase": .string("live"),
                        "generation": .number(7),
                        "attempt": .number(2),
                        "last_reason": .string("network_changed"),
                        "cause": .object([
                            "kind": .string("node_busy"),
                            "retry_after_ms": .number(1500),
                            "capacity": .object(["scope": .string("node_capacity"), "resets_at_unix": .number(1_766_215_000)]),
                            "leaked_extra": .string("CANARY_CAUSE_EXTRA_SECRET"),
                        ]),
                        "retry_after_ms": .number(1500),
                        "gateway_writer_busy": .bool(true),
                        // Forbidden inside networking_snapshot:
                        "session_id": .string("CANARY_SNAPSHOT_SESSION_ID_2288"),
                        "receive": .object([
                            "mode": .string("live_push"),
                            "committed_cursor": .number(42),
                            "live_sessions": .number(3),
                            "catch_up_passes": .number(4),
                            "catch_ups_total": .number(5),
                            "resume_requests": .number(6),
                            "deliver_frames": .number(19),
                            "inbox_gaps_total": .number(1),
                            "inbox_resets_total": .number(0),
                            "held_entries": .number(2),
                            "held_evicted_total": .number(1),
                            "ack_intents_pending": .number(3),
                            "legacy_unverified_total": .number(0),
                            "paused_reason": .string("none"),
                            "incarnation_unverified": .number(1),
                            "fallback_clock_unverified": .bool(false),
                            // Forbidden inside networking_snapshot.receive:
                            "incarnation": .string("CANARY_INCARNATION_RAW_1199"),
                            "target_delivery_id": .string("CANARY_RECV_DELIVERY_ID"),
                        ]),
                    ]),
                ])
            default:
                throw BridgeError.invalidInput
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: RamfluxClient(transport: ProxyTransport { _ in .object([:]) }))
        let repository = NativeSettingsRepository(
            client: client,
            nodes: UnavailableNodeRepository(),
            updates: updates,
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir
        )

        let result = await repository.exportSanitizedDiagnostics(account: "CANARY_ACCOUNT_ID_9911")
        guard case .success(let exportedURL) = result else {
            Issue.record("Diagnostic export failed: \(result)")
            return
        }

        // Verify temp directory hygiene: stale export removed, new export follows naming contract.
        #expect(!FileManager.default.fileExists(atPath: staleExport.path))
        #expect(exportedURL.deletingLastPathComponent().standardizedFileURL.path == exportDir.standardizedFileURL.path)
        #expect(exportedURL.lastPathComponent.hasPrefix("ramflux-diagnostics-ios-"))
        #expect(exportedURL.pathExtension == "json")

        let rawData = try Data(contentsOf: exportedURL)
        #expect(rawData.count <= SanitizedDiagnosticsExporter.maxBundleBytes)
        let rawText = String(decoding: rawData, as: UTF8.self)

        // Negative control: ZERO forbidden canary values or sensitive keys may appear anywhere in output.
        for forbidden in [
            "CANARY_ACCOUNT_ID_9911",
            "CANARY_PRINCIPAL_ID_8822",
            "CANARY_DISPLAY_NAME_ALICE",
            "CANARY_USERNAME_ALICE",
            "CANARY_TARGET_DELIVERY_7733",
            "CANARY_TOP_SESSION_ID_6644",
            "CANARY_SNAPSHOT_SESSION_ID_2288",
            "CANARY_DEVICE_ID_5555",
            "CANARY_CUSTODIAN_4466",
            "CANARY_ANCHOR_3377",
            "CANARY_CONTACT_BOB",
            "CANARY_PLAINTEXT_SECRET",
            "CANARY_PRIVATE_KEY",
            "CANARY_INCARNATION_RAW_1199",
            "CANARY_RECV_DELIVERY_ID",
            "CANARY_CAUSE_EXTRA_SECRET",
            "\"account_id\"",
            "\"principal_id\"",
            "\"display_name\"",
            "\"username\"",
            "\"target_delivery_id\"",
            "\"session_id\"",
            "\"incarnation\"",
            "\"device_id\"",
            "\"leaked_extra\"",
        ] {
            #expect(!rawText.contains(forbidden), "Sensitive token leaked into exported diagnostics: \(forbidden)")
        }

        // Positive control: verify structure, diag_snapshot, diag_export, ndjson_files, and all 27 allowlisted fields.
        let parsed = try JSONDecoder().decode(JSONValue.self, from: rawData)
        #expect(parsed["schema"] == .string("ramflux.client.diag_export.v1"))
        #expect(parsed["platform"] == .string("ios"))
        #expect(parsed["truncated"] == .bool(false))
        #expect(parsed["diag_snapshot"]?["process"] == .string("cabi"))
        #expect(parsed["diag_export"]?["files"] == .array([.string("diag/cabi.1766210000000.ndjson")]))

        guard case .array(let ndjsonFiles) = parsed["ndjson_files"], ndjsonFiles.count == 1 else {
            Issue.record("Expected 1 ndjson file entry")
            return
        }
        #expect(ndjsonFiles[0]["path"] == .string("diag/cabi.1766210000000.ndjson"))
        #expect(ndjsonFiles[0]["truncated"] == .bool(false))
        #expect(ndjsonFiles[0]["lines"] == .array([.string(line1), .string(line2)]))

        let summary = parsed["account_networking_summary"]
        #expect(summary?["networking"] == .string("live"))
        #expect(summary?["active_transport_kind"] == .string("quic"))
        #expect(summary?["session_delivery_mode"] == .string("push"))

        let snapshot = summary?["networking_snapshot"]
        #expect(snapshot?["state"] == .string("live"))
        #expect(snapshot?["phase"] == .string("live"))
        #expect(snapshot?["generation"] == .number(7))
        #expect(snapshot?["attempt"] == .number(2))
        #expect(snapshot?["last_reason"] == .string("network_changed"))
        #expect(snapshot?["cause"]?["kind"] == .string("node_busy"))
        #expect(snapshot?["cause"]?["retry_after_ms"] == .number(1500))
        #expect(snapshot?["cause"]?["capacity"]?["scope"] == .string("node_capacity"))
        #expect(snapshot?["retry_after_ms"] == .number(1500))
        #expect(snapshot?["gateway_writer_busy"] == .bool(true))

        let receive = snapshot?["receive"]
        #expect(receive?["mode"] == .string("live_push"))
        #expect(receive?["committed_cursor"] == .number(42))
        #expect(receive?["live_sessions"] == .number(3))
        #expect(receive?["catch_up_passes"] == .number(4))
        #expect(receive?["catch_ups_total"] == .number(5))
        #expect(receive?["resume_requests"] == .number(6))
        #expect(receive?["deliver_frames"] == .number(19))
        #expect(receive?["inbox_gaps_total"] == .number(1))
        #expect(receive?["inbox_resets_total"] == .number(0))
        #expect(receive?["held_entries"] == .number(2))
        #expect(receive?["held_evicted_total"] == .number(1))
        #expect(receive?["ack_intents_pending"] == .number(3))
        #expect(receive?["legacy_unverified_total"] == .number(0))
        #expect(receive?["paused_reason"] == .string("none"))
        #expect(receive?["incarnation_unverified"] == .number(1))
        #expect(receive?["fallback_clock_unverified"] == .bool(false))

        // Verify exact SDK call arguments (diag.* have account nil; account.status carries the account).
        let calls = transport.calls.withLock { $0 }
        #expect(calls.map(\.method) == ["diag.snapshot", "diag.export", "account.status"])
        #expect(calls[0].accountID == nil)
        #expect(calls[1].accountID == nil)
        #expect(calls[2].accountID == "CANARY_ACCOUNT_ID_9911")
    }

    @Test func pathTraversalAndSymlinkEscapeEntriesAreStrictlyRejectedAndNeverRead() async throws {
        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let dataRoot = sandbox.appendingPathComponent("data", isDirectory: true)
        let diagDir = dataRoot.appendingPathComponent("diag", isDirectory: true)
        let subDir = diagDir.appendingPathComponent("sub", isDirectory: true)
        let exportDir = sandbox.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        // Place real files containing secret canaries at every traversal / invalid target!
        let accountDB = dataRoot.appendingPathComponent("account.db")
        try Data("CANARY_ACCOUNT_DB_CONTENTS\n".utf8).write(to: accountDB)
        let outsideSecret = sandbox.appendingPathComponent("secret.key")
        try Data("CANARY_OUTSIDE_SECRET_KEY\n".utf8).write(to: outsideSecret)
        try Data("CANARY_SUBDIR_FILE_CONTENTS\n".utf8).write(to: subDir.appendingPathComponent("a.ndjson"))
        try Data("CANARY_NON_NDJSON_TXT_CONTENTS\n".utf8).write(to: diagDir.appendingPathComponent("not-ndjson.txt"))
        try Data("CANARY_HIDDEN_DOT_NDJSON\n".utf8).write(to: diagDir.appendingPathComponent(".hidden.ndjson"))
        // Create an actual symlink inside diag/ that has a syntactically valid name but points outside diag/!
        let symlinkEscape = diagDir.appendingPathComponent("escape-link.ndjson")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: accountDB)
        // One legitimate diag file:
        try Data("{\"e\":\"safe.event\",\"s\":1}\n".utf8).write(to: diagDir.appendingPathComponent("cabi.1000.ndjson"))

        // Verify path validator directly as well.
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "../account.db") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/../../secret.key") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/../../secret.ndjson") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/sub/a.ndjson") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/not-ndjson.txt") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/.hidden.ndjson") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/..ndjson") == nil)
        #expect(SanitizedDiagnosticsExporter.validatedDiagFilename(from: "diag/cabi.1000.ndjson") == "cabi.1000.ndjson")

        let transport = ProxyTransport { request in
            switch request.method {
            case "diag.snapshot":
                return .object(["process": .string("cabi"), "level": .string("info")])
            case "diag.export":
                return .object([
                    "files": .array([
                        .string("../account.db"),
                        .string("diag/../../secret.key"),
                        .string("diag/sub/a.ndjson"),
                        .string("diag/not-ndjson.txt"),
                        .string("diag/.hidden.ndjson"),
                        .string("diag/escape-link.ndjson"),
                        .string("diag/cabi.1000.ndjson"),
                    ]),
                    "errors": .array([]),
                    "manifest": .object(["schema": .string("ramflux.diag.bundle.v1")]),
                ])
            default:
                throw BridgeError.invalidInput
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: RamfluxClient(transport: ProxyTransport { _ in .object([:]) }))
        let repository = NativeSettingsRepository(
            client: client,
            nodes: UnavailableNodeRepository(),
            updates: updates,
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir
        )

        guard case .success(let exportedURL) = await repository.exportSanitizedDiagnostics(account: nil) else {
            Issue.record("Diagnostic export unexpectedly failed")
            return
        }
        let rawData = try Data(contentsOf: exportedURL)
        let rawText = String(decoding: rawData, as: UTF8.self)
        for canary in [
            "CANARY_ACCOUNT_DB_CONTENTS",
            "CANARY_OUTSIDE_SECRET_KEY",
            "CANARY_SUBDIR_FILE_CONTENTS",
            "CANARY_NON_NDJSON_TXT_CONTENTS",
            "CANARY_HIDDEN_DOT_NDJSON",
            "../account.db",
            "secret.key",
            "not-ndjson.txt",
            "sub/a.ndjson",
        ] {
            #expect(!rawText.contains(canary), "Rejected traversal or symlink content leaked: \(canary)")
        }

        let parsed = try JSONDecoder().decode(JSONValue.self, from: rawData)
        guard case .array(let files) = parsed["ndjson_files"], files.count == 1 else {
            Issue.record("Expected only the single validated non-symlink file to be read")
            return
        }
        #expect(files[0]["path"] == .string("diag/cabi.1000.ndjson"))
        #expect(files[0]["lines"] == .array([.string("{\"e\":\"safe.event\",\"s\":1}")]))
        #expect(parsed["account_networking_summary"] == .null)
        #expect(transport.calls.withLock { $0.map(\.method) } == ["diag.snapshot", "diag.export"])
    }

    @Test func symlinkedDiagDirectoryIsRefusedWithoutReadingFiles() async throws {
        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let dataRoot = sandbox.appendingPathComponent("data", isDirectory: true)
        let outsideDir = sandbox.appendingPathComponent("outside", isDirectory: true)
        let exportDir = sandbox.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        try Data("CANARY_SYMLINKED_DIAG_DIR_SECRET\n".utf8).write(to: outsideDir.appendingPathComponent("cabi.1.ndjson"))
        try FileManager.default.createSymbolicLink(
            at: dataRoot.appendingPathComponent("diag"),
            withDestinationURL: outsideDir
        )

        let transport = ProxyTransport { request in
            switch request.method {
            case "diag.snapshot": return .object(["process": .string("cabi")])
            case "diag.export": return .object(["files": .array([.string("diag/cabi.1.ndjson")])])
            default: throw BridgeError.invalidInput
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: RamfluxClient(transport: ProxyTransport { _ in .object([:]) }))
        let repository = NativeSettingsRepository(
            client: client,
            nodes: UnavailableNodeRepository(),
            updates: updates,
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir
        )

        guard case .success(let exportedURL) = await repository.exportSanitizedDiagnostics(account: nil) else {
            Issue.record("Expected export to succeed with zero read files")
            return
        }
        let rawText = String(decoding: try Data(contentsOf: exportedURL), as: UTF8.self)
        #expect(!rawText.contains("CANARY_SYMLINKED_DIAG_DIR_SECRET"))
        let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(rawText.utf8))
        #expect(parsed["ndjson_files"] == .array([]))
    }

    @Test func bundleCapTruncatesOldestFilesAndLinesGracefully() async throws {
        #expect(SanitizedDiagnosticsExporter.maxBundleBytes == 2 * 1024 * 1024)

        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let dataRoot = sandbox.appendingPathComponent("data", isDirectory: true)
        let diagDir = dataRoot.appendingPathComponent("diag", isDirectory: true)
        let exportDir = sandbox.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let pad = String(repeating: "x", count: 160)
        let oldLines = (1...10).map { "{\"file\":1,\"seq\":\($0),\"pad\":\"\(pad)\"}" }.joined(separator: "\n") + "\n"
        let newLines = (1...10).map { "{\"file\":2,\"seq\":\($0),\"pad\":\"\(pad)\"}" }.joined(separator: "\n") + "\n"
        try Data(oldLines.utf8).write(to: diagDir.appendingPathComponent("cabi.0001.ndjson"))
        try Data(newLines.utf8).write(to: diagDir.appendingPathComponent("cabi.0002.ndjson"))

        let transport = ProxyTransport { request in
            switch request.method {
            case "diag.snapshot": return .object(["process": .string("cabi")])
            case "diag.export":
                return .object([
                    "files": .array([
                        .string("diag/cabi.0001.ndjson"),
                        .string("diag/cabi.0002.ndjson"),
                    ]),
                    "errors": .array([]),
                    "manifest": .object(["schema": .string("ramflux.diag.bundle.v1")]),
                ])
            default: throw BridgeError.invalidInput
            }
        }
        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: RamfluxClient(transport: ProxyTransport { _ in .object([:]) }))
        let capBytes = 1_600
        let repository = NativeSettingsRepository(
            client: client,
            nodes: UnavailableNodeRepository(),
            updates: updates,
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir,
            diagnosticMaxBundleBytes: capBytes
        )

        guard case .success(let exportedURL) = await repository.exportSanitizedDiagnostics(account: nil) else {
            Issue.record("Truncated export failed")
            return
        }
        let data = try Data(contentsOf: exportedURL)
        #expect(data.count <= capBytes)

        let parsed = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(parsed["truncated"] == .bool(true))
        guard case .array(let files) = parsed["ndjson_files"], !files.isEmpty else {
            Issue.record("Expected newest file lines to remain after truncation")
            return
        }
        // Newest file must be preserved, oldest file must be dropped, and newest line (seq 10) must be present!
        #expect(files.last?["path"] == .string("diag/cabi.0002.ndjson"))
        #expect(!files.contains { $0["path"] == .string("diag/cabi.0001.ndjson") })
        guard case .array(let keptLines) = files.last?["lines"], let newestLine = keptLines.last?.string else {
            Issue.record("Expected kept lines in newest file")
            return
        }
        #expect(newestLine.contains("\"seq\":10"))
    }

    @Test func exportFailsClosedOnCoreErrorOrMissingDataRootAndMarksUnavailableAccountStatus() async throws {
        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let dataRoot = sandbox.appendingPathComponent("data", isDirectory: true)
        let exportDir = sandbox.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        // 1. UnavailableSettingsRepository returns typed unavailableResource.
        guard case .failure(.unavailableResource("settings.unavailable.diagnosticExport")) =
                await UnavailableSettingsRepository().exportSanitizedDiagnostics(account: "a") else {
            Issue.record("Unavailable repository did not return diagnosticExport unavailable failure")
            return
        }

        // 2. NativeSettingsRepository without dataRoot fails closed.
        let noopClient = RamfluxClient(transport: ProxyTransport { _ in .object([:]) })
        let noRootRepo = NativeSettingsRepository(client: noopClient, nodes: UnavailableNodeRepository(), updates: NativeUpdateSource(client: noopClient))
        guard case .failure(.unavailableResource("settings.unavailable.diagnosticExport")) =
                await noRootRepo.exportSanitizedDiagnostics(account: "a") else {
            Issue.record("Repository without dataRoot must fail closed")
            return
        }

        // 3. Core error on diag.export fails closed and writes no temp file.
        let failingTransport = ProxyTransport { request in
            if request.method == "diag.snapshot" { return .object(["process": .string("cabi")]) }
            throw CoreFailure(code: 5, effect: .refused, reasonCode: "diag_unavailable")
        }
        let failingRepo = NativeSettingsRepository(
            client: RamfluxClient(transport: failingTransport),
            nodes: UnavailableNodeRepository(),
            updates: NativeUpdateSource(client: noopClient),
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir
        )
        guard case .failure = await failingRepo.exportSanitizedDiagnostics(account: nil) else {
            Issue.record("Core diag.export failure was swallowed")
            return
        }
        let written = (try? FileManager.default.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: nil)) ?? []
        #expect(written.isEmpty)

        // 4. account.status failure keeps diag_snapshot + diag_export and explicitly flags account_networking_unavailable.
        let lockedStatusTransport = ProxyTransport { request in
            switch request.method {
            case "diag.snapshot": return .object(["process": .string("cabi")])
            case "diag.export": return .object(["files": .array([])])
            case "account.status": throw CoreFailure(code: 5, effect: .refused, reasonCode: "app_locked")
            default: throw BridgeError.invalidInput
            }
        }
        let lockedStatusRepo = NativeSettingsRepository(
            client: RamfluxClient(transport: lockedStatusTransport),
            nodes: UnavailableNodeRepository(),
            updates: NativeUpdateSource(client: noopClient),
            dataRoot: dataRoot,
            diagnosticExportDirectory: exportDir
        )
        guard case .success(let exportedURL) = await lockedStatusRepo.exportSanitizedDiagnostics(account: "a") else {
            Issue.record("Export should succeed when diag.* succeeds and account.status is locked")
            return
        }
        let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: exportedURL))
        #expect(parsed["account_networking_summary"] == .null)
        #expect(parsed["account_networking_unavailable"] == .bool(true))
    }
}
