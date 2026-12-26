// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
import FeatureCards
@Observable @MainActor public final class ChatViewModel {
    /// Non-draft, non-typing timeline state observed by `ChatScreen`.
    /// Never mutated when the user types or a peer's typing indicator changes.
    public internal(set) var timelineState: ChatState
    /// Isolated observable composer draft holder.
    public let composerDraft: ChatComposerDraft
    /// Isolated observable peer/agent typing holder.
    public let typingIndicator: ChatTypingIndicator
    /// Combined snapshot of timeline, draft, and typing state for callers and tests.
    public var state: ChatState {
        get {
            var copy = timelineState
            copy.draft = composerDraft.text
            copy.peerTyping = typingIndicator.peerTyping
            copy.activeAgentTurn = typingIndicator.activeAgentTurn
            copy.stoppingAgentTurn = typingIndicator.stoppingAgentTurn
            return copy
        }
        set {
            var next = newValue
            let nextDraft = next.draft
            let nextTyping = next.peerTyping
            let nextTurn = next.activeAgentTurn
            let nextStopping = next.stoppingAgentTurn
            next.draft = ""
            next.peerTyping = false
            next.activeAgentTurn = nil
            next.stoppingAgentTurn = false
            if timelineState != next { timelineState = next }
            if composerDraft.text != nextDraft { composerDraft.text = nextDraft }
            if typingIndicator.peerTyping != nextTyping { typingIndicator.peerTyping = nextTyping }
            if typingIndicator.activeAgentTurn != nextTurn { typingIndicator.activeAgentTurn = nextTurn }
            if typingIndicator.stoppingAgentTurn != nextStopping { typingIndicator.stoppingAgentTurn = nextStopping }
        }
    }
    public let conversation: String
    let account: String
    /// The group's `group_id` for attachment preparation; nil in a direct chat.
    let groupID: String?
    let repository: any ChatRepository
    let cards: any CardsRepository
    let identityRepository: any ContactIdentityRepository
    let avatars: any AvatarRepository
    let agents: any AgentsRepository
    let emit: (ChatEvent) -> Void
    let now: @Sendable () -> Date
    /// Media steps: per-attachment imports, the trust lookup and the send pipeline.
    @ObservationIgnored var mediaTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var trust: MediaPolicy.Sender?
    @ObservationIgnored var pendingSave: (url: URL, mime: String?, fileName: String?)?
    @ObservationIgnored var pendingPreviewID: String?
    @ObservationIgnored let network: @Sendable () -> MediaPolicy.Network
    @ObservationIgnored let isNetworkOffline: @Sendable () -> Bool
    @ObservationIgnored private var window: TimelineWindow
    /// The direct peer's contact key and its identity review; nil in a group or while the peer is unknown.
    @ObservationIgnored var peerContact: String?
    @ObservationIgnored private var review: IdentityReview?
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var older: Task<Void, Never>?
    @ObservationIgnored private var mutation: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var outboxTask: Task<Void, Never>?
    @ObservationIgnored private var enqueueChainTask: Task<Void, Never>?
    @ObservationIgnored private var outboxMirrorTicket: UInt64 = 0
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored var galleryTask: Task<Void, Never>?
    @ObservationIgnored var typingTask: Task<Void, Never>?
    @ObservationIgnored var eraseTask: Task<Void, Never>?
    /// The latest erase state of each PRX target of this conversation (nil key: a target PRX could not name).
    @ObservationIgnored var eraseTargets: [String: HistoryEraseUpdate.State] = [:]
    @ObservationIgnored var cardsTask: Task<Void, Never>?
    @ObservationIgnored var cardsPending = false
    /// The host's colour scheme and locale that the cards are drawn in.
    @ObservationIgnored var cardDark = false
    @ObservationIgnored var cardLocale = Locale.current.identifier(.bcp47)
    /// Host events sent per card and not yet answered; a card is busy while any is in flight.
    @ObservationIgnored var cardEventsInFlight: [String: Int] = [:]
    /// Cards whose session is being opened again after a tap.
    @ObservationIgnored var cardsOpening: Set<String> = []
    @ObservationIgnored var typingExpiry: Task<Void, Never>?
    @ObservationIgnored var typingPeers: [String: Int64] = [:]
    @ObservationIgnored var galleryCursor: MessageCursor?
    @ObservationIgnored var sideTasks: [Task<Void, Never>] = []
    @ObservationIgnored var epoch: UInt64 = 0
    /// Short optimistic reaction hold per `(normalizedMessageID + NUL + token)` so an immediate
    /// pre-commit `message.read` after `conversation.react` does not wipe an optimistic toggle.
    struct PendingDmReaction {
        let messageID: String
        let token: String
        let remove: Bool
        let baselineCount: Int
        let baselineMine: Bool
        let expiresAt: ContinuousClock.Instant
    }
    @ObservationIgnored private var pendingDmReactions: [String: PendingDmReaction] = [:]
    @ObservationIgnored private var readID: UInt64 = 0
    @ObservationIgnored private var watchID: UInt64 = 0
    @ObservationIgnored private var pendingRefresh = false
    /// A page read or change follow is in flight; invalidations arriving meanwhile are coalesced.
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastMarked: (id: String, order: MessageOrder)?
    @ObservationIgnored private var pendingMark: (id: String, order: MessageOrder)?
    @ObservationIgnored private var markReadTask: Task<Void, Never>?
    @ObservationIgnored private var typingSentAt: Date?
    /// Normalized message ids already present in the timeline when each outbox send was queued, so a pre-existing
    /// identical message never reconciles a newer send of the same text.
    @ObservationIgnored var baselineBeforeOutbox: [String: Set<String>] = [:]
    /// Authoritative unprojected outbox entries (repository queue + locally queued bursts not yet persisted in the actor).
    @ObservationIgnored var rawOutbox: [OutboxEntry] = []
    /// Optimistic entries queued on `@MainActor` whose async `repository.enqueue` / `enqueueMedia` call is still entering the actor.
    @ObservationIgnored var pendingLocalOutbox: [OutboxEntry] = []
    /// Settled outbox entries held briefly on `@MainActor` between `conversation.send.changed` (`.submitted(wireID)`) and
    /// `message.read` projecting `wireID` into `timelineState.messages`, preventing momentary 0-bubble flicker.
    struct SettlingOutboxEntry {
        var entry: OutboxEntry
        var wireID: String
        var recordedReadID: UInt64
        var misses: Int
        var order: Int
    }
    @ObservationIgnored var settlingOutbox: [String: SettlingOutboxEntry] = [:]
    @ObservationIgnored var settlingCounter = 0
    @ObservationIgnored var lastOutboxMillis: Int64 = 0
    /// Original local `createdMillis` of each settled wire message id in this session, used to keep later
    /// FIFO burst entries ordered below earlier siblings whose server HLC settled slightly ahead of local tap time.
    @ObservationIgnored var settledOriginMillisByWireID: [String: Int64] = [:]
    public init(repository: any ChatRepository, cards: any CardsRepository = UnavailableCardsRepository(), identity: any ContactIdentityRepository = UnavailableContactIdentityRepository(), avatars: any AvatarRepository = UnavailableAvatarRepository(), agents: any AgentsRepository = UnavailableAgentsRepository(), peerContact: String? = nil, account: String, conversation: String, isGroup: Bool = false, groupID: String? = nil, title: String? = nil, peerIsAgent: Bool = false, state: ChatState = ChatState(), windowCapacity: Int = 600, now: @escaping @Sendable () -> Date = Date.init, network: (@Sendable () -> MediaPolicy.Network)? = nil, isNetworkOffline: (@Sendable () -> Bool)? = nil, emit: @escaping (ChatEvent) -> Void) {
        // A group's conversation id and group_id are equal only for groups this app created; the
        // host passes the real group_id, and the conversation id stands in only when it has none.
        self.groupID = isGroup ? (groupID ?? conversation) : nil
        self.repository = repository; self.cards = cards; self.identityRepository = identity; self.avatars = avatars; self.agents = agents; self.peerContact = isGroup ? nil : peerContact; self.account = account; self.conversation = conversation; self.now = now; self.network = network ?? { ChatNetwork.shared.current }; self.isNetworkOffline = isNetworkOffline ?? { ChatNetwork.shared.isOffline }
        var initial = state
        let initialDraft = initial.draft
        let initialTyping = initial.peerTyping
        let initialTurn = initial.activeAgentTurn
        let initialStopping = initial.stoppingAgentTurn
        initial.draft = ""
        initial.peerTyping = false
        initial.activeAgentTurn = nil
        initial.stoppingAgentTurn = false
        initial.conversationID = conversation; initial.isGroup = isGroup; initial.displayTitle = title ?? conversation; initial.peerIsAgent = peerIsAgent
        self.timelineState = initial
        self.rawOutbox = initial.outbox
        self.composerDraft = ChatComposerDraft(text: initialDraft)
        self.typingIndicator = ChatTypingIndicator(peerTyping: initialTyping, activeAgentTurn: initialTurn, stoppingAgentTurn: initialStopping)
        self.emit = emit; window = TimelineWindow(capacity: windowCapacity)
    }
    public func send(_ action: ChatAction) {
        switch action {
        case .mlsRetry, .mlsDiscard, .mlsRequestDelete, .mlsConfirmDelete, .mlsCancelDelete, .mlsMention, .mlsDismissError, .mlsSkipCatchUp, .mlsCancelSkip, .mlsConfirmSkip, .mlsHideBanner, .mlsShowUndecryptable, .mlsVoid, .mlsCancelVoid, .mlsConfirmVoid, .mlsOpenInvite: break   // handled by MlsGroupChatModel
        case .openGroupJoinLink(let link): emit(.navigate(.groupJoin(link: link)))
        case .stopAgentTurn: stopActiveAgentTurn()
        case .callRequested: if state.isGroup || state.peerIsAgent { state.failure = repository.unavailable(.calls) } else { emit(.navigate(.calls(conversation))) }
        case .videoCallRequested: if state.isGroup || state.peerIsAgent { state.failure = repository.unavailable(.calls) } else { emit(.navigate(.videoCall(conversation))) }
        case .appeared: restoreDraft(); reload(); observe(); followTyping(); followHistoryErase(); followSendProgress(); loadCards(); loadAgentAuthors(); startIdentity(); loadPeerAvatar(); resolvePeer()
        case .refresh: reload(); observe(); loadPeerAvatar(); resolvePeer()
        case .appLocked:
            outboxTask?.cancel(); outboxTask = nil
            enqueueChainTask?.cancel(); enqueueChainTask = nil
            baselineBeforeOutbox = [:]; rawOutbox = []; pendingLocalOutbox = []; settlingOutbox = [:]; settledOriginMillisByWireID = [:]
            state.outbox = []; state.pendingOutboxDelete = nil; state.pendingOutboxRemove = nil
        case .retryHistoryErase: retryHistoryErase()
        case .loadOlder: loadOlder()
        case .jumpToLatest: reload()
        case .displayed(let id): markRead(id)
        case .draftChanged(let text):
            guard text.utf8.count <= 65_536 else { return }
            if composerDraft.text != text { composerDraft.text = text }
            saveDraft(text); typing(active: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case .send: submitComposer()
        case .retrySameSend: retryHeld()
        case .retryOutbox(let id): runOutbox { repository, account, conversation in await repository.retryOutbox(account: account, conversation: conversation, operationID: id) }
        case .discardOutbox(let id):
            let current = epoch
            outboxTask = Task { [weak self, repository, account, conversation] in
                _ = await repository.discardOutbox(account: account, conversation: conversation, operationID: id)
                let entries = await repository.outbox(account: account, conversation: conversation)
                guard let self, !Task.isCancelled, self.epoch == current else { return }
                self.pendingLocalOutbox.removeAll { $0.operationID == id }
                self.settlingOutbox.removeValue(forKey: id)
                self.commitOutboxSnapshot(entries, settledWireIDs: [:], completedReadPass: false)
            }
        case .cancelOutbox(let id):
            guard rawOutbox.first(where: { $0.operationID == id })?.cancellable == true || state.outbox.first(where: { $0.operationID == id })?.cancellable == true else { return }
            let current = epoch
            outboxTask = Task { [weak self, repository, account, conversation] in
                let result = await repository.cancelOutbox(account: account, conversation: conversation, operationID: id)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                await self.mirrorOutbox([])
                // The send stored its request first (it may have been sent): its Cancel is the delete
                // for everyone, so the confirm opens instead.
                if result == .tooLate, (self.rawOutbox.first(where: { $0.operationID == id }) ?? self.state.outbox.first(where: { $0.operationID == id }))?.deletableWhileSending == true { self.state.pendingOutboxDelete = id }
            }
        case .pauseOutbox(let id), .resumeOutbox(let id):
            let pausing = if case .pauseOutbox = action { true } else { false }
            let candidate = rawOutbox.first(where: { $0.operationID == id }) ?? state.outbox.first(where: { $0.operationID == id })
            guard let candidate, pausing ? candidate.pausable : candidate.resumable else { return }
            // The row shows the choice at once; the repository seals it and tells the SDK.
            if let rawIndex = rawOutbox.firstIndex(where: { $0.operationID == id }) { rawOutbox[rawIndex].paused = pausing }
            if let uiIndex = state.outbox.firstIndex(where: { $0.operationID == id }) { state.outbox[uiIndex].paused = pausing }
            runOutbox { repository, account, conversation in
                _ = await repository.setOutboxPaused(account: account, conversation: conversation, operationID: id, paused: pausing)
                return []
            }
        case .requestOutboxDelete(let id):
            guard (rawOutbox.first(where: { $0.operationID == id }) ?? state.outbox.first(where: { $0.operationID == id }))?.deletableWhileSending == true else { return }
            state.pendingOutboxDelete = id
        case .cancelOutboxDelete: state.pendingOutboxDelete = nil
        case .confirmOutboxDelete:
            guard let id = state.pendingOutboxDelete else { return }
            state.pendingOutboxDelete = nil
            // The row shows the delete running only once the repository has stored its intent (it
            // tells the open chat, which reads the outbox again), until the message is deleted for
            // everyone (the row goes) or the delete failed (the row says so and offers Retry).
            let current = epoch
            outboxTask = Task { [weak self, repository, account, conversation] in
                let accepted = await repository.deleteSendingOutbox(account: account, conversation: conversation, operationID: id)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                await self.mirrorOutbox([])
                if !accepted { self.state.failure = .unavailableResource("chat.media.deleteFailed") }
            }
        case .requestOutboxRemove(let id):
            guard (rawOutbox.first(where: { $0.operationID == id }) ?? state.outbox.first(where: { $0.operationID == id }))?.removableLocally == true else { return }
            state.pendingOutboxRemove = id
        case .cancelOutboxRemove: state.pendingOutboxRemove = nil
        case .confirmOutboxRemove:
            guard let id = state.pendingOutboxRemove else { return }
            state.pendingOutboxRemove = nil
            let current = epoch
            outboxTask = Task { [weak self, repository, account, conversation] in
                _ = await repository.removeOutboxLocally(account: account, conversation: conversation, operationID: id)
                let entries = await repository.outbox(account: account, conversation: conversation)
                guard let self, !Task.isCancelled, self.epoch == current else { return }
                self.pendingLocalOutbox.removeAll { $0.operationID == id }
                self.settlingOutbox.removeValue(forKey: id)
                self.commitOutboxSnapshot(entries, settledWireIDs: [:], completedReadPass: false)
            }
        case .openActions(let id): if visible(id) { state.actionTarget = id }
        case .closeActions: state.actionTarget = nil
        case .selectText(let id): state.actionTarget = nil; if visible(id) { state.textSelectionTarget = id }
        case .closeTextSelection: state.textSelectionTarget = nil
        case .beginReply(let id): state.actionTarget = nil; beginReply(id)
        case .beginEdit(let id): state.actionTarget = nil; beginEdit(id)
        case .cancelComposer: cancelComposer()
        case .beginReact(let id):
            state.actionTarget = nil
            guard visible(id) else { return }
            state.reactionTarget = id; state.reactionRemove = false
        case .reactionMode(let remove): state.reactionRemove = remove
        case .chooseReaction(let token):
            if state.reactionTarget == nil, let target = state.actionTarget { state.reactionTarget = target; state.actionTarget = nil }
            react(token, remove: false)
        case .removeReaction(let token): react(token, remove: true)
        case .cancelReaction: state.reactionTarget = nil; state.reactionRemove = false
        case .requestDelete(let id, let scope):
            state.actionTarget = nil
            guard let message = state.messages.first(where: { $0.id == id }), visible(id), scope == .local || message.isOwn == true else { return }
            state.pendingDelete = PendingMessageDelete(messageID: id, scope: scope)
        case .cancelDelete: state.pendingDelete = nil
        case .confirmDelete: confirmDelete()
        case .mediaTapped, .revealMedia, .cancelMedia, .closePreview, .saveToPhotos, .attachRequested, .closeAttach, .cameraRequested, .attachPicked, .sendSticker, .permissionResolved, .photoSaved, .shareMedia, .shareFinished, .forwardRequested, .forwardTo, .removeDraftItem, .draftCaptionChanged, .sendMediaDraft, .cancelMediaDraft, .openAlbum, .closeAlbum:
            handleMedia(action)
        case .openGallery, .closeGallery, .galleryTab, .galleryMore: handleGallery(action)
        case .cardEvent, .cardResync, .cardAnswer, .appearance: handleCards(action)
        case .clearMediaRequested: state.details?.confirmClear = true
        case .clearMediaCancelled: state.details?.confirmClear = false
        case .clearMediaConfirmed: clearConversationMedia()
        case .detailsRequested: openDetails()
        case .closeDetails: detailsTask?.cancel(); state.details = nil
        case .setMuted(let muted): setMuted(muted)
        case .identityReview: review?.review()
        case .identityLater: review?.later()
        case .identityAccept(let anchor): review?.accept(anchor: anchor)
        case .disappeared, .conceal:
            if !composerDraft.text.isEmpty || action == .conceal { saveDraft(composerDraft.text) }
            if typingSentAt != nil { typing(active: false) }
            if action == .disappeared, let finalMark = pendingMark, Self.advancesRead(finalMark, past: lastMarked) {
                let fallback = fallbackReadAnchor(for: finalMark)
                pendingMark = nil
                lastMarked = finalMark
                sideTasks.append(Task { @MainActor [weak self, repository, account, conversation] in
                    let result = await repository.markRead(account: account, conversation: conversation, message: finalMark.id)
                    if case .success = result {
                        self?.emit(.readMarked(finalMark.id))
                    } else if case .failure(let error) = result, Self.shouldFallbackCallRead(error), let fallback {
                        if case .success = await repository.markRead(account: account, conversation: conversation, message: fallback.id) {
                            self?.emit(.readMarked(fallback.id))
                        }
                    }
                })
            }
            if action == .conceal { markReadTask?.cancel() }
            epoch &+= 1; readID &+= 1; watchID &+= 1
            load?.cancel(); older?.cancel(); mutation?.cancel(); observer?.cancel(); outboxTask?.cancel(); enqueueChainTask?.cancel(); detailsTask?.cancel()
            enqueueChainTask = nil
            observer = nil; pendingRefresh = false; pendingMark = nil; markReadTask = nil; lastMarked = nil; reading = false; older = nil; window = TimelineWindow(capacity: window.capacity)
            baselineBeforeOutbox = [:]; rawOutbox = []; pendingLocalOutbox = []; settlingOutbox = [:]; settledOriginMillisByWireID = [:]
            state.sending = false; state.loading = false; state.loadingOlder = false; state.messages = []; state.outbox = []; state.pendingDelete = nil
            state.composer = nil; state.reactionTarget = nil; state.reactionRemove = false; state.held = nil; state.actionTarget = nil; state.details = nil
            state.olderAvailable = false; state.detached = false
            // Concealed UI keeps no message text; the draft stays in the repository's memory store.
            stopMedia(conceal: action == .conceal); stopTyping(); stopHistoryErase(); stopCards()
            if action == .conceal { composerDraft.text = "" }
            stopIdentity()
        }
    }
    private func visible(_ id: String) -> Bool {
        state.messages.contains { $0.id == id && $0.kind != .deleted && $0.kind != .callHistory }
    }
    private func busy() -> Bool { state.sending || state.held != nil }
    private func beginReply(_ id: String) {
        guard !busy(), let message = state.messages.first(where: { $0.id == id }), visible(id) else { return }
        let preview = switch message.kind { case .text(let text): text; default: "" }
        state.composer = .reply(messageID: id, preview: preview); state.reactionTarget = nil
    }
    private func beginEdit(_ id: String) {
        guard !busy(), let message = state.messages.first(where: { $0.id == id }), message.isOwn == true, case .text(let text) = message.kind else { return }
        timelineState.composer = .edit(messageID: id, previousDraft: composerDraft.text); composerDraft.text = text; timelineState.reactionTarget = nil
    }
    private func cancelComposer() {
        guard timelineState.held == nil else { return }
        if case .edit(_, let previous) = timelineState.composer { composerDraft.text = previous }
        timelineState.composer = nil
    }
    /// The edit revision the timeline shows for a message (the base of an edit).
    private func revision(of id: String) -> Int64 { timelineState.messages.first { $0.id == id }?.revision ?? 0 }
    func nextOutboxTimestamp() -> (seconds: Int64, millis: Int64) {
        let currentNow = now()
        let rawMillis = Int64(currentNow.timeIntervalSince1970 * 1000)
        let millis = max(rawMillis, lastOutboxMillis + 1)
        lastOutboxMillis = millis
        return (max(Int64(currentNow.timeIntervalSince1970), millis / 1000), millis)
    }

    func registerLocalOutbox(_ entry: OutboxEntry) {
        baselineBeforeOutbox[entry.operationID] = Set(timelineState.messages.map { MessageIdentifier.normalized($0.id) })
        if !pendingLocalOutbox.contains(where: { $0.operationID == entry.operationID }) {
            pendingLocalOutbox.append(entry)
        }
        if !rawOutbox.contains(where: { $0.operationID == entry.operationID }) {
            rawOutbox.append(entry)
        }
        reprojectOutbox()
    }

    func finishLocalOutbox(_ operationID: String) {
        pendingLocalOutbox.removeAll { $0.operationID == operationID }
    }

    private func submitComposer() {
        guard !timelineState.sending, timelineState.held == nil else { return }
        let draftText = composerDraft.text
        guard !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch timelineState.composer {
        case .edit(let messageID, let previousDraft):
            guard let target = timelineState.messages.first(where: { $0.id == messageID }),
                  target.isOwn == true,
                  visible(messageID) else {
                composerDraft.text = previousDraft
                timelineState.composer = nil
                return
            }
            let attempt = FrozenSend(operationID: UUID().uuidString, text: draftText)
            timelineState.held = .revision(operationID: attempt.operationID, messageID: messageID, text: attempt.text, reply: false)
            let base = revision(of: messageID)
            runHeld { [repository, account, conversation] in await repository.edit(account: account, conversation: conversation, message: messageID, text: attempt.text, expectedRevision: base, operationID: attempt.operationID) }
        case .reply(let messageID, _):
            guard visible(messageID) else {
                timelineState.composer = nil
                return
            }
            let attempt = FrozenSend(operationID: UUID().uuidString, text: draftText)
            timelineState.held = .revision(operationID: attempt.operationID, messageID: messageID, text: attempt.text, reply: true)
            runHeld { [repository, account, conversation] in await repository.reply(account: account, conversation: conversation, message: messageID, text: attempt.text, operationID: attempt.operationID) }
        case nil:
            let attempt = FrozenSend(operationID: UUID().uuidString, text: draftText)
            let ts = nextOutboxTimestamp()
            // The text moves from the composer into a local outbox row at once (MOB-B08); it is
            // never drawn as a delivered message until the read model has it.
            let localEntry = OutboxEntry(operationID: attempt.operationID, text: attempt.text, created: ts.seconds, createdMillis: ts.millis, state: .sending)
            registerLocalOutbox(localEntry)
            composerDraft.text = ""; saveDraft(""); typing(active: false)
            let current = epoch
            let previousEnqueue = enqueueChainTask
            let task = Task { [weak self, repository, account, conversation] in
                _ = await previousEnqueue?.value
                guard !Task.isCancelled else { return }
                let result = await repository.enqueue(account: account, conversation: conversation, text: attempt.text, operationID: attempt.operationID)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                self.finishLocalOutbox(attempt.operationID)
                switch result {
                case .success(let admitted): await self.mirrorOutbox(admitted)
                case .failure(let error):
                    // Not queued at all (invalid or no SDK): the text goes back to the composer.
                    self.baselineBeforeOutbox.removeValue(forKey: attempt.operationID)
                    self.rawOutbox.removeAll { $0.operationID == attempt.operationID }
                    self.reprojectOutbox()
                    if self.composerDraft.text.isEmpty { self.composerDraft.text = attempt.text; self.saveDraft(attempt.text) }
                    self.timelineState.failure = error
                }
            }
            enqueueChainTask = task
            outboxTask = task
        }
    }
    /// Runs an outbox step, then mirrors the repository's queue and follows newly admitted rows.
    private func runOutbox(_ work: @escaping @Sendable (any ChatRepository, String, String) async -> [SendOutcome]) {
        let current = epoch
        outboxTask = Task { [weak self, repository, account, conversation] in
            let admitted = await work(repository, account, conversation)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            await self.mirrorOutbox(admitted)
        }
    }
    func mirrorOutbox(_ admitted: [SendOutcome]) async {
        outboxMirrorTicket &+= 1
        let ticket = outboxMirrorTicket
        let current = epoch
        var entries = await repository.outbox(account: account, conversation: conversation)
        var settled = await resolveSettledWireIDs(previous: rawOutbox, currentEntries: entries, admitted: admitted)
        guard epoch == current else { return }
        if ticket != outboxMirrorTicket {
            entries = await repository.outbox(account: account, conversation: conversation)
            let moreSettled = await resolveSettledWireIDs(previous: rawOutbox, currentEntries: entries, admitted: admitted)
            for (k, v) in moreSettled { settled[k] = v }
            guard epoch == current else { return }
        }
        commitOutboxSnapshot(entries, settledWireIDs: settled, completedReadPass: false)
        let submitted = admitted.compactMap { $0.state == .submitted ? $0.messageID : nil }.filter { !$0.isEmpty }
        for messageID in submitted { emit(.messageSubmitted(messageID)) }
        if !submitted.isEmpty || !settled.isEmpty { refresh() }
    }
    private func retryHeld() {
        guard !state.sending, let held = state.held else { return }
        switch held {
        case .revision(let operationID, let messageID, let text, let reply):
            let base = revision(of: messageID)
            runHeld { [repository, account, conversation] in
                reply ? await repository.reply(account: account, conversation: conversation, message: messageID, text: text, operationID: operationID)
                    : await repository.edit(account: account, conversation: conversation, message: messageID, text: text, expectedRevision: base, operationID: operationID)
            }
        case .reaction(let operationID, let messageID, let token, let remove):
            runHeld { [repository, account, conversation] in await repository.react(account: account, conversation: conversation, message: messageID, token: token, remove: remove, operationID: operationID) }
        case .deletion(let operationID, let messageID, let scope):
            runDeletion(operationID: operationID, messageID: messageID, scope: scope)
        }
    }
    private func react(_ token: String, remove: Bool) {
        guard !busy(), let messageID = state.reactionTarget, ChatReactionPalette.accepts(token) else { return }
        guard visible(messageID) else {
            state.reactionTarget = nil; state.reactionRemove = false
            return
        }
        let operationID = UUID().uuidString
        state.reactionTarget = nil; state.reactionRemove = false
        state.held = .reaction(operationID: operationID, messageID: messageID, token: token, remove: remove)
        runHeld { [repository, account, conversation] in await repository.react(account: account, conversation: conversation, message: messageID, token: token, remove: remove, operationID: operationID) }
    }
    private func confirmDelete() {
        guard !busy(), let pending = state.pendingDelete else { return }
        guard let target = state.messages.first(where: { $0.id == pending.messageID }),
              visible(pending.messageID),
              pending.scope == .local || target.isOwn == true else {
            state.pendingDelete = nil
            return
        }
        let operationID = UUID().uuidString
        state.pendingDelete = nil
        state.held = .deletion(operationID: operationID, messageID: pending.messageID, scope: pending.scope)
        // Erase for everyone also retires the attachment grants on the relay until the SDK does
        // it itself (request R7); a failed revoke leaves the grants to expire after 24 hours.
        runDeletion(operationID: operationID, messageID: pending.messageID, scope: pending.scope)
    }
    /// Erase for everyone of a message with media also revokes its grants, on the first attempt
    /// and on every retry; a revoke that fails is kept by the repository and retried later.
    private func runDeletion(operationID: String, messageID: String, scope: MessageDeleteScope) {
        let revoke = scope == .everyone && state.messages.contains { $0.id == messageID && !$0.attachments.isEmpty }
        runHeld { [repository, account, conversation] in
            let result = await repository.delete(account: account, conversation: conversation, message: messageID, scope: scope, operationID: operationID)
            if case .success = result, revoke { _ = await repository.revokeMedia(account: account, message: messageID) }
            return result
        }
    }
    private func runHeld(_ work: @escaping @Sendable () async -> RepositoryResult<Void>) {
        state.sending = true; state.failure = nil; let current = epoch; let held = state.held
        mutation = Task { [weak self] in
            let result = await work()
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.sending = false
            switch result {
            case .success:
                self.finish(held); self.refresh()
            case .failure(let error):
                self.state.failure = error
                if let pending = await self.repository.mutationState(account: self.account, conversation: self.conversation), pending.unresolved, let restored = Self.held(pending) {
                    self.state.held = restored
                } else if error != .outcomeUnknown && error != .offline {
                    self.state.held = nil
                }
            }
        }
    }
    private func finish(_ held: HeldMutation?) {
        switch held {
        case .revision(_, _, let text, let reply):
            if reply {
                if composerDraft.text == text { composerDraft.text = ""; saveDraft("") }
                timelineState.composer = nil
            } else if case .edit(_, let previous) = timelineState.composer {
                composerDraft.text = previous; timelineState.composer = nil
            }
        case .reaction(_, let messageID, let token, let remove):
            let norm = MessageIdentifier.normalized(messageID)
            let existing = timelineState.messages
                .first { MessageIdentifier.normalized($0.id) == norm }?
                .reactions
                .first { $0.token == token }
            pendingDmReactions["\(norm)\u{0}\(token)"] = PendingDmReaction(
                messageID: norm,
                token: token,
                remove: remove,
                baselineCount: existing?.count ?? 0,
                baselineMine: existing?.mine ?? false,
                expiresAt: ContinuousClock.now + .seconds(15)
            )
            timelineState.messages = applyPendingDmReactions(to: timelineState.messages)
        default: break
        }
        timelineState.held = nil
    }

    // MARK: Window

    /// Reads the newest page and restarts change following from its snapshot.
    private func reload() {
        readID &+= 1; let current = readID; state.loading = true; reading = true; load?.cancel(); older?.cancel(); older = nil; state.loadingOlder = false
        let capacity = window.capacity
        let baseline = baselineBeforeOutbox
        let previousOutbox = rawOutbox
        load = Task { [weak self, repository, account, conversation] in
            let result = await repository.messages(account: account, conversation: conversation, before: nil)
            let mutation = await repository.mutationState(account: account, conversation: conversation)
            if case .success(let page) = result {
                _ = await repository.reconcileOutbox(account: account, conversation: conversation, delivered: page.records, excludedByOperation: baseline)
            }
            let preFlushEntries = await repository.outbox(account: account, conversation: conversation)
            let preFlushSettled = await self?.resolveSettledWireIDs(previous: previousOutbox, currentEntries: preFlushEntries, admitted: []) ?? [:]
            guard !Task.isCancelled, let self, self.readID == current else { return }
            self.state.loading = false
            if let mutation, mutation.unresolved, let restored = Self.held(mutation) {
                self.state.held = restored
                self.state.failure = .outcomeUnknown
            }
            switch result {
            case .success(let page):
                // A read that works again ends the locked state an earlier refused read left (the app lock was released).
                if self.state.failure == .locked { self.state.failure = nil }
                if let readThrough = page.readThroughMark,
                   Self.advancesRead((id: readThrough.id, order: readThrough.order), past: self.lastMarked) {
                    self.lastMarked = (id: readThrough.id, order: readThrough.order)
                }
                var next = TimelineWindow(capacity: capacity); next.reset(page)
                self.publish(next, outboxSnapshot: (entries: preFlushEntries, settledWireIDs: preFlushSettled, completedReadPass: true))
            case .failure(let error):
                self.commitOutboxSnapshot(preFlushEntries, settledWireIDs: preFlushSettled, completedReadPass: false)
                self.state.failure = error
                if error == .locked { self.window = TimelineWindow(capacity: capacity); self.state.messages = []; self.reprojectOutbox() }
            }
            let beforeFlush = self.rawOutbox
            let admitted = await repository.flushOutbox(account: account, conversation: conversation)
            let entries = await repository.outbox(account: account, conversation: conversation)
            let settled = await self.resolveSettledWireIDs(previous: beforeFlush, currentEntries: entries, admitted: admitted)
            guard !Task.isCancelled, self.readID == current else { return }
            self.reading = false
            self.commitOutboxSnapshot(entries, settledWireIDs: settled, completedReadPass: false)
            let submitted = admitted.compactMap { $0.state == .submitted ? $0.messageID : nil }.filter { !$0.isEmpty }
            for messageID in submitted { self.emit(.messageSubmitted(messageID)) }
            if case .success = result, !submitted.isEmpty || !settled.isEmpty || self.pendingRefresh {
                self.pendingRefresh = false; self.refresh()
            }
        }
    }
    /// Follows changes after the window's journal cursor; falls back to a reload when the cursor
    /// is unknown, pruned or the window asks to be rebuilt.
    private func refresh() {
        if reading { pendingRefresh = true; return }
        guard window.loaded, let journal = window.journal, !window.needsReload else { reload(); return }
        readID &+= 1; let current = readID; reading = true; load?.cancel()
        let snapshot = window
        let baseline = baselineBeforeOutbox
        let previousOutbox = rawOutbox
        load = Task { [weak self, repository, account, conversation] in
            var working = snapshot
            var cursor = journal
            var failure: AppFailure?
            for _ in 0..<64 {
                switch await repository.changes(account: account, conversation: conversation, after: cursor) {
                case .success(let batch):
                    let input = working
                    working = await Task.detached { var next = input; next.apply(batch); return next }.value
                    cursor = batch.nextAfter
                    if !batch.more { failure = nil; break }
                    continue
                case .failure(let error): failure = error
                }
                break
            }
            EventDiagnostics.note("chat refresh from=\(journal) to=\(cursor) failure=\(failure.map { "\($0)" } ?? "none")")
            if failure == nil {
                _ = await repository.reconcileOutbox(account: account, conversation: conversation, delivered: working.records, excludedByOperation: baseline)
            }
            let admitted = await repository.flushOutbox(account: account, conversation: conversation)
            let entries = await repository.outbox(account: account, conversation: conversation)
            let settled = await self?.resolveSettledWireIDs(previous: previousOutbox, currentEntries: entries, admitted: admitted) ?? [:]
            guard !Task.isCancelled, let self, self.readID == current else { return }
            self.reading = false
            let submitted = admitted.compactMap { $0.state == .submitted ? $0.messageID : nil }.filter { !$0.isEmpty }
            switch failure {
            case .resyncRequired?, .typedRefusal("resync_required")?, .invalidData?:
                self.commitOutboxSnapshot(entries, settledWireIDs: settled, completedReadPass: false)
                for messageID in submitted { self.emit(.messageSubmitted(messageID)) }
                self.reload(); return
            case .some(let error):
                self.commitOutboxSnapshot(entries, settledWireIDs: settled, completedReadPass: false)
                for messageID in submitted { self.emit(.messageSubmitted(messageID)) }
                self.state.failure = error
            case nil:
                self.publish(working, outboxSnapshot: (entries: entries, settledWireIDs: settled, completedReadPass: true))
                for messageID in submitted { self.emit(.messageSubmitted(messageID)) }
            }
            if working.needsReload { self.reload(); return }
            if self.pendingRefresh || !submitted.isEmpty { self.pendingRefresh = false; self.refresh() }
        }
    }

    private func resolveSettledWireIDs(previous: [OutboxEntry], currentEntries: [OutboxEntry], admitted: [SendOutcome]) async -> [String: String] {
        let presentIDs = Set(currentEntries.map(\.operationID)).union(pendingLocalOutbox.map(\.operationID))
        let disappeared = previous.filter {
            !presentIDs.contains($0.operationID) && !$0.deleting && ($0.state == .sending || $0.state == .queued)
        }
        guard !disappeared.isEmpty else { return [:] }
        var resolved: [String: String] = [:]
        for entry in disappeared {
            if let wireID = await repository.admittedMessage(account: account, operationID: entry.operationID), !wireID.isEmpty {
                resolved[entry.operationID] = wireID
            }
        }
        let submittedIDs = admitted.compactMap { $0.state == .submitted ? $0.messageID : nil }.filter { !$0.isEmpty }
        if resolved.isEmpty, disappeared.count == 1, submittedIDs.count == 1 {
            resolved[disappeared[0].operationID] = submittedIDs[0]
        }
        return resolved
    }

    func commitOutboxSnapshot(_ repoEntries: [OutboxEntry], settledWireIDs: [String: String], completedReadPass: Bool) {
        let progress = Dictionary(
            (rawOutbox + timelineState.outbox).compactMap { entry in entry.progress.map { (entry.operationID, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var merged = repoEntries.map { entry in
            var entry = entry
            if entry.state == .sending, let known = progress[entry.operationID] ?? entry.progress {
                entry.progress = known
            } else if entry.state == .sending {
                entry.progress = nil
            }
            return entry
        }
        let repoIDs = Set(merged.map(\.operationID))
        pendingLocalOutbox.removeAll { repoIDs.contains($0.operationID) }
        for local in pendingLocalOutbox where !repoIDs.contains(local.operationID) {
            var copy = local
            if copy.state == .sending, let known = progress[copy.operationID] ?? copy.progress { copy.progress = known }
            merged.append(copy)
        }

        let previousByID = Dictionary(rawOutbox.map { ($0.operationID, $0) }, uniquingKeysWith: { first, _ in first })
        let presentMessageIDs = Set(timelineState.messages.map { MessageIdentifier.normalized($0.id) })
        for (opID, wireID) in settledWireIDs {
            let normalized = MessageIdentifier.normalized(wireID)
            if let entry = previousByID[opID] ?? settlingOutbox[opID]?.entry, let originMs = entry.createdMillis {
                recordSettledOrigin(normalizedWireID: normalized, originMillis: originMs)
            }
            if presentMessageIDs.contains(normalized) {
                settlingOutbox.removeValue(forKey: opID)
                continue
            }
            guard let entry = previousByID[opID] ?? settlingOutbox[opID]?.entry else {
                continue
            }
            var heldEntry = entry
            heldEntry.state = .sending
            if settlingOutbox[opID] == nil {
                settlingCounter &+= 1
                settlingOutbox[opID] = SettlingOutboxEntry(
                    entry: heldEntry,
                    wireID: wireID,
                    recordedReadID: readID,
                    misses: 0,
                    order: settlingCounter
                )
            } else {
                settlingOutbox[opID]?.wireID = wireID
            }
        }
        for opID in Array(settlingOutbox.keys) {
            if repoIDs.contains(opID) {
                settlingOutbox.removeValue(forKey: opID)
                continue
            }
            guard let item = settlingOutbox[opID] else { continue }
            let normalized = MessageIdentifier.normalized(item.wireID)
            if presentMessageIDs.contains(normalized) {
                settlingOutbox.removeValue(forKey: opID)
            } else if completedReadPass, readID > item.recordedReadID {
                // One complete read pass started strictly after settlement did not observe `wireID`
                // (e.g. immediately deleted or synthetic non-persisting repository): release the hold cleanly.
                settlingOutbox.removeValue(forKey: opID)
            }
        }

        rawOutbox = merged
        let activeIDs = Set(merged.map(\.operationID)).union(settlingOutbox.keys)
        baselineBeforeOutbox = baselineBeforeOutbox.filter { activeIDs.contains($0.key) }
        timelineState.offline = isNetworkOffline() && merged.contains { $0.state == .queued && !$0.paused && !$0.deleting }
        reprojectOutbox()
    }

    func reprojectOutbox() {
        let chronologicalMessages = TimelineProjection.chronological(timelineState.messages)
        let presentMessageIDs = Set(timelineState.messages.map { MessageIdentifier.normalized($0.id) })
        for (opID, item) in Array(settlingOutbox) where presentMessageIDs.contains(MessageIdentifier.normalized(item.wireID)) {
            settlingOutbox.removeValue(forKey: opID)
        }
        var claimedMessageIDs = Set(settlingOutbox.values.map { MessageIdentifier.normalized($0.wireID) })
        let clockSkewSeconds: Int64 = 30
        var visibleOutbox: [OutboxEntry] = []
        visibleOutbox.reserveCapacity(rawOutbox.count + settlingOutbox.count)

        for entry in rawOutbox {
            // Only active in-flight sends (`.sending` / `.queued`, never `.failed`, `.cancelled`, `.deleting`, or `.paused`)
            // can be suppressed when their committed `MessageRecord` arrived in `message.read` ahead of `send.changed`.
            if (entry.state == .sending || entry.state == .queued), !entry.deleting, !entry.paused {
                let excluded = baselineBeforeOutbox[entry.operationID] ?? []
                if let match = chronologicalMessages.first(where: { record in
                    guard record.isOwn == true, record.kind != .deleted, record.kind != .callHistory else { return false }
                    let normalized = MessageIdentifier.normalized(record.id)
                    guard !claimedMessageIDs.contains(normalized),
                          !excluded.contains(record.id),
                          !excluded.contains(normalized) else { return false }
                    if let timestamp = record.timestamp, timestamp < entry.created - clockSkewSeconds {
                        return false
                    }
                    if Self.matchesDeliveredRecord(entry: entry, record: record) {
                        return true
                    }
                    return false
                }) {
                    let norm = MessageIdentifier.normalized(match.id)
                    claimedMessageIDs.insert(norm)
                    if let originMs = entry.createdMillis {
                        recordSettledOrigin(normalizedWireID: norm, originMillis: originMs)
                    }
                    continue
                }
            }
            visibleOutbox.append(entry)
        }

        let rawIDs = Set(rawOutbox.map(\.operationID))
        let heldEntries = settlingOutbox.values
            .filter { !rawIDs.contains($0.entry.operationID) && !presentMessageIDs.contains(MessageIdentifier.normalized($0.wireID)) }
            .sorted { $0.order < $1.order }
            .map(\.entry)
        visibleOutbox.append(contentsOf: heldEntries)

        // Causal FIFO ordering: if an earlier burst sibling `op_1` (local origin `T_1`) settled with a server HLC `H_1 > T_2`,
        // any later active `.sending` / `.queued` burst sibling `op_2` (`origin >= T_1`) must sort after `H_1` so unsent tail
        // bubbles never jump visually above already-sealed head bubbles.
        var runningFloor: Int64 = 0
        for idx in visibleOutbox.indices {
            var item = visibleOutbox[idx]
            guard (item.state == .sending || item.state == .queued), !item.deleting, !item.paused,
                  let originMs = item.createdMillis, originMs > 0 else { continue }
            var causalFloor = max(originMs, runningFloor)
            for record in chronologicalMessages where record.isOwn == true {
                let norm = MessageIdentifier.normalized(record.id)
                guard let settledOrigin = settledOriginMillisByWireID[norm], settledOrigin <= originMs else { continue }
                let recordMs = record.order?.milliseconds ?? record.timestamp.map { $0 * 1000 } ?? 0
                if recordMs >= causalFloor {
                    causalFloor = recordMs + 1
                }
            }
            if causalFloor != originMs {
                item.createdMillis = causalFloor
                visibleOutbox[idx] = item
            }
            runningFloor = causalFloor + 1
        }

        if timelineState.outbox != visibleOutbox {
            timelineState.outbox = visibleOutbox
        }
    }

    private func recordSettledOrigin(normalizedWireID: String, originMillis: Int64) {
        settledOriginMillisByWireID[normalizedWireID] = originMillis
        if settledOriginMillisByWireID.count > 128, let arbitrary = settledOriginMillisByWireID.keys.first {
            settledOriginMillisByWireID.removeValue(forKey: arbitrary)
        }
    }

    private func applyPendingDmReactions(to records: [MessageRecord]) -> [MessageRecord] {
        guard !pendingDmReactions.isEmpty else { return records }
        let nowInstant = ContinuousClock.now
        pendingDmReactions = pendingDmReactions.filter { $0.value.expiresAt > nowInstant }
        guard !pendingDmReactions.isEmpty else { return records }
        return records.map { record in
            let norm = MessageIdentifier.normalized(record.id)
            let matching = pendingDmReactions.filter { $0.value.messageID == norm }
            guard !matching.isEmpty else { return record }
            var merged = record.reactions
            for (key, pending) in matching {
                if pending.remove {
                    if let idx = merged.firstIndex(where: { $0.token == pending.token }) {
                        let current = merged[idx]
                        let caughtUp = !current.mine && (!pending.baselineMine || current.count < pending.baselineCount)
                        if caughtUp {
                            pendingDmReactions.removeValue(forKey: key)
                        } else {
                            let nextCount = (current.mine || current.count >= pending.baselineCount)
                                ? max(0, current.count - 1)
                                : current.count
                            if nextCount == 0 {
                                merged.remove(at: idx)
                            } else {
                                merged[idx] = MessageReaction(token: current.token, count: nextCount, mine: false)
                            }
                        }
                    } else {
                        pendingDmReactions.removeValue(forKey: key)
                    }
                } else if let idx = merged.firstIndex(where: { $0.token == pending.token }) {
                    let current = merged[idx]
                    if current.mine {
                        pendingDmReactions.removeValue(forKey: key)
                    } else {
                        let nextCount = pending.baselineMine
                            ? current.count
                            : max(current.count, pending.baselineCount + 1)
                        merged[idx] = MessageReaction(token: current.token, count: nextCount, mine: true)
                    }
                } else {
                    merged.append(MessageReaction(token: pending.token, count: max(1, pending.baselineCount + 1), mine: true))
                }
            }
            guard merged != record.reactions else { return record }
            return MessageRecord(
                id: record.id,
                sender: record.sender,
                kind: record.kind,
                isOwn: record.isOwn,
                timestamp: record.timestamp,
                delivery: record.delivery,
                receipts: record.receipts,
                attachments: record.attachments,
                edited: record.edited,
                replyTo: record.replyTo,
                replyPreview: record.replyPreview,
                reactions: merged,
                authorAnchor: record.authorAnchor,
                order: record.order,
                journalSequence: record.journalSequence,
                revision: record.revision,
                callSummary: record.callSummary
            )
        }
    }

    private static func matchesDeliveredRecord(entry: OutboxEntry, record: MessageRecord) -> Bool {
        if entry.media.isEmpty {
            guard record.attachments.isEmpty, case .text(let body) = record.kind else { return false }
            return body == entry.text
        }
        guard record.attachments.count == entry.media.count else { return false }
        let recordCaption: String = switch record.kind {
        case .text(let body): body
        default: ""
        }
        guard recordCaption == entry.text else { return false }
        return zip(entry.media, record.attachments).allSatisfy { upload, attachment in
            if let mime = attachment.mime, !mime.isEmpty, mime != upload.mime {
                return attachment.name == upload.fileName
            }
            return true
        }
    }

    private func loadOlder() {
        guard window.loaded, let cursor = window.nextBefore, older == nil, !reading else { return }
        state.loadingOlder = true; let current = readID
        let snapshot = window
        older = Task { [weak self, repository, account, conversation] in
            let result = await repository.messages(account: account, conversation: conversation, before: cursor)
            let merged: TimelineWindow? = switch result {
            case .success(let page): await Task.detached { var next = snapshot; next.appendOlder(page); return next }.value
            case .failure: nil
            }
            guard let self, !Task.isCancelled, self.readID == current else { return }
            self.older = nil
            self.state.loadingOlder = false
            if let merged { self.publish(merged) } else if case .failure(let error) = result { self.state.failure = error }
        }
    }
    private func publish(
        _ next: TimelineWindow,
        outboxSnapshot: (entries: [OutboxEntry], settledWireIDs: [String: String], completedReadPass: Bool)? = nil
    ) {
        window = next
        // Debug builds: the delivery tally of the own rows now shown, to tell a receipt the window never took from one the table did not draw.
        EventDiagnostics.note("chat publish rows=\(next.records.count) own=\(next.records.filter { $0.isOwn == true }.count) delivered=\(next.records.filter { $0.delivery == .delivered }.count) read=\(next.records.filter { $0.delivery == .read }.count) journal=\(next.journal.map { "\($0)" } ?? "nil")")
        timelineState.messages = applyPendingDmReactions(to: next.records); timelineState.olderAvailable = next.hasOlder; timelineState.detached = next.detached
        if let outboxSnapshot {
            commitOutboxSnapshot(outboxSnapshot.entries, settledWireIDs: outboxSnapshot.settledWireIDs, completedReadPass: outboxSnapshot.completedReadPass)
        } else {
            reprojectOutbox()
        }
        syncMedia()
        if !next.detached, let trailing = next.trailingHiddenPeerReadMark {
            let newestVisibleIncoming = next.records.first(where: { $0.isOwn != true && $0.kind != .deleted && $0.order != nil })
                .flatMap { record in record.order.map { (id: record.id, order: $0) } }
            let highestMarked = Self.newerMark(lastMarked, pendingMark)
            if newestVisibleIncoming == nil || !Self.advancesRead(newestVisibleIncoming!, past: highestMarked) {
                queueReadMark((id: trailing.id, order: trailing.order))
            }
        }
    }
    /// Follows the shared event fan-out while the chat is shown. When the fan-out ends the observation
    /// (the event stream ended or failed), the chat subscribes again with a growing pause instead of
    /// staying without live updates until it is reopened; a lock stops it.
    private func observe() {
        guard observer == nil else { return }; watchID &+= 1; let current = watchID
        observer = Task { [weak self, repository, account, conversation] in
            guard let first = self?.resubscribePause else { return }
            var pause = first
            while !Task.isCancelled {
                let observation = await repository.observe(account: account, conversation: conversation)
                var locked = false, delivered = false
                for await event in observation.stream {
                    guard !Task.isCancelled, let self else { break }
                    delivered = true
                    switch event {
                    case .invalidated: EventDiagnostics.note("chat invalidated reading=\(self.reading) loaded=\(self.window.loaded) journal=\(self.window.journal.map { "\($0)" } ?? "nil")"); self.refresh(); self.loadCards()
                    case .failed(let error): self.state.failure = error; locked = error == .locked || error == .sdkUnavailable
                    }
                }
                await observation.stop()
                guard !Task.isCancelled, !locked, let self, self.watchID == current else { break }
                if delivered { pause = self.resubscribePause }
                do { try await Task.sleep(for: pause) } catch { break }
                pause = min(pause * 2, .seconds(30))
            }
            if let self, self.watchID == current { self.observer = nil }
        }
    }
    /// First pause before the chat subscribes again after its observation ended (shorter in tests).
    @ObservationIgnored var resubscribePause: Duration = .seconds(1)

    // MARK: Read position, typing, drafts

    /// Marks the conversation read through the newest incoming message the timeline displayed.
    /// Synchronous bursts of `willDisplay` callbacks coalesce onto the highest-order displayed
    /// incoming row before invoking the SDK, and any newer row displayed while a read receipt is in
    /// flight is drained once the in-flight call finishes.
    private func markRead(_ id: String) {
        guard let message = state.messages.first(where: { $0.id == id }) else { return }
        guard message.isOwn != true, message.kind != .deleted, let order = message.order else {
            EventDiagnostics.note("markRead skip own=\(message.isOwn.map { "\($0)" } ?? "nil") kind=\(message.kind == .callHistory ? "call" : (message.kind == .deleted ? "del" : "msg")) hasOrder=\(message.order != nil)")
            return
        }
        var candidate = (id: id, order: order)
        if !window.detached,
           let trailing = window.trailingHiddenPeerReadMark,
           state.messages.first(where: { $0.isOwn != true && $0.kind != .deleted && $0.order != nil })?.id == message.id {
            let trailingCandidate = (id: trailing.id, order: trailing.order)
            if Self.advancesRead(trailingCandidate, past: candidate) {
                candidate = trailingCandidate
            }
        }
        queueReadMark(candidate)
    }
    private func queueReadMark(_ candidate: (id: String, order: MessageOrder)) {
        guard Self.advancesRead(candidate, past: lastMarked) else { return }
        guard Self.advancesRead(candidate, past: pendingMark) else { return }
        EventDiagnostics.note("markRead queue ms=\(candidate.order.milliseconds)")
        pendingMark = candidate
        scheduleMarkRead()
    }
    private static func newerMark(_ lhs: (id: String, order: MessageOrder)?, _ rhs: (id: String, order: MessageOrder)?) -> (id: String, order: MessageOrder)? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return advancesRead(rhs, past: lhs) ? rhs : lhs
    }
    private static func advancesRead(_ candidate: (id: String, order: MessageOrder), past current: (id: String, order: MessageOrder)?) -> Bool {
        guard let current else { return true }
        if candidate.order != current.order { return candidate.order > current.order }
        return candidate.id > current.id
    }
    /// Call summary rows carry `hlc = 0` in the Core SDK's shared identity, so `message.receipt.read`
    /// can be refused with permission denied when an earlier read cursor has a higher order key.
    /// Advancing the local read cursor to the earliest subsequent own message (`direction == outgoing`,
    /// local projection only) clears the stale unread count without marking unseen incoming messages.
    private func fallbackReadAnchor(for target: (id: String, order: MessageOrder)) -> (id: String, order: MessageOrder)? {
        guard state.messages.first(where: { $0.id == target.id })?.kind == .callHistory else { return nil }
        return state.messages.last(where: { message in
            message.isOwn == true && message.kind != .deleted && message.kind != .callHistory
                && (message.order.map { $0 > target.order } ?? false)
        }).flatMap { message in message.order.map { (id: message.id, order: $0) } }
    }
    /// `RAMFLUX_ERROR_CODE_PERMISSION_DENIED` (code 12, `StorageError::AuthorizationRejected`)
    /// maps to `.outcomeUnknown` when the call carries an operation id with `effect=unknown`,
    /// or `.locked` otherwise.
    private static func shouldFallbackCallRead(_ error: AppFailure) -> Bool {
        error == .locked || error == .outcomeUnknown
    }
    private func scheduleMarkRead() {
        guard markReadTask == nil, pendingMark != nil else { return }
        let current = epoch
        markReadTask = Task { @MainActor [weak self, repository, account, conversation] in
            // Yield once so all synchronous `willDisplay` calls in one layout pass coalesce onto
            // the single newest visible incoming row before hitting the SDK.
            await Task.yield()
            while !Task.isCancelled, let self, self.epoch == current, let target = self.pendingMark {
                self.pendingMark = nil
                guard Self.advancesRead(target, past: self.lastMarked) else { continue }
                let previous = self.lastMarked
                let fallback = self.fallbackReadAnchor(for: target)
                self.lastMarked = target
                let result = await repository.markRead(account: account, conversation: conversation, message: target.id)
                if case .success = result, !Task.isCancelled {
                    self.emit(.readMarked(target.id))
                } else if case .failure(let error) = result, Self.shouldFallbackCallRead(error), !Task.isCancelled, let fallback {
                    let fallbackResult = await repository.markRead(account: account, conversation: conversation, message: fallback.id)
                    if case .success = fallbackResult, !Task.isCancelled {
                        if self.epoch == current { self.lastMarked = fallback }
                        self.emit(.readMarked(fallback.id))
                        continue
                    }
                }
                guard !Task.isCancelled, self.epoch == current else { return }
                if case .failure = result, self.lastMarked?.id == target.id { self.lastMarked = previous }
            }
            if let self, self.epoch == current { self.markReadTask = nil }
        }
    }
    /// Typing is best effort: at most one start per four seconds while the draft has text, and
    /// one stop when it empties, is sent, or the chat goes away. Failures are ignored.
    private func typing(active: Bool) {
        let time = now()
        if active {
            if let sent = typingSentAt, time.timeIntervalSince(sent) < 4 { return }
            typingSentAt = time
        } else {
            guard typingSentAt != nil else { return }
            typingSentAt = nil
        }
        sideTasks.removeAll { $0.isCancelled }
        let isGroup = state.isGroup
        sideTasks.append(Task { [repository, account, conversation] in _ = await repository.setTyping(account: account, conversation: conversation, isGroup: isGroup, active: active) })
    }
    private func restoreDraft() {
        guard composerDraft.text.isEmpty, timelineState.composer == nil else { return }
        let current = epoch
        sideTasks.append(Task { [weak self, repository, account, conversation] in
            let draft = await repository.draft(account: account, conversation: conversation)
            guard let self, self.epoch == current, self.composerDraft.text.isEmpty, !draft.isEmpty else { return }
            self.composerDraft.text = draft
        })
    }
    private func saveDraft(_ text: String) {
        sideTasks.append(Task { [repository, account, conversation] in await repository.saveDraft(account: account, conversation: conversation, text: text) })
    }

    /// Known participants the SDK verified as AI agents, read once when the chat opens (one contact list read).
    private func loadAgentAuthors() {
        sideTasks.append(Task { [weak self, repository, account] in
            let authors = await repository.agentAuthors(account: account)
            guard let self, !Task.isCancelled else { return }
            self.state.agentAuthors = authors
            if !self.state.isGroup, !self.state.peerIsAgent, let anchor = self.state.messages.first(where: { $0.isOwn == false && $0.authorAnchor != nil })?.authorAnchor {
                self.state.peerIsAgent = authors.contains(anchor)
            }
        })
    }

    // MARK: Identity

    /// Follows the direct peer's identity and encryption state while the chat is shown.
    private func startIdentity() {
        guard !state.isGroup, let contact = peerContact else { return }
        if review == nil {
            review = IdentityReview(repository: identityRepository, account: account, contact: contact, name: state.displayTitle, conversation: conversation) { [weak self] panel in self?.state.identity = panel }
        }
        review?.start()
    }
    private func stopIdentity() {
        review?.stop(); review = nil; state.identity = IdentityPanel()
    }

    // MARK: Details

    private func openDetails() {
        state.details = ChatDetailsState()
        let anchor = state.isGroup ? nil : state.messages.first(where: { $0.isOwn == false && $0.authorAnchor != nil })?.authorAnchor
        detailsTask?.cancel()
        detailsTask = Task { [weak self, repository, account, conversation] in
            let result = await repository.details(account: account, conversation: conversation, peerAnchor: anchor)
            let storage = await repository.mediaUsage(account: account, conversation: conversation)
            guard !Task.isCancelled, let self, self.state.details != nil else { return }
            switch result {
            case .success(let details):
                self.state.details = ChatDetailsState(loading: false, details: details)
                // A chat opened without a directory row learns its peer and display name here.
                if let name = details.peerName, !name.isEmpty, self.state.displayTitle == self.conversation {
                    self.state.displayTitle = name
                }
                if self.peerContact == nil, !self.state.isGroup, let principal = details.peerPrincipal {
                    self.peerContact = principal
                    self.startIdentity()
                    self.loadPeerAvatar()
                    if self.state.agentAuthors.contains(principal) { self.state.peerIsAgent = true }
                }
            case .failure(let error): self.state.details = ChatDetailsState(loading: false, failure: error)
            }
            self.state.details?.storage = storage
        }
    }
    /// Clears this conversation's downloaded media after the user confirmed; items whose relay
    /// window passed cannot be downloaded again.
    private func clearConversationMedia() {
        guard state.details?.confirmClear == true else { return }
        state.details?.confirmClear = false
        for task in mediaTasks.values { task.cancel() }
        mediaTasks = [:]
        detailsTask = Task { [weak self, repository, account, conversation] in
            await repository.purgeConversationMedia(account: account, conversation: conversation)
            let storage = await repository.mediaUsage(account: account, conversation: conversation)
            guard !Task.isCancelled, let self else { return }
            self.state.details?.storage = storage
            self.state.media = [:]; self.state.preview = nil
            self.syncMedia()
        }
    }
    private func setMuted(_ muted: Bool) {
        guard var details = state.details, !details.muting, details.details != nil else { return }
        details.muting = true; details.failure = nil; state.details = details
        let operationID = UUID().uuidString
        detailsTask = Task { [weak self, repository, account, conversation] in
            let result = await repository.setMuted(account: account, conversation: conversation, muted: muted, operationID: operationID)
            guard !Task.isCancelled, let self, var current = self.state.details, let known = current.details else { return }
            current.muting = false
            switch result {
            case .success(let value): current.details = ChatDetails(muted: value, muteUntil: nil, peerPrincipal: known.peerPrincipal, peerName: known.peerName)
            case .failure(let error): current.failure = error
            }
            self.state.details = current
        }
    }

    public func settle() async {
        await review?.settle()
        await mutation?.value; await enqueueChainTask?.value; await outboxTask?.value; await detailsTask?.value
        while true {
            let current = readID
            await enqueueChainTask?.value; await outboxTask?.value
            for (key, task) in mediaTasks where key.hasPrefix("end:") || key.hasPrefix("queue:") {
                await task.value
            }
            await load?.value; await older?.value
            await markReadTask?.value
            for task in sideTasks { await task.value }
            let hasActiveEndOrQueue = mediaTasks.keys.contains { $0.hasPrefix("end:") || $0.hasPrefix("queue:") }
            if current == readID && markReadTask == nil && pendingMark == nil && !hasActiveEndOrQueue { break }
        }
    }
    private static func held(_ pending: PendingChatMutation) -> HeldMutation? {
        switch pending.key.kind {
        case .edit: return .revision(operationID: pending.operationID, messageID: pending.key.message, text: pending.key.text, reply: false)
        case .reply: return .revision(operationID: pending.operationID, messageID: pending.key.message, text: pending.key.text, reply: true)
        case .react: return .reaction(operationID: pending.operationID, messageID: pending.key.message, token: pending.key.token, remove: pending.key.remove)
        case .deletion:
            guard let scope = MessageDeleteScope(rawValue: pending.key.scope) else { return nil }
            return .deletion(operationID: pending.operationID, messageID: pending.key.message, scope: scope)
        }
    }
    private func resolvePeer() {
        guard !state.isGroup, state.displayTitle == conversation || peerContact == nil else { return }
        let current = epoch
        let anchor = state.messages.first(where: { $0.isOwn == false && $0.authorAnchor != nil })?.authorAnchor
        let task = Task { [weak self, repository, account, conversation] in
            guard case .success(let details) = await repository.details(account: account, conversation: conversation, peerAnchor: anchor),
                  !Task.isCancelled, let self, self.epoch == current else { return }
            if let name = details.peerName, !name.isEmpty, self.state.displayTitle == self.conversation {
                self.state.displayTitle = name
            }
            if self.peerContact == nil, let principal = details.peerPrincipal, !principal.isEmpty {
                self.peerContact = principal
                self.startIdentity()
                self.loadPeerAvatar()
                if self.state.agentAuthors.contains(principal) { self.state.peerIsAgent = true }
            }
        }
        sideTasks.append(task)
    }
    private func loadPeerAvatar() {
        guard !state.isGroup, let peer = peerContact else { return }
        let current = epoch
        let task = Task { [weak self, avatars, account] in
            if case .success(let record) = await avatars.contactAvatar(account: account, contact: peer, includeBytes: true),
               !Task.isCancelled, let self, self.epoch == current {
                self.state.peerAvatar = (record.hasAvatar && record.availability == .ready) ? record.pngData : nil
            }
        }
        sideTasks.append(task)
    }
    deinit { load?.cancel(); older?.cancel(); mutation?.cancel(); observer?.cancel(); outboxTask?.cancel(); detailsTask?.cancel(); markReadTask?.cancel() }
}
