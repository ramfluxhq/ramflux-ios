// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import RamfluxCore

/// A message the user sent that the SDK has not admitted yet. It is shown in the timeline as a
/// local row with its state, never as a delivered message. A media send carries its staged
/// outbox files; `text` is then the caption (possibly empty).
public struct OutboxEntry: Identifiable, Sendable, Equatable, CustomStringConvertible {
    public enum State: Sendable, Equatable {
        /// Waiting for its turn or for the connection; retried automatically with the same key.
        case queued
        /// In flight. The SDK reports no upload bytes, so this is indeterminate.
        case sending
        /// The SDK answered with a definite failure; only an explicit retry sends it again.
        case failed(AppFailure)
        /// The user cancelled a media send before the SDK sent the message. The staged files stay
        /// until the entry is sent again (with a new key) or discarded.
        case cancelled
    }
    /// How far an in-flight media send is: staged bytes handed to the SDK, then
    /// the upload inside `conversation.send`, measured by the SDK's transfer snapshots. Never persisted.
    public enum Progress: Sendable, Equatable {
        /// Fraction (0...1) of the staged bytes streamed into `attachment.prepare`; cancel works here.
        case preparing(Double)
        /// `conversation.send` is uploading: the fraction of the message's ciphertext the relay has
        /// confirmed (nil before the first snapshot), and each item's own share. From here a cancel
        /// is a delete for everyone.
        case uploading(Double?, tiles: [UploadTile] = [])
    }
    /// One item of an uploading send: its confirmed fraction (nil before its first snapshot) and
    /// whether the SDK reports it paused.
    public struct UploadTile: Sendable, Equatable {
        public let fraction: Double?
        public let paused: Bool
        public init(fraction: Double?, paused: Bool = false) { self.fraction = fraction; self.paused = paused }
    }
    /// The failure a media send answers when the user cancelled it; never an SDK refusal code.
    public static let userCancelled = "user_cancelled"
    /// The failure a media send answers when the user deleted it for everyone while it uploaded.
    public static let userDeleted = "user_deleted"
    /// The failure a media send answers when the SDK refused to upload its prepares and none of them
    /// proved after the cancel that the message never went out: it becomes an undecided delete.
    public static let uploadRejectedUndecided = "upload_rejected_undecided"
    /// The state of a send the user deleted for everyone when that delete did not go through; Retry
    /// tries the delete again, never the send.
    public static let deleteFailed = "delete_failed"
    public var description: String { "OutboxEntry(<redacted>)" }
    public var id: String { operationID }
    public let operationID: String
    public let text: String
    /// Unix seconds when the user pressed send; used for the local time label only.
    public let created: Int64
    public var state: State
    /// Set for a group conversation's media send (`attachment.prepare.begin` kind `group`).
    public let groupID: String?
    /// Staged files in the account's protected media outbox, in send order (at most 16).
    public let media: [MediaUpload]
    /// Set by the chat while a media send of this entry is in flight; not part of the queue.
    public var progress: Progress?
    /// The user paused the upload. Kept in the sealed entry: after a relaunch or unlock a paused
    /// send stays paused and is not resumed automatically.
    public var paused: Bool
    /// The SDK prepares of this send in item order, recorded before its `conversation.send` is
    /// issued, so a paused send can be matched with `attachment.transfer.list`, and a delete for
    /// everyone can cancel them and send the same body again.
    public var prepareIDs: [String]
    /// The generation of each prepare when it was begun (same order), for the cancel of a purge.
    public var prepareGenerations: [UInt64]
    /// The exact `conversation.send` request object, sealed before the send was issued; a delete for
    /// everyone sends this object again, never one rebuilt. Never logged.
    var sendBody: JSONValue?
    /// The send was prepared again under a new key after its prepares expired; a second expiry
    /// is shown as a failure.
    public var reprepared: Bool
    /// The user confirmed "Delete for everyone" while it uploaded. Kept in the sealed entry: the
    /// delete is finished after a lock or relaunch, and the entry is never sent again.
    public var deleting: Bool
    /// The message core gave for the send (its own call, or the delete's replay), for the delete
    /// for everyone. Never logged.
    public var deleteMessage: String?
    /// How a delete for everyone that did not finish ended; nil while it is still running.
    public var deleteOutcome: DeleteOutcome?
    /// A delete for everyone that stopped without deleting the message.
    public enum DeleteOutcome: String, Sendable, Equatable {
        /// Core cannot say whether the message reached anyone.
        case undecided
        /// The message is known; the delete did not go through.
        case notDone
    }
    public init(operationID: String, text: String, created: Int64, state: State, groupID: String? = nil, media: [MediaUpload] = [], progress: Progress? = nil, paused: Bool = false, prepareIDs: [String] = [],
                prepareGenerations: [UInt64] = [], reprepared: Bool = false, deleting: Bool = false, deleteMessage: String? = nil, deleteOutcome: DeleteOutcome? = nil) {
        self.operationID = operationID; self.text = text; self.created = created; self.state = state; self.groupID = groupID; self.media = media; self.progress = progress
        self.paused = paused; self.prepareIDs = prepareIDs; self.prepareGenerations = prepareGenerations; self.sendBody = nil; self.reprepared = reprepared; self.deleting = deleting
        self.deleteMessage = deleteMessage; self.deleteOutcome = deleteOutcome
    }
    /// A media send the user may still cancel: waiting in the queue, or in flight while its bytes
    /// are being prepared.
    public var cancellable: Bool {
        guard !media.isEmpty, !paused, !deleting else { return false }
        switch (state, progress) {
        case (.queued, _), (.sending, .preparing?): return true
        default: return false
        }
    }
    /// In flight inside `conversation.send`: the upload has started.
    public var uploading: Bool {
        guard !media.isEmpty, !deleting, state == .sending, case .uploading? = progress else { return false }
        return true
    }
    /// The upload can be paused.
    public var pausable: Bool { uploading && !paused }
    /// A paused upload, in flight or waiting after a relaunch.
    public var resumable: Bool { !media.isEmpty && !deleting && paused && (state == .sending || state == .queued) }
    /// The delete for everyone the user confirmed is still running, or waits for the unlock or the
    /// connection ("Deleting for everyone").
    public var deletingNow: Bool { deleting && deleteOutcome == nil }
    /// A delete for everyone that stopped without deleting the message ("Not deleted for everyone."),
    /// with Retry and "Remove from this phone".
    public var deleteNotDone: Bool { deleting && deleteOutcome != nil }
    /// Core could not say whether the message reached anyone ("It may have reached the chat.").
    public var deleteMayHaveReached: Bool { deleting && deleteOutcome == .undecided }
    /// Its `conversation.send` may have been issued (the prepares are sealed just before): an earlier
    /// attempt may have reached some devices, so the row is never discarded locally.
    public var mayHaveBeenIssued: Bool { !media.isEmpty && !prepareIDs.isEmpty }
    /// "Not sent" after its message may have been issued: Retry, or "Delete for everyone"; no local discard.
    public var notSentAfterIssue: Bool {
        guard mayHaveBeenIssued, !deleting else { return false }
        switch state {
        case .failed, .cancelled: return true
        case .queued, .sending: return false
        }
    }
    /// Past the point where a cancel only stops preparation: stopping now deletes the message for
    /// everyone.
    public var deletableWhileSending: Bool { uploading || resumable || notSentAfterIssue }
}

/// What a cancel request did to an outbox entry.
public enum OutboxCancel: Sendable, Equatable {
    /// The entry is now cancelled (it was waiting, or its preparation stopped).
    case cancelled
    /// The send was already past the point where it can be stopped.
    case tooLate
    /// No such entry, or not a media send.
    case unknown
}

/// Per-account unsent chat state: the per-conversation FIFO of unadmitted sends, composer drafts
/// and revokes to retry. It is restored from the sealed vault on first use (after unlock) and
/// written back after every change; drafts are written after a short pause so typing does not
/// write on every key. The SDK makes `conversation.send` idempotent by operation id, so a retry or
/// a resumed send reuses the key. Without a vault (tests, unavailable store) everything stays in
/// process memory.
///
/// Ordering: the sends of a conversation that are not paused leave one at a time, oldest first,
/// each after the previous one ended. A media send the user pauses while it uploads steps out of
/// that order: the flush stops waiting for it and goes on with the entries behind it, while the
/// paused send stays in flight (its row keeps "Paused") and ends on its own once it is resumed,
/// taking its place in the order in which messages actually left. A paused send waiting after a
/// relaunch is skipped the same way until it is resumed. A send the SDK paused on its own (for
/// example when a lock drained it and the replay started paused) steps out of the order the same
/// way while it is resumed. A send the user deleted for everyone is never sent again; its delete
/// is finished outside the flush.
actor ChatOutbox {
    private struct Account {
        var queues: [String: [OutboxEntry]] = [:]
        var drafts: [String: String] = [:]
        var revokes: [String] = []
    }
    private let vault: ChatVault?
    private let draftPause: Duration
    private var accounts: [String: Account] = [:]
    private var loading: [String: Task<Account, Never>] = [:]
    /// The flush running per account and conversation; a seal forgets them so a send interrupted by a
    /// lock or by the SDK closing in the background cannot hold the queue after the next unlock.
    private var flushing: [String: UUID] = [:]
    private var draftWrites: [String: Task<Void, Never>] = [:]
    /// The flush waiting for each in-flight send (`account NUL operation`), woken early when the user
    /// pauses that send.
    private var waiting: [String: CheckedContinuation<Settled, Never>] = [:]
    /// Paused sends the flush stopped waiting for; their result is applied when they end. After a
    /// seal it lands on the entry restored from the vault, or, while the account is sealed, is
    /// dropped and the vault copy is resent later with the same key (the SDK answers it again).
    private var detached: Set<String> = []
    private enum Settled { case ended(RepositoryResult<SendOutcome>), paused }
    /// The message each recently admitted send produced (`account NUL operation`), so a delete that
    /// lands just after the send ended still reaches it. Bounded; never logged or persisted.
    private var admitted: [String: String] = [:]
    private var admittedOrder: [String] = []
    /// Messages core gave for deleted sends while their account was sealed (`account NUL operation`):
    /// the sealed file is not opened for them; they are applied at the next unlock. Memory only.
    private var deferred: [String: String] = [:]
    /// Deletes for everyone running now (`account NUL operation`), so one runs at a time per send.
    private var deleteClaims: Set<String> = []
    init(vault: ChatVault? = nil, draftPause: Duration = .milliseconds(400)) { self.vault = vault; self.draftPause = draftPause }

    private func account(_ id: String) async -> Account {
        if let known = accounts[id] { return known }
        if let running = loading[id] { return await running.value }
        let task = Task { [vault] in
            guard let vault else { return Account() }
            let snapshot = await vault.load(id)
            var restored = Account(drafts: snapshot.drafts, revokes: snapshot.revokes)
            for (conversation, entries) in snapshot.outbox { restored.queues[conversation] = entries.map { vault.decode($0, account: id) } }
            return restored
        }
        loading[id] = task
        let value = await task.value
        loading[id] = nil
        if let known = accounts[id] { return known }
        accounts[id] = value
        return value
    }
    private func update(_ id: String, persist: Bool = true, _ change: (inout Account) -> Void) async {
        _ = await account(id)
        change(&accounts[id, default: Account()])
        if persist { await write(id) }
    }
    private func snapshot(_ id: String) -> ChatVaultSnapshot {
        guard let state = accounts[id] else { return ChatVaultSnapshot() }
        var outbox: [String: [ChatVaultSnapshot.Entry]] = [:]
        for (conversation, entries) in state.queues where !entries.isEmpty { outbox[conversation] = entries.map(ChatVault.encode) }
        return ChatVaultSnapshot(outbox: outbox, drafts: state.drafts, revokes: state.revokes)
    }
    /// A failed write (for example while the device is locked and the file is unreadable) keeps
    /// the memory copy authoritative; the next change writes again.
    private func write(_ id: String) async {
        draftWrites[id]?.cancel(); draftWrites[id] = nil
        guard let vault else { return }
        try? await vault.save(id, snapshot(id))
    }

    // MARK: Queue

    func entries(_ account: String, _ conversation: String) async -> [OutboxEntry] { await self.account(account).queues[conversation] ?? [] }

    func allEntries(_ account: String) async -> [OutboxEntry] { await self.account(account).queues.values.flatMap { $0 } }

    /// Conversations with entries waiting to be sent automatically (a paused entry waits for the user).
    func pendingConversations(_ account: String) async -> [String] {
        await self.account(account).queues.filter { $0.value.contains { $0.state == .queued && !$0.paused && !$0.deleting } }.keys.sorted()
    }

    /// Conversations with a delete for everyone waiting to be finished.
    func deletionConversations(_ account: String) async -> [String] {
        await self.account(account).queues.filter { $0.value.contains { $0.deletingNow } }.keys.sorted()
    }

    /// The flush waiting for this send goes on with the entries behind it, while the send stays in
    /// flight (the SDK paused it on its own and it is being resumed).
    func stepAside(_ account: String, operationID: String) {
        waiting.removeValue(forKey: account + "\u{0}" + operationID)?.resume(returning: .paused)
    }

    /// Marks a media send that has started uploading as deleted for everyone and returns it; nil
    /// when there is no such send (it may have just been admitted, see `admittedMessage`).
    func markDeleting(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index], !entry.media.isEmpty else { return nil }
        if entry.deleting { return entry }
        guard entry.state == .sending || entry.state == .queued || entry.notSentAfterIssue else { return nil }
        if entry.notSentAfterIssue { await update(account) { $0.queues[conversation]?[index].state = .queued } }
        await update(account) { $0.queues[conversation]?[index].deleting = true }
        return accounts[account]?.queues[conversation]?[index]
    }

    /// The message a send admitted moments ago produced; nil once forgotten or never admitted here.
    func admittedMessage(_ account: String, operationID: String) -> String? { admitted[account + "\u{0}" + operationID] }

    private func rememberAdmitted(_ account: String, operationID: String, message: String) {
        let key = account + "\u{0}" + operationID
        if admitted.updateValue(message, forKey: key) == nil { admittedOrder.append(key) }
        while admittedOrder.count > 64 { admitted[admittedOrder.removeFirst()] = nil }
    }

    /// Seals the message core gave for a deleted send, before its delete for everyone is sent.
    /// While the account is sealed it is kept in memory only and applied at the next unlock.
    func recordDeleteMessage(_ account: String, _ conversation: String, operationID: String, message: String) async {
        guard accounts[account] != nil else { deferred[account + "\u{0}" + operationID] = message; return }
        guard let index = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].deleting == true else { return }
        await update(account) { $0.queues[conversation]?[index].deleteMessage = message }
    }

    /// Applies the messages learned while the account was sealed (the unlock pass, first step).
    func applyDeferred(_ account: String) async {
        let prefix = account + "\u{0}"
        let pending = deferred.filter { $0.key.hasPrefix(prefix) }
        guard !pending.isEmpty else { return }
        await update(account) { state in
            for (key, message) in pending {
                let operation = String(key.dropFirst(prefix.count))
                for (conversation, entries) in state.queues {
                    if let index = entries.firstIndex(where: { $0.operationID == operation && $0.deleting }) { state.queues[conversation]?[index].deleteMessage = message }
                }
            }
        }
        for key in pending.keys { deferred[key] = nil }
    }

    /// The deletes for everyone of the conversation that are running or waiting and not claimed
    /// yet, claimed for one run each. Nothing while the account is sealed (it is not loaded again
    /// for this; the next unlock finishes them).
    func claimDeletions(_ account: String, _ conversation: String) -> [OutboxEntry] {
        var claimed: [OutboxEntry] = []
        for entry in accounts[account]?.queues[conversation] ?? [] where entry.deletingNow {
            let key = account + "\u{0}" + entry.operationID
            guard deleteClaims.insert(key).inserted else { continue }
            var entry = entry
            if let message = deferred.removeValue(forKey: key) { entry.deleteMessage = message }
            claimed.append(entry)
        }
        return claimed
    }

    /// Puts a delete for everyone that stopped back for another run. False when the entry is not one.
    func retryDeletion(_ account: String, _ conversation: String, operationID: String) async -> Bool {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].deleting == true else { return false }
        if accounts[account]?.queues[conversation]?[index].deleteOutcome != nil {
            await update(account) { $0.queues[conversation]?[index].deleteOutcome = nil; $0.queues[conversation]?[index].state = .queued }
        }
        return true
    }

    /// Ends one run of a delete for everyone: deleted or never delivered removes the entry and its
    /// staged files; waiting keeps it running ("Deleting for everyone") for the next open or
    /// connection; undecided and not done keep it as "Not deleted for everyone." with Retry. While
    /// the account is sealed nothing is read or written: the entry stays in the sealed file and the
    /// next unlock runs the delete again (it is idempotent).
    func finishDeletion(_ account: String, _ conversation: String, operationID: String, result: ChatMediaEngine.DeleteResult) async {
        deleteClaims.remove(account + "\u{0}" + operationID)
        guard accounts[account] != nil else {
            if case .deleted(let message, _) = result { deferred[account + "\u{0}" + operationID] = message }
            if case .notDone(let message) = result { deferred[account + "\u{0}" + operationID] = message }
            return
        }
        guard let index = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index] else { return }
        switch result {
        case .deleted, .neverDelivered:
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
            await update(account) { $0.queues[conversation]?.remove(at: index) }
        case .waiting:
            if entry.state != .queued { await update(account) { $0.queues[conversation]?[index].state = .queued } }
        case .undecided:
            await update(account) {
                $0.queues[conversation]?[index].state = .failed(.typedRefusal(OutboxEntry.deleteFailed)); $0.queues[conversation]?[index].deleteOutcome = .undecided
            }
        case .notDone(let message):
            await update(account) {
                $0.queues[conversation]?[index].state = .failed(.typedRefusal(OutboxEntry.deleteFailed)); $0.queues[conversation]?[index].deleteOutcome = .notDone
                $0.queues[conversation]?[index].deleteMessage = message
            }
        }
    }

    /// Removes a delete for everyone that stopped ("Remove from this phone") and returns it, so the
    /// caller erases its staged files. Nil when the entry is not such a delete.
    func removeStoppedDeletion(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let entry = await self.account(account).queues[conversation]?.first(where: { $0.operationID == operationID }), entry.deleteNotDone,
              !deleteClaims.contains(account + "\u{0}" + operationID) else { return nil }
        await update(account) { $0.queues[conversation]?.removeAll { $0.operationID == operationID } }
        return entry
    }

    /// Marks a media entry paused or resumed; returns the entry as it is now, or nil when there is
    /// no such media entry.
    func setPaused(_ account: String, _ conversation: String, operationID: String, paused: Bool) async -> OutboxEntry? {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].media.isEmpty == false else { return nil }
        await update(account) { $0.queues[conversation]?[index].paused = paused }
        // A flush waiting for this upload goes on with the entries behind it.
        if paused { waiting.removeValue(forKey: account + "\u{0}" + operationID)?.resume(returning: .paused) }
        return accounts[account]?.queues[conversation]?[index]
    }

    /// Records the prepares a media send has begun, with their generations, and the exact request
    /// object it is about to issue (sealed with the entry before the call).
    func recordPrepares(_ account: String, _ conversation: String, operationID: String, prepares: [(id: String, generation: UInt64)], body: JSONValue?) async {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index],
              entry.prepareIDs != prepares.map(\.id) || entry.prepareGenerations != prepares.map(\.generation) || (body != nil && entry.sendBody != body) else { return }
        await update(account) {
            $0.queues[conversation]?[index].prepareIDs = prepares.map(\.id); $0.queues[conversation]?[index].prepareGenerations = prepares.map(\.generation)
            if let body { $0.queues[conversation]?[index].sendBody = body }
        }
    }

    func enqueue(_ account: String, _ conversation: String, entry: OutboxEntry) async {
        guard !(await self.account(account).queues[conversation] ?? []).contains(where: { $0.operationID == entry.operationID }) else { return }
        await update(account) { $0.queues[conversation, default: []].append(entry) }
    }

    /// Marks a waiting media entry cancelled. Returns nil for an entry in flight (the caller asks
    /// the media engine to stop it) and `.unknown` when there is nothing to cancel.
    func cancel(_ account: String, _ conversation: String, operationID: String) async -> OutboxCancel? {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index], !entry.media.isEmpty, !entry.deleting else { return .unknown }
        switch entry.state {
        case .queued:
            await update(account) { $0.queues[conversation]?[index].state = .cancelled }
            return .cancelled
        case .sending: return nil
        case .cancelled: return .cancelled
        case .failed: return .unknown
        }
    }

    /// Removes an entry that is not in flight and returns it, so the caller can erase its files. A
    /// media send whose message may have been issued is never discarded: only its delete for
    /// everyone (or "Remove from this phone" once that delete stopped) removes it.
    func discard(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let entry = await self.account(account).queues[conversation]?.first(where: { $0.operationID == operationID }), entry.state != .sending,
              !entry.mayHaveBeenIssued else { return nil }
        await update(account) { $0.queues[conversation]?.removeAll { $0.operationID == operationID } }
        return entry
    }

    /// Puts a failed entry back with its key. A cancelled entry goes back under a new key: its
    /// prepares were cancelled in the SDK, so the same item keys would not stream again.
    func requeue(_ account: String, _ conversation: String, operationID: String) async {
        guard let index = await self.account(account).queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index] else { return }
        switch entry.state {
        // A failed delete for everyone is retried as a delete, never sent.
        case .failed where entry.deleting: return
        // The SDK refused the upload of these prepares; they were cancelled, so a retry prepares again.
        case .failed(.typedRefusal("upload_rejected")):
            let fresh = OutboxEntry(operationID: UUID().uuidString, text: entry.text, created: entry.created, state: .queued, groupID: entry.groupID, media: entry.media)
            await update(account) { $0.queues[conversation]?[index] = fresh }
        case .failed(let failure) where failure != .localStorage:
            await update(account) { $0.queues[conversation]?[index].state = .queued }
        case .cancelled:
            let fresh = OutboxEntry(operationID: UUID().uuidString, text: entry.text, created: entry.created, state: .queued, groupID: entry.groupID, media: entry.media)
            await update(account) { $0.queues[conversation]?[index] = fresh }
        default: return
        }
    }

    /// Sends queued entries oldest first until one cannot be admitted. An offline or unknown
    /// outcome stops the flush and keeps the entry queued; a definite failure marks the entry
    /// failed and lets the next one go. Admitted entries are removed and the vault rewritten.
    /// A media send paused while it uploads no longer holds the flush: it goes on with the next
    /// entry, and `settled` is called with the paused send's entry and admitted outcome once it ends
    /// (`retry` when entries may be waiting for a flush).
    func flush(_ account: String, _ conversation: String, send: @escaping @Sendable (OutboxEntry) async -> RepositoryResult<SendOutcome>,
               settled: @escaping @Sendable (OutboxEntry, SendOutcome?, _ retry: Bool) async -> Void = { _, _, _ in }) async -> [SendOutcome] {
        let scope = account + "\u{0}" + conversation
        _ = await self.account(account)
        guard flushing[scope] == nil else { return [] }
        let token = UUID(); flushing[scope] = token
        defer { if flushing[scope] == token { flushing[scope] = nil } }
        var admitted: [SendOutcome] = []
        while let index = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.state == .queued && !$0.paused && !$0.deleting }), let entry = accounts[account]?.queues[conversation]?[index] {
            accounts[account]?.queues[conversation]?[index].state = .sending
            let key = account + "\u{0}" + entry.operationID
            let running = Task { await send(entry) }
            switch await settle(key, running) {
            case .paused:
                detached.insert(key)
                Task { [weak self] in
                    let result = await running.value
                    guard let self else { return }
                    let (outcome, retry) = await self.finishDetached(account, conversation, key: key, entry: entry, result: result)
                    await settled(entry, outcome, retry)
                }
            case .ended(let result):
                let step = await apply(account, conversation, entry: entry, result: result)
                if let outcome = step.admitted { admitted.append(outcome) }
                if step.stop { return admitted }
            }
        }
        return admitted
    }

    /// Waits for a send to end, or until the user pauses it while it uploads.
    private func settle(_ key: String, _ running: Task<RepositoryResult<SendOutcome>, Never>) async -> Settled {
        await withCheckedContinuation { continuation in
            waiting[key] = continuation
            Task { [weak self] in
                let result = await running.value
                await self?.wake(key, .ended(result))
            }
        }
    }
    private func wake(_ key: String, _ settled: Settled) { waiting.removeValue(forKey: key)?.resume(returning: settled) }

    /// Applies the result of a paused send that ended after the flush moved on.
    private func finishDetached(_ account: String, _ conversation: String, key: String, entry: OutboxEntry, result: RepositoryResult<SendOutcome>) async -> (SendOutcome?, Bool) {
        guard detached.remove(key) != nil else { return (nil, false) }
        let step = await apply(account, conversation, entry: entry, result: result)
        return (step.admitted, !step.stop)
    }

    /// Records the result of one send in the queue. `stop` when the flush must end and keep the
    /// entry queued (the network, an unknown outcome, or the account or SDK closing under it).
    private func apply(_ account: String, _ conversation: String, entry: OutboxEntry, result: RepositoryResult<SendOutcome>) async -> (admitted: SendOutcome?, stop: Bool) {
        guard let position = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == entry.operationID }) else { return (nil, false) }
        // Deleted for everyone meanwhile: the entry belongs to its delete and is never shown as sent.
        // Only a message core returned is kept (the delete uses it, and one that stopped as undecided
        // runs again with it); a failure of the call proves nothing and changes nothing.
        if let entry = accounts[account]?.queues[conversation]?[position], entry.deleting {
            if case .success(let outcome) = result {
                accounts[account]?.queues[conversation]?[position].deleteMessage = outcome.messageID
                if entry.deleteOutcome == .undecided { accounts[account]?.queues[conversation]?[position].deleteOutcome = nil }
            }
            if accounts[account]?.queues[conversation]?[position].deleteOutcome == nil { accounts[account]?.queues[conversation]?[position].state = .queued }
            await write(account)
            return (nil, false)
        }
        switch result {
        case .failure(.typedRefusal(OutboxEntry.userCancelled)):
            accounts[account]?.queues[conversation]?[position].state = .cancelled
        case .failure(.typedRefusal(OutboxEntry.userDeleted)):
            accounts[account]?.queues[conversation]?.remove(at: position)
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
        case .failure(.typedRefusal(OutboxEntry.uploadRejectedUndecided)):
            accounts[account]?.queues[conversation]?[position].deleting = true
            accounts[account]?.queues[conversation]?[position].deleteOutcome = .undecided
            accounts[account]?.queues[conversation]?[position].state = .failed(.typedRefusal(OutboxEntry.deleteFailed))
        // The prepares passed their deadline, or the SDK refused their upload (a replay after a lock
        // can meet an upload that never stopped; its prepares were cancelled): prepare once more from
        // the staged files under a new key.
        case .failure(.typedRefusal("expired")) where !entry.media.isEmpty && !entry.reprepared,
             .failure(.typedRefusal("upload_rejected")) where !entry.media.isEmpty && !entry.reprepared:
            accounts[account]?.queues[conversation]?[position] = OutboxEntry(operationID: UUID().uuidString, text: entry.text, created: entry.created, state: .queued,
                                                                              groupID: entry.groupID, media: entry.media, reprepared: true)
        case .success(let outcome) where outcome.state == .submitted:
            // The staged files go only now: a result that lands while the account is sealed is
            // dropped, and the sealed copy resent after unlock still finds its files (the SDK answers
            // the same key with the message it already sent).
            accounts[account]?.queues[conversation]?.remove(at: position)
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
            rememberAdmitted(account, operationID: entry.operationID, message: outcome.messageID)
            await write(account)
            return (outcome, false)
        case .success:
            accounts[account]?.queues[conversation]?[position].state = .failed(.unavailableResource("chat.send.deliveryFailed"))
        // Not a refusal of this message: the network, an unknown outcome, or the account or SDK
        // closing under the send (lock, background). The entry stays queued for the next flush.
        case .failure(let error) where error == .offline || error == .outcomeUnknown || error == .busy || error == .locked || error == .sdkUnavailable:
            accounts[account]?.queues[conversation]?[position].state = .queued
            return (nil, true)
        case .failure(let error):
            accounts[account]?.queues[conversation]?[position].state = .failed(error)
        }
        await write(account)
        return (nil, false)
    }

    // MARK: Drafts

    func draft(_ account: String, _ conversation: String) async -> String { await self.account(account).drafts[conversation] ?? "" }

    func saveDraft(_ account: String, _ conversation: String, text: String) async {
        await update(account, persist: false) { $0.drafts[conversation] = text.isEmpty ? nil : text }
        draftWrites[account]?.cancel()
        let pause = draftPause
        draftWrites[account] = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await self?.write(account)
        }
    }

    // MARK: Revokes

    func revokes(_ account: String) async -> [String] { await self.account(account).revokes }
    func addRevoke(_ account: String, message: String) async {
        guard !(await self.account(account).revokes.contains(message)) else { return }
        await update(account) { $0.revokes.append(message) }
    }
    func removeRevoke(_ account: String, message: String) async { await update(account) { $0.revokes.removeAll { $0 == message } } }

    // MARK: Lifecycle

    /// Writes pending changes and drops the account from memory; the next use restores it.
    func seal(_ account: String) async {
        if accounts[account] != nil { await write(account) }
        accounts[account] = nil
        for scope in flushing.keys where scope.hasPrefix(account + "\u{0}") { flushing[scope] = nil }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
    }

    /// Sign-out: drops the account's media sends (and their deletes) from the queue and returns them,
    /// so the caller cancels their prepares and erases their files. Text sends and drafts stay.
    func purgeMedia(_ account: String) async -> [OutboxEntry] {
        let entries = await self.account(account).queues.values.flatMap { $0 }.filter { !$0.media.isEmpty }
        guard !entries.isEmpty else { return [] }
        await update(account) { state in for conversation in state.queues.keys { state.queues[conversation]?.removeAll { !$0.media.isEmpty } } }
        for key in deferred.keys where key.hasPrefix(account + "\u{0}") { deferred[key] = nil }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
        return entries
    }

    /// Drops everything of the account: memory, the sealed file and its keychain key.
    func purge(_ account: String) async -> [OutboxEntry] {
        let entries = await self.account(account).queues.values.flatMap { $0 }
        draftWrites[account]?.cancel(); draftWrites[account] = nil
        accounts[account] = nil
        for key in deferred.keys where key.hasPrefix(account + "\u{0}") { deferred[key] = nil }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
        await vault?.erase(account)
        return entries
    }
}
