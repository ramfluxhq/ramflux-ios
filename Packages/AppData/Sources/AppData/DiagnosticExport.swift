// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Darwin
import RamfluxCore

/// Builds a strictly sanitized, bounded diagnostic bundle JSON file from Core's `diag.snapshot`,
/// `diag.export`, validated `<dataRoot>/diag/*.ndjson` sink files, and allowlisted networking/receive
/// telemetry from `account.status`. Never reads outside `<dataRoot>/diag/` and never emits account IDs,
/// usernames, display names, session IDs, incarnations, device IDs, contacts, messages, or keys.
enum SanitizedDiagnosticsExporter {
    static let schema = "ramflux.client.diag_export.v1"
    static let maxBundleBytes = 2 * 1024 * 1024
    static let exportDirectoryName = "ramflux-diag-export"
    private static let filePrefix = "ramflux-diagnostics-ios-"
    private static let fileExtension = ".json"

    struct BundledFile: Equatable, Sendable {
        let path: String
        var lines: [String]
        var truncated: Bool

        var jsonValue: JSONValue {
            .object([
                "lines": .array(lines.map(JSONValue.string)),
                "path": .string(path),
                "truncated": .bool(truncated),
            ])
        }
    }

    static func defaultExportDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(exportDirectoryName, isDirectory: true)
    }

    /// Validates that a Core-reported diagnostic file path is strictly `diag/<filename>.ndjson`
    /// with no parent traversal, no extra path separators, no hidden leading dot, and no NUL bytes.
    static func validatedDiagFilename(from rawPath: String) -> String? {
        guard rawPath.hasPrefix("diag/"),
              rawPath.hasSuffix(".ndjson"),
              !rawPath.contains("\0"),
              !rawPath.contains("\\"),
              !rawPath.contains("..") else {
            return nil
        }
        let filename = String(rawPath.dropFirst("diag/".count))
        guard !filename.isEmpty,
              filename != ".ndjson",
              !filename.hasPrefix("."),
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains(".."),
              !filename.contains("\0") else {
            return nil
        }
        let components = (rawPath as NSString).pathComponents
        guard components == ["diag", filename], rawPath == "diag/\(filename)" else {
            return nil
        }
        return filename
    }

    /// Extracts only validated `diag/<name>.ndjson` file paths, `errors`, and `manifest` from Core's
    /// `diag.export` response so rejected traversal entries never appear in the exported bundle.
    static func sanitizeDiagExport(_ raw: JSONValue) -> (sanitized: JSONValue, validPaths: [String], rejectedCount: Int) {
        var validPaths: [String] = []
        var rejectedCount = 0
        if case .array(let entries) = raw["files"] {
            for entry in entries {
                guard let path = entry.string, validatedDiagFilename(from: path) != nil else {
                    rejectedCount += 1
                    continue
                }
                if !validPaths.contains(path) {
                    validPaths.append(path)
                }
            }
        }
        var sanitized: [String: JSONValue] = [
            "files": .array(validPaths.map(JSONValue.string)),
        ]
        if let errors = raw["errors"] {
            sanitized["errors"] = errors
        }
        if let manifest = raw["manifest"] {
            sanitized["manifest"] = manifest
        }
        if rejectedCount > 0 {
            sanitized["rejected_files_count"] = .unsigned(UInt64(rejectedCount))
        }
        return (.object(sanitized), validPaths, rejectedCount)
    }

    /// Extracts ONLY the strict allowlist of sanitized networking/receive telemetry from `account.status`.
    /// Strips all identifiers, names, session IDs, incarnation strings, device lists, and account data.
    static func sanitizeAccountStatus(_ status: JSONValue) -> JSONValue {
        var summary: [String: JSONValue] = [:]
        if let networking = status["networking"]?.string {
            summary["networking"] = .string(networking)
        }
        if let transport = status["active_transport_kind"]?.string {
            summary["active_transport_kind"] = .string(transport)
        }
        if let deliveryMode = status["session_delivery_mode"]?.string {
            summary["session_delivery_mode"] = .string(deliveryMode)
        }
        if case .object(let rawSnapshot) = status["networking_snapshot"] {
            var snapshot: [String: JSONValue] = [:]
            if let state = rawSnapshot["state"]?.string {
                snapshot["state"] = .string(state)
            }
            if let phase = rawSnapshot["phase"]?.string {
                snapshot["phase"] = .string(phase)
            }
            if let generation = allowlistedNumber(rawSnapshot["generation"]) {
                snapshot["generation"] = generation
            }
            if let attempt = allowlistedNumber(rawSnapshot["attempt"]) {
                snapshot["attempt"] = attempt
            }
            if let lastReason = rawSnapshot["last_reason"]?.string {
                snapshot["last_reason"] = .string(lastReason)
            }
            if let cause = sanitizeNetworkingCause(rawSnapshot["cause"]) {
                snapshot["cause"] = cause
            }
            if let retryAfterMs = allowlistedNumber(rawSnapshot["retry_after_ms"]) {
                snapshot["retry_after_ms"] = retryAfterMs
            }
            if let busy = rawSnapshot["gateway_writer_busy"]?.bool {
                snapshot["gateway_writer_busy"] = .bool(busy)
            }
            if case .object(let rawReceive) = rawSnapshot["receive"] {
                var receive: [String: JSONValue] = [:]
                if let mode = rawReceive["mode"]?.string {
                    receive["mode"] = .string(mode)
                }
                for key in [
                    "committed_cursor",
                    "live_sessions",
                    "catch_up_passes",
                    "catch_ups_total",
                    "resume_requests",
                    "deliver_frames",
                    "inbox_gaps_total",
                    "inbox_resets_total",
                    "held_entries",
                    "held_evicted_total",
                    "ack_intents_pending",
                    "legacy_unverified_total",
                    "incarnation_unverified",
                ] {
                    if let number = allowlistedNumber(rawReceive[key]) {
                        receive[key] = number
                    }
                }
                if let pausedReason = rawReceive["paused_reason"]?.string {
                    receive["paused_reason"] = .string(pausedReason)
                }
                if let fallbackClock = rawReceive["fallback_clock_unverified"]?.bool {
                    receive["fallback_clock_unverified"] = .bool(fallbackClock)
                }
                if !receive.isEmpty {
                    snapshot["receive"] = .object(receive)
                }
            }
            if !snapshot.isEmpty {
                summary["networking_snapshot"] = .object(snapshot)
            }
        }
        return .object(summary)
    }

    static func export(
        gateway: ProxyGateway,
        dataRoot: URL,
        account: String?,
        exportDirectory: URL = defaultExportDirectory(),
        maxBundleBytes: Int = maxBundleBytes,
        now: Date = Date(),
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-",
        appBuild: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    ) async throws -> URL {
        let diagSnapshot = try await gateway.call(.diagSnapshot, account: nil, body: .object([:]))
        let rawDiagExport = try await gateway.call(.diagExport, account: nil, body: .object([:]))
        let (sanitizedDiagExport, validPaths, _) = sanitizeDiagExport(rawDiagExport)

        let accountSummary: JSONValue
        var accountStatusUnavailable = false
        if let account {
            do {
                let status = try await gateway.call(.accountStatus, account: account, body: .object([:]))
                accountSummary = sanitizeAccountStatus(status)
            } catch {
                accountSummary = .null
                accountStatusUnavailable = true
            }
        } else {
            accountSummary = .null
        }

        let isoTimestamp = formatISO8601UTC(now)
        let filenameTimestamp = formatFilenameUTC(now)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        func makeDocument(files: [BundledFile], truncated: Bool) -> JSONValue {
            var root: [String: JSONValue] = [
                "account_networking_summary": accountSummary,
                "app_build": .string(appBuild),
                "app_version": .string(appVersion),
                "diag_export": sanitizedDiagExport,
                "diag_snapshot": diagSnapshot,
                "exported_at_utc": .string(isoTimestamp),
                "ndjson_files": .array(files.map(\.jsonValue)),
                "platform": .string("ios"),
                "schema": .string(schema),
                "truncated": .bool(truncated),
            ]
            if accountStatusUnavailable {
                root["account_networking_unavailable"] = .bool(true)
            }
            return .object(root)
        }

        let baseBytes = try encoder.encode(makeDocument(files: [], truncated: true)).count
        var remainingBudget = max(0, maxBundleBytes - baseBytes)
        var bundleTruncated = false
        var keptFilesReversed: [BundledFile] = []

        if let canonicalDiagDir = validatedDiagDirectory(in: dataRoot) {
            for rawPath in validPaths.reversed() {
                guard let filename = validatedDiagFilename(from: rawPath) else { continue }
                let emptyEntry = BundledFile(path: rawPath, lines: [], truncated: true).jsonValue
                let entryOverhead = ((try? encoder.encode(emptyEntry).count) ?? (rawPath.utf8.count + 48)) + 1
                guard remainingBudget >= entryOverhead else {
                    bundleTruncated = true
                    break
                }
                let lineBudget = remainingBudget - entryOverhead
                guard let readResult = readBoundedDiagLines(
                    filename: filename,
                    in: canonicalDiagDir,
                    maxReadBytes: max(1, lineBudget)
                ) else {
                    continue
                }

                var fileTruncated = readResult.truncatedFromHead
                if fileTruncated {
                    bundleTruncated = true
                }

                var keptLinesReversed: [String] = []
                var linesBytes = 0
                for line in readResult.lines.reversed() {
                    let encodedSize = jsonStringEncodedByteCount(line) + 1
                    if linesBytes + encodedSize <= lineBudget {
                        keptLinesReversed.append(line)
                        linesBytes += encodedSize
                    } else {
                        fileTruncated = true
                        bundleTruncated = true
                        break
                    }
                }

                if !keptLinesReversed.isEmpty || !fileTruncated {
                    keptFilesReversed.append(BundledFile(
                        path: rawPath,
                        lines: keptLinesReversed.reversed(),
                        truncated: fileTruncated
                    ))
                    remainingBudget = max(0, remainingBudget - (entryOverhead + linesBytes))
                }

                if fileTruncated {
                    bundleTruncated = true
                    break
                }
            }
        }

        var keptFiles = Array(keptFilesReversed.reversed())
        var encoded = try encoder.encode(makeDocument(files: keptFiles, truncated: bundleTruncated))

        // Final strict cap guard: trim oldest lines/files until encoded JSON strictly fits <= maxBundleBytes.
        while encoded.count > maxBundleBytes, !keptFiles.isEmpty {
            bundleTruncated = true
            if !keptFiles[0].lines.isEmpty {
                keptFiles[0].lines.removeFirst()
                keptFiles[0].truncated = true
                if keptFiles[0].lines.isEmpty {
                    keptFiles.removeFirst()
                }
            } else {
                keptFiles.removeFirst()
            }
            encoded = try encoder.encode(makeDocument(files: keptFiles, truncated: bundleTruncated))
        }

        return try writeExportFile(encoded, directory: exportDirectory, timestamp: filenameTimestamp)
    }

    private static func validatedDiagDirectory(in dataRoot: URL) -> URL? {
        let canonicalRoot = dataRoot.resolvingSymlinksInPath().standardizedFileURL
        let diagURL = canonicalRoot.appendingPathComponent("diag", isDirectory: true)
        var statInfo = stat()
        guard lstat(diagURL.path, &statInfo) == 0 else { return nil }
        guard (statInfo.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let canonicalDiag = diagURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalDiag.path == diagURL.path else { return nil }
        return canonicalDiag
    }

    private struct BoundedReadResult {
        let lines: [String]
        let truncatedFromHead: Bool
    }

    /// Reads at most `maxReadBytes` from the tail of a regular file strictly inside `canonicalDiagDir`.
    /// Uses `lstat` + `O_NOFOLLOW` + `fstat` to prevent symlink escapes and non-regular file opens.
    private static func readBoundedDiagLines(
        filename: String,
        in canonicalDiagDir: URL,
        maxReadBytes: Int
    ) -> BoundedReadResult? {
        let candidate = canonicalDiagDir.appendingPathComponent(filename, isDirectory: false)
        var linkStat = stat()
        guard lstat(candidate.path, &linkStat) == 0,
              (linkStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.deletingLastPathComponent().path == canonicalDiagDir.path,
              resolved.lastPathComponent == filename else {
            return nil
        }

        let fd = Darwin.open(candidate.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var openStat = stat()
        guard fstat(fd, &openStat) == 0,
              (openStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        let fileSize = max(Int64(0), Int64(openStat.st_size))
        let cap = Int64(max(1, maxReadBytes))
        let truncatedFromHead = fileSize > cap
        let bytesToRead = Int(min(fileSize, cap))
        if truncatedFromHead {
            let offset = fileSize - cap
            guard lseek(fd, off_t(offset), SEEK_SET) == off_t(offset) else { return nil }
        }

        var rawBytes = Data()
        rawBytes.reserveCapacity(bytesToRead)
        var chunk = [UInt8](repeating: 0, count: min(65_536, max(1, bytesToRead)))
        while rawBytes.count < bytesToRead {
            let remaining = bytesToRead - rawBytes.count
            let count = chunk.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, min(remaining, ptr.count))
            }
            if count > 0 {
                rawBytes.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        // If we seeked past byte 0, drop the leading partial line so we never split a UTF-8 sequence or JSON record.
        var slice = rawBytes[...]
        if truncatedFromHead {
            if let firstNewline = slice.firstIndex(of: 0x0A) {
                slice = slice[slice.index(after: firstNewline)...]
            } else {
                return BoundedReadResult(lines: [], truncatedFromHead: true)
            }
        }

        var lines: [String] = []
        var lineStart = slice.startIndex
        while lineStart < slice.endIndex {
            let lineEnd = slice[lineStart...].firstIndex(of: 0x0A) ?? slice.endIndex
            var contentEnd = lineEnd
            if contentEnd > lineStart, slice[slice.index(before: contentEnd)] == 0x0D {
                contentEnd = slice.index(before: contentEnd)
            }
            if contentEnd > lineStart {
                lines.append(String(decoding: slice[lineStart..<contentEnd], as: UTF8.self))
            }
            lineStart = lineEnd < slice.endIndex ? slice.index(after: lineEnd) : slice.endIndex
        }

        return BoundedReadResult(lines: lines, truncatedFromHead: truncatedFromHead)
    }

    private static func writeExportFile(_ data: Data, directory: URL, timestamp: String) throws -> URL {
        let fm = FileManager.default
        var dirStat = stat()
        if lstat(directory.path, &dirStat) == 0 {
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw AppFailure.localStorage
            }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        if let existing = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for item in existing where item.pathExtension == "json" {
                try? fm.removeItem(at: item)
            }
        }

        let target = directory.appendingPathComponent("\(filePrefix)\(timestamp)\(fileExtension)", isDirectory: false)
        try data.write(to: target, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        return target
    }

    private static func sanitizeNetworkingCause(_ value: JSONValue?) -> JSONValue? {
        guard let value else { return nil }
        switch value {
        case .string(let text):
            return .string(text)
        case .object(let fields):
            var sanitized: [String: JSONValue] = [:]
            if let kind = fields["kind"]?.string { sanitized["kind"] = .string(kind) }
            if let retryAfter = allowlistedNumber(fields["retry_after_ms"]) { sanitized["retry_after_ms"] = retryAfter }
            if let code = fields["code"]?.string { sanitized["code"] = .string(code) }
            if case .object(let capacity) = fields["capacity"] {
                var cap: [String: JSONValue] = [:]
                if let scope = capacity["scope"]?.string { cap["scope"] = .string(scope) }
                if let resetsAt = allowlistedNumber(capacity["resets_at_unix"]) { cap["resets_at_unix"] = resetsAt }
                if !cap.isEmpty { sanitized["capacity"] = .object(cap) }
            }
            return sanitized.isEmpty ? nil : .object(sanitized)
        default:
            return nil
        }
    }

    private static func allowlistedNumber(_ value: JSONValue?) -> JSONValue? {
        switch value {
        case .unsigned(let v): .unsigned(v)
        case .number(let v) where v.isFinite: .number(v)
        default: nil
        }
    }

    /// Exact UTF-8 byte count of a JSON-encoded string using `.withoutEscapingSlashes`.
    private static func jsonStringEncodedByteCount(_ text: String) -> Int {
        var total = 2 // surrounding quotes
        for byte in text.utf8 {
            switch byte {
            case 0x22, 0x5C, 0x08, 0x0C, 0x0A, 0x0D, 0x09:
                total += 2
            case 0x00...0x1F:
                total += 6 // \u00XX
            default:
                total += 1
            }
        }
        return total
    }

    private static func formatISO8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func formatFilenameUTC(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}
