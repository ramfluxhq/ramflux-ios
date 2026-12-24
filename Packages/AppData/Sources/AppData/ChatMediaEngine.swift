// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CryptoKit
import RamfluxCore
import RFMedia

/// The private media store: decrypted originals and the send outbox, per account, under
/// Application Support (not Caches: after the relay window the local copy is the only copy),
/// excluded from backup, with complete-unless-open file protection on iOS. Originals live in
/// `originals/<hash of conversation id>/<hash of message id>-<index>`; a sender's file name is
/// never used as a path.
///
/// Eviction policy: originals are never evicted silently. They leave the device only when the
/// sender erases the message, the user deletes it, or the user clears media in storage
/// management (per conversation or for the account); a cleared item whose relay window has
/// passed cannot be downloaded again. Staged outbox files leave when their send is admitted or
/// discarded, and unreferenced staged files older than ten minutes are swept after unlock.
/// Share copies are removed when the sheet closes. Decoded images live only in the bounded
/// memory cache of the image pipeline; there is no derived disk cache.
struct MediaStore: Sendable {
    let base: URL
    init(base: URL? = nil) {
        self.base = base ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory).appendingPathComponent("RamfluxMedia", isDirectory: true)
    }
    func accountRoot(_ account: String) -> URL { base.appendingPathComponent(Self.hash(account), isDirectory: true) }
    func originals(_ account: String) -> URL { accountRoot(account).appendingPathComponent("originals", isDirectory: true) }
    func outbox(_ account: String) -> URL { accountRoot(account).appendingPathComponent("outbox", isDirectory: true) }
    /// Transient copies for the share sheet, removed when the sheet closes.
    func share(_ account: String) -> URL { accountRoot(account).appendingPathComponent("share", isDirectory: true) }
    func conversation(_ account: String, _ conversation: String) -> URL { originals(account).appendingPathComponent(Self.hash(conversation), isDirectory: true) }
    func file(_ account: String, conversation: String, message: String, index: Int) -> URL {
        file(account, conversation: conversation, message: message, index: index, safeExtension: nil)
    }
    func file(_ account: String, conversation: String, message: String, index: Int, safeExtension: String?) -> URL {
        let baseName = Self.hash(MessagePage.normalizeIdentifier(message)) + "-" + String(index)
        let validatedExt = safeExtension.flatMap { MediaPreviewFile.isSafeExtension($0) ? $0 : nil }
        let fileName = validatedExt.map { baseName + "." + $0 } ?? baseName
        return self.conversation(account, conversation).appendingPathComponent(fileName)
    }
    func file(_ account: String, _ attachment: AttachmentRecord) -> URL { file(account, conversation: attachment.conversationID, message: attachment.messageID, index: attachment.index) }
    func existing(_ account: String, _ attachment: AttachmentRecord) -> URL? {
        existing(account, conversation: attachment.conversationID, message: attachment.messageID, index: attachment.index)
    }
    /// Looks up a previously cached original by exact extensionless path or allowlisted extension variant
    /// (`<hash>-<index>` or `<hash>-<index>.<safeExt>`), returning nil when missing, evicted, or non-regular.
    func existing(_ account: String, conversation: String, message: String, index: Int) -> URL? {
        let directory = self.conversation(account, conversation)
        let prefix = Self.hash(MessagePage.normalizeIdentifier(message)) + "-" + String(index)
        let plain = directory.appendingPathComponent(prefix)
        if Self.isRegularFile(plain) { return plain }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        let dotted = prefix + "."
        for name in names.sorted() where name.hasPrefix(dotted) {
            let ext = String(name.dropFirst(dotted.count))
            guard !ext.contains("."), MediaPreviewFile.isSafeExtension(ext) else { continue }
            let candidate = directory.appendingPathComponent(name)
            if Self.isRegularFile(candidate) { return candidate }
        }
        return nil
    }
    /// Atomically persists a decrypted attachment original under the account's protected media store,
    /// replacing any prior variant for `(conversation, message, index)` without ever using raw sender names.
    func saveOriginal(_ data: Data, account: String, conversation: String, message: String, index: Int, safeExtension: String?) throws -> URL {
        let directory = self.conversation(account, conversation)
        try prepare(directory)
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: Self.attributes) else {
            throw AppFailure.localStorage
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            let prefix = Self.hash(MessagePage.normalizeIdentifier(message)) + "-" + String(index)
            let dotted = prefix + "."
            if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                for name in names where name == prefix || (name.hasPrefix(dotted) && !name.hasSuffix(".part")) {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            }
            let target = file(account, conversation: conversation, message: message, index: index, safeExtension: safeExtension)
            try FileManager.default.moveItem(at: temporary, to: target)
            return target
        } catch {
            throw error
        }
    }
    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
    func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: Self.attributes)
        var root = base
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }
    /// Removes every stored original of a message (all indexes, in whichever conversation).
    func purge(_ account: String, message: String) {
        let prefix = Self.hash(MessagePage.normalizeIdentifier(message)) + "-"
        let root = originals(account)
        guard let groups = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for group in groups {
            let directory = root.appendingPathComponent(group, isDirectory: true)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names where name.hasPrefix(prefix) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
        }
    }
    func purgeConversation(_ account: String, conversation: String) { try? FileManager.default.removeItem(at: self.conversation(account, conversation)) }
    /// Downloaded originals and share copies only; staged files of queued sends stay.
    func purgeOriginals(_ account: String) {
        try? FileManager.default.removeItem(at: originals(account)); try? FileManager.default.removeItem(at: share(account))
    }
    func purgeAccount(_ account: String) { try? FileManager.default.removeItem(at: accountRoot(account)) }
    func usage(_ account: String) -> MediaUsage { MediaUsage(originals: Self.size(originals(account)), outbox: Self.size(outbox(account))) }
    func usage(_ account: String, conversation: String) -> Int64 { Self.size(self.conversation(account, conversation)) }
    /// Removes staged files no queued send refers to and older than `age` seconds.
    func sweepOutbox(_ account: String, keeping: Set<String>, age: TimeInterval = 600, now: Date = Date()) {
        let directory = outbox(account)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where !keeping.contains(name) {
            let url = directory.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) >= age { try? FileManager.default.removeItem(at: url) }
        }
    }
    static func size(_ directory: URL) -> Int64 {
        guard let items = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items { total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }
    static func hash(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
    static var attributes: [FileAttributeKey: Any] {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUnlessOpen, .posixPermissions: 0o700]
        #else
        [.posixPermissions: 0o700]
        #endif
    }
}

/// Progress of one in-flight media send, published to the chat that shows its outbox row.
public struct MediaSendProgress: Sendable, Equatable {
    public let operationID: String
    public let progress: OutboxEntry.Progress
    /// Set when a send that was paused while it uploaded ended after the queue moved on: the chat
    /// reads its outbox again, and follows the message when the SDK admitted it.
    public let ended: SendOutcome?
    public let isEnd: Bool
    public init(operationID: String, progress: OutboxEntry.Progress) { self.operationID = operationID; self.progress = progress; ended = nil; isEnd = false }
    public init(endOf operationID: String, admitted: SendOutcome?) { self.operationID = operationID; progress = .uploading(nil); ended = admitted; isEnd = true }
}

/// Runs attachment imports and uploads through the SDK. One instance per repository; imports
/// are de-duplicated per attachment and limited to three at a time per process.
///
/// Lock gate: the engine acts for an account only while that account is open here. An account is
/// open only after `openAccount` (a new engine has none open, so nothing runs before the first
/// unlock), and every opening starts a new epoch. Every automatic step captures the epoch when it
/// starts and asks `isOpen(account, epoch)` before each SDK call and after each await; a lock,
/// sign-out or removal closes the account and bumps its epoch at once, so a step that began before
/// it stops at its next check. No other code reads the open set.
actor ChatMediaEngine {
    /// The SDK step a media send is in, for the debug trace of a failure.
    private var stage = ""
    static let chunk = 524_288
    private let gateway: ProxyGateway
    let store: MediaStore
    private let pause: @Sendable (Int) async throws -> Void
    private var enabled: Set<String> = []
    private var imports: [String: Task<MediaTransferState, Never>] = [:]
    /// Import handles open in the SDK per account, cancelled by a purge.
    private var liveImports: [String: Set<String>] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Media sends (`account NUL operation`) still preparing, which a cancel may stop.
    private var cancellable: Set<String> = []
    private var cancelRequested: Set<String> = []
    /// Prepares begun by each running send with their generations.
    private var begun: [String: [(id: String, generation: UInt64)]] = [:]
    private var listeners: [UUID: (account: String, conversation: String, continuation: AsyncStream<MediaSendProgress>.Continuation)] = [:]
    /// Sends inside `conversation.send`, by `account NUL operation`, with what their transfer
    /// snapshots reported so far.
    private var uploads: [String: Upload] = [:]
    /// Which running send a prepare belongs to.
    private var prepareOwner: [String: String] = [:]
    /// Confirmed bytes per prepare from `attachment.transfer.list`, per account, shown until the
    /// first snapshot of a resumed send arrives.
    private var listed: [String: [String: (unique: UInt64, total: UInt64)]] = [:]
    /// Prepares `attachment.transfer.list` reported paused, per account.
    private var listedPaused: [String: Set<String>] = [:]
    private var feed: Task<Void, Never>?
    /// Sends the user deleted for everyone: from then on no `conversation.send` is issued for them
    /// except the delete's own replay.
    private var deleteRequested: Set<String> = []
    /// The message a deleted send's own call returned, for its delete for everyone. Never logged.
    private var learned: [String: String] = [:]
    /// Accounts open here and the epoch of each (see the type comment).
    private var open: Set<String> = []
    private var epochs: [String: UInt64] = [:]
    /// The epoch whose unlock pass has run, per account.
    private var passEpoch: [String: UInt64] = [:]
    /// Accounts whose media were purged: nothing recreates their media folders until the next open.
    private var purged: Set<String> = []
    private let clock: @Sendable () -> ContinuousClock.Instant
    /// Media `conversation.send` calls open at once, paused ones included. Each holds one of the
    /// bridge's 64 admission slots (and one of the SDK's 64 operations) until it ends, but no worker
    /// thread; the bound keeps at least 48 slots for every other call. Further sends wait here,
    /// still cancellable, with their row pending.
    private let laneLimit: Int
    private var laneHeld = 0
    private var laneWaiters: [(key: String, continuation: CheckedContinuation<Bool, Never>)] = []
    /// Waiters dropped because their account locked or left; they end as locked and stay queued.
    private var laneDropped: Set<String> = []
    /// Running sends the user paused (`account NUL operation`). Any other pause the SDK reports is
    /// its own (a lock drained the upload and the replay started paused) and is resumed at once.
    private var userPaused: Set<String> = []
    /// Per running send: lets its flush go on with the messages behind it while a pause the SDK made
    /// on its own is being resumed, or while the send waits for an earlier copy of itself; called once.
    private var stepAside: [String: @Sendable () async -> Void] = [:]
    /// Checks after a replay has started that resume a pause the SDK carried over from a drain.
    private var nudges: [String: Task<Void, Never>] = [:]
    /// Entries (`account NUL operation`) with a cancel-then-read running (a new-key decision or a
    /// delete for everyone), and the runs waiting for it: one at a time per entry, because a cancel
    /// does not move the generation and a read followed by a cancel is not atomic.
    private var entryRuns: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// The last generation the SDK reported for each prepare (status and cancel replies), stored in
    /// the entry for the purge.
    private var knownGenerations: [String: UInt64] = [:]
    /// Hides of known messages ("Remove from this phone") that met a closed account, per account:
    /// sent at its next open. Memory only.
    private var deferredHides: [String: [(conversation: String, message: String, operationID: String)]] = [:]
    /// Test seam: when false, pauses the SDK made on its own are never resumed by this client.
    private var systemResumes = true
    /// Recent terminal `conversation.send.changed` events for async `storedResult` / delete correlation.
    /// Bounded; memory only, never logged.
    private struct RecordedSendEvent: Sendable {
        let account: String
        let event: SendChangedEvent
    }
    private var recentSendEvents: [RecordedSendEvent] = []
    private var sendWaiters: [UUID: (account: String, operationID: String, clientMessageID: String?, continuation: CheckedContinuation<SendChangedEvent?, Never>)] = [:]
    static let mediaSendLane = 16
    /// Waits (ms) after a replay starts before each check for a pause the SDK carried over.
    static let replayChecks = [1_000, 3_000, 8_000, 20_000]
    init(gateway: ProxyGateway, store: MediaStore, pause: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) },
         clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }, laneLimit: Int = ChatMediaEngine.mediaSendLane) {
        self.gateway = gateway; self.store = store; self.pause = pause; self.clock = clock; self.laneLimit = max(1, laneLimit)
    }

    /// One send's upload as its transfer snapshots describe it. Counts are ciphertext bytes.
    struct Upload {
        let account: String
        let conversation: String
        let operationID: String
        /// Prepares in item order with the plaintext size of each staged file.
        let prepares: [(id: String, size: UInt64)]
        var reported: [String: (generation: UInt64, uploaded: UInt64, total: UInt64, paused: Bool)] = [:]
        var shown: Double?
        var lastPublished: ContinuousClock.Instant?
        /// Upload fraction: confirmed over total ciphertext of all prepares; a
        /// prepare without a snapshot yet counts with its plaintext size and nothing confirmed.
        func fraction(listed: [String: (unique: UInt64, total: UInt64)]) -> Double? {
            var done: UInt64 = 0, total: UInt64 = 0, known = false
            for prepare in prepares {
                if let report = reported[prepare.id], report.total > 0 { done += min(report.uploaded, report.total); total += report.total; known = true }
                else if let seed = listed[prepare.id], seed.total > 0 { done += min(seed.unique, seed.total); total += seed.total; known = true }
                else { total += max(prepare.size, 1) }
            }
            return known && total > 0 ? min(1, Double(done) / Double(total)) : nil
        }
        func tiles(listed: [String: (unique: UInt64, total: UInt64)]) -> [OutboxEntry.UploadTile] {
            prepares.map { prepare in
                if let report = reported[prepare.id], report.total > 0 { return .init(fraction: min(1, Double(report.uploaded) / Double(report.total)), paused: report.paused) }
                if let seed = listed[prepare.id], seed.total > 0 { return .init(fraction: min(1, Double(seed.unique) / Double(seed.total))) }
                return .init(fraction: nil)
            }
        }
    }

    // MARK: Lock gate

    /// The one gate: the account is open and has not been closed since `epoch` began.
    func isOpen(_ account: String, _ epoch: UInt64) -> Bool { open.contains(account) && epochs[account] == epoch }

    /// The accounts open here (the app lock seals every one of them).
    func openAccounts() -> [String] { open.sorted() }

    /// The account's current epoch while it is open; nil while it is not.
    func openEpoch(_ account: String) -> UInt64? {
        let epoch = epochs[account, default: 0]
        return isOpen(account, epoch) ? epoch : nil
    }

    /// Unlock: the account opens with a new epoch. Already open (a second trigger for the same
    /// unlock): the current epoch is kept, so its unlock pass does not run twice.
    @discardableResult func openAccount(_ account: String) -> UInt64 {
        if let epoch = openEpoch(account) { return epoch }
        let epoch = epochs[account, default: 0] + 1
        epochs[account] = epoch
        open.insert(account); purged.remove(account)
        return epoch
    }

    /// True once per epoch: the caller runs the unlock pass.
    func claimUnlockPass(_ account: String, _ epoch: UInt64) -> Bool {
        guard isOpen(account, epoch), passEpoch[account] != epoch else { return false }
        passEpoch[account] = epoch
        return true
    }

    /// Lock, sign-out or removal: the account leaves the open set and its epoch moves on before
    /// anything else, so every step of the old epoch stops at its next check. Its checks after a
    /// replay are cancelled, its sends waiting for a lane slot end as locked (they stay queued), and
    /// what was read for it from the SDK is dropped. Nothing of another account changes.
    func closeAccount(_ account: String) {
        open.remove(account); epochs[account, default: 0] += 1
        let prefix = account + "\u{0}"
        for key in nudges.keys where key.hasPrefix(prefix) { nudges.removeValue(forKey: key)?.cancel() }
        listedPaused[account] = nil; listed[account] = nil
        recentSendEvents.removeAll { $0.account == account }
        let accountWaiters = sendWaiters.filter { $0.value.account == account }.map(\.key)
        for id in accountWaiters { finishSendWaiter(id, event: nil) }
        dropLaneWaiters(account)
    }

    /// One SDK call for an account through the gate: refused before it is sent when the epoch is
    /// over, and its answer dropped when the epoch ended while it ran.
    private func call(_ operation: SDKOperation, _ account: String, _ epoch: UInt64, body: JSONValue = .object([:]), operationID: String? = nil,
                      deadline: UInt64 = ProxyGateway.defaultDeadlineMilliseconds, long: Bool = false) async throws -> JSONValue {
        guard isOpen(account, epoch) else { throw AppFailure.locked }
        let result = try await gateway.call(operation, account: account, body: body, operationID: operationID, deadline: deadline, long: long)
        guard isOpen(account, epoch) else { throw AppFailure.locked }
        return result
    }

    /// Starts reading the account subscription's transfer snapshots once per engine.
    func follow(_ events: @escaping @Sendable () async -> AsyncStream<JSONValue>) {
        guard feed == nil else { return }
        feed = Task { [weak self] in
            for await body in await events() { await self?.transferChanged(body) }
        }
    }

    /// Applies one `attachment.transfer.changed` body: an upload snapshot of a running send moves
    /// its fraction (never backwards within a generation) and is published at most four times a
    /// second; a phase change is published at once. A paused snapshot of a send the user did not
    /// pause is resumed at once, and the send stops holding the messages behind it. Download
    /// snapshots are not used yet.
    func transferChanged(_ body: JSONValue) async {
        guard body["direction"]?.string == "upload", let prepare = body["prepare_id"]?.string, let key = prepareOwner[prepare], var upload = uploads[key],
              let generation = MessagePage.unsigned(body["generation"]) else { return }
        let total = MessagePage.unsigned(body["total_bytes"]) ?? 0
        let uploaded = MessagePage.unsigned(body["uploaded_bytes"]) ?? MessagePage.unsigned(body["unique_bytes"]) ?? 0
        let paused = body["phase"]?.string == "paused"
        let previous = upload.reported[prepare]
        let floor = previous.flatMap { $0.generation == generation ? $0.uploaded : nil } ?? 0
        if previous.map({ $0.generation != generation }) == true { upload.shown = nil }
        upload.reported[prepare] = (generation, max(floor, uploaded), total, paused)
        let phaseChanged = previous?.paused != paused
        uploads[key] = upload
        publishUpload(key, force: phaseChanged)
        if paused, let epoch = openEpoch(upload.account) { await resumeSystemPause(key, prepares: upload.prepares.map(\.id), epoch: epoch) }
    }

    /// Resumes prepares of a running send that the SDK paused on its own; nothing when the user
    /// paused the send or deleted it. A resume that returns after the user paused meanwhile is
    /// followed by the pause again, so the user's choice wins.
    private func resumeSystemPause(_ key: String, prepares: [String], epoch: UInt64) async {
        guard systemResumes, let upload = uploads[key], isOpen(upload.account, epoch), !userPaused.contains(key), !deleteRequested.contains(key), !prepares.isEmpty else { return }
        if let aside = stepAside.removeValue(forKey: key) { await aside() }
        for prepare in prepares {
            // The user may have paused, or the account locked, while the previous call ran.
            guard isOpen(upload.account, epoch), !userPaused.contains(key), uploads[key] != nil else { return }
            do { _ = try await call(.attachmentTransferResume, upload.account, epoch, body: .object(["prepare_id": .string(prepare)])) }
            catch { EventDiagnostics.note("media transfer resume refused code=\(Self.code(error) ?? "none")") }
            if userPaused.contains(key), uploads[key] != nil {
                do { _ = try await call(.attachmentTransferPause, upload.account, epoch, body: .object(["prepare_id": .string(prepare)])) }
                catch { EventDiagnostics.note("media transfer pause refused code=\(Self.code(error) ?? "none")") }
            }
        }
    }

    /// After a replay starts, the SDK may start its upload paused (a lock drained it); if the one
    /// paused snapshot is missed, these few checks of `attachment.transfer.list` find it.
    private func checkReplayPauses(_ key: String, account: String, epoch: UInt64) async {
        for wait in Self.replayChecks {
            try? await pause(wait)
            guard !Task.isCancelled, isOpen(account, epoch), let upload = uploads[key], !userPaused.contains(key) else { return }
            guard let body = try? await gateway.call(.attachmentTransferList, account: account) else { continue }
            // The list may answer after the account locked: nothing it says is kept or acted on.
            guard isOpen(account, epoch) else { return }
            guard case .array(let rows)? = body["transfers"] else { continue }
            let mine = Set(upload.prepares.map(\.id))
            var paused: [String] = []
            for row in rows.prefix(1_024) {
                guard let prepare = row["prepare_id"]?.string, mine.contains(prepare) else { continue }
                if let total = MessagePage.unsigned(row["total_bytes"]), let unique = MessagePage.unsigned(row["unique_bytes"]) { listed[account, default: [:]][prepare] = (unique, total) }
                if row["paused"] == .bool(true) { paused.append(prepare) }
            }
            await resumeSystemPause(key, prepares: paused, epoch: epoch)
        }
    }

    private func publishUpload(_ key: String, force: Bool) {
        guard var upload = uploads[key] else { return }
        let now = clock()
        if !force, let last = upload.lastPublished, now - last < .milliseconds(250) { return }
        let seeds = listed[upload.account] ?? [:]
        let fraction = upload.fraction(listed: seeds).map { max($0, upload.shown ?? 0) }
        upload.shown = fraction; upload.lastPublished = now
        uploads[key] = upload
        publish(upload.account, upload.conversation, upload.operationID, .uploading(fraction, tiles: upload.tiles(listed: seeds)))
    }

    /// What the engine holds from `attachment.transfer.list` for the account (prepares with listed
    /// bytes or a listed pause); empty while it is closed.
    func listedPrepares(_ account: String) -> Set<String> { Set((listed[account] ?? [:]).keys).union(listedPaused[account] ?? []) }

    /// Remembers the confirmed bytes and the pauses of pending uploads (`attachment.transfer.list`,
    /// the unlock pass) so a resumed send starts from them instead of from zero.
    func refreshListed(_ account: String, epoch: UInt64) async {
        guard isOpen(account, epoch) else { return }
        guard let body = try? await gateway.call(.attachmentTransferList, account: account) else { return }
        guard isOpen(account, epoch), case .array(let rows)? = body["transfers"] else { return }
        var paused: Set<String> = [], seeds: [String: (unique: UInt64, total: UInt64)] = [:]
        for row in rows.prefix(1_024) {
            guard let prepare = row["prepare_id"]?.string, !prepare.isEmpty, prepare.utf8.count <= 256 else { continue }
            if row["paused"] == .bool(true) { paused.insert(prepare) }
            guard let total = MessagePage.unsigned(row["total_bytes"]), let unique = MessagePage.unsigned(row["unique_bytes"]) else { continue }
            seeds[prepare] = (unique, total)
        }
        listedPaused[account] = paused
        listed[account, default: [:]].merge(seeds) { _, new in new }
    }

    /// Resumes listed paused uploads of sends the user did not pause. A lock drains every upload
    /// and leaves it paused; one that never stopped would refuse the replay of its send. A resume
    /// that returns after the user paused that send meanwhile is followed by the pause again.
    func resumeListedPauses(_ account: String, prepares: [String], epoch: UInt64, userPaused: @Sendable (String) async -> Bool) async {
        guard systemResumes else { return }
        for prepare in prepares where listedPaused[account]?.contains(prepare) == true {
            guard isOpen(account, epoch) else { return }
            listedPaused[account]?.remove(prepare)
            do { _ = try await call(.attachmentTransferResume, account, epoch, body: .object(["prepare_id": .string(prepare)])) }
            catch { EventDiagnostics.note("media transfer resume refused code=\(Self.code(error) ?? "none")"); if !isOpen(account, epoch) { return } }
            if await userPaused(prepare) {
                do { _ = try await call(.attachmentTransferPause, account, epoch, body: .object(["prepare_id": .string(prepare)])) }
                catch { EventDiagnostics.note("media transfer pause refused code=\(Self.code(error) ?? "none")") }
            }
        }
    }

    /// The fraction a paused send had confirmed, from the running upload or the listed bytes of
    /// its prepares; nil when nothing is known.
    func pausedFraction(_ account: String, operationID: String, prepares: [String]) -> Double? {
        let seeds = listed[account] ?? [:]
        if let upload = uploads[account + "\u{0}" + operationID] { return upload.shown ?? upload.fraction(listed: seeds) }
        var done: UInt64 = 0, total: UInt64 = 0
        for prepare in prepares { guard let seed = seeds[prepare], seed.total > 0 else { return nil }; done += min(seed.unique, seed.total); total += seed.total }
        return total > 0 ? Double(done) / Double(total) : nil
    }

    /// The user confirmed "Delete for everyone": from now on no `conversation.send` is issued for this
    /// send (a running send stops preparing, its wait for an earlier copy of itself ends) except the
    /// delete's own replay. The send's own call is not cancelled; its answer may name the message.
    func markDeleteRequested(_ account: String, operationID: String) {
        let key = account + "\u{0}" + operationID
        deleteRequested.insert(key)
        if let index = laneWaiters.firstIndex(where: { $0.key == key }) { laneWaiters.remove(at: index).continuation.resume(returning: false) }
    }

    /// The message a deleted send's own call returned, once it is known.
    func learnedMessage(_ account: String, operationID: String) -> String? { learned[account + "\u{0}" + operationID] }
    /// Forgets the deleted send once its delete ended.
    func forgetDelete(_ account: String, operationID: String) {
        let key = account + "\u{0}" + operationID
        learned[key] = nil
        // A send of this key still running here (preparing, a replay included) keeps the ban, so it
        // never issues its request after the delete ended.
        if uploads[key] == nil, begun[key] == nil { deleteRequested.remove(key) }
    }

    /// Pauses (or resumes) every prepare of a send that is uploading in this process
    /// (`attachment.transfer.pause/resume {prepare_id}`). False when the send is not uploading here,
    /// for example after a relaunch, or the account is not open; the caller then only keeps the
    /// user's choice.
    func setPaused(_ account: String, operationID: String, paused: Bool) async -> Bool {
        let key = account + "\u{0}" + operationID
        guard let upload = uploads[key], let epoch = openEpoch(account) else { return false }
        if paused { userPaused.insert(key) } else { userPaused.remove(key) }
        for prepare in upload.prepares {
            do { _ = try await call(paused ? .attachmentTransferPause : .attachmentTransferResume, account, epoch, body: .object(["prepare_id": .string(prepare.id)])) }
            catch { EventDiagnostics.note("media transfer \(paused ? "pause" : "resume") refused code=\(Self.code(error) ?? "none")") }
        }
        return true
    }

    /// `attachment.enable {from_node: true}` once per account: the recipient needs the relay
    /// authority pin too. A repeated pin answers `duplicate_operation`, which counts as enabled.
    func enable(_ account: String, epoch: UInt64) async throws {
        guard !enabled.contains(account) else { return }
        do { _ = try await call(.attachmentEnable, account, epoch, body: .object(["from_node": .bool(true)])) }
        catch { guard Self.code(error) == "duplicate_operation" else { throw error } }
        enabled.insert(account)
    }

    func state(_ account: String, _ attachment: AttachmentRecord) -> MediaTransferState? {
        if let url = store.existing(account, attachment) { return .ready(url) }
        return imports[key(account, attachment)] == nil ? nil : .downloading
    }

    /// Downloads one attachment for an open account; a closed account calls nothing.
    func download(_ account: String, _ attachment: AttachmentRecord, now: Date = Date()) async -> MediaTransferState {
        if let url = store.existing(account, attachment) { return .ready(url) }
        if attachment.isExpired(now: now) { return .expired }
        let id = key(account, attachment)
        if let task = imports[id] { return await task.value }
        guard let epoch = openEpoch(account) else { return .failed(.locked, retryable: true) }
        let task = Task { await self.runImport(account, attachment, epoch: epoch) }
        imports[id] = task
        let result = await task.value
        imports[id] = nil
        return result
    }

    func cancel(_ account: String, _ attachment: AttachmentRecord) { imports[key(account, attachment)]?.cancel() }
    /// Cancels every running import of the account.
    func cancelAll(_ account: String) { for (key, task) in imports where key.hasPrefix(account + "\u{0}") { task.cancel() } }

    private func runImport(_ account: String, _ attachment: AttachmentRecord, epoch: UInt64, now: @Sendable () -> Date = { Date() }) async -> MediaTransferState {
        await acquire(); defer { release() }
        var restarts = 0, enabledAgain = false
        while true {
            switch await importOnce(account, attachment, restart: restarts, epoch: epoch) {
            case .finished(let state): return state
            case .refused(let code, let failure):
                // Import lease rule: `expired` while the attachment's own window
                // is open means the one-hour import handle lease ran out. Start once more under a new
                // operation id from zero; a second `expired` in the window is a retryable failure.
                if code == "expired", let until = attachment.availableUntil, Int64(now().timeIntervalSince1970) < until {
                    if restarts == 0 { restarts = 1; continue }
                    return .failed(.typedRefusal("expired"), retryable: true)
                }
                // The account has not enabled large attachments (yet): enable once and try again.
                if code == "large_attachments", !enabledAgain { enabledAgain = true; enabled.remove(account); continue }
                if code == "attachment_deleted" || code == "retirement_pending" { store.purge(account, message: attachment.messageID) }
                return MediaRefusal.state(code, failure: failure)
            }
        }
    }

    private enum ImportAttempt { case finished(MediaTransferState), refused(String?, AppFailure) }

    /// One `attachment.import.begin` to stored file. The first attempt uses the deterministic
    /// operation id `import:<message hash>:<index>`, so a repeat resumes the same SDK record; a
    /// lease restart appends `:<n>`. Every call and every write is behind the gate: a download that
    /// outlives a lock or a purge writes nothing.
    private func importOnce(_ account: String, _ attachment: AttachmentRecord, restart: Int, epoch: UInt64) async -> ImportAttempt {
        var importID: String?
        // Locked since the download began: nothing is called; the user can download again after unlock.
        guard isOpen(account, epoch) else { return .finished(.failed(.locked, retryable: true)) }
        defer { if let importID { liveImports[account]?.remove(importID) } }
        do {
            try await enable(account, epoch: epoch)
            var operation = "import:" + MediaStore.hash(attachment.messageID) + ":" + String(attachment.index)
            if restart > 0 { operation += ":" + String(restart) }
            let begun = try await call(.attachmentImportBegin, account, epoch, body: .object([
                "message_id": .string(attachment.messageID), "index": .number(Double(attachment.index)), "operation_id": .string(operation),
            ]))
            let id = try ProxyGateway.text(begun, "import_id"); importID = id
            liveImports[account, default: []].insert(id)
            var generation = MessagePage.unsigned(begun["generation"]) ?? 1
            var length = MessagePage.unsigned(begun["plaintext_length"])
            var delay = 250
            while begun["state"] != .string("ready") {
                try Task.checkCancellation()
                let status = try await call(.attachmentImportStatus, account, epoch, body: .object(["import_id": .string(id)]))
                generation = MessagePage.unsigned(status["generation"]) ?? generation
                length = MessagePage.unsigned(status["plaintext_length"]) ?? length
                if status["state"] == .string("ready") { break }
                try await pause(delay); delay = min(delay * 2, 2_000)
                guard isOpen(account, epoch) else { throw AppFailure.locked }
            }
            guard let total = length else { throw AppFailure.invalidData }
            guard isOpen(account, epoch), !purged.contains(account) else { throw AppFailure.locked }
            let directory = store.conversation(account, attachment.conversationID)
            try store.prepare(directory)
            let temporary = directory.appendingPathComponent(UUID().uuidString + ".part")
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: MediaStore.attributes) else { throw AppFailure.localStorage }
            defer { try? FileManager.default.removeItem(at: temporary) }
            let handle = try FileHandle(forWritingTo: temporary)
            var offset: UInt64 = 0
            do {
                while offset < total {
                    try Task.checkCancellation()
                    let read = try await call(.attachmentImportRead, account, epoch, body: .object([
                        "import_id": .string(id), "generation": .unsigned(generation), "offset": .unsigned(offset), "max_bytes": .number(Double(Self.chunk)),
                    ]))
                    guard let encoded = read["bytes"]?.string, let bytes = Self.base64URL(encoded), MessagePage.unsigned(read["offset"]) == offset else { throw AppFailure.invalidData }
                    guard !bytes.isEmpty || read["eof"] == .bool(true) else { throw AppFailure.invalidData }
                    try handle.write(contentsOf: bytes); offset += UInt64(bytes.count)
                    if read["eof"] == .bool(true) { break }
                }
                try handle.synchronize(); try handle.close()
            } catch { try? handle.close(); throw error }
            guard offset == total, isOpen(account, epoch), !purged.contains(account) else { throw offset == total ? AppFailure.locked : AppFailure.invalidData }
            let final = store.file(account, attachment)
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: temporary, to: final)
            _ = try? await call(.attachmentImportFinish, account, epoch, body: .object(["import_id": .string(id)]))
            return .finished(.ready(final))
        } catch {
            if let importID { _ = try? await call(.attachmentImportCancel, account, epoch, body: .object(["import_id": .string(importID)])) }
            if error is CancellationError || Task.isCancelled { return .finished(.idle) }
            return .refused(Self.code(error), AppFailure.map(error))
        }
    }

    /// Progress of the media sends of one conversation, for its outbox rows. The stream ends when
    /// the caller stops iterating it.
    func progressUpdates(account: String, conversation: String) -> AsyncStream<MediaSendProgress> {
        let (stream, continuation) = AsyncStream.makeStream(of: MediaSendProgress.self, bufferingPolicy: .bufferingNewest(32))
        let id = UUID()
        listeners[id] = (account, conversation, continuation)
        continuation.onTermination = { [weak self] _ in Task { await self?.dropListener(id) } }
        return stream
    }
    private func dropListener(_ id: UUID) { listeners[id] = nil }
    /// Tells the conversation's chat that a send which stepped out of the queue ended.
    func publishEnd(_ account: String, _ conversation: String, _ operationID: String, admitted: SendOutcome?) {
        for listener in listeners.values where listener.account == account && listener.conversation == conversation {
            listener.continuation.yield(MediaSendProgress(endOf: operationID, admitted: admitted))
        }
    }
    private func publish(_ account: String, _ conversation: String, _ operationID: String, _ progress: OutboxEntry.Progress) {
        for listener in listeners.values where listener.account == account && listener.conversation == conversation {
            listener.continuation.yield(MediaSendProgress(operationID: operationID, progress: progress))
        }
    }

    /// Test seam: stops (or allows again) every resume of a pause the SDK made on its own.
    func setSystemResumes(_ enabled: Bool) { systemResumes = enabled }

    /// The answer of the commit point (`prepared`): the prepares and the request were stored with the
    /// entry, or why nothing may be sent.
    enum PrepareRecord: Equatable, Sendable {
        case stored
        /// The entry is gone or cancelled: the send stops as cancelled.
        case cancelled
        /// The entry is being deleted for everyone: the send stops for its delete.
        case deleting
        /// The account is sealed: nothing was stored or sent; the entry keeps its key.
        case locked
        /// The write did not complete: nothing is sent; "Not sent" with Retry under the same key.
        case failed
    }

    /// The first two steps of a person's Cancel, in one step of this actor: the running send of the
    /// entry (if it is still preparing) is told to stop, and the entry's lock is queued for. True when
    /// a running send was told to stop. The caller stores the mark and then calls `endEntryRun`.
    func beginLocalCancel(_ account: String, operationID: String) async -> Bool {
        let flagged = requestCancel(account, operationID: operationID)
        await beginEntryRun(account + "\u{0}" + operationID)
        return flagged
    }
    /// Takes the entry's lock (one cancel sequence per send at a time); `endEntryRun` releases it.
    func beginEntryRun(_ account: String, operationID: String) async { await beginEntryRun(account + "\u{0}" + operationID) }
    func endEntryRun(_ account: String, operationID: String) { endEntryRun(account + "\u{0}" + operationID) }
    /// Runs waiting for the entry's lock (tests).
    func entryRunWaiting(_ account: String, operationID: String) -> Int { entryRuns[account + "\u{0}" + operationID]?.count ?? 0 }

    /// Asks a running media send to stop while it is still preparing. Returns false when the send
    /// is not running here, is a replay, or has passed its commit point (from then on its request may
    /// have been sent, and its cancel is a delete for everyone).
    func requestCancel(_ account: String, operationID: String) -> Bool {
        let key = account + "\u{0}" + operationID
        guard cancellable.contains(key) else { return false }
        cancelRequested.insert(key)
        // A send waiting for the lane stops waiting at once.
        if let index = laneWaiters.firstIndex(where: { $0.key == key }) { laneWaiters.remove(at: index).continuation.resume(returning: false) }
        return true
    }
    /// Sends waiting for a lane slot.
    var laneWaiting: Int { laneWaiters.count }
    /// Takes a lane slot, waiting in order when all are held; false when the send was cancelled meanwhile.
    private func acquireLane(_ key: String) async -> Bool {
        if laneHeld < laneLimit { laneHeld += 1; return true }
        return await withCheckedContinuation { laneWaiters.append((key, $0)) }
    }
    /// Hands the slot to the oldest waiter, or frees it.
    private func releaseLane() {
        if laneWaiters.isEmpty { laneHeld -= 1 } else { laneWaiters.removeFirst().continuation.resume(returning: true) }
    }
    private func checkCancel(_ key: String) throws { if cancelRequested.contains(key) || deleteRequested.contains(key) { throw CancellationError() } }

    /// Streams each upload into `attachment.prepare.*` with the BLAKE3 digest, then sends one
    /// message with all prepares. Item keys are `<operation>:<index>`, as the CLI derives them,
    /// so a retry with the same operation resumes instead of uploading twice. Progress is the
    /// fraction of staged bytes handed to the SDK; a cancel before `conversation.send` cancels
    /// every prepare this send began (`attachment.prepare.cancel`) and answers `userCancelled`.
    ///
    /// `prepared` receives the prepares in item order with their generations; the caller seals
    /// them before `conversation.send` is issued. `replay` marks a send resent with its key after a
    /// lock, relaunch or background: the SDK may start its upload paused, which is resumed unless
    /// the user paused it. `systemPaused` lets the queue go on with later messages while such a pause
    /// is resumed or while the send waits for an earlier copy of itself. The staged files stay; the
    /// outbox erases them when it records the admitted send.
    func send(_ account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String, replay: Bool = false, recorded: [String] = [],
              prepared: @Sendable ([(id: String, generation: UInt64)], JSONValue?) async -> PrepareRecord = { _, _ in .stored }, systemPaused: @escaping @Sendable () async -> Void = {}) async -> RepositoryResult<SendOutcome> {
        // Not open (never unlocked, or locked since the flush began): nothing is called; the entry stays queued.
        guard let epoch = openEpoch(account) else { return .failure(.locked) }
        let first = await sendOnce(account, epoch: epoch, conversation: conversation, groupID: groupID, caption: caption, items: items, operationID: operationID, replay: replay,
                                   recorded: recorded, prepared: prepared, systemPaused: systemPaused)
        // `large_attachments`: the account has not enabled attachments with its node yet. Enable once
        // and send again with the same key; a second refusal is shown.
        guard first == .failure(.typedRefusal("large_attachments")) else { return first }
        enabled.remove(account)
        return await sendOnce(account, epoch: epoch, conversation: conversation, groupID: groupID, caption: caption, items: items, operationID: operationID, replay: replay,
                              recorded: recorded, prepared: prepared, systemPaused: systemPaused)
    }

    /// The `conversation.send` body of a media send; the delete's replay sends it byte for byte again.
    static func sendBody(conversation: String, caption: String, prepares: [String], groupID: String?) -> JSONValue {
        var body: [String: JSONValue] = ["conversation_id": .string(conversation), "text": .string(caption), "prepares": .array(prepares.map { .object(["prepare_id": .string($0)]) })]
        if let groupID { body["group_id"] = .string(groupID) }
        return .object(body)
    }

    private func sendOnce(_ account: String, epoch: UInt64, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String, replay: Bool,
                          recorded earlier: [String], prepared: @Sendable ([(id: String, generation: UInt64)], JSONValue?) async -> PrepareRecord,
                          systemPaused: @escaping @Sendable () async -> Void) async -> RepositoryResult<SendOutcome> {
        guard (1...MessagePage.maxAttachments).contains(items.count) else { return .failure(.invalidInput) }
        guard isOpen(account, epoch) else { return .failure(.locked) }
        let key = account + "\u{0}" + operationID
        // Deleted for everyone before it ran: never issued again.
        guard !deleteRequested.contains(key) else { return .failure(.typedRefusal(OutboxEntry.userDeleted)) }
        // A replay's request may have been sent before: it is never cancelled locally.
        if !replay { cancellable.insert(key) }
        begun[key] = []
        var laned = false, issued = false, recorded = false
        defer {
            if laned { releaseLane() }
            cancellable.remove(key); cancelRequested.remove(key); begun[key] = nil
            userPaused.remove(key); stepAside[key] = nil; nudges.removeValue(forKey: key)?.cancel()
            if let upload = uploads.removeValue(forKey: key) { for prepare in upload.prepares { prepareOwner[prepare.id] = nil; listed[account]?[prepare.id] = nil } }
        }
        let total = items.reduce(UInt64(0)) { $0 + UInt64(max(0, (try? $1.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
        var done: UInt64 = 0
        publish(account, conversation, operationID, .preparing(0))
        do {
            stage = "attachment.enable"; try await enable(account, epoch: epoch)
            var running: [(id: String, size: UInt64)] = []
            for (index, item) in items.enumerated() {
                try checkCancel(key)
                let base = done
                let prepared = try await prepare(account, epoch: epoch, conversation: conversation, groupID: groupID, item: item, operationID: operationID + ":" + String(index), sendID: operationID, key: key) { [total] bytes in
                    Self.fraction(base + bytes, of: total)
                }
                done += prepared.length
                running.append((prepared.id, prepared.length))
            }
            // The prepares and the exact request object are sealed with the entry before
            // `conversation.send` is issued; a delete sends that object again, never one rebuilt.
            let body = Self.sendBody(conversation: conversation, caption: caption, prepares: running.map(\.id), groupID: groupID)
            // The commit point, under the entry's lock (one cancel sequence per send at a time). A
            // cancel already asked for stops here before the lock is queued for (no suspension between).
            try checkCancel(key)
            await beginEntryRun(key)
            let record: PrepareRecord
            // What changed while it waited for the lock: a cancel or a delete stops it, and the gate
            // right before the sealed write leaves nothing recorded and nothing issued for a lock.
            if cancelRequested.contains(key) || deleteRequested.contains(key) { record = .cancelled }
            else if !isOpen(account, epoch) { record = .locked }
            else {
                // From here a Cancel finds the stored request, or the send stops: no local cancel any more.
                cancellable.remove(key)
                record = await prepared(begun[key] ?? [], body)
            }
            endEntryRun(key)
            switch record {
            case .stored: recorded = true
            case .locked: return .failure(.locked)
            // Nothing was stored, so nothing is issued; the prepares are kept, because a Retry under
            // the same key finds them again (they cannot deliver without `conversation.send`).
            case .failed:
                EventDiagnostics.note("media send not stored stage=commit")
                return .failure(.failed)
            case .cancelled:
                cancelRequested.insert(key); throw CancellationError()
            case .deleting:
                deleteRequested.insert(key); throw CancellationError()
            }
            try checkCancel(key)
            laned = await acquireLane(key)
            if laneDropped.remove(key) != nil { return .failure(.locked) }
            guard laned else { throw CancellationError() }
            try checkCancel(key)
            guard isOpen(account, epoch) else { return .failure(.locked) }
            // From here the message may reach the peer; a cancel is a delete for everyone.
            cancellable.remove(key)
            uploads[key] = Upload(account: account, conversation: conversation, operationID: operationID, prepares: running)
            for prepare in running { prepareOwner[prepare.id] = key }
            stepAside[key] = systemPaused
            publishUpload(key, force: true)
            if replay { nudges[key] = Task { [weak self] in await self?.checkReplayPauses(key, account: account, epoch: epoch) } }
            stage = "conversation.send"
            issued = true
            let result = try await admit(key, account: account, epoch: epoch, body: body, operationID: operationID)
            let outcome = try NativeChatRepository.outcome(result, conversation: conversation)
            if deleteRequested.contains(key) {
                // Admitted while the delete ran: the delete uses this message, which the SDK stored.
                if let messageID = outcome.messageID, !messageID.isEmpty { learned[key] = messageID }
                return .failure(.typedRefusal(OutboxEntry.userDeleted))
            }
            return .success(outcome)
        } catch {
            if deleteRequested.contains(key) {
                // Stopped by the delete before its message was issued: the prepares it began are
                // sealed with the entry so the delete can cancel them; whatever the call answered
                // otherwise proves nothing about an earlier copy of this send.
                // The gate right before the sealed write: nothing is written for a closed account.
                if !issued, !recorded, let started = begun[key], !started.isEmpty, isOpen(account, epoch) { _ = await prepared(started, nil) }
                return .failure(.typedRefusal(OutboxEntry.userDeleted))
            }
            if cancelRequested.contains(key) {
                // Only a send that never stored its request gets here, after it stopped at a
                // checkpoint. Under the entry's lock, after the person's Cancel stored its mark: every
                // prepare it began (one whose begin answered after the Cancel included) is read first,
                // and one already `cleaning` or `fenced` is never cancelled again.
                await beginEntryRun(key)
                for prepare in begun[key] ?? [] { _ = await cancelOnce(prepare.id, account: account, epoch: epoch) }
                endEntryRun(key)
                return .failure(.typedRefusal(OutboxEntry.userCancelled))
            }
            let failure = issued ? Self.issuedSendFailure(error) : MediaRefusal.sendFailure(Self.code(error), failure: AppFailure.map(error))
            if case .typedRefusal(let code) = failure, Self.newKeyRefusals.contains(code) {
                // Sending this again needs a new key (the prepares expired, their upload was refused, or
                // they were cancelled). The new-key rule decides from the prepares after the phone's own
                // cancel-then-read.
                let ids = Self.ordered(earlier + (begun[key] ?? []).map(\.id))
                let mayHaveBeenIssued = replay || recorded || issued || !earlier.isEmpty
                guard mayHaveBeenIssued else {
                    // Nothing was sealed for this key and no request was issued: the prepares it began
                    // are cancelled under the entry's lock, and the send may go again under a new key.
                    await beginEntryRun(key)
                    for prepare in ids { _ = await cancelOnce(prepare, account: account, epoch: epoch) }
                    endEntryRun(key)
                    return .failure(failure)
                }
                switch await decideNewKey(account, operationID: operationID, prepares: ids, epoch: epoch) {
                // The message never went out under this key: the outbox seals that proof and goes on.
                case .fenced: return .failure(failure)
                case .stay:
                    EventDiagnostics.note("media send stopped stage=\(stage) code=\(code)")
                    return .failure(.typedRefusal(OutboxEntry.sendStopped))
                // Undecided for now: the send waits under its key and is decided at the next attempt.
                case .unknown: return .failure(.outcomeUnknown)
                }
            }
            EventDiagnostics.note("media send failed stage=\(stage) code=\(Self.code(error) ?? "none") mapped=\(failure) raw=\(EventDiagnostics.describe(error))")
            return .failure(failure)
        }
    }

    /// Refusals of an issued `conversation.send` that the SDK raises only before delivery: only these
    /// make the row "Not sent" (or keep it waiting for the connection). Anything else may come after
    /// some devices received the message, so the send keeps waiting and is replayed with its key.
    static let refusedBeforeDelivery: Set<String> = ["peer_upgrade_required", "recipient_limit", "file_too_large", "manifest_too_large", "quota_exceeded", "disk_full", "expired",
                                                     "upload_rejected", "large_attachments", "layout_invalid", "stream_closed", "authority_unavailable", "cancelled", "home_unpinned"]
    /// The failure an issued media send shows: a refusal from before delivery as before, every other
    /// failure as an unknown outcome (the entry waits and is replayed with its key).
    static func issuedSendFailure(_ error: any Error) -> AppFailure {
        let failure = MediaRefusal.sendFailure(code(error), failure: AppFailure.map(error))
        if [.offline, .outcomeUnknown, .busy, .locked, .sdkUnavailable].contains(failure) { return failure }
        if failure == .typedRefusal(liveTwinGaveUp) { return failure }
        guard let code = code(error), refusedBeforeDelivery.contains(code) else { return .outcomeUnknown }
        return failure
    }

    static func fraction(_ done: UInt64, of total: UInt64) -> Double { total == 0 ? 1 : min(1, Double(done) / Double(total)) }

    /// Refusals after which sending again needs a new key: they run the new-key rule.
    static let newKeyRefusals: Set<String> = ["expired", "upload_rejected", OutboxEntry.userCancelled]
    private static func ordered(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }

    // MARK: New-key rule

    /// Whether a send whose request may have been issued may go again under a new key.
    enum NewKeyDecision: Equatable, Sendable {
        /// A prepare read `fenced` after the phone's cancel: the message never went out under the key.
        case fenced
        /// Every prepare `cleaning`, one the SDK does not know, or none recorded: the send keeps its key.
        case stay
        /// A state after the cancel is unknown: nothing changes; decided again at the next attempt.
        case unknown
    }

    /// The cancel-then-read of the new-key rule: each prepare is read and cancelled unless it is
    /// `cleaning` or `fenced` already (a wrong generation is read again once), then decided from the
    /// states after the cancel. One run per entry at a time, also against a delete for everyone.
    func decideNewKey(_ account: String, operationID: String, prepares: [String], epoch: UInt64) async -> NewKeyDecision {
        let key = account + "\u{0}" + operationID
        await beginEntryRun(key)
        defer { endEntryRun(key) }
        // A delete for everyone owns the entry (and never cancels after its delete): nothing here.
        guard !deleteRequested.contains(key) else { return .unknown }
        guard !prepares.isEmpty else { return .stay }
        var after: [CancelResult] = []
        for prepare in prepares { after.append(await cancelOnce(prepare, account: account, epoch: epoch)) }
        if after.contains(.state("fenced")) { return .fenced }
        if after.allSatisfy({ $0 == .state("cleaning") || $0 == .notOwner }) { return .stay }
        return .unknown
    }

    /// The generations the SDK last reported for these prepares.
    func reportedGenerations(_ prepares: [String]) -> [String: UInt64] {
        var found: [String: UInt64] = [:]
        for prepare in prepares { if let generation = knownGenerations[prepare] { found[prepare] = generation } }
        return found
    }

    private func beginEntryRun(_ key: String) async {
        // A run whose task was cancelled still takes and then releases the lock: the queue never stalls.
        guard entryRuns[key] != nil else { entryRuns[key] = []; return }
        await withCheckedContinuation { entryRuns[key, default: []].append($0) }
    }
    private func endEntryRun(_ key: String) {
        guard var waiting = entryRuns[key], !waiting.isEmpty else { entryRuns[key] = nil; return }
        let next = waiting.removeFirst(); entryRuns[key] = waiting
        next.resume()
    }

    /// `conversation.send` of a prepared send, polled without a bridge worker so a long or paused
    /// upload never delays other calls. While the SDK still runs an earlier call with the same key
    /// (the app was suspended in the background and the call ended as suspended while the upload went
    /// on), the replay is refused as a live twin. The send then stops holding the messages behind it
    /// and asks again with a growing wait, for at most five minutes in all; after that it is "Not
    /// sent" with Retry. Its snapshots keep the row's progress meanwhile. The answer of an issued call
    /// is returned even when the account locked meanwhile: the outbox keeps it for the next unlock.
    private func admit(_ key: String, account: String, epoch: UInt64, body: JSONValue, operationID: String) async throws -> JSONValue {
        var waited = 0, attempt = 0
        while true {
            guard isOpen(account, epoch) else { throw AppFailure.locked }
            do {
                return try await gateway.call(.conversationSend, account: account, body: body, operationID: operationID,
                                              deadline: ProxyGateway.mediaSendDeadlineMilliseconds, long: true)
            } catch where Self.liveTwin(error) && !deleteRequested.contains(key) && !cancelRequested.contains(key) {
                guard waited < Self.liveTwinCapMilliseconds else { throw AppFailure.typedRefusal(Self.liveTwinGaveUp) }
                attempt += 1
                // The first wait already lets the messages behind this send go.
                if let aside = stepAside.removeValue(forKey: key) { await aside() }
                let wait = min(1_000 * attempt, 5_000, Self.liveTwinCapMilliseconds - waited)
                waited += wait
                try await pause(wait)
                // Deleted or cancelled while it waited: no further call. Locked meanwhile: the entry stays queued.
                if deleteRequested.contains(key) || cancelRequested.contains(key) { throw CancellationError() }
                guard isOpen(account, epoch) else { throw AppFailure.locked }
            }
        }
    }
    /// The longest a send waits in all for an earlier copy of itself to end.
    static let liveTwinCapMilliseconds = 300_000
    /// The failure of a send whose earlier copy outlived the wait: shown as "Not sent" with Retry.
    static let liveTwinGaveUp = "operation_reconciliation_required"

    /// Whether the SDK refused a call because the same operation key is still running: only the
    /// error's reason code `OperationReconciliationRequired` says so (the C ABI fills it from the bus
    /// code); a name or a message that mentions it does not.
    static func liveTwin(_ error: any Error) -> Bool {
        guard let failure = error as? CoreFailure else { return false }
        return failure.reasonCode == reconciliation || failure.response?["error"]?["reason_code"]?.string == reconciliation
    }
    static let reconciliation = "OperationReconciliationRequired"

    // MARK: Delete for everyone of an unfinished send

    /// What a delete for everyone of an unfinished send needs: the send's key and its exact body.
    struct DeleteRequest: Sendable {
        let account: String
        let conversation: String
        let prepares: [String]
        /// The exact `conversation.send` request object that was sealed before the send was issued;
        /// nil when it was lost.
        let body: JSONValue?
        let operationID: String
        /// The message core already gave for this send (its own call, or an earlier run).
        let message: String?
    }
    /// How a delete for everyone ended.
    enum DeleteResult: Equatable, Sendable {
        /// Deleted for everyone with the message core gave; `revokePending` when the grant revoke has to be retried.
        case deleted(String, revokePending: Bool)
        /// Never delivered (a prepare read `fenced` after the cancel): the row goes without a delete.
        case neverDelivered
        /// A step's outcome is unknown or the account closed: the delete goes on at the next open or connection.
        case waiting
        /// Core cannot say whether the message reached anyone.
        case undecided
        /// The message is known, the delete did not go through.
        case notDone(String)
    }
    /// Unfinished prepare send reported by `conversation.send.pending`.
    struct PendingSend: Equatable, Sendable {
        let operationID: String
        let conversationID: String
        let prepareIDs: [String]
        let drainPaused: Bool
        let live: Bool
    }
    /// Read-only status of one `conversation.send` operation (`conversation.send.status`).
    enum SendStatus: Equatable, Sendable {
        case delivered(String)
        case failed(errorCode: String?)
        case pending(phase: String)
        case unavailable
    }

    /// Records a `conversation.send.changed` event for in-flight delete
    /// correlation and wakes any `storedResult` waiter matching its `operationID` or `clientMessageID`.
    func sendChanged(account: String, event: SendChangedEvent) {
        if event.deliveryState == .submitted, let messageID = event.messageID, !messageID.isEmpty, let opID = event.operationID {
            let key = account + "\u{0}" + opID
            if deleteRequested.contains(key) { learned[key] = messageID }
        }
        guard event.deliveryState != .pending else { return }
        recentSendEvents.removeAll { existing in
            guard existing.account == account, existing.event.conversationID == event.conversationID else { return false }
            let sameOp = event.operationID != nil && existing.event.operationID == event.operationID
            let sameClient = event.clientMessageID != nil && existing.event.clientMessageID == event.clientMessageID
            return sameOp || sameClient
        }
        recentSendEvents.append(RecordedSendEvent(account: account, event: event))
        while recentSendEvents.count > 64 { recentSendEvents.removeFirst() }
        let matchedWaiters = sendWaiters.compactMap { id, waiter -> UUID? in
            guard waiter.account == account else { return nil }
            let sameOp = event.operationID != nil && waiter.operationID == event.operationID
            let sameClient = event.clientMessageID != nil && waiter.clientMessageID == event.clientMessageID
            return (sameOp || sameClient) ? id : nil
        }
        for id in matchedWaiters { finishSendWaiter(id, event: event) }
    }

    private func terminalSendChanged(account: String, operationID: String, clientMessageID: String?) -> SendChangedEvent? {
        recentSendEvents.last { existing in
            guard existing.account == account, existing.event.deliveryState != .pending else { return false }
            let sameOp = existing.event.operationID == operationID
            let sameClient = clientMessageID != nil && existing.event.clientMessageID == clientMessageID
            return sameOp || sameClient
        }?.event
    }

    private func waitForSendChanged(account: String, operationID: String, clientMessageID: String?, milliseconds: Int) async -> SendChangedEvent? {
        if let existing = terminalSendChanged(account: account, operationID: operationID, clientMessageID: clientMessageID) {
            return existing
        }
        let id = UUID()
        let pause = self.pause
        return await withCheckedContinuation { continuation in
            sendWaiters[id] = (account, operationID, clientMessageID, continuation)
            Task { [weak self] in
                try? await pause(milliseconds)
                await self?.finishSendWaiter(id, event: nil)
            }
        }
    }

    private func finishSendWaiter(_ id: UUID, event: SendChangedEvent?) {
        sendWaiters.removeValue(forKey: id)?.continuation.resume(returning: event)
    }
    /// Lists unfinished prepare sends from the SDK (`conversation.send.pending`).
    func pendingSends(_ account: String, epoch: UInt64) async -> [PendingSend] {
        var result: [PendingSend] = []
        var cursor: String?
        for _ in 0..<4 {
            guard isOpen(account, epoch) else { break }
            var body: [String: JSONValue] = ["limit": .number(64)]
            if let cursor { body["cursor"] = .string(cursor) }
            let reply: JSONValue
            do { reply = try await call(.conversationSendPending, account, epoch, body: .object(body)) }
            catch { break }
            guard case .array(let rows) = reply["sends"] else { break }
            for row in rows {
                guard let opID = row["operation_id"]?.string, !opID.isEmpty,
                      let intent = row["intent"],
                      let convID = intent["conversation_id"]?.string, !convID.isEmpty else { continue }
                let prepares: [String] = if case .array(let list) = intent["prepares"] {
                    list.compactMap { $0["prepare_id"]?.string }
                } else { [] }
                result.append(PendingSend(
                    operationID: opID,
                    conversationID: convID,
                    prepareIDs: prepares,
                    drainPaused: row["drain_paused"]?.bool ?? false,
                    live: row["live"]?.bool ?? false
                ))
            }
            guard let next = reply["next_cursor"]?.string, !next.isEmpty else { break }
            cursor = next
        }
        return result
    }
    /// Queries `conversation.send.status` for one operation id (read-only; never replays).
    func sendStatus(account: String, operationID: String, epoch: UInt64) async -> SendStatus {
        guard isOpen(account, epoch), !operationID.isEmpty, operationID.utf8.count <= 256 else { return .unavailable }
        do {
            let reply = try await call(.conversationSendStatus, account, epoch, body: .object(["operation_id": .string(operationID)]))
            let phase = reply["phase"]?.string ?? ""
            let delivered = reply["delivered"]?.bool
            if delivered == true, let messageID = reply["message_id"]?.string, !messageID.isEmpty, messageID.utf8.count <= 65_536 {
                return .delivered(messageID)
            }
            if phase == "failed" && delivered != true {
                return .failed(errorCode: NativeChatRepository.errorCode(from: reply))
            }
            return phase.isEmpty ? .unavailable : .pending(phase: phase)
        } catch {
            return .unavailable
        }
    }

    /// The delete for everyone of a send that may still be unfinished. Decided only from what core
    /// says after this client's own cancel:
    /// - a message core already gave goes straight to the delete;
    /// - each prepare is read, and cancelled only when it is not `cleaning` or `fenced` yet (a second
    ///   cancel would turn `cleaning` into `fenced`);
    /// - any prepare whose state after the cancel is unknown stops here (waiting); one core does not
    ///   know is undecided; any prepare `fenced` proves the message was never delivered;
    /// - every prepare `cleaning`: the same `conversation.send` is sent again with its key and body.
    ///   No copy of the send can deliver any more, so core answers only with its stored result (the
    ///   message, then deleted for everyone) or refuses it (undecided).
    /// `learned` seals a message core gave before the delete is sent. The send's own call is never
    /// awaited; when it returns a message at any point, the delete uses it.
    func resolveDelete(_ request: DeleteRequest, epoch: UInt64, learned seal: @Sendable (String) async -> Void) async -> DeleteResult {
        let key = request.account + "\u{0}" + request.operationID
        // No `conversation.send` of this send is issued any more except the replay below.
        deleteRequested.insert(key)
        await beginEntryRun(key)
        defer { endEntryRun(key) }
        var message = request.message ?? learned[key]
        if message == nil {
            guard !request.prepares.isEmpty else { return .undecided }
            var after: [CancelResult] = []
            for prepare in request.prepares {
                after.append(await cancelOnce(prepare, account: request.account, epoch: epoch))
                if let known = learned[key] { message = known; break }
            }
            if message == nil {
                if after.contains(.unknown) { return .waiting }
                if after.contains(.notOwner) { return .undecided }
                if after.contains(.state("fenced")) { return .neverDelivered }
                guard after.allSatisfy({ $0 == .state("cleaning") }) else { return .undecided }
                switch await sendStatus(account: request.account, operationID: request.operationID, epoch: epoch) {
                case .delivered(let stored): message = stored
                case .failed: return .neverDelivered
                case .pending, .unavailable:
                    // Without the exact request object nothing is sent again: undecided, never "never sent".
                    guard request.body != nil else { return .undecided }
                    switch await storedResult(request, epoch: epoch) {
                    case .message(let stored): message = stored
                    case .neverDelivered: return .neverDelivered
                    case .waiting: guard let known = learned[key] else { return .waiting }; message = known
                    case .undecided: guard let known = learned[key] else { return .undecided }; message = known
                    }
                }
            }
        }
        guard let message else { return .undecided }
        await seal(message)
        guard isOpen(request.account, epoch) else { return .waiting }
        return await deleteForEveryone(request, message: message, epoch: epoch)
    }

    private enum CancelResult: Equatable { case state(String), unknown, notOwner }

    /// Reads one prepare and cancels it unless it is `cleaning` or `fenced` already; the state after
    /// the cancel. A wrong generation is read again and cancelled once more; a second one is unknown.
    private func cancelOnce(_ prepare: String, account: String, epoch: UInt64) async -> CancelResult {
        for _ in 0..<2 {
            let status: JSONValue
            do { status = try await call(.attachmentPrepareStatus, account, epoch, body: .object(["prepare_id": .string(prepare)])) }
            catch { return Self.code(error) == "not_owner" ? .notOwner : .unknown }
            guard let state = status["state"]?.string, let generation = MessagePage.unsigned(status["generation"]) else { return .unknown }
            knownGenerations[prepare] = generation
            if state == "cleaning" || state == "fenced" { return .state(state) }
            do {
                let reply = try await call(.attachmentPrepareCancel, account, epoch, body: .object(["prepare_id": .string(prepare), "generation": .unsigned(generation)]))
                if let replied = MessagePage.unsigned(reply["generation"]) { knownGenerations[prepare] = replied }
                guard let after = reply["state"]?.string else { return .unknown }
                return .state(after)
            } catch {
                switch Self.code(error) {
                case "not_owner"?: return .notOwner
                case "stale_generation"?: continue
                default: EventDiagnostics.note("media delete cancel refused code=\(Self.code(error) ?? "none")"); return .unknown
                }
            }
        }
        return .unknown
    }

    private enum StoredResult { case message(String), neverDelivered, waiting, undecided }

    /// Sends the same `conversation.send` again with the send's key and exact body, only after every
    /// prepare reads `cleaning`: core answers with the stored result of a completed send, or refuses.
    /// A copy of the send still admitted (live twin or async `delivery_state: "pending"`)
    /// is resolved via `conversation.send.status` / `conversation.send.changed` (bounded by 2, 4 and
    /// 8 s) before it counts as undecided.
    private func storedResult(_ request: DeleteRequest, epoch: UInt64) async -> StoredResult {
        guard let body = request.body else { return .undecided }
        let key = request.account + "\u{0}" + request.operationID
        var waits = [2_000, 4_000, 8_000]
        var pendingClientMessageID: String?
        var awaitingPending = false
        while true {
            guard isOpen(request.account, epoch) else { return .waiting }
            if let known = learned[key] { return .message(known) }
            if let terminal = terminalSendChanged(account: request.account, operationID: request.operationID, clientMessageID: pendingClientMessageID) {
                switch terminal.deliveryState {
                case .submitted:
                    if let messageID = terminal.messageID, !messageID.isEmpty { return .message(messageID) }
                case .failed:
                    return .neverDelivered
                case .pending:
                    break
                }
            }
            if awaitingPending {
                switch await sendStatus(account: request.account, operationID: request.operationID, epoch: epoch) {
                case .delivered(let messageID): return .message(messageID)
                case .failed: return .neverDelivered
                case .pending, .unavailable:
                    guard !waits.isEmpty else { return .undecided }
                    _ = await waitForSendChanged(account: request.account, operationID: request.operationID, clientMessageID: pendingClientMessageID, milliseconds: waits.removeFirst())
                    continue
                }
            }
            do {
                let result = try await gateway.call(.conversationSend, account: request.account, body: body, operationID: request.operationID,
                                                    deadline: ProxyGateway.mediaSendDeadlineMilliseconds, long: true)
                guard result["conversation_id"] == .string(request.conversation) else { return .undecided }
                if let message = NativeChatRepository.optionalToken(result["message_id"], maxBytes: 65_536) {
                    return .message(message)
                }
                let deliveryState = result["delivery_state"]?.string.flatMap(SendOutcome.State.init(rawValue:))
                switch deliveryState {
                case .pending?:
                    pendingClientMessageID = NativeChatRepository.optionalToken(result["client_message_id"], maxBytes: 256)
                    awaitingPending = true
                    continue
                case .failed?:
                    return .neverDelivered
                case .submitted?, nil:
                    return .undecided
                }
            } catch {
                if Self.liveTwin(error) {
                    guard !waits.isEmpty else { return .undecided }
                    try? await pause(waits.removeFirst())
                    continue
                }
                if Self.code(error) == "cancelled" { return .undecided }
                if Self.transient(error) { return .waiting }
                EventDiagnostics.note("media delete replay refused code=\(Self.code(error) ?? "none")")
                return .undecided
            }
        }
    }

    /// Refusals that say nothing about the message: the connection, the account or the SDK closing
    /// or locking, or an unknown outcome. The step is repeated later.
    static let waitingCodes: Set<String> = ["shutdown_draining", "app_locked", "account_unavailable", "not_connected"]
    static func transient(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let failure = error as? CoreFailure {
            let names = [failure.typedName, failure.reasonCode, failure.reason, failure.response?["error"]?["code"]?.string]
            if names.contains(where: { $0.map(waitingCodes.contains) == true }) { return true }
        }
        return [.offline, .outcomeUnknown, .busy, .locked, .sdkUnavailable].contains(AppFailure.map(error))
    }

    /// `conversation.delete` with scope everyone under `delete:<operation>`, then the grant revoke.
    /// Never followed by a cancel: the prepares the delete leaves `cleaning` must stay so.
    private func deleteForEveryone(_ request: DeleteRequest, message: String, epoch: UInt64) async -> DeleteResult {
        let body: JSONValue = .object(["conversation_id": .string(request.conversation), "message_id": .string(message), "scope": .string(MessageDeleteScope.everyone.rawValue)])
        do {
            let result = try await call(.conversationDelete, request.account, epoch, body: body, operationID: "delete:" + request.operationID)
            let target = result["target_message_id"]?.string ?? result["message_id"]?.string
            guard result["conversation_id"] == .string(request.conversation), target == message,
                  let state = result["delivery_state"]?.string, state == "submitted" || state == "local" else { return .waiting }
        } catch {
            let code = (error as? CoreFailure).flatMap { $0.typedName ?? $0.reasonCode }
            if code == "target_deleted" || code == "target_not_found" || AppFailure.map(error) == .typedRefusal("target_deleted") || AppFailure.map(error) == .typedRefusal("target_not_found") {
                // Deleted already (an earlier run): counts as done.
            } else if Self.transient(error) {
                return .waiting
            } else {
                EventDiagnostics.note("media delete refused")
                return .notDone(message)
            }
        }
        switch await revoke(request.account, message: message, epoch: epoch) {
        case .success: return .deleted(message, revokePending: false)
        case .failure(.locked): return .waiting
        case .failure: return .deleted(message, revokePending: true)
        }
    }

    /// "Remove from this phone" of a row whose message is known: the scope-local delete under
    /// `remove:<operation>`, gated right before the call (no await between the check and the call).
    /// A closed account sends nothing: the hide waits in memory for the account's next open.
    func hideLocally(_ account: String, conversation: String, message: String, operationID: String, epoch: UInt64) async {
        guard isOpen(account, epoch) else { deferredHides[account, default: []].append((conversation, message, operationID)); return }
        let body: JSONValue = .object(["conversation_id": .string(conversation), "message_id": .string(message), "scope": .string(MessageDeleteScope.local.rawValue)])
        do { _ = try await call(.conversationDelete, account, epoch, body: body, operationID: "remove:" + operationID) }
        catch {
            if Self.transient(error) { deferredHides[account, default: []].append((conversation, message, operationID)) }
            EventDiagnostics.note("media remove hide refused code=\(Self.code(error) ?? "none")")
        }
    }

    /// Sends the hides that met a closed account (the unlock pass).
    func applyDeferredHides(_ account: String, epoch: UInt64) async {
        guard isOpen(account, epoch), let pending = deferredHides.removeValue(forKey: account) else { return }
        for hide in pending { await hideLocally(account, conversation: hide.conversation, message: hide.message, operationID: hide.operationID, epoch: epoch) }
    }

    /// Deletes for everyone a message core gave for a send admitted just before the request.
    func deleteAdmitted(_ account: String, conversation: String, operationID: String, message: String) async -> DeleteResult {
        guard let epoch = openEpoch(account) else { return .waiting }
        let request = DeleteRequest(account: account, conversation: conversation, prepares: [], body: nil, operationID: operationID, message: message)
        return await deleteForEveryone(request, message: message, epoch: epoch)
    }

    // MARK: Purge

    /// Sign-out or removal, before the SDK closes the account: the account leaves the open set, its
    /// imports and the prepares of its unsent sends are cancelled in the SDK (only
    /// `attachment.transfer.list`, `attachment.import.cancel` and `attachment.prepare.cancel` are
    /// called), and its media folders go. Nothing recreates them until the account opens again.
    func purge(_ account: String, prepares: [(id: String, generation: UInt64)]) async {
        closeAccount(account)
        purged.insert(account)
        deferredHides[account] = nil
        cancelAll(account)
        var handles = liveImports.removeValue(forKey: account) ?? []
        if let body = try? await gateway.call(.attachmentTransferList, account: account), case .array(let rows)? = body["transfers"] {
            for row in rows.prefix(1_024) where row["direction"]?.string == "download" {
                if let id = row["import_id"]?.string, !id.isEmpty, id.utf8.count <= 256 { handles.insert(id) }
            }
        }
        for handle in handles.sorted() { _ = try? await gateway.call(.attachmentImportCancel, account: account, body: .object(["import_id": .string(handle)])) }
        var cancelled: Set<String> = []
        let running = begun.filter { $0.key.hasPrefix(account + "\u{0}") }.values.flatMap { $0 }
        for prepare in running + prepares where cancelled.insert(prepare.id).inserted {
            _ = try? await gateway.call(.attachmentPrepareCancel, account: account, body: .object(["prepare_id": .string(prepare.id), "generation": .unsigned(prepare.generation)]))
        }
        store.purgeAccount(account)
    }

    /// Whether the account's media folders may be written (false from a purge until the next open).
    func mayStore(_ account: String) -> Bool { !purged.contains(account) }

    /// Drops the account's sends waiting for a lane slot (lock, sign-out, removal): each ends as
    /// locked and stays queued for the next unlock.
    private func dropLaneWaiters(_ account: String) {
        let prefix = account + "\u{0}"
        let (dropped, kept) = (laneWaiters.filter { $0.key.hasPrefix(prefix) }, laneWaiters.filter { !$0.key.hasPrefix(prefix) })
        laneWaiters = kept
        for waiter in dropped { laneDropped.insert(waiter.key); waiter.continuation.resume(returning: false) }
    }

    /// Streams one staged file; `progress` maps the bytes of this file to the send's fraction.
    private func prepare(_ account: String, epoch: UInt64, conversation: String, groupID: String?, item: MediaUpload, operationID: String, sendID: String, key: String,
                         progress: @Sendable (UInt64) -> Double) async throws -> (id: String, length: UInt64) {
        var body: [String: JSONValue] = ["operation_id": .string(operationID), "file_name": .string(item.fileName), "mime": .string(item.mime)]
        if let groupID { body["kind"] = .string("group"); body["group_id"] = .string(groupID) } else { body["kind"] = .string("dm"); body["peer"] = .string(conversation) }
        stage = "attachment.prepare.begin"
        let begun = try await call(.attachmentPrepareBegin, account, epoch, body: .object(body), operationID: operationID)
        let prepareID = try ProxyGateway.text(begun, "prepare_id")
        guard let generation = MessagePage.unsigned(begun["generation"]) else { throw AppFailure.invalidData }
        self.begun[key, default: []].append((prepareID, generation))
        let size = UInt64(max(0, (try? item.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        // A retry whose bytes the SDK already holds streams nothing again.
        guard begun["state"] == .string("accepting") else {
            publish(account, conversation, sendID, .preparing(progress(size)))
            return (prepareID, size)
        }
        // A resumed prepare (after a crash or relaunch) continues after the bytes the SDK has
        // accepted; those are only hashed again, because the digest covers the whole file.
        let accepted = MessagePage.unsigned(begun["accepted_through"]) ?? 0
        let handle = try FileHandle(forReadingFrom: item.file)
        defer { try? handle.close() }
        var digest = BLAKE3()
        var offset: UInt64 = 0
        while let data = try handle.read(upToCount: Self.chunk), !data.isEmpty {
            try Task.checkCancellation()
            try checkCancel(key)
            digest.update(data)
            let end = offset + UInt64(data.count)
            if end > accepted {
                let skip = Int(accepted > offset ? accepted - offset : 0)
                let start = offset + UInt64(skip)
                stage = "attachment.prepare.chunk"
                _ = try await call(.attachmentPrepareChunk, account, epoch, body: .object([
                    "prepare_id": .string(prepareID), "generation": .unsigned(generation), "offset": .unsigned(start), "data_base64": .string(Self.base64URLEncoded(data.dropFirst(skip))),
                ]), operationID: operationID + ":c" + String(start))
            }
            offset = end
            publish(account, conversation, sendID, .preparing(progress(offset)))
        }
        try checkCancel(key)
        stage = "attachment.prepare.finish"
        var finish: [String: JSONValue] = ["prepare_id": .string(prepareID), "generation": .unsigned(generation), "plaintext_length": .unsigned(offset), "plaintext_digest": .string(digest.hex())]
        finish.merge(Self.finishMetadata(item.metadata)) { current, _ in current }
        _ = try await call(.attachmentPrepareFinish, account, epoch, body: .object(finish), operationID: operationID + ":f")
        return (prepareID, offset)
    }

    /// The optional fields of `attachment.prepare.finish` (`width`/`height` together, `duration_ms`
    /// as a decimal string, `animated`, `thumbnail` as unpadded base64url JPEG or WebP). Values outside the
    /// SDK's bounds are left out rather than sent and refused.
    static func finishMetadata(_ metadata: MediaMetadata?) -> [String: JSONValue] {
        guard let metadata else { return [:] }
        var fields: [String: JSONValue] = [:]
        if let width = metadata.width, let height = metadata.height, (1...32_768).contains(width), (1...32_768).contains(height) {
            fields["width"] = .number(Double(width)); fields["height"] = .number(Double(height))
        }
        if let duration = metadata.durationMs { fields["duration_ms"] = .string(String(duration)) }
        if let animated = metadata.animated { fields["animated"] = .bool(animated) }
        if let thumbnail = metadata.validThumbnail {
            fields["thumbnail"] = .object(["mime_type": .string(thumbnail.mimeType), "width": .number(Double(thumbnail.width)), "height": .number(Double(thumbnail.height)),
                                           "encoded_image_base64": .string(base64URLEncoded(thumbnail.jpeg))])
        }
        return fields
    }

    /// Retires the message's grants on the relay. Until `message.delete` with scope everyone
    /// does this itself, the client calls it after erasing for everyone.
    func revoke(_ account: String, message: String, epoch: UInt64) async -> RepositoryResult<Void> {
        store.purge(account, message: message)
        do {
            _ = try await call(.attachmentRevoke, account, epoch, body: .object(["message_id": .string(message)]))
            return .success(())
        } catch {
            if !isOpen(account, epoch) { return .failure(.locked) }
            // Still retiring on the relay: kept and sent again at the next open.
            return .failure(Self.code(error) == "retirement_pending" ? .typedRefusal(Self.retirementPending) : AppFailure.map(error))
        }
    }
    static let retirementPending = "retirement_pending"
    /// The same for the person's own request (erase with media): only while the account is open.
    func revoke(_ account: String, message: String) async -> RepositoryResult<Void> {
        guard let epoch = openEpoch(account) else { store.purge(account, message: message); return .failure(.locked) }
        return await revoke(account, message: message, epoch: epoch)
    }

    private func acquire() async {
        if running < 3 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
    private func key(_ account: String, _ attachment: AttachmentRecord) -> String { account + "\u{0}" + attachment.id }

    /// The attachment refusal code of a failure, from the typed name, reason or response body.
    static func code(_ error: any Error) -> String? {
        guard let failure = error as? CoreFailure else { return nil }
        var candidates = [failure.typedName, failure.reasonCode, failure.response?["error"]?["code"]?.string, failure.response?["error"]?["name"]?.string,
                          failure.response?["error"]?["details"]?["code"]?.string, failure.response?["body"]?["code"]?.string]
        if let sealed = failure.sealedResponse, let frame = try? sealed.consume({ try JSONDecoder().decode(JSONValue.self, from: Data($0)) }) {
            let response = frame["response"] ?? frame
            candidates += [response["error"]?["code"]?.string, response["error"]?["name"]?.string, response["error"]?["details"]?["code"]?.string, response["body"]?["code"]?.string]
        }
        for candidate in candidates.compactMap({ $0 }) {
            if MediaRefusal.known.contains(candidate) { return candidate }
            if let prefix = candidate.split(separator: ":").first.map(String.init), MediaRefusal.known.contains(prefix) { return prefix }
        }
        return nil
    }

    /// The SDK reads chunk bytes as base64url without padding (`decode_base64url`, URL_SAFE_NO_PAD); standard
    /// base64 with `+`, `/` or `=` is refused.
    static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func base64URL(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 { standard += "=" }
        return Data(base64Encoded: standard)
    }
}
