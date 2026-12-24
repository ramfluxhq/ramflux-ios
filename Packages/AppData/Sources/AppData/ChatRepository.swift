// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
public enum ChatCapability: Sendable { case attachmentTransfer, calls, details }
public enum MessageDeleteScope: String, Sendable, Equatable { case local, everyone }
public struct SendOutcome: Equatable, Sendable {
    public enum State: String, Sendable { case pending, submitted, failed }
    public let messageID: String?
    public let state: State
    public let clientMessageID: String?
    public let reason: String?
    public let errorCode: String?
    public init(messageID: String? = nil, state: State, clientMessageID: String? = nil, reason: String? = nil, errorCode: String? = nil) {
        self.messageID = messageID
        self.state = state
        self.clientMessageID = clientMessageID
        self.reason = reason
        self.errorCode = errorCode
    }
}
public struct ChatMutationKey: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case edit, reply, react, deletion }
    public let kind: Kind
    public let message: String
    public let text: String
    public let token: String
    public let remove: Bool
    public let scope: String
    public init(kind: Kind, message: String, text: String = "", token: String = "", remove: Bool = false, scope: String = "") {
        self.kind = kind; self.message = message; self.text = text; self.token = token; self.remove = remove; self.scope = scope
    }
}
public struct PendingChatMutation: Equatable, Sendable {
    public let operationID: String
    public let key: ChatMutationKey
    public let unresolved: Bool
    public init(operationID: String, key: ChatMutationKey, unresolved: Bool) {
        self.operationID = operationID; self.key = key; self.unresolved = unresolved
    }
}
public protocol ChatRepository: Sendable {
    func unavailable(_ capability: ChatCapability) -> AppFailure
    func sendState(account: String, conversation: String) async -> PendingChatSend?
    func mutationState(account: String, conversation: String) async -> PendingChatMutation?
    /// One read-model page, newest first. `before` is the previous page's `nextBefore`.
    func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage>
    /// Rows changed after the journal cursor, oldest change first.
    func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch>
    func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome>
    /// Unadmitted sends of the conversation in the order the user sent them.
    func outbox(account: String, conversation: String) async -> [OutboxEntry]
    /// Returns the committed wire `message_id` that a recently settled outbox operation produced, if known.
    func admittedMessage(account: String, operationID: String) async -> String?
    /// Queues a send and flushes the queue. Returns the outcomes the SDK admitted in this flush.
    func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]>
    /// Sends queued entries with their original keys; called when the chat appears or the
    /// account changes (for example after the connection returns).
    func flushOutbox(account: String, conversation: String) async -> [SendOutcome]
    /// Flushes every conversation of `account` with queued outbox entries (resetting exhausted retry limits).
    func flushPendingOutbox(account: String) async -> [SendOutcome]
    /// Puts a failed entry back into the queue with its original key and text, then flushes.
    func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome]
    func discardOutbox(account: String, conversation: String, operationID: String) async -> Bool
    /// Reconciles text-only outbox entries against committed own server rows and returns the remaining queue.
    func reconcileOutbox(account: String, conversation: String, delivered: [MessageRecord], excludedByOperation: [String: Set<String>]) async -> [OutboxEntry]
    /// Cancels a media send whose request cannot have been sent yet: a waiting entry at once, an
    /// in-flight one after its current chunk (its prepares are cancelled in the SDK). The entry
    /// stays as cancelled with its staged files until it is sent again or discarded. A send whose
    /// request may have been sent is refused (`.tooLate`): its cancel is a delete for everyone.
    func cancelOutbox(account: String, conversation: String, operationID: String) async -> OutboxCancel
    /// Progress of the conversation's in-flight media sends; ends when the caller stops reading.
    func sendProgress(account: String, conversation: String) async -> AsyncStream<MediaSendProgress>
    /// Pauses or resumes a media upload. The choice is sealed with the entry: a paused send
    /// is not resumed after a relaunch or unlock until the user resumes it. Returns the entry.
    func setOutboxPaused(account: String, conversation: String, operationID: String, paused: Bool) async -> OutboxEntry?
    /// Stops a media send whose upload has started (sending or paused) and deletes it for everyone.
    /// The intent is sealed first; then the send's prepares are cancelled and the outcome is decided
    /// only from what the SDK reports after that cancel: a prepare `fenced` proves the message never
    /// went out (the row goes, nothing else is sent); a message the SDK gave for the send (its own
    /// call, or the same `conversation.send` sent again once every prepare is `cleaning`, which core
    /// answers from its stored result and cannot deliver) is deleted with scope everyone and its grants
    /// revoked. Until then the row shows the delete running, also across a lock; a delete core cannot
    /// decide, or that does not go through, stays as "Not deleted for everyone." with Retry and
    /// "Remove from this phone". A send admitted just before the request is deleted directly. False
    /// when there was nothing to delete or that direct delete failed.
    func deleteSendingOutbox(account: String, conversation: String, operationID: String) async -> Bool
    /// "Remove from this phone" of a delete for everyone that stopped, or of a stopped send: the entry
    /// and its staged files go, with no call for everyone (anyone who received the message keeps it).
    /// A known message is also hidden here with the scope-local delete, as "Delete from my devices"
    /// does. False when the entry is neither.
    func removeOutboxLocally(account: String, conversation: String, operationID: String) async -> Bool
    /// `expectedRevision` is the edit revision the caller saw (`MessageRecord.revision`); the SDK requires it.
    func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void>
    func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void>
    func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void>
    func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void>
    /// Marks the conversation read through `message` for this device (`message.receipt.read`).
    func markRead(account: String, conversation: String, message: String) async -> RepositoryResult<Void>
    /// Best-effort typing indicator over the live session; never queued or retried. `message.focus`
    /// is sent only for direct chats: the core does not support it for groups.
    func setTyping(account: String, conversation: String, isGroup: Bool, active: Bool) async -> RepositoryResult<Void>
    func details(account: String, conversation: String, peerAnchor: String?) async -> RepositoryResult<ChatDetails>
    func setMuted(account: String, conversation: String, muted: Bool, operationID: String) async -> RepositoryResult<Bool>
    func draft(account: String, conversation: String) async -> String
    func saveDraft(account: String, conversation: String, text: String) async
    /// The stored original when it is on this device, `.downloading` while an import runs, else nil.
    func mediaState(account: String, attachment: AttachmentRecord) async -> MediaTransferState?
    /// Imports, decrypts and stores one attachment; returns its final state.
    func download(account: String, attachment: AttachmentRecord) async -> MediaTransferState
    func cancelDownload(account: String, attachment: AttachmentRecord) async
    /// The protected directory where normalised files wait for upload.
    func mediaOutbox(account: String) async -> URL?
    /// Queues a media send (staged outbox files, optional caption) like a text send and flushes
    /// the queue. The files are erased when the SDK admits the send or the entry is discarded.
    func enqueueMedia(account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String) async -> RepositoryResult<[SendOutcome]>
    /// Retires a message's attachment grants on the relay and drops local copies. The revoke is
    /// remembered until it succeeds and retried on the next flush or after unlock.
    func revokeMedia(account: String, message: String) async -> RepositoryResult<Void>
    /// Clears downloaded originals of the account (staged files of queued sends stay).
    func purgeAccountMedia(account: String) async
    func mediaUsage(account: String, conversation: String) async -> Int64
    /// Clears downloaded originals of one conversation.
    func purgeConversationMedia(account: String, conversation: String) async
    /// Restores the account's sealed unsent state after unlock and resumes queued sends in every
    /// conversation with their original operation ids, plus pending revokes.
    func resumeAfterUnlock(account: String) async -> [SendOutcome]
    /// Writes unsent state to the sealed vault and drops it from memory (a lock of this account).
    func sealForLock(account: String) async
    /// The app lock: every account open here is sealed, not only the one on screen.
    func sealAllForLock() async
    /// The first step of `resumeAfterUnlock`: the account opens and its epoch is returned (nil when
    /// the repository has no lock gate). The caller orders it with the seals.
    func openForUnlock(account: String) async -> UInt64?
    /// The rest of `resumeAfterUnlock` for that opening; nothing when the account closed since.
    func continueUnlock(account: String, epoch: UInt64) async -> [SendOutcome]
    /// Sign-out or removal, before the SDK closes the account: cancels the account's imports and the
    /// prepares of its unsent media sends in the SDK, drops those sends, and erases their staged
    /// files and every stored original. Text sends and drafts stay.
    func purgeMedia(account: String) async
    /// Erases all chat state of the account on this device: queued sends, drafts, pending
    /// revokes, the sealed vault and its keychain key, staged files and stored media.
    func purgeAccount(account: String) async
    /// A temporary copy of a stored original under a sanitised original name, for the share
    /// sheet; removed with `removeShareCopy` when the sheet closes.
    func shareCopy(account: String, file: URL, name: String) async -> URL?
    func removeShareCopy(account: String) async
    /// Forwards a message to another conversation: text is queued as text; attachments are
    /// imported when not on this device, copied into the outbox and queued as a new media send,
    /// so the SDK uploads them again with new keys for the new recipients. Each item's preview and
    /// metadata are derived on this device from its bytes; nothing the original declared is relayed.
    func forward(account: String, text: String, attachments: [AttachmentRecord], to conversation: String, groupID: String?, operationID: String) async -> RepositoryResult<[SendOutcome]>
    func mediaUsage(account: String) async -> MediaUsage
    func observe(account: String) async -> RepositoryObservation
    /// Conversation-scoped observation: ignores events belonging to other conversations or unrelated domains.
    func observe(account: String, conversation: String) async -> RepositoryObservation
    /// Typing updates of peers in the conversation from `message.transient`; finishes at once
    /// when no transient source is connected.
    func typing(account: String, conversation: String) async -> AsyncStream<TypingEvent>
    /// Root commitments and principal ids of contacts the SDK verified as AI agents (`verified_classification`).
    func agentAuthors(account: String) async -> Set<String>
    /// Progress of the PRX agent history erase of the conversation (`prx.history.erase.changed`) while the stream is read.
    func historyErasures(account: String, conversation: String) async -> AsyncStream<HistoryEraseUpdate>
    /// Issues the conversation's last delete for everyone again, which starts a new erase after a final failure.
    func retryHistoryErase(account: String, conversation: String) async -> RepositoryResult<Void>
    /// Posts the generic local notification that an agent history was erased.
    func notifyHistoryErased() async
}
public extension ChatRepository {
    func agentAuthors(account: String) async -> Set<String> { [] }
    func admittedMessage(account: String, operationID: String) async -> String? { nil }
    func flushPendingOutbox(account: String) async -> [SendOutcome] { [] }
    func observe(account: String, conversation: String) async -> RepositoryObservation {
        await observe(account: account)
    }
    func historyErasures(account: String, conversation: String) async -> AsyncStream<HistoryEraseUpdate> { AsyncStream { $0.finish() } }
    func retryHistoryErase(account: String, conversation: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func notifyHistoryErased() async {}
    func cancelOutbox(account: String, conversation: String, operationID: String) async -> OutboxCancel { .unknown }
    func sendProgress(account: String, conversation: String) async -> AsyncStream<MediaSendProgress> { AsyncStream { $0.finish() } }
    func setOutboxPaused(account: String, conversation: String, operationID: String, paused: Bool) async -> OutboxEntry? { nil }
    func deleteSendingOutbox(account: String, conversation: String, operationID: String) async -> Bool { false }
    func removeOutboxLocally(account: String, conversation: String, operationID: String) async -> Bool { false }
    func sealAllForLock() async {}
    func openForUnlock(account: String) async -> UInt64? { nil }
    func continueUnlock(account: String, epoch: UInt64) async -> [SendOutcome] { [] }
    func reconcileOutbox(account: String, conversation: String, delivered: [MessageRecord], excludedByOperation: [String: Set<String>]) async -> [OutboxEntry] {
        let entries = await outbox(account: account, conversation: conversation)
        guard !entries.isEmpty, !delivered.isEmpty else { return entries }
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
        guard !ownTextRows.isEmpty else { return entries }
        var usedRowIDs = Set<String>()
        var pruned = false
        let clockSkewSeconds: Int64 = 30
        for entry in entries where entry.media.isEmpty && !entry.deleting && ChatOutbox.isEligibleForTextReconcile(entry.state) {
            let excluded = excludedByOperation[entry.operationID] ?? []
            if let match = ownTextRows.first(where: { row in
                let normalized = MessageIdentifier.normalized(row.id)
                guard !usedRowIDs.contains(normalized), !excluded.contains(row.id), !excluded.contains(normalized) else { return false }
                guard row.text == entry.text else { return false }
                return row.timestamp == nil || row.timestamp! >= entry.created - clockSkewSeconds
            }) {
                usedRowIDs.insert(MessageIdentifier.normalized(match.id))
                if await discardOutbox(account: account, conversation: conversation, operationID: entry.operationID) {
                    pruned = true
                }
            }
        }
        return pruned ? await outbox(account: account, conversation: conversation) : entries
    }
}
public struct NativeChatRepository: ChatRepository {
    private let sends = RetainedMutation<String, SendOutcome>()
    private let mutations = RetainedMutation<ChatMutationKey, Void>()
    /// Internal so tests can check what the outbox holds and refuses while sealed.
    let queue: ChatOutbox
    private let background: any MediaBackgroundAssertion
    private let transients: (any ChatTransientSource)?
    private let devices = OwnDeviceCache()
    private let everyoneDeletes = EveryoneDeleteMemory()
    /// Internal so tests can drive the lock gate of the engine directly.
    let media: ChatMediaEngine
    public func sendState(account: String, conversation: String) async -> PendingChatSend? {
        guard let entry = await sends.snapshot(scope: Self.scope(account, conversation)) else { return nil }
        return PendingChatSend(operationID: entry.operationID, text: entry.arguments, unresolved: entry.unresolved, result: entry.result)
    }
    public func mutationState(account: String, conversation: String) async -> PendingChatMutation? {
        guard let entry = await mutations.snapshot(scope: Self.mutationScope(account, conversation)) else { return nil }
        return PendingChatMutation(operationID: entry.operationID, key: entry.arguments, unresolved: entry.unresolved)
    }
    private let gateway: ProxyGateway
    private let updates: NativeUpdateSource
    private let sendFeed = SendChangedFeed()
    public init(client: RamfluxClient, updates: NativeUpdateSource, transients: (any ChatTransientSource)? = nil) { self.init(client: client, updates: updates, mediaRoot: nil, vaultKeys: KeychainChatVaultKeys(), transients: transients) }
    /// Without `vaultKeys` unsent state stays in process memory (tests).
    init(client: RamfluxClient, updates: NativeUpdateSource, mediaRoot: URL?, vaultRoot: URL? = nil, vaultKeys: (any ChatVaultKeys)? = nil, background: any MediaBackgroundAssertion = MediaBackgroundTransfer.system, transients: (any ChatTransientSource)? = nil,
         pause: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }) {
        let gateway = ProxyGateway(proxy: SDKProxy(client: client))
        self.gateway = gateway; self.updates = updates; self.background = background; self.transients = transients
        let store = MediaStore(base: mediaRoot)
        let engine = ChatMediaEngine(gateway: gateway, store: store, pause: pause)
        media = engine
        // The automatic new-key mint takes the engine's entry lock of the old key.
        let lock = EntryLock(begin: { await engine.beginEntryRun($0, operationID: $1) }, end: { await engine.endEntryRun($0, operationID: $1) })
        queue = ChatOutbox(vault: vaultKeys.map { ChatVault(base: vaultRoot, keys: $0, outbox: { store.outbox($0) }) }, lock: lock)
    }
    public func unavailable(_ capability: ChatCapability) -> AppFailure { ChatUnavailable.failure(capability) }
    public func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage> {
        guard Self.identity(conversation) else { return .failure(.invalidInput) }
        do {
            var body: [String: JSONValue] = ["conversation_id": .string(conversation), "read_model": .bool(true), "limit": .number(Double(Self.pageSize))]
            if let before { body["before_order_key"] = before.value }
            let page = try MessagePage.page(body: try await gateway.call(.messageRead, account: account, body: .object(body)), conversation: conversation)
            purgeErased(account, page.records)
            return .success(page)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch> {
        guard Self.identity(conversation) else { return .failure(.invalidInput) }
        do {
            let body: JSONValue = .object(["conversation_id": .string(conversation), "after_sequence": .unsigned(after), "limit": .number(Double(Self.pageSize))])
            let batch = try MessagePage.changes(body: try await gateway.call(.messageRead, account: account, body: body), conversation: conversation)
            purgeErased(account, batch.changes.compactMap { if case .row(let record) = $0 { record } else { nil } })
            return .success(batch)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        guard Self.usableText(text), Self.identity(conversation), Self.identity(operationID) else { return .failure(.invalidInput) }
        await ensureSendChangedFeed()
        return await sends.run(scope: Self.scope(account, conversation), arguments: text, operationID: operationID) { [gateway] in
            await Self.performSendText(gateway: gateway, account: account, conversation: conversation, text: text, operationID: operationID)
        }
    }
    /// Direct outbox text submission without the single-slot `RetainedMutation` conversation latch,
    /// because `ChatOutbox` owns per-entry durable `operationID` persistence and FIFO retry ordering.
    private func sendOutboxText(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        guard Self.usableText(text), Self.identity(conversation), Self.identity(operationID) else { return .failure(.invalidInput) }
        await ensureSendChangedFeed()
        return await Self.performSendText(gateway: gateway, account: account, conversation: conversation, text: text, operationID: operationID)
    }
    private static func performSendText(gateway: ProxyGateway, account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> {
        do {
            let body = try await gateway.call(.conversationSend, account: account, body: .object(["conversation_id": .string(conversation), "text": .string(text)]), operationID: operationID)
            return .success(try Self.outcome(body, conversation: conversation))
        } catch { return .failure(AppFailure.map(error)) }
    }
    /// A paused entry carries the fraction it had confirmed, so its frozen ring shows it.
    public func outbox(account: String, conversation: String) async -> [OutboxEntry] {
        var entries = await queue.entries(account, conversation)
        for index in entries.indices where entries[index].paused && entries[index].progress == nil {
            entries[index].progress = .uploading(await media.pausedFraction(account, operationID: entries[index].operationID, prepares: entries[index].prepareIDs))
        }
        return entries
    }
    public func admittedMessage(account: String, operationID: String) async -> String? {
        await queue.admittedMessage(account, operationID: operationID)
    }
    public func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        guard Self.usableText(text), Self.identity(conversation), Self.identity(operationID) else { return .failure(.invalidInput) }
        await ensureSendChangedFeed()
        let now = Date()
        await queue.enqueue(account, conversation, entry: OutboxEntry(operationID: operationID, text: text, created: Int64(now.timeIntervalSince1970), createdMillis: Int64(now.timeIntervalSince1970 * 1000), state: .queued))
        return .success(await flushOutbox(account: account, conversation: conversation))
    }
    public func enqueueMedia(account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String) async -> RepositoryResult<[SendOutcome]> {
        guard Self.identity(conversation), Self.identity(operationID), caption.utf8.count <= 65_536, groupID.map(Self.identity) ?? true,
              (1...MessagePage.maxAttachments).contains(items.count) else { return .failure(.invalidInput) }
        await ensureSendChangedFeed()
        let outbox = media.store.outbox(account).standardizedFileURL.path
        guard items.allSatisfy({ $0.file.standardizedFileURL.deletingLastPathComponent().path == outbox && FileManager.default.fileExists(atPath: $0.file.path)
            && (1...256).contains($0.fileName.utf8.count) && (1...256).contains($0.mime.utf8.count) }) else { return .failure(.invalidInput) }
        // Previews are fitted to the message budget once, here: the sealed entry then finishes every
        // retry with the same body.
        let fitted = MediaMetadata.fitThumbnails(items, caption: caption)
        let now = Date()
        await queue.enqueue(account, conversation, entry: OutboxEntry(operationID: operationID, text: caption, created: Int64(now.timeIntervalSince1970), createdMillis: Int64(now.timeIntervalSince1970 * 1000), state: .queued, groupID: groupID, media: fitted))
        return .success(await flushOutbox(account: account, conversation: conversation))
    }
    public func flushOutbox(account: String, conversation: String) async -> [SendOutcome] {
        // Not open (never unlocked here, or locked since): the sealed outbox is not opened; the unlock flushes.
        guard let epoch = await media.openEpoch(account) else { return [] }
        await ensureSendChangedFeed()
        await retryRevokes(account, epoch: epoch)
        var admitted = await reconcilePendingSends(account: account, conversation: conversation, epoch: epoch)
        admitted += await queue.flush(account, conversation) { [media, background, queue] entry in
            guard !entry.media.isEmpty else { return await sendOutboxText(account: account, conversation: conversation, text: entry.text, operationID: entry.operationID) }
            return await MediaBackgroundTransfer.run(background, name: "ramflux.media.upload") {
                await media.send(account, conversation: conversation, groupID: entry.groupID, caption: entry.text, items: entry.media, operationID: entry.operationID,
                                 replay: entry.mayHaveBeenIssued, recorded: entry.prepareIDs) { prepares, body in
                    // The commit point's store step: only a completed write lets the send go.
                    do throws(OutboxStoreRefusal) {
                        try await queue.recordPrepares(account, conversation, operationID: entry.operationID, prepares: prepares, body: body)
                        return .stored
                    } catch {
                        switch error {
                        // Refused while the account is sealed: nothing is recorded and nothing is issued.
                        case .sealed: return .locked
                        case .noMatch, .cancelled: return .cancelled
                        case .deleting: return .deleting
                        case .unreadable, .storage: return .failed
                        }
                    }
                } systemPaused: {
                    await queue.stepAside(account, operationID: entry.operationID)
                }
            }
        } settled: { [media] entry, admitted, retry in
            // A send that stepped out of the order (paused) ended after later messages went out.
            await finishDeletes(account: account, conversation: conversation)
            await media.publishEnd(account, conversation, entry.operationID, admitted: admitted)
            if retry { _ = await flushOutbox(account: account, conversation: conversation) }
        } onRetryPass: { [media] retryAdmitted in
            await finishDeletes(account: account, conversation: conversation)
            if retryAdmitted.isEmpty {
                await media.publishEnd(account, conversation, "", admitted: nil)
            } else {
                for outcome in retryAdmitted {
                    await media.publishEnd(account, conversation, "", admitted: outcome)
                }
            }
        } onPendingStatusCheck: { [media] in
            guard let currentEpoch = await media.openEpoch(account) else { return }
            _ = await reconcilePendingSends(account: account, conversation: conversation, epoch: currentEpoch)
        }
        await finishDeletes(account: account, conversation: conversation)
        return admitted
    }
    /// Queries `conversation.send.status` for asynchronously admitted sends (`admittedPending`) in
    /// `conversation` so a missed `conversation.send.changed` event (for example after background
    /// suspension or subscription reconnect) cannot leave a stale sending bubble behind.
    private func reconcilePendingSends(account: String, conversation: String, epoch: UInt64) async -> [SendOutcome] {
        let candidates = await queue.entries(account, conversation).filter {
            !$0.deleting && $0.admittedPending && ($0.state == .sending || $0.state == .queued)
        }
        guard !candidates.isEmpty else { return [] }
        var admitted: [SendOutcome] = []
        for entry in candidates {
            guard await media.isOpen(account, epoch) else { return admitted }
            switch await media.sendStatus(account: account, operationID: entry.operationID, epoch: epoch) {
            case .delivered(let messageID):
                if let removed = await queue.reconcileAdmitted(account, conversation, operationID: entry.operationID, messageID: messageID) {
                    for item in removed.media { try? FileManager.default.removeItem(at: item.file) }
                    let outcome = SendOutcome(messageID: messageID, state: .submitted)
                    admitted.append(outcome)
                    await media.publishEnd(account, conversation, entry.operationID, admitted: outcome)
                }
            case .failed(let errorCode):
                if await queue.reconcileFailed(account, conversation, operationID: entry.operationID, failure: SendChangedEvent.failure(for: errorCode)) {
                    await media.publishEnd(account, conversation, entry.operationID, admitted: nil)
                }
            case .pending, .unavailable:
                break
            }
        }
        return admitted
    }
    public func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome] {
        // A delete for everyone that did not go through is tried again as a delete.
        if await queue.retryDeletion(account, conversation, operationID: operationID) {
            await finishDeletes(account: account, conversation: conversation)
            return []
        }
        // Sending again needs a new key while the request may have been sent: the new-key rule first.
        if let entry = await queue.newKeyCandidate(account, conversation, operationID: operationID) {
            guard let epoch = await media.openEpoch(account), await decideNewKey(account: account, conversation: conversation, entry: entry, epoch: epoch) else { return [] }
        }
        await requeueLocked(account: account, conversation: conversation, operationID: operationID)
        return await flushOutbox(account: account, conversation: conversation)
    }
    /// Send again, Retry and the unlock-pass continuation: the new key is minted (or the entry put
    /// back) holding the old key's lock, from what is stored once the lock is held, so a delete for
    /// everyone confirmed meanwhile either stored its intent first (nothing is minted) or follows the
    /// send to its new key (rule K0-3).
    private func requeueLocked(account: String, conversation: String, operationID: String) async {
        await media.beginEntryRun(account, operationID: operationID)
        await queue.requeue(account, conversation, operationID: operationID)
        await media.endEntryRun(account, operationID: operationID)
    }
    /// The new-key rule for a "Send again" or Retry: true when a prepare read `fenced` after the
    /// phone's cancel (the proof is sealed and the send may go under a new key). Every prepare
    /// `cleaning`, or one the SDK does not know: "Sending stopped.". Unknown: nothing changes, and
    /// it runs again at the next open or connection.
    private func decideNewKey(account: String, conversation: String, entry: OutboxEntry, epoch: UInt64) async -> Bool {
        let decision = await media.decideNewKey(account, operationID: entry.operationID, prepares: entry.prepareIDs, epoch: epoch)
        await recordGenerations(account: account, conversation: conversation, entry: entry, epoch: epoch)
        // The gate right before the sealed write; the outbox also refuses a sealed account.
        guard await media.isOpen(account, epoch) else { return false }
        switch decision {
        case .fenced: return (try? await queue.sealFencedProof(account, conversation, operationID: entry.operationID)) != nil
        case .stay:
            try? await queue.stop(account, conversation, operationID: entry.operationID)
            await media.publishEnd(account, conversation, entry.operationID, admitted: nil)
            return false
        case .unknown:
            await queue.markNewKeyPending(account, operationID: entry.operationID)
            return false
        }
    }
    /// Stores the generations the SDK last reported for the entry's prepares (for the purge).
    private func recordGenerations(account: String, conversation: String, entry: OutboxEntry, epoch: UInt64) async {
        let generations = await media.reportedGenerations(entry.prepareIDs)
        guard !generations.isEmpty, await media.isOpen(account, epoch) else { return }
        try? await queue.updateGenerations(account, conversation, operationID: entry.operationID, generations)
    }
    /// "Send again" taps whose new-key rule could not decide run again (the unlock pass, a connection).
    private func runPendingNewKeys(account: String, epoch: UInt64) async {
        for (conversation, entry) in await queue.pendingNewKeys(account) where await media.isOpen(account, epoch) {
            guard await decideNewKey(account: account, conversation: conversation, entry: entry, epoch: epoch) else { continue }
            await requeueLocked(account: account, conversation: conversation, operationID: entry.operationID)
            _ = await flushOutbox(account: account, conversation: conversation)
        }
    }
    /// Discards an entry that was never issued (a cancelled or failed send), under its lock; a send
    /// still stopping cancels its own prepares once it has stopped.
    public func discardOutbox(account: String, conversation: String, operationID: String) async -> Bool {
        await media.beginEntryRun(account, operationID: operationID)
        let removed = await queue.discard(account, conversation, operationID: operationID)
        await media.endEntryRun(account, operationID: operationID)
        guard let entry = removed else { return false }
        for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
        return true
    }
    public func reconcileOutbox(account: String, conversation: String, delivered: [MessageRecord], excludedByOperation: [String: Set<String>]) async -> [OutboxEntry] {
        _ = await queue.reconcileText(account, conversation, delivered: delivered, excludedByOperation: excludedByOperation)
        return await outbox(account: account, conversation: conversation)
    }
    /// The local cancel sequence: the running send is told to stop and the entry's lock is taken in
    /// one step; under the lock the entry is read again and, when it was never issued, stored as
    /// cancelled before this answers `.cancelled` (the row reads "Cancelled" only then). The running
    /// send stops at its next checkpoint and cancels every prepare it began under the same lock. An
    /// entry the commit point stored first answers `.tooLate`: its Cancel is a delete for everyone.
    /// A Cancel that finds its key replaced by a mint follows the send to the new key (rule K0-3):
    /// the same sequence under that key's lock too (always the old key first).
    public func cancelOutbox(account: String, conversation: String, operationID: String) async -> OutboxCancel {
        _ = await media.beginLocalCancel(account, operationID: operationID)
        var mark = await queue.markCancelled(account, conversation, operationID: operationID)
        if mark == .unknown, await queue.entry(account, conversation, operationID: operationID) == nil, let next = await queue.mintedKey(account, operationID: operationID) {
            _ = await media.beginLocalCancel(account, operationID: next)
            mark = await queue.markCancelled(account, conversation, operationID: next)
            await media.endEntryRun(account, operationID: next)
        }
        await media.endEntryRun(account, operationID: operationID)
        switch mark {
        case .stored, .notStored: return .cancelled
        case .issued: return .tooLate
        case .unknown: return .unknown
        }
    }
    public func sendProgress(account: String, conversation: String) async -> AsyncStream<MediaSendProgress> {
        await ensureSendChangedFeed()
        await media.follow { [updates] in await updates.transferEvents() }
        return await media.progressUpdates(account: account, conversation: conversation)
    }
    /// Applies one `attachment.transfer.changed` body, as the subscription feed does.
    func transferChanged(_ body: JSONValue) async { await media.transferChanged(body) }
    /// Applies one `conversation.send.changed` event, as the subscription feed does.
    func sendChanged(account: String, event: SendChangedEvent) async {
        await Self.applySendChanged(account: account, event: event, queue: queue, media: media)
    }
    /// Starts reading `conversation.send.changed` events from the shared update hub once per repository.
    private func ensureSendChangedFeed() async {
        await sendFeed.start { [updates, queue, media] in
            for await update in await updates.sendChangedUpdates() {
                guard !Task.isCancelled else { break }
                guard let account = update.account else { continue }
                await Self.applySendChanged(account: account, event: update.event, queue: queue, media: media)
            }
        }
    }
    private static func applySendChanged(account: String, event: SendChangedEvent, queue: ChatOutbox, media: ChatMediaEngine) async {
        await media.sendChanged(account: account, event: event)
        switch await queue.applySendChanged(account, event: event) {
        case .none:
            break
        case .settled(let operationID, let outcome):
            await media.publishEnd(account, event.conversationID, operationID, admitted: outcome)
        case .failed(let operationID):
            await media.publishEnd(account, event.conversationID, operationID, admitted: nil)
        case .triggerDeletes:
            await finishDeletes(account: account, conversation: event.conversationID, queue: queue, media: media)
        }
    }
    public func setOutboxPaused(account: String, conversation: String, operationID: String, paused: Bool) async -> OutboxEntry? {
        guard let entry = await queue.setPaused(account, conversation, operationID: operationID, paused: paused) else { return nil }
        let inFlight = await media.setPaused(account, operationID: operationID, paused: paused)
        // A paused send that was not uploading here (relaunch, unlock) goes back into the queue.
        if !paused, !inFlight, entry.state == .queued { _ = await flushOutbox(account: account, conversation: conversation) }
        return entry
    }
    public func deleteSendingOutbox(account: String, conversation: String, operationID: String) async -> Bool {
        // The person's action goes through the gate too: nothing for an account that is not open.
        guard await media.openEpoch(account) != nil else { return false }
        // A0 under the entry's lock: the intent is stored before any core call; a write that does not
        // complete changes nothing and calls nothing, and the confirm can be repeated.
        await media.beginEntryRun(account, operationID: operationID)
        // Rule K0-3: once it holds the lock it reads the entry again. When a mint gave the send a new
        // key meanwhile, the delete follows it under that key's lock too (always the old key first).
        var held = [operationID]
        var target = operationID
        while held.count < 4, await queue.entry(account, conversation, operationID: target) == nil, let next = await queue.mintedKey(account, operationID: target) {
            await media.beginEntryRun(account, operationID: next)
            held.append(next); target = next
        }
        let release = { [media, held] in for key in held.reversed() { await media.endEntryRun(account, operationID: key) } }
        if target != operationID, let minted = await queue.entry(account, conversation, operationID: target), !minted.mayHaveBeenIssued, !minted.deleting {
            // The new key was never issued: the local cancel sequence. Its running preparation is told
            // to stop and the cancelled mark is stored before this answers; the send stops at its next
            // checkpoint and cancels the prepares it began, and its commit point refuses it.
            _ = await media.requestCancel(account, operationID: target)
            let mark = await queue.markCancelled(account, conversation, operationID: target)
            await release()
            await media.publishEnd(account, conversation, target, admitted: nil)
            return mark == .stored || mark == .notStored
        }
        let marked: OutboxEntry?
        do { marked = try await queue.markDeleting(account, conversation, operationID: target) } catch {
            await release()
            return false
        }
        if marked != nil { await media.markDeleteRequested(account, operationID: target) }
        await release()
        guard let entry = marked else {
            // Admitted moments before the request: delete the message its own call returned.
            guard let message = await queue.admittedMessage(account, operationID: target) else { return false }
            let result = await media.deleteAdmitted(account, conversation: conversation, operationID: target, message: message)
            guard case .deleted(_, let pending) = result else { return false }
            if pending { await queue.addRevoke(account, message: message) }
            return true
        }
        // The intent is stored: the open chat reads the outbox again and shows the delete running.
        await media.publishEnd(account, conversation, target, admitted: nil)
        // The intent is sealed: no `conversation.send` of this send is issued any more except the
        // delete's own replay. The staged files are not needed for the delete (the SDK holds what it
        // uploaded): they go now, whatever the delete's outcome.
        for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
        // Still preparing here: the preparation stops before its message is issued and seals the
        // prepares it began; the flush then hands the entry to the delete.
        if await media.requestCancel(account, operationID: target) { return true }
        // Otherwise the delete runs now, whether or not the send's own call is still open.
        await finishDeletes(account: account, conversation: conversation)
        return true
    }
    public func removeOutboxLocally(account: String, conversation: String, operationID: String) async -> Bool {
        await removeOutboxLocally(account: account, conversation: conversation, operationID: operationID, beforeHide: {})
    }
    /// `beforeHide` runs between the removal and the scope-local delete (tests place a lock there).
    func removeOutboxLocally(account: String, conversation: String, operationID: String, beforeHide: @Sendable () async -> Void) async -> Bool {
        // The epoch of the tap: a lock after it sends nothing for the account.
        guard let epoch = await media.openEpoch(account) else { return false }
        // Under the entry's lock, so it never runs inside another cancel sequence of the same send.
        await media.beginEntryRun(account, operationID: operationID)
        guard let entry = await queue.removeStoppedDeletion(account, conversation, operationID: operationID) else {
            await media.endEntryRun(account, operationID: operationID)
            return false
        }
        for item in entry.media { try? FileManager.default.removeItem(at: item.file) }
        // The message is known: hide it on this device the way "Delete from my devices" does, with
        // the scope-local delete (never scope everyone, never a prepare call), gated right before it.
        if let message = entry.deleteMessage {
            await beforeHide()
            await media.hideLocally(account, conversation: conversation, message: message, operationID: operationID, epoch: epoch)
        }
        await media.endEntryRun(account, operationID: operationID)
        await media.publishEnd(account, conversation, operationID, admitted: nil)
        return true
    }
    /// Runs the conversation's deletes for everyone that are not running; the chat showing the
    /// conversation hears each end and reads its outbox again.
    private func finishDeletes(account: String, conversation: String) async {
        await Self.finishDeletes(account: account, conversation: conversation, queue: queue, media: media)
    }
    private static func finishDeletes(account: String, conversation: String, queue: ChatOutbox, media: ChatMediaEngine) async {
        for entry in await queue.claimDeletions(account, conversation) {
            await finishDelete(account: account, conversation: conversation, entry: entry, queue: queue, media: media)
            await media.publishEnd(account, conversation, entry.operationID, admitted: nil)
        }
    }
    /// One run of the delete for everyone of an unfinished send (`ChatMediaEngine.resolveDelete`).
    /// Nothing runs while the account is not open; the delete then goes on at the next unlock.
    private static func finishDelete(account: String, conversation: String, entry: OutboxEntry, queue: ChatOutbox, media: ChatMediaEngine) async {
        guard let epoch = await media.openEpoch(account) else {
            return await queue.finishDeletion(account, conversation, operationID: entry.operationID, result: .waiting)
        }
        let request = ChatMediaEngine.DeleteRequest(account: account, conversation: conversation, prepares: entry.prepareIDs, body: entry.sendBody,
                                                    operationID: entry.operationID, message: entry.deleteMessage)
        let result = await media.resolveDelete(request, epoch: epoch) { [queue] message in
            await queue.recordDeleteMessage(account, conversation, operationID: entry.operationID, message: message)
        }
        let generations = await media.reportedGenerations(entry.prepareIDs)
        if !generations.isEmpty, await media.isOpen(account, epoch) {
            try? await queue.updateGenerations(account, conversation, operationID: entry.operationID, generations)
        }
        if case .deleted(let message, revokePending: true) = result, await media.openEpoch(account) == epoch { await queue.addRevoke(account, message: message) }
        if result != .waiting { await media.forgetDelete(account, operationID: entry.operationID) }
        await queue.finishDeletion(account, conversation, operationID: entry.operationID, result: result)
    }
    /// Unlock, and every return to the foreground. The account opens in the media engine; the first
    /// call for an opening runs the unlock pass once, in this order: messages learned while sealed
    /// are applied, pending revokes are retried, `attachment.transfer.list` is read once, uploads the
    /// SDK left paused for sends the user did not pause are resumed (a lock drains and pauses them;
    /// one still registered would refuse the replay), deletes for everyone go on, queued sends are
    /// replayed with their keys (a replay the SDK starts paused is resumed too), and old staged files
    /// are swept. Every step stops when the account locks meanwhile. A later call for the same opening
    /// (a return to the foreground) replays queued sends only.
    public func resumeAfterUnlock(account: String) async -> [SendOutcome] {
        guard let epoch = await openForUnlock(account: account) else { return [] }
        return await continueUnlock(account: account, epoch: epoch)
    }
    /// The account opens in the media engine and in the outbox (the only path that opens a sealed
    /// outbox again).
    public func openForUnlock(account: String) async -> UInt64? {
        let epoch = await media.openAccount(account)
        await queue.open(account)
        return epoch
    }
    public func continueUnlock(account: String, epoch: UInt64) async -> [SendOutcome] {
        var admitted: [SendOutcome] = []
        guard await media.isOpen(account, epoch) else { return [] }
        await ensureSendChangedFeed()
        guard await media.claimUnlockPass(account, epoch) else {
            await runPendingNewKeys(account: account, epoch: epoch)
            for conversation in await queue.flushOrReconcileConversations(account) where await media.isOpen(account, epoch) { admitted += await flushOutbox(account: account, conversation: conversation) }
            return admitted
        }
        await queue.applyDeferred(account)
        guard await media.isOpen(account, epoch) else { return admitted }
        await media.applyDeferredHides(account, epoch: epoch)
        await retryRevokes(account, epoch: epoch)
        await media.refreshListed(account, epoch: epoch)
        let pendingSends = await media.pendingSends(account, epoch: epoch)
        let livePendingOps = Set(pendingSends.filter(\.live).map(\.operationID))
        let pausedPendingPrepares = Set(pendingSends.filter(\.drainPaused).flatMap(\.prepareIDs))
        let allEntries = await queue.allEntriesByConversation(account)
        for (conversation, entry) in allEntries where !entry.deleting && (entry.mayHaveBeenIssued || entry.admittedPending) && !livePendingOps.contains(entry.operationID) {
            guard await media.isOpen(account, epoch) else { return admitted }
            switch await media.sendStatus(account: account, operationID: entry.operationID, epoch: epoch) {
            case .delivered(let messageID):
                if let removed = await queue.reconcileAdmitted(account, conversation, operationID: entry.operationID, messageID: messageID) {
                    for item in removed.media { try? FileManager.default.removeItem(at: item.file) }
                    let outcome = SendOutcome(messageID: messageID, state: .submitted)
                    admitted.append(outcome)
                    await media.publishEnd(account, conversation, entry.operationID, admitted: outcome)
                }
            case .failed(let errorCode):
                if await queue.reconcileFailed(account, conversation, operationID: entry.operationID, failure: SendChangedEvent.failure(for: errorCode)) {
                    await media.publishEnd(account, conversation, entry.operationID, admitted: nil)
                }
            case .pending(let phase) where entry.admittedPending && phase != "uncommitted":
                await queue.markAdmittedPending(account, conversation, operationID: entry.operationID, clientMessageID: entry.clientMessageID)
            case .pending, .unavailable:
                break
            }
        }
        let automaticSet = Set(await queue.allEntries(account).filter { !$0.media.isEmpty && !$0.paused && !$0.deleting }.flatMap(\.prepareIDs))
            .union(pausedPendingPrepares)
        await media.resumeListedPauses(account, prepares: Array(automaticSet), epoch: epoch) { [queue] prepare in
            await queue.allEntries(account).contains { $0.paused && $0.prepareIDs.contains(prepare) }
        }
        for conversation in await queue.deletionConversations(account) where await media.isOpen(account, epoch) { await finishDeletes(account: account, conversation: conversation) }
        await runPendingNewKeys(account: account, epoch: epoch)
        for conversation in await queue.pendingConversations(account) where await media.isOpen(account, epoch) { admitted += await flushOutbox(account: account, conversation: conversation) }
        guard await media.isOpen(account, epoch) else { return admitted }
        media.store.sweepOutbox(account, keeping: Set(await queue.allEntries(account).flatMap { $0.media.map(\.file.lastPathComponent) }))
        return admitted
    }
    /// The media engine closes the account at once (resumes, checks after a replay, waiting sends and
    /// running deletes stop at their next step) and calls nothing for it until unlock.
    public func sealForLock(account: String) async {
        await media.closeAccount(account)
        await queue.seal(account)
    }
    /// The app lock: every account open in the media engine, and every account whose decoded outbox
    /// is in memory, is closed and sealed. Each opens again only through its own unlock pass.
    public func sealAllForLock() async {
        let accounts = Set(await media.openAccounts()).union(await queue.loadedAccounts()).sorted()
        // Every account closes in the engine first, so no step of any of them runs while the
        // outboxes are written and dropped.
        for account in accounts { await media.closeAccount(account) }
        for account in accounts { await queue.seal(account) }
    }
    public func purgeMedia(account: String) async {
        let entries = await queue.purgeMedia(account)
        // A delete that stopped already cancelled its prepares; cancelling them again is not needed.
        let prepares = entries.filter { !$0.deleteNotDone }.flatMap { entry in
            entry.prepareGenerations.count == entry.prepareIDs.count ? Array(zip(entry.prepareIDs, entry.prepareGenerations)).map { (id: $0.0, generation: $0.1) } : []
        }
        await media.purge(account, prepares: prepares)
        for entry in entries { for item in entry.media { try? FileManager.default.removeItem(at: item.file) } }
    }
    public func purgeAccount(account: String) async {
        await media.closeAccount(account)
        for entry in await queue.purge(account) { for item in entry.media { try? FileManager.default.removeItem(at: item.file) } }
        await media.cancelAll(account)
        media.store.purgeAccount(account)
        await everyoneDeletes.forget(account: account)
    }
    public func shareCopy(account: String, file: URL, name: String) async -> URL? {
        let originals = media.store.originals(account).standardizedFileURL.path
        guard file.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().path == originals else { return nil }
        let directory = media.store.share(account).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = directory.appendingPathComponent(MediaFileName.sanitized(name))
        do {
            try? FileManager.default.removeItem(at: media.store.share(account))
            try media.store.prepare(directory)
            try FileManager.default.copyItem(at: file, to: target)
            return target
        } catch { try? FileManager.default.removeItem(at: directory); return nil }
    }
    public func removeShareCopy(account: String) async { try? FileManager.default.removeItem(at: media.store.share(account)) }
    public func forward(account: String, text: String, attachments: [AttachmentRecord], to conversation: String, groupID: String?, operationID: String) async -> RepositoryResult<[SendOutcome]> {
        guard !attachments.isEmpty else { return await enqueue(account: account, conversation: conversation, text: text, operationID: operationID) }
        guard attachments.count <= MessagePage.maxAttachments, Self.identity(conversation), Self.identity(operationID) else { return .failure(.invalidInput) }
        let outbox = media.store.outbox(account)
        do { try media.store.prepare(outbox) } catch { return .failure(.localStorage) }
        var items: [MediaUpload] = []
        for attachment in attachments {
            var state = await media.state(account, attachment)
            if state == nil || state == .downloading { state = await download(account: account, attachment: attachment) }
            guard case .ready(let source)? = state else {
                for item in items { try? FileManager.default.removeItem(at: item.file) }
                return .failure(Self.forwardFailure(state ?? .idle))
            }
            let target = outbox.appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.copyItem(at: source, to: target) } catch {
                for item in items { try? FileManager.default.removeItem(at: item.file) }
                return .failure(.localStorage)
            }
            let mime = attachment.mime.flatMap { (1...256).contains($0.utf8.count) ? $0 : nil } ?? "application/octet-stream"
            // Preview and metadata come from the bytes on this device, never from what the original declared.
            items.append(MediaUpload(file: target, fileName: MediaFileName.sanitized(attachment.name), mime: mime, metadata: await MediaMetadata.forwarding(file: target, mime: mime)))
        }
        let result = await enqueueMedia(account: account, conversation: conversation, groupID: groupID, caption: text, items: items, operationID: operationID)
        if case .failure = result { for item in items { try? FileManager.default.removeItem(at: item.file) } }
        return result
    }
    private static func forwardFailure(_ state: MediaTransferState) -> AppFailure {
        switch state {
        case .expired: .typedRefusal("expired")
        case .removed: .typedRefusal("attachment_deleted")
        case .notAvailable: .typedRefusal("not_grantee")
        case .failed(let failure, _): failure
        default: .outcomeUnknown
        }
    }
    /// Revokes that failed earlier (offline, unknown outcome) are sent again, oldest first.
    private func retryRevokes(_ account: String, epoch: UInt64) async {
        for message in await queue.revokes(account) {
            guard case .success = await media.revoke(account, message: message, epoch: epoch) else { return }
            await queue.removeRevoke(account, message: message)
        }
    }
    public func agentAuthors(account: String) async -> Set<String> {
        guard let rows = try? ProxyGateway.rows(try await gateway.call(.contactList, account: account), "contacts") else { return [] }
        var authors = Set<String>()
        for row in rows.prefix(50_000) where PrincipalClassification(sdk: row["verified_classification"]).isAIAgent {
            if let principal = row["principal_id"]?.string { authors.insert(principal) }
            if let root = row["root_commitment"]?.string { authors.insert(root) }
        }
        return authors
    }
    public func markRead(account: String, conversation: String, message: String) async -> RepositoryResult<Void> {
        guard Self.identity(conversation), Self.identity(message) else { return .failure(.invalidInput) }
        do {
            let reader = try await devices.device(account: account) { [gateway] in try ProxyGateway.text(try await gateway.call(.accountStatus, account: account), "device_id") }
            let body = try await gateway.call(.messageReceiptRead, account: account, body: .object(["conversation_id": .string(conversation), "message_id": .string(message), "reader_id": .string(reader)]))
            guard body["conversation_id"] == .string(conversation) else { throw AppFailure.invalidData }
            EventDiagnostics.note("message.receipt.read ok scope=\(body["scope"]?.string ?? "-")")
            return .success(())
        } catch {
            EventDiagnostics.failed("message.receipt.read", error)
            return .failure(AppFailure.map(error))
        }
    }
    public func setTyping(account: String, conversation: String, isGroup: Bool, active: Bool) async -> RepositoryResult<Void> {
        guard Self.identity(conversation) else { return .failure(.invalidInput) }
        let operation = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        do {
            if active, !isGroup { try await focus(account: account, conversation: .string(conversation)) }
            let send: JSONValue = .object(["conversationId": .string(conversation), "operationId": .string(Data(operation.utf8).base64EncodedString()), "content": .object(["typing": .object(["active": .bool(active)])])])
            _ = try await gateway.call(.messageSubmit, account: account, body: .object(["requestId": .string(operation), "accountId": .string(account), "send": send]), operationID: operation)
            if !active, !isGroup { try await focus(account: account, conversation: .null) }
            return .success(())
        } catch { return .failure(AppFailure.map(error)) }
    }
    /// `message.focus`, which the core refuses for a group with the typed reason `unsupported_for_group`. That refusal
    /// only means the conversation has no typing focus, so it is dropped silently; any other failure is thrown.
    private func focus(account: String, conversation: JSONValue) async throws {
        do { _ = try await gateway.call(.messageFocus, account: account, body: .object(["conversation_id": conversation])) }
        catch let failure as CoreFailure where failure.reason == "unsupported_for_group" || failure.reasonCode == "unsupported_for_group" { return }
    }
    public func details(account: String, conversation: String, peerAnchor: String?) async -> RepositoryResult<ChatDetails> {
        guard Self.identity(conversation) else { return .failure(.invalidInput) }
        do {
            var row: JSONValue?
            var cursor: String?
            for _ in 0..<Self.directoryPages {
                var body: [String: JSONValue] = ["limit": .number(100)]
                if let cursor { body["cursor"] = .string(cursor) }
                let page = try await gateway.call(.conversationDirectory, account: account, body: .object(body))
                row = try ProxyGateway.rows(page, "conversations").first { $0["id"] == .string(conversation) }
                guard row == nil, let next = page["next_cursor"]?.string, !next.isEmpty else { break }
                cursor = next
            }
            var principal: String? = row.flatMap(NativeConversationsRepository.peer)
            var name: String? = row?["peer_display_name"]?.string.flatMap { $0.isEmpty || $0.utf8.count > 1024 ? nil : $0 }
            if principal == nil || name == nil {
                if let contactsBody = try? await gateway.call(.contactList, account: account),
                   let contacts = try? ProxyGateway.rows(contactsBody, "contacts") {
                    var matched: JSONValue?
                    if let peerAnchor, !peerAnchor.isEmpty {
                        matched = contacts.first(where: { $0["root_commitment"] == .string(peerAnchor) || $0["principal_id"] == .string(peerAnchor) })
                    }
                    if matched == nil, let principal {
                        matched = contacts.first(where: { $0["principal_id"] == .string(principal) || $0["root_commitment"] == .string(principal) })
                    }
                    if matched == nil, conversation.hasPrefix("dm:"),
                       let status = try? await gateway.call(.accountStatus, account: account),
                       let own = status["principal_commitment"]?.string {
                        matched = contacts.first(where: { contact in
                            if let root = contact["root_commitment"]?.string, DirectConversationID.derive(own, root) == conversation { return true }
                            if let pid = contact["principal_id"]?.string, DirectConversationID.derive(own, pid) == conversation { return true }
                            return false
                        })
                    }
                    if let contact = matched {
                        if let pid = try? ProxyGateway.text(contact, "principal_id") { principal = pid }
                        if let display = contact["display_name"]?.string, !display.isEmpty, display.utf8.count <= 1024 {
                            name = display
                        }
                    }
                }
            }
            return .success(ChatDetails(muted: row?["muted"]?.bool, muteUntil: row.flatMap { ProxyGateway.integer($0["mute_until"]) }, peerPrincipal: principal, peerName: name))
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func setMuted(account: String, conversation: String, muted: Bool, operationID: String) async -> RepositoryResult<Bool> {
        guard Self.identity(conversation), Self.identity(operationID) else { return .failure(.invalidInput) }
        do {
            let body: JSONValue = muted ? .object(["conversation_id": .string(conversation)]) : .object(["conversation_id": .string(conversation), "unmute": .bool(true)])
            let result = try await gateway.call(.conversationMute, account: account, body: body, operationID: operationID)
            guard result["conversation_id"] == .string(conversation) else { throw AppFailure.outcomeUnknown }
            let until = ProxyGateway.integer(result["mute_until"])
            return .success(until.map { $0 > Int64(Date().timeIntervalSince1970) } ?? false)
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func mediaState(account: String, attachment: AttachmentRecord) async -> MediaTransferState? { await media.state(account, attachment) }
    public func download(account: String, attachment: AttachmentRecord) async -> MediaTransferState {
        guard Self.identity(attachment.messageID), (0..<MessagePage.maxAttachments).contains(attachment.index) else { return .failed(.invalidInput, retryable: false) }
        return await MediaBackgroundTransfer.run(background, name: "ramflux.media.download") { await media.download(account, attachment) }
    }
    public func cancelDownload(account: String, attachment: AttachmentRecord) async { await media.cancel(account, attachment) }
    public func mediaOutbox(account: String) async -> URL? {
        // Purged (sign-out, removal): nothing recreates the account's media folders until it opens again.
        guard await media.mayStore(account) else { return nil }
        let directory = media.store.outbox(account)
        return (try? media.store.prepare(directory)) == nil ? nil : directory
    }
    public func revokeMedia(account: String, message: String) async -> RepositoryResult<Void> {
        guard Self.identity(message) else { return .failure(.invalidInput) }
        await queue.addRevoke(account, message: message)
        let result = await media.revoke(account, message: message)
        if case .success = result { await queue.removeRevoke(account, message: message) }
        // Still retiring on the relay: the revoke is kept and sent again at the next open.
        if case .failure(.typedRefusal(let code)) = result, code == ChatMediaEngine.retirementPending { return .success(()) }
        return result
    }
    public func purgeAccountMedia(account: String) async { await media.cancelAll(account); media.store.purgeOriginals(account) }
    public func mediaUsage(account: String) async -> MediaUsage { media.store.usage(account) }
    public func mediaUsage(account: String, conversation: String) async -> Int64 { media.store.usage(account, conversation: conversation) }
    public func purgeConversationMedia(account: String, conversation: String) async {
        guard Self.identity(conversation) else { return }
        await media.cancelAll(account)
        media.store.purgeConversation(account, conversation: conversation)
    }
    /// Erased rows lose their local media at once (erase for everyone, local delete, expiry).
    private func purgeErased(_ account: String, _ records: [MessageRecord]) {
        for record in records where record.kind == .deleted { media.store.purge(account, message: record.id) }
    }
    public func draft(account: String, conversation: String) async -> String { await queue.draft(account, conversation) }
    public func saveDraft(account: String, conversation: String, text: String) async {
        guard text.utf8.count <= 65_536, Self.identity(conversation) else { return }
        await queue.saveDraft(account, conversation, text: text)
    }
    public func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void> {
        await mutate(.conversationEdit, account: account, conversation: conversation, message: message, operationID: operationID, text: text, extra: ["expected_revision": .number(Double(max(expectedRevision, 0)))], states: ["submitted"])
    }
    public func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void> {
        await mutate(.conversationReply, account: account, conversation: conversation, message: message, operationID: operationID, text: text, extra: [:], states: ["submitted"])
    }
    public func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void> {
        guard ReactionToken.valid(token) else { return .failure(.invalidInput) }
        var extra: [String: JSONValue] = ["token": .string(token)]
        if remove { extra["remove"] = .bool(true) }
        return await mutate(.conversationReact, account: account, conversation: conversation, message: message, operationID: operationID, text: nil, extra: extra, states: ["submitted"])
    }
    public func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void> {
        let result = await mutate(.conversationDelete, account: account, conversation: conversation, message: message, operationID: operationID, text: nil, extra: ["scope": .string(scope.rawValue)], states: ["submitted", "local"])
        if scope == .everyone, case .success = result { await everyoneDeletes.remember(Self.scope(account, conversation), .init(message: message, operationID: operationID)) }
        return result
    }
    public func historyErasures(account: String, conversation: String) async -> AsyncStream<HistoryEraseUpdate> {
        let events = await updates.historyEraseEvents()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let task = Task {
                for await body in events { if let update = HistoryEraseUpdate.parse(body), update.conversationID == conversation { continuation.yield(update) } }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func retryHistoryErase(account: String, conversation: String) async -> RepositoryResult<Void> {
        guard let entry = await everyoneDeletes.entry(Self.scope(account, conversation)) else { return .failure(.unsupported) }
        // The same delete under its own key: the message stays deleted and the SDK asks PRX to erase again.
        do {
            _ = try await gateway.call(.conversationDelete, account: account, body: .object(["conversation_id": .string(conversation), "message_id": .string(entry.message), "scope": .string(MessageDeleteScope.everyone.rawValue)]), operationID: entry.operationID)
            return .success(())
        } catch { return .failure(AppFailure.map(error)) }
    }
    public func notifyHistoryErased() async { await HistoryErasedNotification.post() }
    public func flushPendingOutbox(account: String) async -> [SendOutcome] {
        var admitted: [SendOutcome] = []
        for conversation in await queue.flushOrReconcileConversations(account) {
            admitted += await flushOutbox(account: account, conversation: conversation)
        }
        return admitted
    }
    public func observe(account: String) async -> RepositoryObservation {
        await ensureSendChangedFeed()
        return await updates.observe(account: account, filter: ObservationFilter(domains: [.messages, .conversations, .cards, .tasks, .contacts, .avatars, .account]))
    }
    public func observe(account: String, conversation: String) async -> RepositoryObservation {
        await ensureSendChangedFeed()
        return await updates.observe(account: account, filter: ObservationFilter(domains: [.messages, .conversations, .cards, .tasks, .contacts, .avatars, .account], conversationID: conversation))
    }
    public func typing(account: String, conversation: String) async -> AsyncStream<TypingEvent> {
        guard let transients else { return AsyncStream { $0.finish() } }
        let frames = await transients.transients(account: account)
        return AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task {
                for await body in frames {
                    if let event = TypingEvent.parse(body), event.conversationID == conversation { continuation.yield(event) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func mutate(_ operation: SDKOperation, account: String, conversation: String, message: String, operationID: String, text: String?, extra: [String: JSONValue], states: Set<String>) async -> RepositoryResult<Void> {
        guard Self.identity(conversation), Self.identity(message), Self.identity(operationID) else { return .failure(.invalidInput) }
        if await queue.isUnsealedIdentifier(account, conversation, id: message) { return .failure(.invalidInput) }
        if let text, !Self.usableText(text) { return .failure(.invalidInput) }
        var body: [String: JSONValue] = ["conversation_id": .string(conversation), "message_id": .string(message)]
        if let text { body["text"] = .string(text) }
        for (key, value) in extra { body[key] = value }
        let attempt = ChatMutationKey(kind: Self.kind(operation), message: message, text: text ?? "", token: extra["token"]?.string ?? "", remove: extra["remove"] == .bool(true), scope: extra["scope"]?.string ?? "")
        let request = body
        return await mutations.run(scope: Self.mutationScope(account, conversation), arguments: attempt, operationID: operationID) { [gateway] in
            do {
                let result = try await gateway.call(operation, account: account, body: .object(request), operationID: operationID)
                guard result["conversation_id"] == .string(conversation), let state = result["delivery_state"]?.string else { throw AppFailure.outcomeUnknown }
                let target = result["target_message_id"]?.string ?? result["message_id"]?.string
                guard target == message else { throw AppFailure.outcomeUnknown }
                if state == "failed" { throw Self.partial(result) ? AppFailure.outcomeUnknown : AppFailure.failed }
                guard states.contains(state) else { throw AppFailure.outcomeUnknown }
                return .success(())
            } catch { return .failure(AppFailure.map(error)) }
        }
    }
    static let pageSize = 50
    static let directoryPages = 100
    private static func scope(_ account: String, _ conversation: String) -> String { account + "\u{0}" + conversation }
    static func outcome(_ body: JSONValue, conversation: String) throws -> SendOutcome {
        guard body["conversation_id"] == .string(conversation),
              let state = body["delivery_state"]?.string.flatMap(SendOutcome.State.init(rawValue:)) else {
            throw AppFailure.outcomeUnknown
        }
        let message = optionalToken(body["message_id"], maxBytes: 65_536)
        let clientMessageID = optionalToken(body["client_message_id"], maxBytes: 256)
        let reason = optionalToken(body["reason"], maxBytes: 256)
        let errorCode = errorCode(from: body)
        switch state {
        case .submitted:
            guard let message else { throw AppFailure.outcomeUnknown }
            return SendOutcome(messageID: message, state: .submitted, clientMessageID: clientMessageID, reason: reason, errorCode: errorCode)
        case .pending:
            return SendOutcome(messageID: message, state: .pending, clientMessageID: clientMessageID, reason: reason, errorCode: errorCode)
        case .failed:
            return SendOutcome(messageID: message, state: .failed, clientMessageID: clientMessageID, reason: reason, errorCode: errorCode)
        }
    }
    static func optionalToken(_ value: JSONValue?, maxBytes: Int) -> String? {
        guard let text = value?.string, !text.isEmpty, text.utf8.count <= maxBytes else { return nil }
        return text
    }
    static func errorCode(from body: JSONValue) -> String? {
        if let top = optionalToken(body["error_code"], maxBytes: 256) { return top }
        if case .array(let deliveries) = body["deliveries"] {
            for row in deliveries.prefix(256) {
                if let code = optionalToken(row["error_code"], maxBytes: 256) { return code }
            }
        }
        return nil
    }
    private static func mutationScope(_ account: String, _ conversation: String) -> String { account + "\u{0}" + conversation + "\u{0}" + "mutation" }
    private static func kind(_ operation: SDKOperation) -> ChatMutationKey.Kind {
        switch operation {
        case .conversationEdit: .edit
        case .conversationReply: .reply
        case .conversationReact: .react
        default: .deletion
        }
    }
    /// A failed delivery that already reached one recipient must stay retryable on the same key.
    private static func partial(_ result: JSONValue) -> Bool {
        guard case .array(let rows) = result["deliveries"] else { return false }
        let submitted = rows.contains { $0["state"] == .string("submitted") }
        let failed = rows.contains { $0["state"] == .string("failed") }
        return submitted && failed
    }
    private static func usableText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 65_536
    }
    private static func identity(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 256 }
}
public struct UnavailableChatRepository: ChatRepository {
    public init() {}
    public func unavailable(_ capability: ChatCapability) -> AppFailure { ChatUnavailable.failure(capability) }
    public func messages(account: String, conversation: String, before: MessageCursor?) async -> RepositoryResult<MessageWindowPage> { .failure(.sdkUnavailable) }
    public func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch> { .failure(.sdkUnavailable) }
    public func send(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<SendOutcome> { .failure(.sdkUnavailable) }
    public func enqueue(account: String, conversation: String, text: String, operationID: String) async -> RepositoryResult<[SendOutcome]> { .failure(.sdkUnavailable) }
    public func edit(account: String, conversation: String, message: String, text: String, expectedRevision: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func reply(account: String, conversation: String, message: String, text: String, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func react(account: String, conversation: String, message: String, token: String, remove: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func delete(account: String, conversation: String, message: String, scope: MessageDeleteScope, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
}

/// Defaults for repositories without these capabilities: nothing queued, nothing retained, and
/// typed unavailable results instead of invented state.
public extension ChatRepository {
    func sendState(account: String, conversation: String) async -> PendingChatSend? { nil }
    func mutationState(account: String, conversation: String) async -> PendingChatMutation? { nil }
    func changes(account: String, conversation: String, after: UInt64) async -> RepositoryResult<MessageChangeBatch> { .failure(.sdkUnavailable) }
    func outbox(account: String, conversation: String) async -> [OutboxEntry] { [] }
    func flushOutbox(account: String, conversation: String) async -> [SendOutcome] { [] }
    func retryOutbox(account: String, conversation: String, operationID: String) async -> [SendOutcome] { [] }
    func discardOutbox(account: String, conversation: String, operationID: String) async -> Bool { false }
    func markRead(account: String, conversation: String, message: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func setTyping(account: String, conversation: String, isGroup: Bool, active: Bool) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    func details(account: String, conversation: String, peerAnchor: String?) async -> RepositoryResult<ChatDetails> { .failure(unavailable(.details)) }
    func setMuted(account: String, conversation: String, muted: Bool, operationID: String) async -> RepositoryResult<Bool> { .failure(unavailable(.details)) }
    func draft(account: String, conversation: String) async -> String { "" }
    func saveDraft(account: String, conversation: String, text: String) async {}
    func mediaState(account: String, attachment: AttachmentRecord) async -> MediaTransferState? { nil }
    func download(account: String, attachment: AttachmentRecord) async -> MediaTransferState { .failed(unavailable(.attachmentTransfer), retryable: false) }
    func cancelDownload(account: String, attachment: AttachmentRecord) async {}
    func mediaOutbox(account: String) async -> URL? { nil }
    func enqueueMedia(account: String, conversation: String, groupID: String?, caption: String, items: [MediaUpload], operationID: String) async -> RepositoryResult<[SendOutcome]> { .failure(unavailable(.attachmentTransfer)) }
    func revokeMedia(account: String, message: String) async -> RepositoryResult<Void> { .failure(unavailable(.attachmentTransfer)) }
    func purgeAccountMedia(account: String) async {}
    func mediaUsage(account: String, conversation: String) async -> Int64 { 0 }
    func purgeConversationMedia(account: String, conversation: String) async {}
    func resumeAfterUnlock(account: String) async -> [SendOutcome] { [] }
    func sealForLock(account: String) async {}
    func purgeMedia(account: String) async {}
    func purgeAccount(account: String) async {}
    func typing(account: String, conversation: String) async -> AsyncStream<TypingEvent> { AsyncStream { $0.finish() } }
    func shareCopy(account: String, file: URL, name: String) async -> URL? { nil }
    func removeShareCopy(account: String) async {}
    func forward(account: String, text: String, attachments: [AttachmentRecord], to conversation: String, groupID: String?, operationID: String) async -> RepositoryResult<[SendOutcome]> { .failure(unavailable(.attachmentTransfer)) }
    func mediaUsage(account: String) async -> MediaUsage { MediaUsage(originals: 0, outbox: 0) }
}
enum ChatUnavailable {
    static func failure(_ capability: ChatCapability) -> AppFailure {
        switch capability {
        case .calls: .unavailableResource("chat.unavailable.calls")
        case .details: .unavailableResource("chat.unavailable.details")
        case .attachmentTransfer: .unavailableResource("chat.unavailable.attachmentTransfer")
        }
    }
}
/// The local device id, read once per account from `account.status`.
actor OwnDeviceCache {
    private var devices: [String: String] = [:]
    func device(account: String, read: @Sendable () async throws -> String) async throws -> String {
        if let device = devices[account] { return device }
        let device = try await read(); devices[account] = device; return device
    }
}
/// Owns the single `conversation.send.changed` consumer task per `NativeChatRepository` without a retain cycle.
private actor SendChangedFeed {
    private var task: Task<Void, Never>?
    func start(_ run: @escaping @Sendable () async -> Void) {
        guard task == nil else { return }
        task = Task { await run() }
    }
    deinit { task?.cancel() }
}
