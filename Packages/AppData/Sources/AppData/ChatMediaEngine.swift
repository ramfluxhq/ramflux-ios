// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import CryptoKit
import RamfluxCore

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
        self.conversation(account, conversation).appendingPathComponent(Self.hash(MessagePage.normalizeIdentifier(message)) + "-" + String(index))
    }
    func file(_ account: String, _ attachment: AttachmentRecord) -> URL { file(account, conversation: attachment.conversationID, message: attachment.messageID, index: attachment.index) }
    func existing(_ account: String, _ attachment: AttachmentRecord) -> URL? {
        let url = file(account, attachment)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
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
actor ChatMediaEngine {
    /// The SDK step a media send is in, for the debug trace of a failure.
    private var stage = ""
    static let chunk = 524_288
    private let gateway: ProxyGateway
    let store: MediaStore
    private let pause: @Sendable (Int) async throws -> Void
    private var enabled: Set<String> = []
    private var imports: [String: Task<MediaTransferState, Never>] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Media sends (`account NUL operation`) still preparing, which a cancel may stop.
    private var cancellable: Set<String> = []
    private var cancelRequested: Set<String> = []
    /// Prepares begun by each running send, cancelled in the SDK when the user cancels.
    private var begun: [String: [(id: String, generation: UInt64)]] = [:]
    private var listeners: [UUID: (account: String, conversation: String, continuation: AsyncStream<MediaSendProgress>.Continuation)] = [:]
    /// Sends inside `conversation.send`, by `account NUL operation`, with what their transfer
    /// snapshots reported so far.
    private var uploads: [String: Upload] = [:]
    /// Which running send a prepare belongs to.
    private var prepareOwner: [String: String] = [:]
    /// Confirmed bytes per prepare from `attachment.transfer.list` at unlock, shown until the first
    /// snapshot of a resumed send arrives.
    private var listed: [String: (unique: UInt64, total: UInt64)] = [:]
    private var feed: Task<Void, Never>?
    /// Sends the user deleted for everyone while they uploaded.
    private var deleteRequested: Set<String> = []
    /// What each deleted send left behind (the message from a snapshot or the send's completion,
    /// or how its call ended), for the caller's delete for everyone. Never logged.
    private var deletedSends: [String: DeletedSend] = [:]
    /// Accounts that are unlocked here. Nothing automatic (resuming a pause the SDK made, the checks
    /// after a replay, the resume pass at unlock) runs for an account outside this set; a lock,
    /// sign-out or removal takes the account out at once and unlock puts it back.
    private var open: Set<String> = []
    /// Accounts locked, signed out or removed since they were last unlocked here: no call of any
    /// kind is made for them until unlock.
    private var closed: Set<String> = []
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
    /// on its own is being resumed; called once per send.
    private var stepAside: [String: @Sendable () async -> Void] = [:]
    /// Checks after a replay has started that resume a pause the SDK carried over from a drain.
    private var nudges: [String: Task<Void, Never>] = [:]
    /// Prepares `attachment.transfer.list` reported paused at unlock.
    private var listedPaused: Set<String> = []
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
        /// The message the SDK sealed for this send, once a snapshot names it. Never logged.
        var messageID: String?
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
        if let message = body["message_id"]?.string, !message.isEmpty, message.utf8.count <= 256 { upload.messageID = message }
        let phaseChanged = previous?.paused != paused
        uploads[key] = upload
        publishUpload(key, force: phaseChanged)
        if paused { await resumeSystemPause(key, prepares: [prepare]) }
    }

    /// Unlock: the account's automatic work may run again. Called before the resume pass.
    func openAccount(_ account: String) { open.insert(account); closed.remove(account) }

    /// Lock, sign-out or removal: the account leaves the open set, its checks after a replay stop at
    /// once, and its sends waiting for a lane slot end as locked (they stay queued for the next unlock).
    func closeAccount(_ account: String) {
        open.remove(account); closed.insert(account)
        let prefix = account + "\u{0}"
        for key in nudges.keys where key.hasPrefix(prefix) { nudges.removeValue(forKey: key)?.cancel() }
        listedPaused = []
        dropLaneWaiters(account)
    }

    /// Whether calls for the account may be made at all: false from a lock until the next unlock.
    func usable(_ account: String) -> Bool { !closed.contains(account) }

    /// Resumes prepares of a running send that the SDK paused on its own; nothing when the user
    /// paused the send or deleted it, or the account is not open. A resume that returns after the
    /// user paused meanwhile is followed by the pause again, so the user's choice wins.
    private func resumeSystemPause(_ key: String, prepares: [String]) async {
        guard let upload = uploads[key], open.contains(upload.account), !userPaused.contains(key), !deleteRequested.contains(key), !prepares.isEmpty else { return }
        if let aside = stepAside.removeValue(forKey: key) { await aside() }
        for prepare in prepares {
            // The user may have paused, or the account locked, while the previous call ran.
            guard open.contains(upload.account), !userPaused.contains(key), uploads[key] != nil else { return }
            do { _ = try await gateway.call(.attachmentTransferResume, account: upload.account, body: .object(["prepare_id": .string(prepare)])) }
            catch { EventDiagnostics.note("media transfer resume refused code=\(Self.code(error) ?? "none")") }
            if userPaused.contains(key), uploads[key] != nil, usable(upload.account) {
                do { _ = try await gateway.call(.attachmentTransferPause, account: upload.account, body: .object(["prepare_id": .string(prepare)])) }
                catch { EventDiagnostics.note("media transfer pause refused code=\(Self.code(error) ?? "none")") }
            }
        }
    }

    /// After a replay starts, the SDK may start its upload paused (a lock drained it); if the one
    /// paused snapshot is missed, these few checks of `attachment.transfer.list` find it.
    private func checkReplayPauses(_ key: String, account: String) async {
        for wait in Self.replayChecks {
            try? await pause(wait)
            guard !Task.isCancelled, open.contains(account), let upload = uploads[key] else { return }
            guard !userPaused.contains(key), let body = try? await gateway.call(.attachmentTransferList, account: account),
                  case .array(let rows)? = body["transfers"] else { continue }
            let mine = Set(upload.prepares.map(\.id))
            let paused = rows.prefix(1_024).compactMap { row -> String? in
                guard let prepare = row["prepare_id"]?.string, mine.contains(prepare), row["paused"] == .bool(true) else { return nil }
                return prepare
            }
            await resumeSystemPause(key, prepares: paused)
        }
    }

    private func publishUpload(_ key: String, force: Bool) {
        guard var upload = uploads[key] else { return }
        let now = clock()
        if !force, let last = upload.lastPublished, now - last < .milliseconds(250) { return }
        let fraction = upload.fraction(listed: listed).map { max($0, upload.shown ?? 0) }
        upload.shown = fraction; upload.lastPublished = now
        uploads[key] = upload
        publish(upload.account, upload.conversation, upload.operationID, .uploading(fraction, tiles: upload.tiles(listed: listed)))
    }

    /// Remembers the confirmed bytes of pending uploads (`attachment.transfer.list`, called after
    /// unlock) so a resumed send starts from them instead of from zero.
    func refreshListed(_ account: String) async {
        guard open.contains(account), let body = try? await gateway.call(.attachmentTransferList, account: account),
              case .array(let rows)? = body["transfers"] else { return }
        listedPaused = []
        for row in rows.prefix(1_024) {
            guard let prepare = row["prepare_id"]?.string, !prepare.isEmpty, prepare.utf8.count <= 256 else { continue }
            if row["paused"] == .bool(true) { listedPaused.insert(prepare) }
            guard let total = MessagePage.unsigned(row["total_bytes"]), let unique = MessagePage.unsigned(row["unique_bytes"]) else { continue }
            listed[prepare] = (unique, total)
        }
    }

    /// Resumes listed paused uploads of sends the user did not pause. A lock drains every upload
    /// and leaves it paused; one that never stopped would refuse the replay of its send.
    func resumeListedPauses(_ account: String, prepares: [String]) async {
        for prepare in prepares where listedPaused.contains(prepare) {
            guard open.contains(account) else { return }
            listedPaused.remove(prepare)
            do { _ = try await gateway.call(.attachmentTransferResume, account: account, body: .object(["prepare_id": .string(prepare)])) }
            catch { EventDiagnostics.note("media transfer resume refused code=\(Self.code(error) ?? "none")") }
        }
    }

    /// The fraction a paused send had confirmed, from the running upload or the listed bytes of
    /// its prepares; nil when nothing is known.
    func pausedFraction(_ account: String, operationID: String, prepares: [String]) -> Double? {
        if let upload = uploads[account + "\u{0}" + operationID] { return upload.shown ?? upload.fraction(listed: listed) }
        var done: UInt64 = 0, total: UInt64 = 0
        for prepare in prepares { guard let seed = listed[prepare], seed.total > 0 else { return nil }; done += min(seed.unique, seed.total); total += seed.total }
        return total > 0 ? Double(done) / Double(total) : nil
    }

    /// Stops a send that is uploading in this process because the user deleted it for everyone:
    /// every prepare it began is cancelled (`attachment.prepare.cancel`, which after commit retires
    /// the grants), so `conversation.send` ends and the send answers `userDeleted`. False when the
    /// send is not uploading here.
    func requestDelete(_ account: String, operationID: String) async -> Bool {
        let key = account + "\u{0}" + operationID
        guard uploads[key] != nil, !deleteRequested.contains(key) else { return uploads[key] != nil }
        deleteRequested.insert(key)
        if let message = uploads[key]?.messageID { deletedSends[key] = .message(message) }
        for prepare in begun[key] ?? [] where usable(account) {
            do { _ = try await gateway.call(.attachmentPrepareCancel, account: account, body: .object(["prepare_id": .string(prepare.id), "generation": .unsigned(prepare.generation)])) }
            catch { EventDiagnostics.note("media delete cancel refused code=\(Self.code(error) ?? "none")") }
        }
        return true
    }

    /// What a deleted send left behind, once; nil when it was not deleted while it ran here.
    func takeDeletedSend(_ account: String, operationID: String) -> DeletedSend? { deletedSends.removeValue(forKey: account + "\u{0}" + operationID) }

    /// Pauses (or resumes) every prepare of a send that is uploading in this process
    /// (`attachment.transfer.pause/resume {prepare_id}`). False when the send is not uploading here,
    /// for example after a relaunch; the caller then only keeps the user's choice.
    func setPaused(_ account: String, operationID: String, paused: Bool) async -> Bool {
        let key = account + "\u{0}" + operationID
        guard let upload = uploads[key], usable(account) else { return false }
        if paused { userPaused.insert(key) } else { userPaused.remove(key) }
        for prepare in upload.prepares {
            do { _ = try await gateway.call(paused ? .attachmentTransferPause : .attachmentTransferResume, account: account, body: .object(["prepare_id": .string(prepare.id)])) }
            catch { EventDiagnostics.note("media transfer \(paused ? "pause" : "resume") refused code=\(Self.code(error) ?? "none")") }
        }
        return true
    }

    /// `attachment.enable {from_node: true}` once per account: the recipient needs the relay
    /// authority pin too. A repeated pin answers `duplicate_operation`, which counts as enabled.
    func enable(_ account: String) async throws {
        guard !enabled.contains(account) else { return }
        do { _ = try await gateway.call(.attachmentEnable, account: account, body: .object(["from_node": .bool(true)])) }
        catch { guard Self.code(error) == "duplicate_operation" else { throw error } }
        enabled.insert(account)
    }

    func state(_ account: String, _ attachment: AttachmentRecord) -> MediaTransferState? {
        if let url = store.existing(account, attachment) { return .ready(url) }
        return imports[key(account, attachment)] == nil ? nil : .downloading
    }

    func download(_ account: String, _ attachment: AttachmentRecord, now: Date = Date()) async -> MediaTransferState {
        if let url = store.existing(account, attachment) { return .ready(url) }
        if attachment.isExpired(now: now) { return .expired }
        let id = key(account, attachment)
        if let task = imports[id] { return await task.value }
        let task = Task { await self.runImport(account, attachment) }
        imports[id] = task
        let result = await task.value
        imports[id] = nil
        return result
    }

    func cancel(_ account: String, _ attachment: AttachmentRecord) { imports[key(account, attachment)]?.cancel() }
    /// Cancels every running import of the account (account purge).
    func cancelAll(_ account: String) { for (key, task) in imports where key.hasPrefix(account + "\u{0}") { task.cancel() } }

    private func runImport(_ account: String, _ attachment: AttachmentRecord, now: @Sendable () -> Date = { Date() }) async -> MediaTransferState {
        await acquire(); defer { release() }
        var restarts = 0, enabledAgain = false
        while true {
            switch await importOnce(account, attachment, restart: restarts) {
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
    /// lease restart appends `:<n>`.
    private func importOnce(_ account: String, _ attachment: AttachmentRecord, restart: Int) async -> ImportAttempt {
        var importID: String?
        // Locked since the download began: nothing is called; the user can download again after unlock.
        guard usable(account) else { return .finished(.failed(.locked, retryable: true)) }
        do {
            try await enable(account)
            var operation = "import:" + MediaStore.hash(attachment.messageID) + ":" + String(attachment.index)
            if restart > 0 { operation += ":" + String(restart) }
            let begun = try await gateway.call(.attachmentImportBegin, account: account, body: .object([
                "message_id": .string(attachment.messageID), "index": .number(Double(attachment.index)), "operation_id": .string(operation),
            ]))
            let id = try ProxyGateway.text(begun, "import_id"); importID = id
            var generation = MessagePage.unsigned(begun["generation"]) ?? 1
            var length = MessagePage.unsigned(begun["plaintext_length"])
            var delay = 250
            while begun["state"] != .string("ready") {
                try Task.checkCancellation()
                guard usable(account) else { throw AppFailure.locked }
                let status = try await gateway.call(.attachmentImportStatus, account: account, body: .object(["import_id": .string(id)]))
                generation = MessagePage.unsigned(status["generation"]) ?? generation
                length = MessagePage.unsigned(status["plaintext_length"]) ?? length
                if status["state"] == .string("ready") { break }
                try await pause(delay); delay = min(delay * 2, 2_000)
            }
            guard let total = length else { throw AppFailure.invalidData }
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
                    guard usable(account) else { throw AppFailure.locked }
                    let read = try await gateway.call(.attachmentImportRead, account: account, body: .object([
                        "import_id": .string(id), "generation": .unsigned(generation), "offset": .unsigned(offset), "max_bytes": .number(Double(Self.chunk)),
                    ]))
                    guard let encoded = read["bytes"]?.string, let bytes = Self.base64URL(encoded), MessagePage.unsigned(read["offset"]) == offset else { throw AppFailure.invalidData }
                    guard !bytes.isEmpty || read["eof"] == .bool(true) else { throw AppFailure.invalidData }
                    try handle.write(contentsOf: bytes); offset += UInt64(bytes.count)
                    if read["eof"] == .bool(true) { break }
                }
                try handle.synchronize(); try handle.close()
            } catch { try? handle.close(); throw error }
            guard offset == total else { throw AppFailure.invalidData }
            let final = store.file(account, attachment)
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: temporary, to: final)
            _ = try? await gateway.call(.attachmentImportFinish, account: account, body: .object(["import_id": .string(id)]))
            return .finished(.ready(final))
        } catch {
            if let importID, usable(account) { _ = try? await gateway.call(.attachmentImportCancel, account: account, body: .object(["import_id": .string(importID)])) }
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

    /// Asks a running media send to stop while it is still preparing. Returns false when the send
    /// is not running here or has reached `conversation.send`, which cannot be taken back.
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
    private func checkCancel(_ key: String) throws { if cancelRequested.contains(key) { throw CancellationError() } }

    /// Streams each upload into `attachment.prepare.*` with the BLAKE3 digest, then sends one
    /// message with all prepares. Item keys are `<operation>:<index>`, as the CLI derives them,
    /// so a retry with the same operation resumes instead of uploading twice. Progress is the
    /// fraction of staged bytes handed to the SDK; a cancel before `conversation.send` cancels
    /// every prepare this send began (`attachment.prepare.cancel`) and answers `userCancelled`.
    ///
    /// `replay` marks a send resent with its key after a lock, relaunch or background: the SDK may
    /// start its upload paused, which is resumed unless the user paused it. `systemPaused` lets the
    /// queue go on with later messages while such a pause is resumed. The staged files stay; the
    /// outbox erases them when it records the admitted send.
    func send(_ account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String, replay: Bool = false,
              prepared: @Sendable ([String]) async -> Void = { _ in }, systemPaused: @escaping @Sendable () async -> Void = {}) async -> RepositoryResult<SendOutcome> {
        let first = await sendOnce(account, conversation: conversation, groupID: groupID, caption: caption, items: items, operationID: operationID, replay: replay, prepared: prepared, systemPaused: systemPaused)
        // `large_attachments`: the account has not enabled attachments with its node yet. Enable once
        // and send again with the same key; a second refusal is shown.
        guard first == .failure(.typedRefusal("large_attachments")) else { return first }
        enabled.remove(account)
        return await sendOnce(account, conversation: conversation, groupID: groupID, caption: caption, items: items, operationID: operationID, replay: replay, prepared: prepared, systemPaused: systemPaused)
    }

    private func sendOnce(_ account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String, replay: Bool,
                          prepared: @Sendable ([String]) async -> Void, systemPaused: @escaping @Sendable () async -> Void) async -> RepositoryResult<SendOutcome> {
        guard (1...MessagePage.maxAttachments).contains(items.count) else { return .failure(.invalidInput) }
        // Locked since the flush began: nothing is called; the entry stays queued for the unlock.
        guard usable(account) else { return .failure(.locked) }
        let key = account + "\u{0}" + operationID
        cancellable.insert(key); begun[key] = []
        var laned = false
        defer {
            if laned { releaseLane() }
            cancellable.remove(key); cancelRequested.remove(key); begun[key] = nil; deleteRequested.remove(key)
            userPaused.remove(key); stepAside[key] = nil; nudges.removeValue(forKey: key)?.cancel()
            if let upload = uploads.removeValue(forKey: key) { for prepare in upload.prepares { prepareOwner[prepare.id] = nil; listed[prepare.id] = nil } }
        }
        let total = items.reduce(UInt64(0)) { $0 + UInt64(max(0, (try? $1.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
        var done: UInt64 = 0
        publish(account, conversation, operationID, .preparing(0))
        do {
            stage = "attachment.enable"; try await enable(account)
            var prepares: [JSONValue] = []
            var running: [(id: String, size: UInt64)] = []
            for (index, item) in items.enumerated() {
                try checkCancel(key)
                let base = done
                let prepared = try await prepare(account, conversation: conversation, groupID: groupID, item: item, operationID: operationID + ":" + String(index), sendID: operationID, key: key) { [total] bytes in
                    Self.fraction(base + bytes, of: total)
                }
                done += prepared.length
                prepares.append(.object(["prepare_id": .string(prepared.id)]))
                running.append((prepared.id, prepared.length))
            }
            await prepared(running.map(\.id))
            var body: [String: JSONValue] = ["conversation_id": .string(conversation), "text": .string(caption), "prepares": .array(prepares)]
            if let groupID { body["group_id"] = .string(groupID) }
            try checkCancel(key)
            laned = await acquireLane(key)
            if laneDropped.remove(key) != nil { return .failure(.locked) }
            guard laned else { throw CancellationError() }
            try checkCancel(key)
            guard usable(account) else { return .failure(.locked) }
            // From here the message may reach the peer; a cancel is a delete for everyone.
            cancellable.remove(key)
            uploads[key] = Upload(account: account, conversation: conversation, operationID: operationID, prepares: running)
            for prepare in running { prepareOwner[prepare.id] = key }
            stepAside[key] = systemPaused
            publishUpload(key, force: true)
            if replay { nudges[key] = Task { [weak self] in await self?.checkReplayPauses(key, account: account) } }
            stage = "conversation.send"
            let result = try await admit(key, account: account, body: body, operationID: operationID)
            let outcome = try NativeChatRepository.outcome(result, conversation: conversation)
            if deleteRequested.contains(key) {
                // Admitted before the cancel landed: the caller deletes the message for everyone.
                deletedSends[key] = .message(outcome.messageID)
                return .failure(.typedRefusal(OutboxEntry.userDeleted))
            }
            return .success(outcome)
        } catch {
            if deleteRequested.contains(key) {
                // The message, when a snapshot named it; otherwise whether the call ended with a definite
                // refusal (the message never went out) or with an outcome nobody knows.
                if let message = uploads[key]?.messageID { deletedSends[key] = .message(message) }
                else if case .message? = deletedSends[key] {}
                else { deletedSends[key] = Self.definite(error) ? .notSent : .unknown }
                return .failure(.typedRefusal(OutboxEntry.userDeleted))
            }
            if cancelRequested.contains(key) {
                for prepare in begun[key] ?? [] where usable(account) {
                    _ = try? await gateway.call(.attachmentPrepareCancel, account: account, body: .object(["prepare_id": .string(prepare.id), "generation": .unsigned(prepare.generation)]))
                }
                return .failure(.typedRefusal(OutboxEntry.userCancelled))
            }
            if Self.code(error) == "upload_rejected" {
                // The SDK refused to upload these prepares, for example because an upload of them that
                // a lock left paused is still registered. They are cancelled (nothing was granted yet) and
                // the outbox prepares the send once more under a new key.
                for prepare in begun[key] ?? [] where usable(account) {
                    _ = try? await gateway.call(.attachmentPrepareCancel, account: account, body: .object(["prepare_id": .string(prepare.id), "generation": .unsigned(prepare.generation)]))
                }
            }
            let failure = MediaRefusal.sendFailure(Self.code(error), failure: AppFailure.map(error))
            EventDiagnostics.note("media send failed stage=\(stage) code=\(Self.code(error) ?? "none") mapped=\(failure) raw=\(EventDiagnostics.describe(error))")
            return .failure(failure)
        }
    }

    static func fraction(_ done: UInt64, of total: UInt64) -> Double { total == 0 ? 1 : min(1, Double(done) / Double(total)) }

    /// `conversation.send` of a prepared send, polled without a bridge worker so a long or paused
    /// upload never delays other calls. While the SDK still runs an earlier call with the same key
    /// (the app was suspended in the background and the call ended as suspended while the upload went
    /// on), the replay is refused as a live twin; it is asked again until that upload ends, and its
    /// snapshots keep the row's progress meanwhile.
    private func admit(_ key: String, account: String, body: [String: JSONValue], operationID: String) async throws -> JSONValue {
        var waits = 0
        while true {
            do {
                return try await gateway.call(.conversationSend, account: account, body: .object(body), operationID: operationID,
                                              deadline: ProxyGateway.mediaSendDeadlineMilliseconds, long: true)
            } catch where Self.liveTwin(error) && !deleteRequested.contains(key) && !cancelRequested.contains(key) && waits < Self.liveTwinWaits {
                waits += 1
                try await pause(min(1_000 * waits, 5_000))
                // Deleted or cancelled while it waited: no further call. Locked meanwhile: the entry stays queued.
                if deleteRequested.contains(key) || cancelRequested.contains(key) { throw CancellationError() }
                if !usable(account) { throw AppFailure.locked }
            }
        }
    }
    /// About an hour of five-second waits for an upload that outlived its call.
    static let liveTwinWaits = 720

    /// Whether the SDK refused a call because the same operation key is still running
    /// (`OperationReconciliationRequired`).
    static func liveTwin(_ error: any Error) -> Bool {
        guard let failure = error as? CoreFailure else { return false }
        let candidates = [failure.typedName, failure.reasonCode, failure.reason, failure.statusName, failure.response?["error"]?["code"]?.string, failure.response?["error"]?["name"]?.string]
        return candidates.contains { $0?.caseInsensitiveCompare("OperationReconciliationRequired") == .orderedSame || $0 == "operation_reconciliation_required" }
    }

    /// The state and generation of each prepare (`attachment.prepare.status`); nil when one cannot be read.
    func prepareStatuses(_ account: String, prepares: [String]) async -> [(id: String, state: String, generation: UInt64)]? {
        var statuses: [(id: String, state: String, generation: UInt64)] = []
        for prepare in prepares {
            guard usable(account), let status = try? await gateway.call(.attachmentPrepareStatus, account: account, body: .object(["prepare_id": .string(prepare)])),
                  let state = status["state"]?.string, let generation = MessagePage.unsigned(status["generation"]) else { return nil }
            statuses.append((prepare, state, generation))
        }
        return statuses
    }

    /// Prepare states before the grants: the SDK wraps keys and registers grants only after every
    /// upload committed, and delivers only after that, so while any prepare is in one of these the
    /// message was never delivered.
    static let beforeGrant: Set<String> = ["accepting", "accepted", "reserved", "sealing", "bound", "uploading", "committed"]

    /// What a delete for everyone of a send that is not running here may do, from its prepare states
    /// as the SDK reports them.
    enum DeleteStep: Equatable, Sendable {
        /// Never delivered: cancel the prepares and remove the row; no replay, no delete.
        case neverSent
        /// Delivered and recorded (every prepare `admitted`): the same `conversation.send` replayed
        /// with its key returns the stored message without sending anything, which is then deleted.
        case replay
        /// Cannot be decided here (`granted`, or cancelled after a call whose outcome is unknown):
        /// cancel, do not replay, and keep the row as not deleted.
        case undecided
    }
    /// `knownNotSent`: the send's own call ended with a definite refusal before its prepares were
    /// cancelled by this client.
    static func deleteStep(_ states: [String], knownNotSent: Bool) -> DeleteStep {
        if states.contains(where: { beforeGrant.contains($0) }) { return .neverSent }
        if !states.isEmpty, states.allSatisfy({ $0 == "admitted" }) { return .replay }
        if knownNotSent, !states.isEmpty, states.allSatisfy({ $0 == "cleaning" || $0 == "fenced" }) { return .neverSent }
        return .undecided
    }

    /// Whether a failed send call ended with a definite refusal, so its message never went out.
    static func definite(_ error: any Error) -> Bool {
        guard !(error is CancellationError), !liveTwin(error) else { return false }
        let failure = MediaRefusal.sendFailure(code(error), failure: AppFailure.map(error))
        return ![.offline, .outcomeUnknown, .busy, .locked, .sdkUnavailable].contains(failure)
    }

    /// Cancels prepares that are not cancelled yet (`attachment.prepare.cancel`, which after commit
    /// retires the grants). Best effort.
    func cancel(_ account: String, statuses: [(id: String, state: String, generation: UInt64)]) async {
        for status in statuses where status.state != "cleaning" && status.state != "fenced" {
            guard usable(account) else { return }
            do { _ = try await gateway.call(.attachmentPrepareCancel, account: account, body: .object(["prepare_id": .string(status.id), "generation": .unsigned(status.generation)])) }
            catch { EventDiagnostics.note("media delete cancel refused code=\(Self.code(error) ?? "none")") }
        }
    }

    /// Sends the same `conversation.send` again with the stored key and prepares, to learn the message
    /// a send that is not running here produced. Only for a send whose prepares are all `admitted`:
    /// the SDK then answers with the stored content; for any other state it would run the send again.
    func replaySend(_ account: String, conversation: String, groupID: String?, caption: String, prepares: [String], operationID: String) async -> RepositoryResult<SendOutcome> {
        guard usable(account) else { return .failure(.locked) }
        var body: [String: JSONValue] = ["conversation_id": .string(conversation), "text": .string(caption), "prepares": .array(prepares.map { .object(["prepare_id": .string($0)]) })]
        if let groupID { body["group_id"] = .string(groupID) }
        do {
            let result = try await gateway.call(.conversationSend, account: account, body: .object(body), operationID: operationID, deadline: ProxyGateway.mediaSendDeadlineMilliseconds, long: true)
            return .success(try NativeChatRepository.outcome(result, conversation: conversation))
        } catch {
            if Self.liveTwin(error) { return .failure(.outcomeUnknown) }
            return .failure(MediaRefusal.sendFailure(Self.code(error), failure: AppFailure.map(error)))
        }
    }

    /// Drops the account's sends waiting for a lane slot (lock, sign-out, removal): each ends as
    /// locked and stays queued for the next unlock.
    private func dropLaneWaiters(_ account: String) {
        let prefix = account + "\u{0}"
        let (dropped, kept) = (laneWaiters.filter { $0.key.hasPrefix(prefix) }, laneWaiters.filter { !$0.key.hasPrefix(prefix) })
        laneWaiters = kept
        for waiter in dropped { laneDropped.insert(waiter.key); waiter.continuation.resume(returning: false) }
    }

    /// Streams one staged file; `progress` maps the bytes of this file to the send's fraction.
    private func prepare(_ account: String, conversation: String, groupID: String?, item: MediaUpload, operationID: String, sendID: String, key: String, progress: @Sendable (UInt64) -> Double) async throws -> (id: String, length: UInt64) {
        var body: [String: JSONValue] = ["operation_id": .string(operationID), "file_name": .string(item.fileName), "mime": .string(item.mime)]
        if let groupID { body["kind"] = .string("group"); body["group_id"] = .string(groupID) } else { body["kind"] = .string("dm"); body["peer"] = .string(conversation) }
        stage = "attachment.prepare.begin"
        let begun = try await gateway.call(.attachmentPrepareBegin, account: account, body: .object(body), operationID: operationID)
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
            guard usable(account) else { throw AppFailure.locked }
            digest.update(data)
            let end = offset + UInt64(data.count)
            if end > accepted {
                let skip = Int(accepted > offset ? accepted - offset : 0)
                let start = offset + UInt64(skip)
                stage = "attachment.prepare.chunk"
                _ = try await gateway.call(.attachmentPrepareChunk, account: account, body: .object([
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
        _ = try await gateway.call(.attachmentPrepareFinish, account: account, body: .object(finish), operationID: operationID + ":f")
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
    /// does this itself (request R7), the client calls it after erasing for everyone.
    func revoke(_ account: String, message: String) async -> RepositoryResult<Void> {
        store.purge(account, message: message)
        guard usable(account) else { return .failure(.locked) }
        do {
            let result = try await gateway.call(.attachmentRevoke, account: account, body: .object(["message_id": .string(message)]))
            _ = result
            return .success(())
        } catch {
            return Self.code(error) == "retirement_pending" ? .success(()) : .failure(AppFailure.map(error))
        }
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

/// What a send the user deleted for everyone while it ran left behind.
enum DeletedSend: Equatable, Sendable {
    /// The SDK named the message (in a snapshot or the send's result).
    case message(String)
    /// The call ended with a definite refusal: the message never went out.
    case notSent
    /// The call ended without a known outcome (lock, transport, unknown effect).
    case unknown
}
