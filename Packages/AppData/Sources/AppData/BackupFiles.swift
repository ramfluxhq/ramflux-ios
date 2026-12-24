// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
private final class BackupFileCancellation: Sendable {
    let flag = Mutex(false)
    func cancel() { flag.withLock { $0 = true } }
    var cancelled: Bool { flag.withLock { $0 } }
}
/// A restore job this install started, kept on disk so a relaunch can find it again (`account.backup.jobs` and the
/// account list decide what happened to it). It holds no secret, path or archive content: the job id, the local account
/// the authenticated archive names, and whether an installation was asked for and not definitely refused.
/// `scope` is the open account a merge was installed into (absent for a new install); such an entry only carries the
/// install mark, so a lost reply never leads to a second installation after a relaunch either.
/// `markedAt` is when the install mark was set; a mark clears `BackupFiles.markLifetime` after it (rule 7, expiry).
struct PendingRestore: Codable, Equatable, Sendable {
    let jobID: String
    var accountID: String?
    var merge: Bool?
    var scope: String? = nil
    var installRequested: Bool
    var markedAt: Date? = nil
}
/// Bounded file work stays on one worker, outside the UI and Swift cooperative executor.
final class BackupFiles: Sendable {
    let root: URL
    /// The wall clock install marks are set and expired by; a mark must outlive a relaunch, so it is never a monotonic clock.
    let now: @Sendable () -> Date
    private let worker = OperationQueue()
    init(root: URL, now: @escaping @Sendable () -> Date = { Date() }) { self.root = root; self.now = now; worker.maxConcurrentOperationCount = 1 }
    private func run<T: Sendable>(_ operation: @escaping @Sendable (BackupFileCancellation) throws -> T) async throws -> T {
        let cancellation = BackupFileCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                worker.addOperation { continuation.resume(with: Result { try operation(cancellation) }) }
            }
        } onCancel: { cancellation.cancel() }
    }
    private func prepare() throws {
        if FileManager.default.fileExists(atPath: root.path), try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { throw AppFailure.invalidInput }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw AppFailure.invalidInput }
        var url = root; var values = URLResourceValues(); values.isExcludedFromBackup = true; try url.setResourceValues(values)
    }
    func exportPath() async throws -> URL { try await run { [self] token in
        guard !token.cancelled else { throw CancellationError() }; try prepare()
        return root.appendingPathComponent(UUID().uuidString + ".rfb")
    } }
    func copyImport(_ source: URL) async throws -> URL { try await run { [self] token in
        guard source.isFileURL else { throw AppFailure.invalidInput }; try prepare()
        let scoped = source.startAccessingSecurityScopedResource(); defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw AppFailure.invalidInput }
        // Refuse a known oversize file before copying; the copy loop still enforces the bound.
        if let size = values.fileSize, size > Self.importLimitBytes { throw AppFailure.backup(.importTooLarge) }
        let target = root.appendingPathComponent(UUID().uuidString + ".rfb")
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw AppFailure.localStorage }
        var complete = false; defer { if !complete { try? FileManager.default.removeItem(at: target) } }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: target)
        defer { try? input.close(); try? output.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30)); var total = 0
        while true {
            guard !token.cancelled, ContinuousClock.now < deadline else { throw CancellationError() }
            guard let chunk = try input.read(upToCount: 65_536), !chunk.isEmpty else { break }
            total += chunk.count
            guard total <= Self.importLimitBytes else { throw AppFailure.backup(.importTooLarge) }
            try output.write(contentsOf: chunk)
        }
        guard total > 0 else { throw AppFailure.invalidData }; complete = true; return target
    } }
    /// The pending-restore record lives in a subdirectory, so no job path (whose parent must be `root`) can name it.
    private var pendingURL: URL { root.appendingPathComponent("state", isDirectory: true).appendingPathComponent("pending-restores.json") }
    /// At most this many install marks (`installRequested`) are kept at once, matching Android. A mark is never dropped to
    /// make room: while this many are held, a new installation is refused (`BackupIssue.unknownInstallsFull`) until a mark is
    /// settled by positive evidence.
    static let markLimit = 16
    /// At most this many entries are kept in all, the SDK's retained job history. Room is made only by dropping the oldest
    /// entry without a mark (a job remembered for listing after a relaunch); a mark is never dropped.
    static let pendingLimit = 32
    /// The largest record read or written; a change that would write a larger record is refused, never truncated.
    static let pendingRecordBytes = 64 * 1024
    /// An install mark clears this long after it was set: core's staging window (30 minutes) has then ended, so the job can
    /// no longer be installed. That is positive evidence, and it covers removed accounts, process death and jobs that left
    /// the listing. The 5 minutes beyond the window are a margin for clock and delivery skew.
    static let markLifetime: TimeInterval = 35 * 60
    /// Applies the expiry to every install mark, as of `now`. A mark without a set-time (a record from an earlier build) is
    /// stamped with `now`, the time it is first read; a set-time in the future is treated as `now`. A mark at least
    /// `markLifetime` old is cleared: an open account's entry only carries the mark and is removed, a new install's entry is
    /// kept for listing without its mark. Nothing else is ever cleared here.
    static func expireMarks(in entries: inout [PendingRestore], now: Date) {
        entries = entries.compactMap { entry in
            guard entry.installRequested else { return entry }
            var entry = entry
            if let set = entry.markedAt, set <= now {
                guard now.timeIntervalSince(set) < markLifetime else {
                    if entry.scope != nil { return nil }
                    entry.installRequested = false; entry.markedAt = nil; return entry
                }
            } else {
                entry.markedAt = now
            }
            return entry
        }
    }
    /// Makes room for one more entry in `entries` by dropping the oldest entries that hold no install mark. Returns false
    /// when there is no room without dropping a mark: the caller then leaves the entry out (or refuses the installation).
    static func makeRoom(in entries: inout [PendingRestore]) -> Bool {
        while entries.count >= pendingLimit {
            guard let oldest = entries.firstIndex(where: { !$0.installRequested }) else { return false }
            entries.remove(at: oldest)
        }
        return true
    }
    /// The pending restores, for listing only: an absent or unreadable record reads as none. Every change goes through
    /// `updatePendingRestores`, which refuses an unreadable record instead.
    /// Expired marks are left out and a record from an earlier build is stamped; that change is written back when it can be.
    func pendingRestores() async -> [PendingRestore] {
        (try? await run { [self] _ in
            let current = try readPending()
            var entries = current
            Self.expireMarks(in: &entries, now: now())
            if entries != current { try? writePending(entries) }
            return entries
        }) ?? []
    }
    /// Reads, changes and writes the pending restores in one step on the file worker, so no other read or write can land
    /// between them. A record that exists but cannot be read (a link, oversize, undecodable) is refused with `.localStorage`
    /// and left as it is: it may hold an install mark. `change` sees the record with expired marks already cleared (so the
    /// mark cap counts live marks only), and a mark it sets without a set-time is stamped with the current time. The record
    /// is written only when it changed.
    func updatePendingRestores<T: Sendable>(_ change: @escaping @Sendable (inout [PendingRestore]) throws -> T) async throws -> T {
        try await run { [self] _ in
            let current = try readPending()
            var entries = current
            let time = now()
            Self.expireMarks(in: &entries, now: time)
            let result = try change(&entries)
            Self.expireMarks(in: &entries, now: time)
            if entries != current { try writePending(entries) }
            return result
        }
    }
    /// Write options of the record: written whole, and readable only while the device is unlocked.
    static let pendingWriteOptions: Data.WritingOptions = [.atomic, .completeFileProtection]
    /// An absent record is none; one that exists and cannot be read is a `.localStorage` failure.
    private func readPending() throws -> [PendingRestore] {
        let url = pendingURL
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        catch { throw AppFailure.localStorage }
        guard attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? NSNumber, size.intValue <= Self.pendingRecordBytes,
              let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([PendingRestore].self, from: data) else { throw AppFailure.localStorage }
        // Every entry is kept, even beyond the limits (a record from an earlier build): an entry may hold an install mark.
        return entries
    }
    /// Replaces the pending restores (an empty list removes the record), newest last. Nothing is truncated here: a record
    /// that would exceed `pendingRecordBytes` is refused with `.localStorage`, so the change (and any installation that
    /// waits on it) does not go ahead.
    private func writePending(_ entries: [PendingRestore]) throws {
        try prepare()
        let url = pendingURL, directory = url.deletingLastPathComponent()
        if entries.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw AppFailure.invalidInput }
        let data = try JSONEncoder().encode(entries)
        guard data.count <= Self.pendingRecordBytes else { throw AppFailure.localStorage }
        #if os(iOS)
        try data.write(to: url, options: Self.pendingWriteOptions)
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    /// The phone's import bound; larger archives are refused while copying, before the SDK sees them.
    static let importLimitBytes = 256 * 1024 * 1024
    /// Removes a private archive file; paths outside the private directory are ignored.
    func remove(path: String) async {
        guard let url = shareURL(path: path) else { return }
        _ = try? await run { _ in try FileManager.default.removeItem(at: url) }
    }
    func shareURL(path: String) -> URL? {
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        guard candidate.deletingLastPathComponent() == root.standardizedFileURL,
              candidate.resolvingSymlinksInPath().deletingLastPathComponent() == root.resolvingSymlinksInPath(),
              (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
              (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return candidate
    }
}
