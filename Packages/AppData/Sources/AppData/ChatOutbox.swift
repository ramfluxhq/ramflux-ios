// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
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
        /// The user cancelled a media send before its request could have been sent. The staged files
        /// stay until the entry is sent again (with a new key) or discarded. An entry from an older
        /// build may be cancelled after its request was sealed: "Send again" then first proves that
        /// the message never went out, or the row becomes "Sending stopped.".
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
    /// The state of a send the phone stopped after its request may have been sent, because it would
    /// need a new key and no prepare proved after the phone's own cancel that the message never went
    /// out ("Sending stopped.", "It may have reached the chat."). It keeps its key, body and prepares;
    /// it offers "Delete for everyone" and "Remove from this phone", never Retry.
    public static let sendStopped = "send_stopped"
    /// The state of a send the user deleted for everyone when that delete did not go through; Retry
    /// tries the delete again, never the send.
    public static let deleteFailed = "delete_failed"
    public var description: String { "OutboxEntry(<redacted>)" }
    public var id: String { operationID }
    public let operationID: String
    public let text: String
    /// Unix seconds when the user pressed send; used for the local time label and chronological fallback.
    public let created: Int64
    /// Unix milliseconds when the user pressed send; aligns chronological timeline ordering with Core `hlc_ms`.
    public var createdMillis: Int64?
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
    /// After the phone's own cancel at least one prepare of this key read `fenced`, so the message
    /// never went out under it: sealed before the entry is sent again under a new key.
    public var fencedProof: Bool
    /// The user confirmed "Delete for everyone" while it uploaded. Kept in the sealed entry: the
    /// delete is finished after a lock or relaunch, and the entry is never sent again.
    public var deleting: Bool
    /// The message core gave for the send (its own call, or the delete's replay), for the delete
    /// for everyone. Never logged.
    public var deleteMessage: String?
    /// How a delete for everyone that did not finish ended; nil while it is still running.
    public var deleteOutcome: DeleteOutcome?
    /// The SDK returned `delivery_state: "pending"` and will settle this send asynchronously
    /// via `conversation.send.changed` or `conversation.send.status`.
    public var admittedPending: Bool
    /// The SDK's `client_message_id` returned with `delivery_state: "pending"`, used to correlate
    /// `conversation.send.changed` alongside `operationID`.
    public var clientMessageID: String?
    /// The person cancelled this send but the cancelled mark could not be stored: the staged files
    /// were erased instead (a copy restored later is dropped as inert), so the row shows "Cancelled"
    /// without "Send again". Its Delete stores the removal again. Memory only, never sealed.
    public var cancelUnsaved: Bool = false
    /// A delete for everyone that stopped without deleting the message.
    public enum DeleteOutcome: String, Sendable, Equatable {
        /// Core cannot say whether the message reached anyone.
        case undecided
        /// The message is known; the delete did not go through.
        case notDone
    }
    public init(operationID: String, text: String, created: Int64, createdMillis: Int64? = nil, state: State, groupID: String? = nil, media: [MediaUpload] = [], progress: Progress? = nil, paused: Bool = false, prepareIDs: [String] = [],
                prepareGenerations: [UInt64] = [], reprepared: Bool = false, fencedProof: Bool = false, deleting: Bool = false, deleteMessage: String? = nil, deleteOutcome: DeleteOutcome? = nil,
                admittedPending: Bool = false, clientMessageID: String? = nil) {
        self.operationID = operationID; self.text = text; self.created = created; self.createdMillis = createdMillis; self.state = state; self.groupID = groupID; self.media = media; self.progress = progress
        self.paused = paused; self.prepareIDs = prepareIDs; self.prepareGenerations = prepareGenerations; self.sendBody = nil; self.reprepared = reprepared; self.fencedProof = fencedProof; self.deleting = deleting
        self.deleteMessage = deleteMessage; self.deleteOutcome = deleteOutcome; self.admittedPending = admittedPending; self.clientMessageID = clientMessageID
    }
    /// A media send the user may still cancel on this phone alone: waiting in the queue, or in flight
    /// while its bytes are being prepared, and only until its request may have been sent. After that
    /// its Cancel is a delete for everyone (`cancelDeletesForEveryone`).
    public var cancellable: Bool {
        guard !media.isEmpty, !paused, !deleting, !mayHaveBeenIssued else { return false }
        switch (state, progress) {
        case (.queued, _), (.sending, .preparing?): return true
        default: return false
        }
    }
    /// Never issued (no prepares and no request stored) and its staged files are gone: it can never be
    /// sent, and a restore drops it with no core call.
    var inert: Bool { !media.isEmpty && prepareIDs.isEmpty && sendBody == nil && !deleting && state == .failed(.localStorage) }
    /// "Send again" is offered: a cancelled send whose staged files are still there.
    public var sendAgainOffered: Bool { state == .cancelled && !cancelUnsaved }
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
    /// Its `conversation.send` may have been issued (the prepares and the request are sealed just
    /// before): an earlier attempt may have reached some devices, so the row is never discarded or
    /// cancelled locally, and it is sent again under a new key only after a `fenced` proof.
    public var mayHaveBeenIssued: Bool { !media.isEmpty && (!prepareIDs.isEmpty || sendBody != nil) }
    /// The phone stopped the send after its request may have been sent ("Sending stopped.").
    public var stopped: Bool { !deleting && state == .failed(.typedRefusal(Self.sendStopped)) }
    /// "Remove from this phone" is offered: a delete for everyone that stopped, or a stopped send.
    public var removableLocally: Bool { deleteNotDone || stopped }
    /// Waiting, preparing, uploading or paused after its request may have been sent: its Cancel asks
    /// "Delete for everyone?" and runs the delete, never a local cancel.
    public var cancelDeletesForEveryone: Bool {
        guard !media.isEmpty, !deleting else { return false }
        if uploading || resumable { return true }
        return mayHaveBeenIssued && (state == .queued || state == .sending)
    }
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
    public var deletableWhileSending: Bool { cancelDeletesForEveryone || notSentAfterIssue }
    /// Sending it again needs a new key (a cancelled send, or one whose prepares the SDK refused or
    /// let expire). Such an entry whose request may have been sent gets the new key only after a
    /// `fenced` proof; otherwise it stays under its key.
    var needsNewKey: Bool {
        guard !media.isEmpty, !deleting else { return false }
        switch state {
        case .cancelled, .failed(.typedRefusal("upload_rejected")): return true
        case .failed(.typedRefusal(Self.sendStopped)): return false
        case .failed(let failure): return fencedProof && failure != .localStorage
        case .queued, .sending: return false
        }
    }
}

/// The outbox refused to read or write an account, or a write did not reach the sealed file.
enum OutboxStoreRefusal: Error, Equatable {
    /// The account is sealed (locked) and only the unlock pass opens it again. Nothing of it was
    /// decrypted or loaded.
    case sealed
    /// The account's sealed file exists but could not be read or opened: it is never overwritten.
    case unreadable
    /// The sealed write did not complete; memory keeps what it had before the write.
    case storage
    /// No entry of the account, conversation and operation is there.
    case noMatch
    /// The entry is cancelled: it is never sent.
    case cancelled
    /// The entry is being deleted for everyone: only its delete continues.
    case deleting
}

/// What a person's Cancel of a send did to its entry (the local cancel sequence, under the entry's lock).
enum CancelMark: Equatable, Sendable {
    /// The entry is stored as cancelled (it was waiting or preparing, or was cancelled already).
    case stored
    /// The cancelled mark could not be stored: the entry is cancelled in memory and its staged files are erased.
    case notStored
    /// Its request may have been sent (prepares or the request are stored): its Cancel is a delete for everyone.
    case issued
    /// No such media entry, or nothing to cancel.
    case unknown
}

/// The entry lock of the media engine (`account|op`, one cancel sequence per send at a time). The
/// outbox takes it for the automatic new-key mint after `expired` or `upload_rejected`, so the mint
/// is ordered against a delete for everyone or a Cancel of the same send (rule K0-2). Without an
/// engine (tests of the outbox alone) it is a no-op.
struct EntryLock: Sendable {
    let begin: @Sendable (_ account: String, _ operationID: String) async -> Void
    let end: @Sendable (_ account: String, _ operationID: String) async -> Void
    static let none = EntryLock(begin: { _, _ in }, end: { _, _ in })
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
    private var loading: [String: Task<(Account, unreadable: Bool), Never>] = [:]
    /// Accounts whose sealed file exists but could not be read or opened (for example while the device
    /// is locked): they work in memory, and nothing is written over that file. The next load after a
    /// seal reads it again.
    private var unreadable: Set<String> = []
    /// One write of an account's sealed file at a time, in order; each takes its snapshot of memory
    /// when its turn comes, so a later write never carries an older state than an earlier one.
    private var writing: Set<String> = []
    private var writeWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// The flush running per account and conversation; a seal forgets them so a send interrupted by a
    /// lock or by the SDK closing in the background cannot hold the queue after the next unlock.
    private var flushing: [String: UUID] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var retryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10)]
    private var pendingStatusTasks: [String: Task<Void, Never>] = [:]
    private var pendingStatusDelays: [Duration] = [
        .milliseconds(750),
        .seconds(2),
        .seconds(5),
        .seconds(12),
        .seconds(25),
    ]
    /// Text sends retried after Core had previously assigned a `client_message_id` and completed the
    /// operation as `failed`: if Core replays that stored `failed` receipt on the old `operationID`,
    /// the outbox mints a fresh `operationID` in place once so the retry actually submits a new send.
    private var retriedAsyncOps: Set<String> = []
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
    /// lands just after the send ended still reaches it, and the view layer can bridge any async gap
    /// before `message.read` projects the row. Bounded; never logged or persisted.
    private var admitted: [String: String] = [:]
    private var admittedOrder: [String] = []
    /// Entries pruned early by `reconcileText` when `message.read` arrived before `conversation.send.changed`,
    /// keyed by `account NUL operation`, so a subsequent terminal `send.changed` correlates cleanly (emitting
    /// `.settled` on `.submitted`, or restoring `.failed` if the read row belonged to another send).
    private struct ReconciledTextEntry: Sendable {
        let conversation: String
        let entry: OutboxEntry
        let matchedMessageID: String
    }
    private var recentlyReconciled: [String: ReconciledTextEntry] = [:]
    private var recentlyReconciledOrder: [String] = []
    /// Messages core gave for deleted sends while their account was sealed (`account NUL operation`):
    /// the sealed file is not opened for them; they are applied at the next unlock. Memory only.
    private var deferred: [String: String] = [:]
    /// Deletes for everyone running now (`account NUL operation`), so one runs at a time per send.
    private var deleteClaims: Set<String> = []
    /// Accounts sealed by a lock: nothing of them is read, written, decrypted or loaded until the
    /// unlock pass opens them (`open`). Only sign-out and removal still read them, to erase them.
    private var sealed: Set<String> = []
    /// Sends whose "Send again" needed a new key while the cancel-then-read could not decide
    /// (`account NUL operation`); it runs again at the next open or connection. Memory only.
    private var newKeyPending: Set<String> = []
    /// The new key each recent mint gave a send (`account NUL old operation` to the new operation), so
    /// a delete or Cancel that waited for the old key's lock follows the send to its new key (rule
    /// K0-3). The durable mark is the new entry itself. Bounded; memory only, never logged.
    private var minted: [String: String] = [:]
    private var mintedOrder: [String] = []
    /// Terminal `conversation.send.changed` events that arrived before `conversation.send` returned
    /// (for example when correlated only by `client_message_id`). Bounded; memory only, never logged.
    private struct BufferedSendEvent: Sendable {
        let account: String
        let event: SendChangedEvent
    }
    private var bufferedSendEvents: [BufferedSendEvent] = []
    enum SendChangedAction: Equatable, Sendable {
        case none
        case settled(operationID: String, outcome: SendOutcome)
        case failed(operationID: String)
        case triggerDeletes
    }
    private let lock: EntryLock
    init(vault: ChatVault? = nil, draftPause: Duration = .milliseconds(400), lock: EntryLock = .none) { self.vault = vault; self.draftPause = draftPause; self.lock = lock }

    /// The account's state, restored from the sealed vault on first use; nil while it is sealed
    /// (`force` only for sign-out and removal, which erase it).
    private func account(_ id: String, force: Bool = false) async -> Account? {
        if let known = accounts[id] { return known }
        guard force || !sealed.contains(id) else { return nil }
        if let running = loading[id] { return await running.value.0 }
        let task = Task { [vault] () -> (Account, unreadable: Bool) in
            guard let vault else { return (Account(), false) }
            guard let snapshot = try? await vault.read(id) else { return (Account(), true) }
            var restored = Account(drafts: snapshot.drafts, revokes: snapshot.revokes)
            // An entry that was never issued and whose staged files are gone is dropped with no core
            // call (a cancel whose mark could not be stored erased them): it can never be sent.
            for (conversation, entries) in snapshot.outbox { restored.queues[conversation] = entries.map { vault.decode($0, account: id) }.filter { !$0.inert } }
            return (restored, false)
        }
        loading[id] = task
        let (value, failed) = await task.value
        loading[id] = nil
        if let known = accounts[id] { return known }
        // Sealed while the vault was read: the copy is not kept.
        guard force || !sealed.contains(id) else { return nil }
        if failed { unreadable.insert(id) }
        accounts[id] = value
        return value
    }
    private func update(_ id: String, persist: Bool = true, force: Bool = false, _ change: (inout Account) -> Void) async {
        guard await account(id, force: force) != nil else { return }
        change(&accounts[id, default: Account()])
        if persist { await write(id) }
    }
    private static func snapshot(_ state: Account) -> ChatVaultSnapshot {
        var outbox: [String: [ChatVaultSnapshot.Entry]] = [:]
        for (conversation, entries) in state.queues where !entries.isEmpty { outbox[conversation] = entries.map(ChatVault.encode) }
        return ChatVaultSnapshot(outbox: outbox, drafts: state.drafts, revokes: state.revokes)
    }
    /// A failed write (for example while the device is locked and the file is unreadable) keeps
    /// the memory copy authoritative; the next change writes again.
    private func write(_ id: String) async {
        draftWrites[id]?.cancel(); draftWrites[id] = nil
        try? await persist(id)
    }
    /// One write of the account's sealed file, in order with its other writes. `change` (when given)
    /// is written with the snapshot and applied to memory only once the write has completed, so
    /// memory never shows a stored state ahead of the store. A memory-only outbox (no vault) applies
    /// it at once. Refused for an account not in memory (sealed, or never loaded: an empty snapshot
    /// would erase the sealed file) and for one whose sealed file could not be read.
    private func persist(_ id: String, _ change: ((inout Account) -> Void)? = nil) async throws(OutboxStoreRefusal) {
        await beginWrite(id)
        defer { endWrite(id) }
        guard var next = accounts[id] else { throw .sealed }
        guard let vault else { if let change { change(&accounts[id, default: Account()]) }; return }
        guard !unreadable.contains(id) else { throw .unreadable }
        change?(&next)
        do { try await vault.save(id, Self.snapshot(next)) } catch { throw .storage }
        if let change, accounts[id] != nil { change(&accounts[id, default: Account()]) }
    }
    private func beginWrite(_ id: String) async {
        guard writing.insert(id).inserted else { return await withCheckedContinuation { writeWaiters[id, default: []].append($0) } }
    }
    private func endWrite(_ id: String) {
        guard var waiters = writeWaiters[id], !waiters.isEmpty else { writing.remove(id); writeWaiters[id] = nil; return }
        let next = waiters.removeFirst(); writeWaiters[id] = waiters
        next.resume()
    }
    /// Applies `change` to the entry of the operation wherever it is now (indexes move while a write waits).
    private static func entry(_ conversation: String, _ operationID: String, _ change: @escaping (inout OutboxEntry) -> Void) -> (inout Account) -> Void {
        { state in
            guard let index = state.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }), var item = state.queues[conversation]?[index] else { return }
            change(&item)
            state.queues[conversation]?[index] = item
        }
    }

    // MARK: Queue

    func entries(_ account: String, _ conversation: String) async -> [OutboxEntry] { await self.account(account)?.queues[conversation] ?? [] }

    func allEntries(_ account: String) async -> [OutboxEntry] { await self.account(account)?.queues.values.flatMap { $0 } ?? [] }

    func allEntriesByConversation(_ account: String) async -> [(conversation: String, entry: OutboxEntry)] {
        guard let queues = await self.account(account)?.queues else { return [] }
        return queues.keys.sorted().flatMap { conversation in
            (queues[conversation] ?? []).map { (conversation: conversation, entry: $0) }
        }
    }

    /// Reconciles an outbox entry that `conversation.send.status` confirmed was already delivered:
    /// removes it from the queue, remembers its message id, and returns it so staged files can be erased.
    func reconcileAdmitted(_ account: String, _ conversation: String, operationID: String, messageID: String) async -> OutboxEntry? {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }),
              !entry.deleting else { return nil }
        do { try await persist(account) { $0.queues[conversation]?.removeAll { $0.operationID == operationID } } } catch { return nil }
        rememberAdmitted(account, operationID: operationID, message: messageID)
        dropBufferedSendEvents(account, operationID: operationID, clientMessageID: entry.clientMessageID)
        if !hasQueuedEntries(account, conversation) {
            retryTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
        }
        if !hasAdmittedPendingEntries(account, conversation) {
            pendingStatusTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
        }
        return entry
    }

    /// Reconciles an outbox entry that `conversation.send.status` confirmed failed (`phase: "failed"`).
    func reconcileFailed(_ account: String, _ conversation: String, operationID: String, failure: AppFailure) async -> Bool {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }),
              !entry.deleting else { return false }
        do {
            try await persist(account, Self.entry(conversation, operationID) {
                $0.state = .failed(failure)
                $0.admittedPending = false
            })
        } catch { return false }
        dropBufferedSendEvents(account, operationID: operationID, clientMessageID: entry.clientMessageID)
        if !hasQueuedEntries(account, conversation) {
            retryTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
        }
        if !hasAdmittedPendingEntries(account, conversation) {
            pendingStatusTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
        }
        return true
    }

    /// Marks an entry as actively running in Core's async send pipeline (`.sending`) after unlock
    /// reconciliation confirmed it is still in flight.
    func markAdmittedPending(_ account: String, _ conversation: String, operationID: String, clientMessageID: String?) async {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }),
              !entry.deleting, entry.state == .queued || entry.state == .sending else { return }
        await update(account) { state in
            guard let index = state.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }) else { return }
            state.queues[conversation]?[index].state = .sending
            state.queues[conversation]?[index].admittedPending = true
            if let clientMessageID { state.queues[conversation]?[index].clientMessageID = clientMessageID }
        }
    }

    /// Applies one `conversation.send.changed` event, correlating by
    /// `operationID` or `clientMessageID`. Handles both normal order and event-before-response races.
    func applySendChanged(_ account: String, event: SendChangedEvent) async -> SendChangedAction {
        if accounts[account] == nil {
            if sealed.contains(account) {
                if event.deliveryState == .submitted, let messageID = event.messageID, let opID = event.operationID {
                    deferred[account + "\u{0}" + opID] = messageID
                }
                return .none
            }
            if event.deliveryState != .pending { bufferSendEvent(account, event) }
            return .none
        }
        let conversation = event.conversationID
        let position: Int? = {
            guard let entries = accounts[account]?.queues[conversation] else { return nil }
            if let opID = event.operationID, let idx = entries.firstIndex(where: { $0.operationID == opID }) { return idx }
            if let cmid = event.clientMessageID, let idx = entries.firstIndex(where: { $0.clientMessageID == cmid }) { return idx }
            return nil
        }()
        guard let position, let entry = accounts[account]?.queues[conversation]?[position] else {
            if let reconciledKey = findRecentlyReconciledKey(account, conversation: conversation, operationID: event.operationID, clientMessageID: event.clientMessageID),
               let reconciled = recentlyReconciled[reconciledKey] {
                switch event.deliveryState {
                case .pending:
                    return .none
                case .submitted:
                    recentlyReconciled.removeValue(forKey: reconciledKey)
                    recentlyReconciledOrder.removeAll { $0 == reconciledKey }
                    let messageID = (event.messageID?.isEmpty == false ? event.messageID : nil) ?? reconciled.matchedMessageID
                    rememberAdmitted(account, operationID: reconciled.entry.operationID, message: messageID)
                    dropBufferedSendEvents(account, operationID: reconciled.entry.operationID, clientMessageID: event.clientMessageID ?? reconciled.entry.clientMessageID)
                    let outcome = SendOutcome(
                        messageID: messageID,
                        state: .submitted,
                        clientMessageID: event.clientMessageID ?? reconciled.entry.clientMessageID,
                        reason: event.reason,
                        errorCode: event.errorCode
                    )
                    return .settled(operationID: reconciled.entry.operationID, outcome: outcome)
                case .failed:
                    recentlyReconciled.removeValue(forKey: reconciledKey)
                    recentlyReconciledOrder.removeAll { $0 == reconciledKey }
                    forgetAdmitted(account, operationID: reconciled.entry.operationID)
                    var restored = reconciled.entry
                    restored.state = .failed(SendChangedEvent.failure(for: event.errorCode))
                    restored.admittedPending = false
                    if let cmid = event.clientMessageID { restored.clientMessageID = cmid }
                    accounts[account]?.queues[conversation, default: []].append(restored)
                    dropBufferedSendEvents(account, operationID: restored.operationID, clientMessageID: restored.clientMessageID)
                    await write(account)
                    return .failed(operationID: restored.operationID)
                }
            }
            if let opID = event.operationID, let existingMsg = admitted[account + "\u{0}" + opID], event.deliveryState == .submitted {
                let messageID = (event.messageID?.isEmpty == false ? event.messageID : nil) ?? existingMsg
                rememberAdmitted(account, operationID: opID, message: messageID)
                dropBufferedSendEvents(account, operationID: opID, clientMessageID: event.clientMessageID)
                let outcome = SendOutcome(
                    messageID: messageID,
                    state: .submitted,
                    clientMessageID: event.clientMessageID,
                    reason: event.reason,
                    errorCode: event.errorCode
                )
                return .settled(operationID: opID, outcome: outcome)
            }
            if event.deliveryState != .pending { bufferSendEvent(account, event) }
            return .none
        }
        if entry.deleting {
            if event.deliveryState == .submitted, let messageID = event.messageID {
                accounts[account]?.queues[conversation]?[position].deleteMessage = messageID
                if entry.deleteOutcome == .undecided {
                    accounts[account]?.queues[conversation]?[position].deleteOutcome = nil
                    accounts[account]?.queues[conversation]?[position].state = .queued
                }
                await write(account)
                return .triggerDeletes
            }
            return .none
        }
        switch event.deliveryState {
        case .pending:
            if entry.state == .sending || entry.state == .queued {
                accounts[account]?.queues[conversation]?[position].state = .sending
                accounts[account]?.queues[conversation]?[position].admittedPending = true
                if let cmid = event.clientMessageID {
                    accounts[account]?.queues[conversation]?[position].clientMessageID = cmid
                }
            }
            return .none
        case .submitted:
            guard let messageID = event.messageID, !messageID.isEmpty else { return .none }
            accounts[account]?.queues[conversation]?.remove(at: position)
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
            rememberAdmitted(account, operationID: entry.operationID, message: messageID)
            dropBufferedSendEvents(account, operationID: entry.operationID, clientMessageID: event.clientMessageID ?? entry.clientMessageID)
            await write(account)
            if !hasQueuedEntries(account, conversation) {
                retryTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
            }
            if !hasAdmittedPendingEntries(account, conversation) {
                pendingStatusTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
            }
            let outcome = SendOutcome(
                messageID: messageID,
                state: .submitted,
                clientMessageID: event.clientMessageID ?? entry.clientMessageID,
                reason: event.reason,
                errorCode: event.errorCode
            )
            return .settled(operationID: entry.operationID, outcome: outcome)
        case .failed:
            let failure = SendChangedEvent.failure(for: event.errorCode)
            accounts[account]?.queues[conversation]?[position].state = .failed(failure)
            accounts[account]?.queues[conversation]?[position].admittedPending = false
            dropBufferedSendEvents(account, operationID: entry.operationID, clientMessageID: event.clientMessageID ?? entry.clientMessageID)
            await write(account)
            if !hasQueuedEntries(account, conversation) {
                retryTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
            }
            if !hasAdmittedPendingEntries(account, conversation) {
                pendingStatusTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
            }
            return .failed(operationID: entry.operationID)
        }
    }

    private func bufferSendEvent(_ account: String, _ event: SendChangedEvent) {
        bufferedSendEvents.removeAll { existing in
            guard existing.account == account, existing.event.conversationID == event.conversationID else { return false }
            let sameOp = event.operationID != nil && existing.event.operationID == event.operationID
            let sameClient = event.clientMessageID != nil && existing.event.clientMessageID == event.clientMessageID
            return sameOp || sameClient
        }
        bufferedSendEvents.append(BufferedSendEvent(account: account, event: event))
        while bufferedSendEvents.count > 64 { bufferedSendEvents.removeFirst() }
    }

    private func consumeBufferedSendEvent(_ account: String, _ conversation: String, operationID: String, clientMessageID: String?) -> SendChangedEvent? {
        var matched: SendChangedEvent?
        bufferedSendEvents.removeAll { existing in
            guard existing.account == account, existing.event.conversationID == conversation else { return false }
            let sameOp = existing.event.operationID == operationID
            let sameClient = clientMessageID != nil && existing.event.clientMessageID == clientMessageID
            if sameOp || sameClient {
                matched = existing.event
                return true
            }
            return false
        }
        return matched
    }

    private func dropBufferedSendEvents(_ account: String, operationID: String, clientMessageID: String?) {
        bufferedSendEvents.removeAll { existing in
            guard existing.account == account else { return false }
            let sameOp = existing.event.operationID == operationID
            let sameClient = clientMessageID != nil && existing.event.clientMessageID == clientMessageID
            return sameOp || sameClient
        }
    }

    /// Only in-flight sends or ambiguous `outcome_unknown` sends may reconcile against a delayed own server row.
    /// Definite failures (such as async `delivery_state: "failed"` or typed refusals) must never be auto-pruned
    /// when a later message with identical text arrives.
    static func isEligibleForTextReconcile(_ state: OutboxEntry.State) -> Bool {
        switch state {
        case .queued, .sending, .failed(.outcomeUnknown): return true
        case .failed, .cancelled: return false
        }
    }

    /// Prunes text-only outbox entries whose message has already landed as a committed own server row in
    /// `delivered` (for example after a delayed commit following an `outcome_unknown` send), preventing
    /// duplicate pending/failed + sent bubbles until relaunch.
    func reconcileText(_ account: String, _ conversation: String, delivered: [MessageRecord], excludedByOperation: [String: Set<String>] = [:]) async -> [String] {
        guard let entries = await self.account(account)?.queues[conversation], !entries.isEmpty, !delivered.isEmpty else { return [] }
        let ownTextRows: [(id: String, text: String, timestamp: Int64?, orderMs: Int64?, offset: Int)] = delivered.enumerated().compactMap { offset, record in
            guard record.isOwn == true, record.attachments.isEmpty, case .text(let body) = record.kind else { return nil }
            let orderMs = record.order?.milliseconds ?? record.timestamp.map { $0 * 1000 }
            return (record.id, body, record.timestamp, orderMs, offset)
        }.sorted { lhs, rhs in
            switch (lhs.orderMs, rhs.orderMs) {
            case (let a?, let b?): return a != b ? a < b : lhs.offset < rhs.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }
        guard !ownTextRows.isEmpty else { return [] }
        let prefix = account + "\u{0}"
        var usedRowIDs = Set(admitted.filter { $0.key.hasPrefix(prefix) }.values.map(MessageIdentifier.normalized))
        var matched: [(entry: OutboxEntry, messageID: String)] = []
        let clockSkewSeconds: Int64 = 30
        for entry in entries {
            guard entry.media.isEmpty, !entry.deleting, Self.isEligibleForTextReconcile(entry.state) else { continue }
            let excluded = excludedByOperation[entry.operationID] ?? []
            if let match = ownTextRows.first(where: { row in
                let normalized = MessageIdentifier.normalized(row.id)
                guard !usedRowIDs.contains(normalized), !excluded.contains(row.id), !excluded.contains(normalized) else { return false }
                guard row.text == entry.text else { return false }
                return row.timestamp == nil || row.timestamp! >= entry.created - clockSkewSeconds
            }) {
                usedRowIDs.insert(MessageIdentifier.normalized(match.id))
                matched.append((entry, match.id))
            }
        }
        guard !matched.isEmpty else { return [] }
        let matchedIDs = Set(matched.map(\.entry.operationID))
        await update(account) { $0.queues[conversation]?.removeAll { matchedIDs.contains($0.operationID) } }
        for pair in matched {
            rememberAdmitted(account, operationID: pair.entry.operationID, message: pair.messageID)
            if pair.entry.admittedPending || pair.entry.state == .sending {
                rememberRecentlyReconciled(account, conversation: conversation, entry: pair.entry, messageID: pair.messageID)
            }
        }
        if !hasQueuedEntries(account, conversation) {
            retryTasks.removeValue(forKey: account + "\u{0}" + conversation)?.cancel()
        }
        return matched.map(\.entry.operationID)
    }

    /// True when `id` names an unsealed local outbox entry (`operationID` or `clientMessageID`) in `conversation`,
    /// which must never be sent to Core as a wire `message_id` in edit/reply/react/delete calls.
    func isUnsealedIdentifier(_ account: String, _ conversation: String, id: String) async -> Bool {
        guard !id.isEmpty, let entries = await self.account(account)?.queues[conversation] else { return false }
        return entries.contains { $0.operationID == id || $0.clientMessageID == id }
    }

    /// One entry, or nil (none, or the account is sealed).
    func entry(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        await self.account(account)?.queues[conversation]?.first { $0.operationID == operationID }
    }

    /// Conversations with entries waiting to be sent automatically (a paused entry waits for the user).
    func pendingConversations(_ account: String) async -> [String] {
        await self.account(account)?.queues.filter { $0.value.contains { $0.state == .queued && !$0.paused && !$0.deleting } }.keys.sorted() ?? []
    }

    /// Conversations with either queued sends or asynchronously admitted pending sends (`admittedPending`)
    /// that need status reconciliation after background resume or network recovery.
    func flushOrReconcileConversations(_ account: String) async -> [String] {
        await self.account(account)?.queues.filter {
            $0.value.contains { entry in
                guard !entry.deleting else { return false }
                if entry.state == .queued && !entry.paused { return true }
                return entry.admittedPending && (entry.state == .sending || entry.state == .queued)
            }
        }.keys.sorted() ?? []
    }

    /// Conversations with a delete for everyone waiting to be finished.
    func deletionConversations(_ account: String) async -> [String] {
        await self.account(account)?.queues.filter { $0.value.contains { $0.deletingNow } }.keys.sorted() ?? []
    }

    /// The flush waiting for this send goes on with the entries behind it, while the send stays in
    /// flight (the SDK paused it on its own and it is being resumed).
    func stepAside(_ account: String, operationID: String) {
        waiting.removeValue(forKey: account + "\u{0}" + operationID)?.resume(returning: .paused)
    }

    /// Marks a media send that has started uploading as deleted for everyone and returns it; nil
    /// when there is no such send (it may have just been admitted, see `admittedMessage`). The mark is
    /// stored before anything is sent for the delete: a write that does not complete throws and changes
    /// nothing, so the delete makes no core call and can be confirmed again.
    func markDeleting(_ account: String, _ conversation: String, operationID: String) async throws(OutboxStoreRefusal) -> OutboxEntry? {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }), !entry.media.isEmpty else { return nil }
        if entry.deleting { return entry }
        guard entry.state == .sending || entry.state == .queued || entry.notSentAfterIssue else { return nil }
        let wasNotSent = entry.notSentAfterIssue
        try await persist(account, Self.entry(conversation, operationID) { if wasNotSent { $0.state = .queued }; $0.deleting = true })
        return accounts[account]?.queues[conversation]?.first { $0.operationID == operationID }
    }

    /// The message a send admitted moments ago produced; nil once forgotten or never admitted here.
    func admittedMessage(_ account: String, operationID: String) -> String? { admitted[account + "\u{0}" + operationID] }

    private func rememberAdmitted(_ account: String, operationID: String, message: String) {
        let key = account + "\u{0}" + operationID
        if admitted.updateValue(message, forKey: key) == nil { admittedOrder.append(key) }
        while admittedOrder.count > 64 { admitted[admittedOrder.removeFirst()] = nil }
    }

    private func forgetAdmitted(_ account: String, operationID: String) {
        let key = account + "\u{0}" + operationID
        admitted.removeValue(forKey: key)
        admittedOrder.removeAll { $0 == key }
    }

    private func rememberRecentlyReconciled(_ account: String, conversation: String, entry: OutboxEntry, messageID: String) {
        let key = account + "\u{0}" + entry.operationID
        let record = ReconciledTextEntry(conversation: conversation, entry: entry, matchedMessageID: messageID)
        if recentlyReconciled.updateValue(record, forKey: key) == nil {
            recentlyReconciledOrder.append(key)
        }
        while recentlyReconciledOrder.count > 64 {
            recentlyReconciled[recentlyReconciledOrder.removeFirst()] = nil
        }
    }

    private func findRecentlyReconciledKey(_ account: String, conversation: String, operationID: String?, clientMessageID: String?) -> String? {
        if let operationID {
            let key = account + "\u{0}" + operationID
            if let item = recentlyReconciled[key], item.conversation == conversation { return key }
        }
        if let clientMessageID {
            let prefix = account + "\u{0}"
            for key in recentlyReconciledOrder where key.hasPrefix(prefix) {
                if let item = recentlyReconciled[key], item.conversation == conversation, item.entry.clientMessageID == clientMessageID {
                    return key
                }
            }
        }
        return nil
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
        guard let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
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

    /// Removes a delete for everyone that stopped, or a stopped send ("Remove from this phone"), and
    /// returns it, so the caller erases its staged files. Nil when the entry is neither.
    func removeStoppedDeletion(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }), entry.removableLocally,
              !deleteClaims.contains(account + "\u{0}" + operationID) else { return nil }
        await update(account) { $0.queues[conversation]?.removeAll { $0.operationID == operationID } }
        return entry
    }

    /// Marks a media entry paused or resumed; returns the entry as it is now, or nil when there is
    /// no such media entry.
    func setPaused(_ account: String, _ conversation: String, operationID: String, paused: Bool) async -> OutboxEntry? {
        guard let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].media.isEmpty == false else { return nil }
        await update(account) { $0.queues[conversation]?[index].paused = paused }
        // A flush waiting for this upload goes on with the entries behind it.
        if paused { waiting.removeValue(forKey: account + "\u{0}" + operationID)?.resume(returning: .paused) }
        return accounts[account]?.queues[conversation]?[index]
    }

    /// The commit point of a media send (with `body`): stores the prepares it has begun, with their
    /// generations, and the exact request object it is about to issue in that entry, in one write,
    /// before `conversation.send`. It succeeds only when exactly that entry is there, is not cancelled
    /// or being deleted, and the sealed write completed; every other answer throws and nothing is
    /// sent. Memory takes the prepares only from a completed write. Without `body` it records the
    /// prepares of a send stopped by its delete for everyone, so that delete can cancel them. Refused
    /// while the account is sealed: the vault is not opened for it.
    func recordPrepares(_ account: String, _ conversation: String, operationID: String, prepares: [(id: String, generation: UInt64)], body: JSONValue?) async throws(OutboxStoreRefusal) {
        guard !sealed.contains(account) else { throw .sealed }
        guard let state = await self.account(account) else { throw .sealed }
        let matches = state.queues[conversation]?.filter { $0.operationID == operationID } ?? []
        guard matches.count == 1, let entry = matches.first else { throw .noMatch }
        if body != nil {
            guard !entry.deleting else { throw .deleting }
            guard entry.state != .cancelled else { throw .cancelled }
        } else {
            guard entry.deleting else { throw .noMatch }
        }
        guard entry.prepareIDs != prepares.map(\.id) || entry.prepareGenerations != prepares.map(\.generation) || (body != nil && entry.sendBody != body) else { return }
        try await persist(account, Self.entry(conversation, operationID) { stored in
            stored.prepareIDs = prepares.map(\.id); stored.prepareGenerations = prepares.map(\.generation)
            if let body { stored.sendBody = body }
        })
    }

    func enqueue(_ account: String, _ conversation: String, entry: OutboxEntry) async {
        guard !(await self.account(account)?.queues[conversation] ?? []).contains(where: { $0.operationID == entry.operationID }) else { return }
        await update(account) { state in
            var next = entry
            if let rawMillis = entry.createdMillis, rawMillis > 0 {
                let previousMax = state.queues[conversation]?.compactMap(\.createdMillis).max() ?? 0
                if rawMillis <= previousMax {
                    let bumped = previousMax + 1
                    next = OutboxEntry(
                        operationID: entry.operationID,
                        text: entry.text,
                        created: max(entry.created, bumped / 1000),
                        createdMillis: bumped,
                        state: entry.state,
                        groupID: entry.groupID,
                        media: entry.media,
                        progress: entry.progress,
                        paused: entry.paused,
                        prepareIDs: entry.prepareIDs,
                        prepareGenerations: entry.prepareGenerations,
                        reprepared: entry.reprepared,
                        fencedProof: entry.fencedProof,
                        deleting: entry.deleting,
                        deleteMessage: entry.deleteMessage,
                        deleteOutcome: entry.deleteOutcome,
                        admittedPending: entry.admittedPending,
                        clientMessageID: entry.clientMessageID
                    )
                }
            }
            state.queues[conversation, default: []].append(next)
        }
    }

    /// Updates the generations stored for the entry's prepares from what the SDK answered last (the
    /// purge cancels with them). Refused while the account is sealed.
    func updateGenerations(_ account: String, _ conversation: String, operationID: String, _ generations: [String: UInt64]) async throws(OutboxStoreRefusal) {
        guard !sealed.contains(account) else { throw .sealed }
        guard !generations.isEmpty, let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index], entry.prepareGenerations.count == entry.prepareIDs.count else { return }
        let updated = zip(entry.prepareIDs, entry.prepareGenerations).map { generations[$0.0] ?? $0.1 }
        guard updated != entry.prepareGenerations else { return }
        await update(account) { $0.queues[conversation]?[index].prepareGenerations = updated }
    }

    /// The stored step of a person's Cancel (run under the entry's lock, after the running send was
    /// told to stop). A waiting or preparing entry that was never issued is stored as cancelled before
    /// the row may read "Cancelled", and memory takes the mark only from the completed write. When
    /// that write fails, the entry is cancelled in memory (this process never sends it) and its staged
    /// files are erased, so a copy restored later is inert and dropped. An entry whose prepares or
    /// request are stored answers `.issued`: its Cancel is a delete for everyone.
    func markCancelled(_ account: String, _ conversation: String, operationID: String) async -> CancelMark {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }), !entry.media.isEmpty, !entry.deleting else { return .unknown }
        if entry.state == .cancelled, !entry.cancelUnsaved { return .stored }
        if entry.mayHaveBeenIssued { return .issued }
        switch entry.state {
        case .queued, .sending, .cancelled:
            do {
                try await persist(account, Self.entry(conversation, operationID) { $0.state = .cancelled; $0.cancelUnsaved = false })
                return .stored
            } catch {
                for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
                if let index = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }) {
                    accounts[account]?.queues[conversation]?[index].state = .cancelled
                    accounts[account]?.queues[conversation]?[index].cancelUnsaved = true
                }
                return .notStored
            }
        case .failed: return .unknown
        }
    }

    /// Removes an entry that is not in flight and returns it, so the caller can erase its files. A
    /// media send whose message may have been issued is never discarded: only its delete for
    /// everyone (or "Remove from this phone" once that delete stopped) removes it. The removal is
    /// stored first; a write that does not complete keeps the entry and returns nil.
    func discard(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let entry = await self.account(account)?.queues[conversation]?.first(where: { $0.operationID == operationID }), entry.state != .sending,
              !entry.mayHaveBeenIssued else { return nil }
        do { try await persist(account) { $0.queues[conversation]?.removeAll { $0.operationID == operationID } } } catch { return nil }
        return entry
    }

    /// Puts a failed entry back with its key. An entry whose prepares were cancelled, refused or let
    /// expire goes back under a new key (the same item keys would not stream again), but one whose
    /// request may have been sent only with a sealed `fenced` proof: without it nothing changes here
    /// (the repository first runs the cancel-then-read). A stopped send is never sent again. The
    /// caller holds the old key's lock; the new key is decided at its write's turn (`mint`).
    func requeue(_ account: String, _ conversation: String, operationID: String) async {
        guard let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              let entry = accounts[account]?.queues[conversation]?[index] else { return }
        if entry.needsNewKey {
            // Its staged files were erased when its cancelled mark could not be stored: nothing to send.
            guard !entry.cancelUnsaved else { return }
            guard entry.fencedProof || !entry.mayHaveBeenIssued else { return }
            // A write that does not complete mints nothing; the row stays as it is and can be sent again.
            _ = try? await mint(account, conversation, from: entry, reprepared: false, automatic: false)
            return
        }
        switch entry.state {
        // A failed delete for everyone is retried as a delete, never sent; a stopped send is not sent again.
        case .failed where entry.deleting || entry.stopped: return
        case .failed(let failure) where failure != .localStorage:
            dropBufferedSendEvents(account, operationID: entry.operationID, clientMessageID: entry.clientMessageID)
            if entry.media.isEmpty, entry.clientMessageID != nil {
                retriedAsyncOps.insert(account + "\u{0}" + entry.operationID)
            }
            await update(account) {
                $0.queues[conversation]?[index].state = .queued
                $0.queues[conversation]?[index].admittedPending = false
                $0.queues[conversation]?[index].clientMessageID = nil
            }
        default: return
        }
    }

    /// The same send under a new key, with no prepares and no request.
    private static func fresh(_ entry: OutboxEntry, reprepared: Bool) -> OutboxEntry {
        OutboxEntry(operationID: UUID().uuidString, text: entry.text, created: entry.created, createdMillis: entry.createdMillis, state: .queued, groupID: entry.groupID, media: entry.media, reprepared: reprepared)
    }

    /// Replaces the entry of `old` with the same send under a new key, in one sealed write that
    /// decides at its own turn, after every earlier write (a delete's stored intent among them) has
    /// landed in memory: nothing is minted when the entry is gone or being deleted for everyone, or,
    /// for the `automatic` mint after `expired`/`upload_rejected`, when it was cancelled meanwhile.
    /// Memory takes the new key only from the completed write, so the flush never picks it before it
    /// is stored. The caller holds the old key's lock. The new key, or nil when nothing was minted.
    private func mint(_ account: String, _ conversation: String, from old: OutboxEntry, reprepared: Bool, automatic: Bool) async throws(OutboxStoreRefusal) -> String? {
        let fresh = Self.fresh(old, reprepared: reprepared)
        let operationID = old.operationID
        try await persist(account) { state in
            guard let index = state.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }), let current = state.queues[conversation]?[index],
                  !current.deleting, !(automatic && current.state == .cancelled) else { return }
            state.queues[conversation]?[index] = fresh
        }
        guard accounts[account]?.queues[conversation]?.contains(where: { $0.operationID == fresh.operationID }) == true else { return nil }
        let key = account + "\u{0}" + operationID
        if minted.updateValue(fresh.operationID, forKey: key) == nil { mintedOrder.append(key) }
        while mintedOrder.count > 64 { minted[mintedOrder.removeFirst()] = nil }
        return fresh.operationID
    }

    /// The new key a mint gave the send of `operationID`, while it is remembered (rule K0-3).
    func mintedKey(_ account: String, operationID: String) -> String? { minted[account + "\u{0}" + operationID] }

    /// The entry whose "Send again" or Retry needs a new key while its request may have been sent and
    /// no `fenced` proof is sealed: the repository runs the cancel-then-read before `requeue`.
    func newKeyCandidate(_ account: String, _ conversation: String, operationID: String) async -> OutboxEntry? {
        guard let entry = await self.entry(account, conversation, operationID: operationID), entry.needsNewKey, entry.mayHaveBeenIssued, !entry.fencedProof else { return nil }
        return entry
    }

    /// Seals the proof that the message never went out under this key (a prepare read `fenced` after
    /// the phone's cancel), before the entry is sent again under a new key. Refused while sealed.
    func sealFencedProof(_ account: String, _ conversation: String, operationID: String) async throws(OutboxStoreRefusal) {
        guard !sealed.contains(account) else { throw .sealed }
        newKeyPending.remove(account + "\u{0}" + operationID)
        guard let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].deleting == false else { return }
        await update(account) { $0.queues[conversation]?[index].fencedProof = true }
    }

    /// Stops a send whose request may have been sent and that would need a new key without a proof:
    /// it keeps its key, body and prepares as "Sending stopped.", or, when the person had confirmed
    /// the delete for everyone, stays with that delete. Refused while sealed.
    func stop(_ account: String, _ conversation: String, operationID: String) async throws(OutboxStoreRefusal) {
        guard !sealed.contains(account) else { throw .sealed }
        newKeyPending.remove(account + "\u{0}" + operationID)
        guard let index = await self.account(account)?.queues[conversation]?.firstIndex(where: { $0.operationID == operationID }),
              accounts[account]?.queues[conversation]?[index].deleting == false else { return }
        await update(account) { $0.queues[conversation]?[index].state = .failed(.typedRefusal(OutboxEntry.sendStopped)) }
    }

    /// The cancel-then-read of a "Send again" could not decide: it runs again at the next open or
    /// connection. Nothing of the row changes.
    func markNewKeyPending(_ account: String, operationID: String) { newKeyPending.insert(account + "\u{0}" + operationID) }

    /// The entries whose undecided "Send again" runs again now.
    func pendingNewKeys(_ account: String) async -> [(conversation: String, entry: OutboxEntry)] {
        let prefix = account + "\u{0}"
        let operations = Set(newKeyPending.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        guard !operations.isEmpty, let state = await self.account(account) else { return [] }
        var found: [(String, OutboxEntry)] = []
        for (conversation, entries) in state.queues { for entry in entries where operations.contains(entry.operationID) && entry.needsNewKey && !entry.fencedProof { found.append((conversation, entry)) } }
        let present = Set(found.map(\.1.operationID))
        for operation in operations where !present.contains(operation) { newKeyPending.remove(prefix + operation) }
        return found
    }

    /// Sends queued entries oldest first until one cannot be admitted. An offline or unknown
    /// outcome stops the flush and keeps the entry queued; a definite failure marks the entry
    /// failed and lets the next one go. Admitted entries are removed and the vault rewritten.
    /// A media send paused while it uploads no longer holds the flush: it goes on with the next
    /// entry, and `settled` is called with the paused send's entry and admitted outcome once it ends
    /// (`retry` when entries may be waiting for a flush).
    func flush(_ account: String, _ conversation: String, send: @escaping @Sendable (OutboxEntry) async -> RepositoryResult<SendOutcome>,
               settled: @escaping @Sendable (OutboxEntry, SendOutcome?, _ retry: Bool) async -> Void = { _, _, _ in },
               onRetryPass: @escaping @Sendable ([SendOutcome]) async -> Void = { _ in },
               onPendingStatusCheck: @escaping @Sendable () async -> Void = {}) async -> [SendOutcome] {
        await flush(account, conversation, send: send, settled: settled, onRetryPass: onRetryPass, onPendingStatusCheck: onPendingStatusCheck, scheduleBackoff: true)
    }

    private func flush(_ account: String, _ conversation: String, send: @escaping @Sendable (OutboxEntry) async -> RepositoryResult<SendOutcome>,
                       settled: @escaping @Sendable (OutboxEntry, SendOutcome?, _ retry: Bool) async -> Void,
                       onRetryPass: @escaping @Sendable ([SendOutcome]) async -> Void,
                       onPendingStatusCheck: @escaping @Sendable () async -> Void,
                       scheduleBackoff: Bool) async -> [SendOutcome] {
        let scope = account + "\u{0}" + conversation
        if scheduleBackoff { retryTasks.removeValue(forKey: scope)?.cancel() }
        guard await self.account(account) != nil, flushing[scope] == nil else { return [] }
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
                if step.stop {
                    if scheduleBackoff {
                        scheduleRetry(account, conversation, scope: scope, send: send, settled: settled, onRetryPass: onRetryPass, onPendingStatusCheck: onPendingStatusCheck)
                    }
                    if hasAdmittedPendingEntries(account, conversation) {
                        schedulePendingStatusCheck(account, conversation, scope: scope, check: onPendingStatusCheck)
                    }
                    return admitted
                }
            }
        }
        if hasAdmittedPendingEntries(account, conversation) {
            schedulePendingStatusCheck(account, conversation, scope: scope, check: onPendingStatusCheck)
        }
        return admitted
    }

    /// Bounded automatic backoff retry (2s / 5s / 10s) for `.queued` entries when a send hits a transient
    /// `.outcomeUnknown`/`.busy`/`.offline` while the account remains open. Cancelled on seal/purge/deinit.
    private func scheduleRetry(_ account: String, _ conversation: String, scope: String,
                               send: @escaping @Sendable (OutboxEntry) async -> RepositoryResult<SendOutcome>,
                               settled: @escaping @Sendable (OutboxEntry, SendOutcome?, _ retry: Bool) async -> Void,
                               onRetryPass: @escaping @Sendable ([SendOutcome]) async -> Void,
                               onPendingStatusCheck: @escaping @Sendable () async -> Void) {
        guard !sealed.contains(account), !retryDelays.isEmpty else { return }
        retryTasks[scope]?.cancel()
        let delays = retryDelays
        retryTasks[scope] = Task { [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, let self else { return }
                guard await self.hasQueuedEntries(account, conversation) else { break }
                let admitted = await self.flush(account, conversation, send: send, settled: settled, onRetryPass: onRetryPass, onPendingStatusCheck: onPendingStatusCheck, scheduleBackoff: false)
                await onRetryPass(admitted)
                guard await self.hasQueuedEntries(account, conversation) else { break }
            }
            await self?.clearRetryTask(scope)
        }
    }

    /// Bounded `conversation.send.status` poll for `admittedPending` entries so a deferred or missed
    /// `conversation.send.changed` event under rapid burst load cannot leave tail entries stuck in flight.
    private func schedulePendingStatusCheck(_ account: String, _ conversation: String, scope: String,
                                            check: @escaping @Sendable () async -> Void) {
        guard !sealed.contains(account), !pendingStatusDelays.isEmpty, pendingStatusTasks[scope] == nil else { return }
        let delays = pendingStatusDelays
        pendingStatusTasks[scope] = Task { [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, let self else { return }
                guard await self.hasAdmittedPendingEntries(account, conversation) else { break }
                await check()
                guard await self.hasAdmittedPendingEntries(account, conversation) else { break }
            }
            await self?.clearPendingStatusTask(scope)
        }
    }

    private func hasQueuedEntries(_ account: String, _ conversation: String) -> Bool {
        guard !sealed.contains(account) else { return false }
        return accounts[account]?.queues[conversation]?.contains(where: { $0.state == .queued && !$0.paused && !$0.deleting }) == true
    }

    private func hasAdmittedPendingEntries(_ account: String, _ conversation: String) -> Bool {
        guard !sealed.contains(account) else { return false }
        return accounts[account]?.queues[conversation]?.contains(where: { !$0.deleting && $0.admittedPending && ($0.state == .sending || $0.state == .queued) }) == true
    }

    private func clearRetryTask(_ scope: String) { retryTasks[scope] = nil }
    private func clearPendingStatusTask(_ scope: String) { pendingStatusTasks[scope] = nil }

    /// Overrides retry backoff delays for deterministic unit tests.
    func setRetryDelays(_ delays: [Duration]) { retryDelays = delays }

    /// Overrides pending status reconciliation delays for deterministic unit tests.
    func setPendingStatusDelays(_ delays: [Duration]) { pendingStatusDelays = delays }

    /// Exposes the configured pending status reconciliation schedule for test assertions.
    var configuredPendingStatusDelays: [Duration] { pendingStatusDelays }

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
    /// entry queued (the network, an unknown outcome, or the account or SDK closing under it). A
    /// result that mints a new key is applied holding the old key's lock (rule K0-2 item 3): a delete
    /// for everyone or a Cancel confirmed meanwhile either stored its mark first, and nothing is
    /// minted, or waits and then follows the send to its new key (rule K0-3).
    private func apply(_ account: String, _ conversation: String, entry: OutboxEntry, result: RepositoryResult<SendOutcome>) async -> (admitted: SendOutcome?, stop: Bool) {
        guard Self.mintCode(entry, result) != nil else { return await applyResult(account, conversation, entry: entry, result: result) }
        await lock.begin(account, entry.operationID)
        let step = await applyResult(account, conversation, entry: entry, result: result)
        await lock.end(account, entry.operationID)
        return step
    }

    /// The refusal after which the send is prepared once more under a new key (`expired` or
    /// `upload_rejected` of a media send not prepared again yet), or nil.
    private static func mintCode(_ entry: OutboxEntry, _ result: RepositoryResult<SendOutcome>) -> String? {
        guard !entry.media.isEmpty, !entry.reprepared, case .failure(.typedRefusal(let code)) = result, code == "expired" || code == "upload_rejected" else { return nil }
        return code
    }

    private func applyResult(_ account: String, _ conversation: String, entry: OutboxEntry, result: RepositoryResult<SendOutcome>) async -> (admitted: SendOutcome?, stop: Bool) {
        let wasRetriedAsync = retriedAsyncOps.remove(account + "\u{0}" + entry.operationID) != nil
        guard let position = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == entry.operationID }) else { return (nil, false) }
        // Deleted for everyone meanwhile: the entry belongs to its delete and is never shown as sent.
        // Only a message core returned is kept (the delete uses it, and one that stopped as undecided
        // runs again with it); a failure of the call proves nothing and changes nothing.
        if let entry = accounts[account]?.queues[conversation]?[position], entry.deleting {
            if case .success(let outcome) = result, let messageID = outcome.messageID, !messageID.isEmpty {
                accounts[account]?.queues[conversation]?[position].deleteMessage = messageID
                if entry.deleteOutcome == .undecided { accounts[account]?.queues[conversation]?[position].deleteOutcome = nil }
            }
            if accounts[account]?.queues[conversation]?[position].deleteOutcome == nil { accounts[account]?.queues[conversation]?[position].state = .queued }
            await write(account)
            return (nil, false)
        }
        // Cancelled by the person and never issued: whatever the stopped send answers (an unknown
        // outcome, the network, a lock), it is never sent again. A success cannot happen, because the
        // commit point refuses a cancelled entry.
        if let current = accounts[account]?.queues[conversation]?[position], current.state == .cancelled, !current.mayHaveBeenIssued, !entry.media.isEmpty, !Self.isSuccess(result) {
            await write(account)
            return (nil, false)
        }
        // The media engine answers these three for a send whose request may have been sent only after
        // its own cancel-then-read found a prepare `fenced` (the message never went out under this
        // key); that proof is sealed first. Otherwise it answers `sendStopped` or keeps the send waiting.
        let current = accounts[account]?.queues[conversation]?[position]
        if current?.mayHaveBeenIssued == true, case .failure(.typedRefusal(let code)) = result, [OutboxEntry.userCancelled, "expired", "upload_rejected"].contains(code) {
            // Kept in the same sealed write as the new key or the failure below.
            accounts[account]?.queues[conversation]?[position].fencedProof = true
        }
        switch result {
        case .failure(.typedRefusal(OutboxEntry.userCancelled)):
            accounts[account]?.queues[conversation]?[position].state = .cancelled
        case .failure(.typedRefusal(OutboxEntry.userDeleted)):
            accounts[account]?.queues[conversation]?.remove(at: position)
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
        // Stopped after its request may have been sent: it keeps its key, body and prepares.
        case .failure(.typedRefusal(OutboxEntry.sendStopped)):
            accounts[account]?.queues[conversation]?[position].state = .failed(.typedRefusal(OutboxEntry.sendStopped))
        // The prepares passed their deadline, or the SDK refused their upload (a replay after a lock
        // can meet an upload that never stopped): with the proof above, or when nothing was sealed
        // for the key, prepare once more from the staged files under a new key. Under the old key's
        // lock, as a stored change decided at its write's turn (`mint`).
        case .failure(.typedRefusal(let code)) where Self.mintCode(entry, result) != nil:
            guard let current = accounts[account]?.queues[conversation]?[position] else { return (nil, false) }
            do throws(OutboxStoreRefusal) {
                _ = try await mint(account, conversation, from: current, reprepared: true, automatic: true)
            } catch {
                // Not stored: nothing is minted. The row reads "Not sent"; its Retry mints the key
                // (nothing can go out under the old one: its prepares were cancelled or refused).
                guard let index = accounts[account]?.queues[conversation]?.firstIndex(where: { $0.operationID == entry.operationID }) else { return (nil, false) }
                accounts[account]?.queues[conversation]?[index].state = .failed(.typedRefusal(code))
                accounts[account]?.queues[conversation]?[index].fencedProof = true
                await write(account)
            }
            return (nil, false)
        case .success(let outcome) where outcome.state == .submitted:
            guard let messageID = outcome.messageID, !messageID.isEmpty else {
                accounts[account]?.queues[conversation]?[position].state = .queued
                return (nil, true)
            }
            // The staged files go only now: a result that lands while the account is sealed is
            // dropped, and the sealed copy resent after unlock still finds its files (the SDK answers
            // the same key with the message it already sent).
            accounts[account]?.queues[conversation]?.remove(at: position)
            for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
            rememberAdmitted(account, operationID: entry.operationID, message: messageID)
            dropBufferedSendEvents(account, operationID: entry.operationID, clientMessageID: outcome.clientMessageID)
            await write(account)
            return (outcome, false)
        case .success(let outcome) where outcome.state == .pending:
            // Event-before-response race: if a terminal `conversation.send.changed` arrived while
            // `conversation.send` was in flight (correlated by `operation_id` or `client_message_id`),
            // apply it immediately instead of parking the entry in `.sending`.
            if let buffered = consumeBufferedSendEvent(account, conversation, operationID: entry.operationID, clientMessageID: outcome.clientMessageID) {
                switch buffered.deliveryState {
                case .submitted:
                    if let messageID = buffered.messageID, !messageID.isEmpty {
                        accounts[account]?.queues[conversation]?.remove(at: position)
                        for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
                        rememberAdmitted(account, operationID: entry.operationID, message: messageID)
                        await write(account)
                        let settled = SendOutcome(
                            messageID: messageID,
                            state: .submitted,
                            clientMessageID: buffered.clientMessageID ?? outcome.clientMessageID,
                            reason: buffered.reason,
                            errorCode: buffered.errorCode
                        )
                        return (settled, false)
                    }
                case .failed:
                    accounts[account]?.queues[conversation]?[position].state = .failed(SendChangedEvent.failure(for: buffered.errorCode))
                    accounts[account]?.queues[conversation]?[position].admittedPending = false
                    await write(account)
                    return (nil, false)
                case .pending:
                    break
                }
            }
            // If an async terminal event already transitioned this entry out of `.sending`/`.queued`
            // before `conversation.send` returned, preserve that terminal state.
            if let currentState = accounts[account]?.queues[conversation]?[position].state,
               currentState == .sending || currentState == .queued {
                accounts[account]?.queues[conversation]?[position].state = .sending
                accounts[account]?.queues[conversation]?[position].admittedPending = true
                if let cmid = outcome.clientMessageID {
                    accounts[account]?.queues[conversation]?[position].clientMessageID = cmid
                }
                await write(account)
            }
            return (nil, false)
        case .success(let outcome):
            if wasRetriedAsync, entry.media.isEmpty, let current = accounts[account]?.queues[conversation]?[position] {
                if (try? await mint(account, conversation, from: current, reprepared: false, automatic: true)) != nil {
                    return (nil, false)
                }
            }
            accounts[account]?.queues[conversation]?[position].state = .failed(SendChangedEvent.failure(for: outcome.errorCode))
            accounts[account]?.queues[conversation]?[position].admittedPending = false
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

    private static func isSuccess(_ result: RepositoryResult<SendOutcome>) -> Bool { if case .success = result { true } else { false } }

    // MARK: Drafts

    func draft(_ account: String, _ conversation: String) async -> String { await self.account(account)?.drafts[conversation] ?? "" }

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

    func revokes(_ account: String) async -> [String] { await self.account(account)?.revokes ?? [] }
    func addRevoke(_ account: String, message: String) async {
        guard let state = await self.account(account), !state.revokes.contains(message) else { return }
        await update(account) { $0.revokes.append(message) }
    }
    func removeRevoke(_ account: String, message: String) async { await update(account) { $0.revokes.removeAll { $0 == message } } }

    // MARK: Lifecycle

    /// Writes pending changes, drops the account from memory and refuses to load it again until the
    /// unlock pass opens it (`open`).
    func seal(_ account: String) async {
        sealed.insert(account)
        if accounts[account] != nil { await write(account) }
        accounts[account] = nil
        // The next load reads the sealed file again.
        unreadable.remove(account)
        for scope in flushing.keys where scope.hasPrefix(account + "\u{0}") { flushing[scope] = nil }
        for scope in Array(retryTasks.keys) where scope.hasPrefix(account + "\u{0}") { retryTasks.removeValue(forKey: scope)?.cancel() }
        for scope in Array(pendingStatusTasks.keys) where scope.hasPrefix(account + "\u{0}") { pendingStatusTasks.removeValue(forKey: scope)?.cancel() }
        retriedAsyncOps = retriedAsyncOps.filter { !$0.hasPrefix(account + "\u{0}") }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
        recentlyReconciledOrder.removeAll { $0.hasPrefix(account + "\u{0}") }
        recentlyReconciled = recentlyReconciled.filter { !$0.key.hasPrefix(account + "\u{0}") }
        bufferedSendEvents.removeAll { $0.account == account }
    }

    /// The explicit open of the unlock pass: the account may be read and written again.
    func open(_ account: String) { sealed.remove(account) }

    /// Whether the account is sealed (tests).
    func isSealed(_ account: String) -> Bool { sealed.contains(account) }

    /// Writes of the account's sealed file waiting for their turn (tests).
    func writersWaiting(_ account: String) -> Int { writeWaiters[account]?.count ?? 0 }

    /// Accounts whose decoded state is in memory.
    func loadedAccounts() -> [String] { Array(accounts.keys) }

    /// Sign-out: drops the account's media sends (and their deletes) from the queue and returns them,
    /// so the caller cancels their prepares and erases their files. Text sends and drafts stay. It
    /// reads a sealed account too (to erase it); the lock that follows seals it again.
    func purgeMedia(_ account: String) async -> [OutboxEntry] {
        let entries = (await self.account(account, force: true)?.queues.values.flatMap { $0 } ?? []).filter { !$0.media.isEmpty }
        guard !entries.isEmpty else { return [] }
        await update(account, force: true) { state in for conversation in state.queues.keys { state.queues[conversation]?.removeAll { !$0.media.isEmpty } } }
        for key in deferred.keys where key.hasPrefix(account + "\u{0}") { deferred[key] = nil }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
        return entries
    }

    /// Drops everything of the account: memory, the sealed file and its keychain key.
    func purge(_ account: String) async -> [OutboxEntry] {
        let entries = await self.account(account, force: true)?.queues.values.flatMap { $0 } ?? []
        draftWrites[account]?.cancel(); draftWrites[account] = nil
        for scope in Array(retryTasks.keys) where scope.hasPrefix(account + "\u{0}") { retryTasks.removeValue(forKey: scope)?.cancel() }
        for scope in Array(pendingStatusTasks.keys) where scope.hasPrefix(account + "\u{0}") { pendingStatusTasks.removeValue(forKey: scope)?.cancel() }
        retriedAsyncOps = retriedAsyncOps.filter { !$0.hasPrefix(account + "\u{0}") }
        accounts[account] = nil
        unreadable.remove(account)
        for key in deferred.keys where key.hasPrefix(account + "\u{0}") { deferred[key] = nil }
        deleteClaims = deleteClaims.filter { !$0.hasPrefix(account + "\u{0}") }
        mintedOrder.removeAll { $0.hasPrefix(account + "\u{0}") }; minted = minted.filter { !$0.key.hasPrefix(account + "\u{0}") }
        admittedOrder.removeAll { $0.hasPrefix(account + "\u{0}") }; admitted = admitted.filter { !$0.key.hasPrefix(account + "\u{0}") }
        recentlyReconciledOrder.removeAll { $0.hasPrefix(account + "\u{0}") }; recentlyReconciled = recentlyReconciled.filter { !$0.key.hasPrefix(account + "\u{0}") }
        bufferedSendEvents.removeAll { $0.account == account }
        await vault?.erase(account)
        return entries
    }

    deinit {
        for task in retryTasks.values { task.cancel() }
        for task in pendingStatusTasks.values { task.cancel() }
        for task in draftWrites.values { task.cancel() }
    }
}
