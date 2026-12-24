// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
#if canImport(Photos)
import Photos
#endif
import AppData
import FeatureCards
import FeatureChat
import RFMedia

/// The group chat on the shared `ChatScreen`: maps `MlsGroupSession` snapshots to `ChatState` and handles the actions a
/// group supports (send, attachments, retry, load older, delete, refresh, reply, mentions). Direct-chat actions that do not
/// apply (calls, forward) are ignored. Sends go to the session, which keeps the outcome if this model goes away.
@Observable @MainActor public final class MlsGroupChatModel {
    /// Non-draft timeline state observed by `ChatScreen`. Never mutated on keystrokes.
    public private(set) var timelineState: ChatState
    /// Isolated observable composer draft holder.
    public let composerDraft = ChatComposerDraft()
    public var state: ChatState {
        get {
            var copy = timelineState
            copy.draft = composerDraft.text
            return copy
        }
        set {
            var next = newValue
            let nextDraft = next.draft
            next.draft = ""
            if timelineState != next { timelineState = next }
            if composerDraft.text != nextDraft { composerDraft.text = nextDraft }
        }
    }
    public let groupID: String
    @ObservationIgnored let session: MlsGroupSession
    @ObservationIgnored let cards: any CardsRepository
    @ObservationIgnored private let openInfo: () -> Void
    @ObservationIgnored private let openInvite: () -> Void
    @ObservationIgnored private let requestPermission: (DevicePermission, @escaping @MainActor (Bool) -> Void) -> Void
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var mediaTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    @ObservationIgnored private var loadedAvatarID: String?
    @ObservationIgnored private var mediaEpoch: UInt64 = 0
    @ObservationIgnored var cardEpoch: UInt64 = 0
    @ObservationIgnored var cardsTask: Task<Void, Never>?
    @ObservationIgnored var cardsObserver: Task<Void, Never>?
    @ObservationIgnored var cardsPending = false
    @ObservationIgnored var cardDark = false
    @ObservationIgnored var cardLocale = Locale.current.identifier(.bcp47)
    @ObservationIgnored var cardEventsInFlight: [String: Int] = [:]
    @ObservationIgnored var cardsOpening: Set<String> = []
    @ObservationIgnored var lastSyncedCardPosts: [MlsCardTarget] = []
    @ObservationIgnored private var pendingSave: URL?
    @ObservationIgnored private var pendingPreviewID: String?
    @ObservationIgnored private var mentionMembersTask: Task<Void, Never>?
    @ObservationIgnored private var enqueueSendTask: Task<Void, Never>?
    @ObservationIgnored private var tempMediaDirectory: URL?
    @ObservationIgnored private var appeared = false
    @ObservationIgnored private var mentions: [String: String] = [:]   // anchor -> inserted "@Name"
    @ObservationIgnored private var replyTo: String?
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(
        session: MlsGroupSession,
        groupID: String,
        title: String,
        cards: any CardsRepository = UnavailableCardsRepository(),
        openInfo: @escaping () -> Void,
        openInvite: @escaping () -> Void = {},
        requestPermission: @escaping (DevicePermission, @escaping @MainActor (Bool) -> Void) -> Void = { _, done in done(false) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.cards = cards
        self.groupID = groupID
        self.openInfo = openInfo
        self.openInvite = openInvite
        self.requestPermission = requestPermission
        self.now = now
        var initial = ChatState(loading: true)
        initial.isGroup = true; initial.conversationID = groupID; initial.displayTitle = title; initial.mls = MlsChatState()
        timelineState = initial
    }

    public var cardImages: CardImageProvider {
        let cards = self.cards, account = session.account
        return CardImageProvider { ref, attachment in await cards.image(account: account, surfaceRef: ref, attachment: attachment) }
    }

    public func send(_ action: ChatAction) {
        switch action {
        case .appeared: appear()
        case .disappeared: disappear(conceal: false)
        case .conceal: disappear(conceal: true)
        case .refresh: Task { [session, groupID] in
            await session.refresh(groupID)
            if await session.timelineSnapshot(groupID).phase != .ready { await session.loadNewest(groupID) }
        }
        case .loadOlder: Task { [session, groupID] in await session.loadOlder(groupID) }
        case .jumpToLatest: Task { [session, groupID] in await session.loadNewest(groupID) }
        case .draftChanged(let text):
            if text.utf8.count <= 65_536, composerDraft.text != text { composerDraft.text = text }
            if canSendNow, MlsMentionAutocomplete.activeToken(in: text) != nil {
                ensureMentionCandidatesLoaded()
            }
        case .send: submit()
        case .attachRequested:
            guard canSendNow, !state.staging, !state.sending else { return }
            state.attachSheet = true
        case .closeAttach:
            state.attachSheet = false
        case .cameraRequested:
            state.attachSheet = false
            guard canSendNow else { return }
            requestPermission(.camera) { [weak self] granted in
                self?.send(.permissionResolved(.camera, granted: granted))
            }
        case .permissionResolved(let permission, let granted):
            switch permission {
            case .camera: state.cameraActive = granted
            case .photoAdd:
                guard let url = pendingSave else { return }
                pendingSave = nil
                if granted { savePhotoToLibrary(url) } else { state.photoSaved = false }
            default: break
            }
        case .photoSaved(let saved):
            state.photoSaved = saved
        case .attachPicked(let picked):
            state.attachSheet = false
            state.cameraActive = false
            stageMedia(picked)
        case .sendSticker(let packID, let stickerID):
            sendSticker(packID: packID, stickerID: stickerID)
        case .removeDraftItem(let index):
            guard var draft = state.mediaDraft, draft.items.indices.contains(index) else { return }
            let removed = draft.items.remove(at: index).file
            draft.fileItems.remove(removed)
            try? FileManager.default.removeItem(at: removed)
            state.mediaDraft = draft.items.isEmpty ? nil : draft
        case .draftCaptionChanged(let text):
            guard text.utf8.count <= 65_536 else { return }
            state.mediaDraft?.caption = text
        case .cancelMediaDraft:
            discardMediaDraft()
        case .sendMediaDraft:
            sendMediaDraft()
        case .mediaTapped(let id):
            mediaTapped(id)
        case .revealMedia(let id):
            state.revealed.insert(id)
        case .cancelMedia(let id):
            if pendingPreviewID == id { pendingPreviewID = nil }
            mediaTasks[id]?.cancel(); mediaTasks[id] = nil
            state.media[id] = .idle
        case .closePreview:
            pendingPreviewID = nil
            state.preview = nil; state.photoSaved = nil
        case .saveToPhotos(let id):
            let item = attachmentRecord(id)
            guard case .ready(let url)? = state.media[id], [.image, .animated, .video].contains(ChatViewModel.previewKind(url, mime: item?.mime, fileName: item?.name)) else { return }
            pendingSave = url; state.photoSaved = nil
            requestPermission(.photoAdd) { [weak self] granted in
                self?.send(.permissionResolved(.photoAdd, granted: granted))
            }
        case .shareMedia(let id):
            shareAttachment(id)
        case .shareFinished:
            if let share = state.shareFile, let dir = tempMediaDirectory, share.standardizedFileURL.deletingLastPathComponent() == dir.standardizedFileURL {
                try? FileManager.default.removeItem(at: share)
            }
            state.shareFile = nil
        case .openAlbum(let id):
            if state.messages.contains(where: { $0.id == id && $0.attachments.count > 1 }) { state.album = id }
        case .closeAlbum:
            state.album = nil
        case .beginReply(let id): state.actionTarget = nil; beginReply(id)
        case .beginEdit(let id): state.actionTarget = nil; beginEdit(id)
        case .beginReact(let id):
            state.actionTarget = nil
            if state.mls?.readOnly == nil, isActionablePost(id) {
                state.reactionTarget = id
                state.reactionRemove = false
            }
        case .reactionMode(let remove):
            state.reactionRemove = remove
        case .chooseReaction(let token):
            let wasQuickBar = state.reactionTarget == nil && state.actionTarget != nil
            let id = state.reactionTarget ?? state.actionTarget
            state.reactionTarget = nil
            state.actionTarget = nil
            state.reactionRemove = false
            guard let id, state.mls?.readOnly == nil, ChatReactionPalette.accepts(token), isActionablePost(id) else { return }
            let alreadyMine = wasQuickBar && (state.messages.first(where: { $0.id == id })?.reactions.contains(where: { $0.token == token && $0.mine }) == true)
            Task { [session, groupID] in _ = await session.reactPost(groupID, postID: id, token: token, remove: alreadyMine) }
        case .removeReaction(let token):
            let id = state.reactionTarget ?? state.actionTarget
            state.reactionTarget = nil
            state.actionTarget = nil
            state.reactionRemove = false
            guard let id, state.mls?.readOnly == nil, ChatReactionPalette.accepts(token), isActionablePost(id) else { return }
            Task { [session, groupID] in _ = await session.reactPost(groupID, postID: id, token: token, remove: true) }
        case .cancelReaction:
            state.reactionTarget = nil
            state.reactionRemove = false
        case .cancelComposer:
            if case .edit(_, let previous)? = timelineState.composer {
                composerDraft.text = previous
            }
            timelineState.composer = nil
            replyTo = nil
        case .openActions(let id): if isActionablePost(id) { state.actionTarget = id }
        case .closeActions: state.actionTarget = nil
        case .selectText(let id): state.actionTarget = nil; if isActionablePost(id) { state.textSelectionTarget = id }
        case .closeTextSelection: state.textSelectionTarget = nil
        case .detailsRequested: openInfo()
        case .mlsRetry(let id): Task { [session, groupID] in await session.retry(groupID, localID: id) }
        case .mlsDiscard(let id): Task { [session, groupID] in await session.discard(groupID, localID: id) }
        case .mlsRequestDelete(let id):
            state.actionTarget = nil
            guard state.mls?.readOnly == nil, isDeletablePost(id) else { return }
            state.mls?.deleteTarget = id
        case .mlsCancelDelete: state.mls?.deleteTarget = nil
        case .mlsConfirmDelete:
            guard let id = state.mls?.deleteTarget else { return }
            state.mls?.deleteTarget = nil
            Task { [session, groupID] in await session.deletePost(groupID, postID: id) }
        case .mlsMention(let anchor): mention(anchor)
        case .mlsDismissError:
            state.failure = nil
            Task { [session, groupID] in await session.clearActionError(groupID); await session.clearAdminNotice(groupID) }
        case .mlsSkipCatchUp: if case .running(_, _, false, _)? = state.mls?.catchUp { state.mls?.skipDialog = true }
        case .mlsCancelSkip: state.mls?.skipDialog = false
        case .mlsConfirmSkip:
            // The only path to `skip: true`: the dialog's destructive button.
            guard state.mls?.skipDialog == true else { return }
            state.mls?.skipDialog = false
            Task { [session, groupID] in await session.skipCatchUp(groupID) }
        case .mlsHideBanner(let code): Task { [session, groupID] in await session.hideWarning(groupID, code: code) }
        case .mlsShowUndecryptable: state.mls?.scrollSerial += 1
        case .mlsVoid(let logSeq): state.mls?.voidTarget = logSeq
        case .mlsCancelVoid: state.mls?.voidTarget = nil
        case .mlsConfirmVoid:
            guard let logSeq = state.mls?.voidTarget else { return }
            state.mls?.voidTarget = nil
            Task { [session, groupID] in await session.void(groupID, logSeq: logSeq) }
        case .cardEvent, .cardAnswer, .cardResync, .appearance: handleCards(action)
        case .mlsOpenInvite: openInvite()
        default: break
        }
    }

    private var canSendNow: Bool {
        let nowMillis = Int64(now().timeIntervalSince1970 * 1000)
        return state.mls?.readOnly == nil && (state.mls?.composerOffUntil ?? 0) <= nowMillis
    }

    private func appear() {
        guard !appeared else { return }
        appeared = true
        observeCards()
        observer = Task { [weak self] in
            guard let session = self?.session, let group = self?.groupID else { return }
            let changes = await session.changes()
            await self?.reload()
            await session.open(group)
            await session.openMembers(group)
            await self?.reload()
            await session.markRead(group)
            for await _ in changes {
                await self?.reload()
                await session.markRead(group)
            }
        }
    }
    private func disappear(conceal: Bool) {
        appeared = false
        observer?.cancel(); observer = nil
        avatarTask?.cancel(); avatarTask = nil
        mentionMembersTask?.cancel(); mentionMembersTask = nil
        stopMedia(conceal: conceal)
        stopCards()
        Task { [session, groupID] in
            if !conceal { await session.markRead(groupID) }
            await session.close(groupID)
        }
    }

    private func reload() async {
        let snapshot = await session.timelineSnapshot(groupID)
        let candidates = await session.mentionCandidates(groupID)
        let info = await session.group(groupID)
        let named = info?.name
        let admin = await session.adminSnapshot(groupID)
        var mls = state.mls ?? MlsChatState()
        let locallyMuted = MlsLocalMemberMuteStore.shared.mutedAnchors(for: groupID)
        if locallyMuted.isEmpty {
            mls.entries = snapshot.entries
        } else {
            mls.entries = snapshot.entries.filter { entry in
                if case .post(let row) = entry, !row.isMine, let anchor = row.post.author?.anchor, locallyMuted.contains(anchor) {
                    return false
                }
                return true
            }
        }
        mls.readOnly = snapshot.readOnly; mls.composerOffUntil = snapshot.composerOffUntil
        mls.mentionCandidates = candidates
        // M3: banners and the privacy ETA come from the session's snapshots; a read-only group shows none.
        let nowMillis = Int64(now().timeIntervalSince1970 * 1000)
        mls.catchUp = admin.catchUp; mls.banners = admin.banners; mls.rejectedLogSeq = admin.rejectedLogSeq
        mls.privacyEta = snapshot.readOnly == nil ? info.flatMap { MlsPrivacyRule.eta($0.privacyDelay, now: nowMillis) } : nil
        if case .running(_, _, true, _)? = admin.catchUp { mls.skipDialog = false }
        if admin.catchUp == nil { mls.skipDialog = false }
        if snapshot.readOnly != nil { mls.voidTarget = nil }
        let voidError = admin.notice.flatMap { $0.kind == .void ? $0.error : nil }
        let phaseError: MlsGroupError? = if case .failed(let error) = snapshot.phase { error } else { nil }
        let candidateError = snapshot.actionError ?? voidError ?? phaseError
        let infoSyncing = info?.isSyncing == true
        if let candidateError, candidateError.isReadinessRefusal {
            mls.syncing = true
            mls.actionError = nil
        } else {
            mls.syncing = infoSyncing
            mls.actionError = candidateError
        }
        mls.mutationNotice = snapshot.mutationNotice
        let records = mls.messageRecords()
        var lookup: [(id: String, postID: String, index: Int)] = []
        for message in records where message.kind != .deleted {
            for item in message.attachments {
                lookup.append((id: item.id, postID: item.messageID, index: item.index))
            }
        }
        let cached = lookup.isEmpty ? [:] : await session.cachedAttachmentURLs(groupID, items: lookup)
        guard appeared else { return }
        var next = state
        next.mls = mls
        next.messages = records
        next.loading = snapshot.phase == .loading
        next.olderAvailable = snapshot.olderAvailable; next.loadingOlder = snapshot.loadingOlder; next.detached = snapshot.detached
        if let named, !named.isEmpty { next.displayTitle = named }
        let autoDownloadStickers = hydrateAttachmentStates(in: &next, cached: cached)
        if next != state { state = next }
        for sticker in autoDownloadStickers { downloadAttachment(sticker) }
        syncGroupAvatar(info?.avatar)
        syncCardStates()
    }

    private func syncGroupAvatar(_ avatar: MlsGroupAvatar?) {
        guard let avatar else {
            if loadedAvatarID != nil || state.peerAvatar != nil {
                avatarTask?.cancel(); avatarTask = nil
                loadedAvatarID = nil
                state.peerAvatar = nil
            }
            return
        }
        guard loadedAvatarID != avatar.avatarID else { return }
        loadedAvatarID = avatar.avatarID
        avatarTask?.cancel()
        let avatarID = avatar.avatarID
        avatarTask = Task { [weak self, session, groupID] in
            guard case .success(let result) = await session.avatarGet(groupID),
                  !Task.isCancelled,
                  let path = result.path, !path.isEmpty else {
                if let self, self.loadedAvatarID == avatarID { self.loadedAvatarID = nil }
                return
            }
            let data: Data? = await Task.detached(priority: .utility) {
                try? Data(contentsOf: URL(fileURLWithPath: path))
            }.value
            guard !Task.isCancelled, let self, self.loadedAvatarID == avatarID else { return }
            self.state.peerAvatar = (data?.isEmpty == false) ? data : nil
        }
    }

    // MARK: Attachments (send + receive)

    private func ensureTempDirectory() -> URL? {
        if let existing = tempMediaDirectory { return existing }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ramflux-mls-media-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            tempMediaDirectory = dir
            return dir
        } catch {
            return nil
        }
    }

    private func stopMedia(conceal: Bool) {
        mediaEpoch &+= 1
        for task in mediaTasks.values { task.cancel() }
        mediaTasks.removeAll()
        pendingSave = nil
        pendingPreviewID = nil
        discardMediaDraft()
        if let dir = tempMediaDirectory {
            try? FileManager.default.removeItem(at: dir)
            tempMediaDirectory = nil
        }
        state.attachSheet = false
        state.cameraActive = false
        state.staging = false
        state.sending = false
        state.media = [:]
        state.revealed = []
        state.preview = nil
        state.album = nil
        state.shareFile = nil
        state.photoSaved = nil
        if conceal { ImagePipeline.shared.purge() }
    }

    private func stageMedia(_ picked: [PickedMedia]) {
        guard canSendNow, !picked.isEmpty, mediaTasks["stage"] == nil, state.mediaDraft == nil else {
            for item in picked { try? FileManager.default.removeItem(at: item.url) }
            return
        }
        guard let dir = ensureTempDirectory() else {
            for item in picked { try? FileManager.default.removeItem(at: item.url) }
            state.failure = .localStorage
            return
        }
        let current = mediaEpoch
        let operationID = UUID().uuidString
        state.staging = true
        state.failure = nil
        mediaTasks["stage"] = Task { [weak self] in
            let staged = await ChatMediaStager.stage(picked, into: dir)
            guard let self, self.mediaEpoch == current else {
                if case .success(let value) = staged {
                    for upload in value.uploads { try? FileManager.default.removeItem(at: upload.file) }
                }
                return
            }
            self.mediaTasks["stage"] = nil
            self.state.staging = false
            switch staged {
            case .success(let value):
                self.state.mediaDraft = MediaDraft(operationID: operationID, items: value.uploads, fileItems: value.files)
            case .failure(let error):
                self.state.failure = error
            }
        }
    }

    private func discardMediaDraft() {
        guard let draft = state.mediaDraft else { return }
        state.mediaDraft = nil
        for item in draft.items { try? FileManager.default.removeItem(at: item.file) }
    }

    private func sendMediaDraft() {
        guard canSendNow, let draft = state.mediaDraft, !draft.items.isEmpty else { return }
        state.mediaDraft = nil
        let caption = draft.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchors = MlsMentionAutocomplete.resolvedMentions(in: caption, recorded: mentions)
        let reply = replyTo
        state.composer = nil; replyTo = nil; mentions = [:]
        state.sending = true
        state.failure = nil
        let current = mediaEpoch
        let stagedUploads = draft.items
        mediaTasks["upload"]?.cancel()
        mediaTasks["upload"] = Task { [weak self, session, groupID] in
            let uploadItems: [MlsUploadItem]? = await Task.detached(priority: .userInitiated) {
                defer {
                    for item in stagedUploads { try? FileManager.default.removeItem(at: item.file) }
                }
                var payloads: [MlsUploadItem] = []
                payloads.reserveCapacity(stagedUploads.count)
                for item in stagedUploads {
                    guard let data = try? Data(contentsOf: item.file) else { return nil }
                    payloads.append(MlsUploadItem(fileName: item.fileName, mime: item.mime, data: data, metadata: item.metadata))
                }
                return payloads
            }.value
            guard let self, self.mediaEpoch == current, !Task.isCancelled else { return }
            guard let uploadItems, !uploadItems.isEmpty else {
                self.mediaTasks["upload"] = nil
                self.state.sending = false
                self.state.failure = .localStorage
                return
            }
            let result = await session.sendAttachments(
                groupID,
                items: uploadItems,
                caption: caption.isEmpty ? nil : caption,
                replyTo: reply,
                mentions: anchors
            )
            guard self.mediaEpoch == current, !Task.isCancelled else { return }
            self.mediaTasks["upload"] = nil
            self.state.sending = false
            switch result {
            case .success:
                await self.reload()
            case .failure(let error):
                self.state.mls?.actionError = error
            }
        }
    }

    private func sendSticker(packID: String, stickerID: String) {
        guard canSendNow, !state.staging, !state.sending else { return }
        guard let payload = StickerCatalog.shared.loadPayload(packID: packID, stickerID: stickerID) else {
            state.failure = .invalidInput
            return
        }
        let reply = replyTo
        state.composer = nil; replyTo = nil; mentions = [:]
        state.sending = true
        state.failure = nil
        let current = mediaEpoch
        let metadata = MediaMetadata(
            width: payload.item.width,
            height: payload.item.height,
            durationMs: nil,
            animated: false,
            thumbnail: MediaMetadata.Thumbnail(
                width: 192,
                height: 192,
                jpeg: payload.thumbData,
                mime: "image/webp"
            )
        )
        let uploadItem = MlsUploadItem(
            fileName: payload.fileName,
            mime: "image/webp",
            data: payload.mainData,
            metadata: metadata
        )
        mediaTasks["upload"]?.cancel()
        mediaTasks["upload"] = Task { [weak self, session, groupID] in
            let result = await session.sendAttachments(
                groupID,
                items: [uploadItem],
                caption: nil,
                replyTo: reply,
                mentions: []
            )
            guard let self, self.mediaEpoch == current, !Task.isCancelled else { return }
            self.mediaTasks["upload"] = nil
            self.state.sending = false
            switch result {
            case .success:
                await self.reload()
            case .failure(let error):
                self.state.mls?.actionError = error
            }
        }
    }

    private func attachmentRecord(_ id: String) -> AttachmentRecord? {
        for message in state.messages {
            if let found = message.attachments.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    private func hydrateAttachmentStates(in next: inout ChatState, cached: [String: URL]) -> [AttachmentRecord] {
        var present: [String: AttachmentRecord] = [:]
        for message in next.messages where message.kind != .deleted {
            for item in message.attachments { present[item.id] = item }
        }
        for id in Array(next.media.keys) where present[id] == nil {
            if pendingPreviewID == id { pendingPreviewID = nil }
            next.media[id] = nil
            mediaTasks[id]?.cancel()
            mediaTasks[id] = nil
        }
        let nowDate = now()
        var stickersToDownload: [AttachmentRecord] = []
        for item in present.values {
            if let cachedURL = cached[item.id] {
                next.media[item.id] = .ready(cachedURL)
                continue
            }
            if case .ready? = next.media[item.id] {
                // Previously cached file was removed or evicted from disk: fall back honestly.
                next.media[item.id] = item.isExpired(now: nowDate) ? .expired : .idle
                if item.isStickerAttachment, !item.isExpired(now: nowDate) {
                    stickersToDownload.append(item)
                }
                continue
            }
            guard next.media[item.id] == nil else { continue }
            if item.isExpired(now: nowDate) {
                next.media[item.id] = .expired
            } else if item.isStickerAttachment {
                next.media[item.id] = .idle
                stickersToDownload.append(item)
            } else {
                next.media[item.id] = .idle
            }
        }
        return stickersToDownload
    }

    private func shareAttachment(_ id: String) {
        guard case .ready(let url)? = state.media[id], let item = attachmentRecord(id) else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            state.media[id] = item.isExpired(now: now()) ? .expired : .idle
            return
        }
        if let dir = ensureTempDirectory() {
            let resolvedExt = MediaPreviewFile.resolvedExtension(for: url, declaredMime: item.mime, declaredFileName: item.name)
            let safeName = MediaPreviewFile.safeFileName(rawName: item.name, resolvedExtension: resolvedExt, fallbackStem: "attachment")
            let target = dir.appendingPathComponent(UUID().uuidString + "-" + safeName)
            do {
                do {
                    try FileManager.default.linkItem(at: url, to: target)
                } catch {
                    try FileManager.default.copyItem(at: url, to: target)
                }
                state.shareFile = target
                return
            } catch {}
        }
        state.shareFile = url
    }

    private func mediaTapped(_ id: String) {
        guard let item = attachmentRecord(id) else { return }
        switch state.media[id] {
        case .ready(let url)?:
            if FileManager.default.fileExists(atPath: url.path) {
                pendingPreviewID = nil
                openPreview(for: item, url: url)
            } else if item.isExpired(now: now()) {
                pendingPreviewID = nil
                state.media[id] = .expired
            } else {
                state.media[id] = .idle
                state.revealed.insert(id)
                pendingPreviewID = id
                downloadAttachment(item)
            }
        case .downloading?:
            pendingPreviewID = id
        case .idle?, .blockedByPolicy?, nil:
            state.revealed.insert(id)
            pendingPreviewID = id
            downloadAttachment(item)
        case .failed(_, let retryable)? where retryable:
            pendingPreviewID = id
            downloadAttachment(item)
        default: break
        }
    }

    private func openPreview(for item: AttachmentRecord, url: URL) {
        state.preview = MediaPreview(
            attachmentID: item.id,
            file: url,
            kind: ChatViewModel.previewKind(url, mime: item.mime, fileName: item.name),
            mime: item.mime,
            fileName: item.name
        )
    }

    private func downloadAttachment(_ item: AttachmentRecord) {
        guard mediaTasks[item.id] == nil else { return }
        let current = mediaEpoch
        state.media[item.id] = .downloading
        mediaTasks[item.id] = Task { [weak self, session, groupID] in
            let result = await session.downloadAttachmentToCache(
                groupID,
                postID: item.messageID,
                index: item.index,
                declaredMime: item.mime,
                declaredFileName: item.name
            )
            guard let self, self.mediaEpoch == current, !Task.isCancelled else { return }
            self.mediaTasks[item.id] = nil
            switch result {
            case .failure(let error):
                if self.pendingPreviewID == item.id { self.pendingPreviewID = nil }
                let retryable = error != .notMember && error != .groupDissolved && error != .banned
                let failure: AppFailure = switch error {
                case .offline: .offline
                case .generic("local_storage"): .localStorage
                default: .failed
                }
                self.state.media[item.id] = .failed(failure, retryable: retryable)
            case .success(let target):
                self.state.media[item.id] = .ready(target)
                if self.pendingPreviewID == item.id {
                    self.pendingPreviewID = nil
                    self.openPreview(for: item, url: target)
                }
            }
        }
    }

    private func savePhotoToLibrary(_ url: URL) {
        #if canImport(Photos)
        let current = mediaEpoch
        let isVideo = ChatViewModel.previewKind(url) == .video
        mediaTasks["save"] = Task { [weak self] in
            let preparedVideo: VideoPlaybackFile? = isVideo ? (try? VideoPlaybackFile.prepare(source: url)) : nil
            let fileToSave = preparedVideo?.url ?? url
            defer { preparedVideo?.cleanup() }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    if isVideo { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileToSave) }
                    else { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileToSave) }
                }
                guard let self, self.mediaEpoch == current else { return }
                self.state.photoSaved = true
            } catch {
                guard let self, self.mediaEpoch == current else { return }
                self.state.photoSaved = false
            }
        }
        #else
        state.photoSaved = false
        #endif
    }

    private func isActionablePost(_ id: String) -> Bool {
        guard state.messages.contains(where: { $0.id == id && $0.kind != .deleted && $0.kind != .callHistory }) else { return false }
        if let entries = state.mls?.entries, !entries.isEmpty {
            return entries.contains {
                if case .post(let row) = $0 { row.post.postID == id && !row.isDeleted && row.post.logSeq != nil } else { false }
            }
        }
        return true
    }

    private func isDeletablePost(_ id: String) -> Bool {
        guard let entries = state.mls?.entries else { return false }
        return entries.contains {
            if case .post(let row) = $0 { row.post.postID == id && row.canDelete && !row.isDeleted && !row.deleting && row.post.logSeq != nil } else { false }
        }
    }

    private func beginReply(_ id: String) {
        guard state.mls?.readOnly == nil, isActionablePost(id), let record = state.messages.first(where: { $0.id == id }) else { return }
        replyTo = id
        var preview = ""
        if case .text(let text) = record.kind { preview = String(text.prefix(120)) }
        state.composer = .reply(messageID: id, preview: preview)
    }
    private func beginEdit(_ id: String) {
        guard state.mls?.readOnly == nil, isActionablePost(id), let record = state.messages.first(where: { $0.id == id }), record.isOwn == true, case .text(let current) = record.kind else { return }
        replyTo = nil
        timelineState.composer = .edit(messageID: id, previousDraft: composerDraft.text)
        composerDraft.text = current
    }
    private func ensureMentionCandidatesLoaded() {
        guard mentionMembersTask == nil else { return }
        mentionMembersTask = Task { [weak self, session, groupID] in
            defer { Task { @MainActor [weak self] in self?.mentionMembersTask = nil } }
            let snapshot = await session.membersSnapshot(groupID)
            switch snapshot.phase {
            case .idle:
                await session.openMembers(groupID)
            case .pageError:
                await session.retryMembers(groupID)
            case .done, .loading:
                break
            }
            if await session.membersSnapshot(groupID).hasMore {
                await session.loadAllMembers(groupID)
            }
            await self?.reload()
        }
    }

    private func mention(_ anchor: String) {
        guard canSendNow,
              let member = timelineState.mls?.mentionCandidates.first(where: { !$0.isMe && $0.anchor == anchor }) else { return }
        let name = MlsMentionAutocomplete.insertableDisplayName(for: member, locale: .current)
        let result = MlsMentionAutocomplete.applySelection(in: composerDraft.text, displayName: name)
        guard result.text.utf8.count <= 65_536 else { return }
        mentions[anchor] = result.insertedToken
        composerDraft.text = result.text
    }
    private func submit() {
        // The limit is checked against the clock here, not against a snapshot that may be stale.
        guard canSendNow else { return }
        let text = composerDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if case .edit(let editID, let previousDraft)? = timelineState.composer {
            guard isActionablePost(editID) else {
                composerDraft.text = previousDraft
                timelineState.composer = nil
                return
            }
            composerDraft.text = ""; timelineState.composer = nil
            Task { [session, groupID] in _ = await session.editPost(groupID, postID: editID, text: text) }
            return
        }
        // Only the mentions whose token is still in the text are sent (anchors of the loaded members).
        let anchors = MlsMentionAutocomplete.resolvedMentions(in: text, recorded: mentions)
        let reply = replyTo.flatMap { isActionablePost($0) ? $0 : nil }
        composerDraft.text = ""; timelineState.composer = nil; replyTo = nil; mentions = [:]
        let previous = enqueueSendTask
        enqueueSendTask = Task { [session, groupID] in
            _ = await previous?.value
            _ = await session.enqueueSend(groupID, text: text, replyTo: reply, mentions: anchors)
        }
    }
}
