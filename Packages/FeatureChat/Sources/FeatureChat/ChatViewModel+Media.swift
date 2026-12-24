// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Network
import Synchronization
import AppData
import RFMedia

/// Media in the chat: receive (policy, import, preview), send (normalise, stage, upload) and the
/// device permission hand-offs. Imports run in the repository; this layer only decides when.
extension ChatViewModel {
    func handleMedia(_ action: ChatAction) {
        switch action {
        case .mediaTapped(let id): tapped(id)
        case .revealMedia(let id): state.revealed.insert(id)
        case .cancelMedia(let id):
            guard let attachment = attachment(id) else { return }
            if pendingPreviewID == id { pendingPreviewID = nil }
            mediaTasks[id]?.cancel(); mediaTasks[id] = nil
            state.media[id] = .idle
            Task { [repository, account] in await repository.cancelDownload(account: account, attachment: attachment) }
        case .closePreview: pendingPreviewID = nil; state.preview = nil; state.photoSaved = nil
        case .saveToPhotos(let id):
            let item = attachment(id)
            guard case .ready(let url)? = state.media[id], [.image, .animated, .video].contains(Self.previewKind(url, mime: item?.mime, fileName: item?.name)) else { return }
            pendingSave = (url, item?.mime, item?.name); state.photoSaved = nil
            emit(.requestPermission(.photoAdd))
        case .attachRequested: state.attachSheet = true
        case .closeAttach: state.attachSheet = false
        case .cameraRequested: state.attachSheet = false; emit(.requestPermission(.camera))
        case .permissionResolved(let permission, let granted):
            switch permission {
            case .camera: state.cameraActive = granted
            case .photoAdd:
                guard let save = pendingSave else { return }
                pendingSave = nil
                if granted { savePhoto(save.url, mime: save.mime, fileName: save.fileName) } else { state.photoSaved = false }
            default: break
            }
        case .photoSaved(let saved): state.photoSaved = saved
        case .attachPicked(let picked): state.attachSheet = false; state.cameraActive = false; stage(picked)
        case .sendSticker(let packID, let stickerID): sendSticker(packID: packID, stickerID: stickerID)
        case .shareMedia(let id): share(id)
        case .shareFinished:
            state.shareFile = nil
            Task { [repository, account] in await repository.removeShareCopy(account: account) }
        case .forwardRequested(let id):
            state.actionTarget = nil
            guard let message = state.messages.first(where: { $0.id == id }), message.kind != .deleted, message.kind != .callHistory else { return }
            emit(.chooseForwardTarget(messageID: id))
        case .forwardTo(let id, let target, let group): forward(id, to: target, groupID: group)
        case .removeDraftItem(let index):
            guard var draft = state.mediaDraft, draft.items.indices.contains(index) else { return }
            let removed = draft.items.remove(at: index).file
            draft.fileItems.remove(removed)
            try? FileManager.default.removeItem(at: removed)
            state.mediaDraft = draft.items.isEmpty ? nil : draft
        case .draftCaptionChanged(let text):
            guard text.utf8.count <= 65_536 else { return }
            state.mediaDraft?.caption = text
        case .sendMediaDraft:
            guard let draft = state.mediaDraft, !draft.items.isEmpty else { return }
            state.mediaDraft = nil
            let caption = draft.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draft.caption
            // Photos and videos go together (one album); every file is a message of its own. The
            // caption travels with the album, or with the first file when there is no album.
            let visual = draft.items.filter { !draft.fileItems.contains($0.file) }
            let files = draft.items.filter { draft.fileItems.contains($0.file) }
            if !visual.isEmpty { enqueueMedia(visual, caption: caption, operationID: draft.operationID) }
            for (index, file) in files.enumerated() {
                let first = visual.isEmpty && index == 0
                enqueueMedia([file], caption: first ? caption : "", operationID: first ? draft.operationID : UUID().uuidString)
            }
        case .cancelMediaDraft: discardDraft()
        case .openAlbum(let id): if state.messages.contains(where: { $0.id == id && $0.attachments.count > 1 }) { state.album = id }
        case .closeAlbum: state.album = nil
        default: break
        }
    }

    func stopMedia(conceal: Bool) {
        for task in mediaTasks.values { task.cancel() }
        mediaTasks = [:]; trust = nil; pendingSave = nil; pendingPreviewID = nil
        discardDraft(); state.album = nil; galleryTask?.cancel(); galleryTask = nil; state.gallery = nil; galleryCursor = nil
        state.media = [:]; state.revealed = []; state.preview = nil; state.attachSheet = false; state.cameraActive = false; state.photoSaved = nil; state.staging = false
        if state.shareFile != nil { state.shareFile = nil; Task { [repository, account] in await repository.removeShareCopy(account: account) } }
        if conceal { ImagePipeline.shared.purge() }
    }

    private func attachment(_ id: String) -> AttachmentRecord? {
        for message in state.messages { if let found = message.attachments.first(where: { $0.id == id }) { return found } }
        return state.gallery.flatMap { gallery in gallery.media.first { $0.id == id } ?? gallery.files.first { $0.id == id } }
    }

    /// Reconciles transfer states with the window: drops states of attachments that left it,
    /// reads stored originals for new ones and starts the downloads the policy allows.
    func syncMedia() {
        var present: [String: AttachmentRecord] = [:]
        var owners: [String: Bool] = [:]
        for message in state.messages where message.kind != .deleted {
            for item in message.attachments { present[item.id] = item; owners[item.id] = message.isOwn == true }
        }
        let gallery = state.gallery?.ids ?? []
        for id in state.media.keys where present[id] == nil && !gallery.contains(id) {
            if pendingPreviewID == id { pendingPreviewID = nil }
            state.media[id] = nil; mediaTasks[id]?.cancel(); mediaTasks[id] = nil
        }
        let fresh = present.values.filter { state.media[$0.id] == nil && mediaTasks[$0.id] == nil }
        guard !fresh.isEmpty else { return }
        let current = epoch
        for item in fresh { state.media[item.id] = item.isExpired(now: now()) ? .expired : .idle }
        let key = "sync:" + String(fresh.count) + ":" + (fresh.first?.id ?? "")
        mediaTasks[key] = Task { [weak self, repository, account] in
            var known: [String: MediaTransferState] = [:]
            for item in fresh { if let stored = await repository.mediaState(account: account, attachment: item) { known[item.id] = stored } }
            guard let self, self.epoch == current else { return }
            self.mediaTasks[key] = nil
            let sender = await self.resolveTrust()
            guard self.epoch == current else { return }
            let network = self.network()
            for item in fresh {
                if let stored = known[item.id] {
                    self.state.media[item.id] = stored
                    if self.pendingPreviewID == item.id {
                        self.pendingPreviewID = nil
                        if case .ready(let url) = stored { self.openPreview(for: item, url: url) }
                    }
                    continue
                }
                guard self.state.media[item.id] == .idle else { continue }
                let own = owners[item.id] == true
                if !own && sender == .untrusted { self.state.media[item.id] = .blockedByPolicy; continue }
                if own || MediaPolicy.autoDownload(item, sender: sender, network: network) { self.download(item) }
            }
        }
    }

    /// Contacts, groups and everyone else. A direct peer counts as a contact only when the
    /// details lookup matches a contact by root commitment; otherwise media stays behind a tap.
    func resolveTrust() async -> MediaPolicy.Sender {
        if let trust { return trust }
        if state.isGroup { trust = .group; return .group }
        let anchor = state.messages.first { $0.isOwn == false && $0.authorAnchor != nil }?.authorAnchor
        guard let anchor else { return .untrusted }
        let result = await repository.details(account: account, conversation: conversation, peerAnchor: anchor)
        let resolved: MediaPolicy.Sender = if case .success(let details) = result, details.peerPrincipal != nil { .contact } else { .untrusted }
        trust = resolved
        return resolved
    }

    private func tapped(_ id: String) {
        guard let item = attachment(id) else { return }
        switch state.media[id] {
        case .ready(let url)?:
            pendingPreviewID = nil
            openPreview(for: item, url: url)
        case .downloading?:
            pendingPreviewID = id
        case .idle?, .blockedByPolicy?, nil:
            state.revealed.insert(id)
            pendingPreviewID = id
            download(item)
        case .failed(_, let retryable)? where retryable:
            pendingPreviewID = id
            download(item)
        default: break
        }
    }

    private func openPreview(for item: AttachmentRecord, url: URL) {
        state.preview = MediaPreview(
            attachmentID: item.id,
            file: url,
            kind: Self.previewKind(url, mime: item.mime, fileName: item.name),
            mime: item.mime,
            fileName: item.name
        )
    }

    public nonisolated static func previewKind(_ url: URL) -> MediaPreview.Kind {
        previewKind(url, mime: nil, fileName: nil)
    }

    public nonisolated static func previewKind(_ url: URL, mime: String?, fileName: String?) -> MediaPreview.Kind {
        let format = MediaSniffer.format(of: url)
        if format.isVideo { return .video }
        if format.isImage {
            return (MediaSniffer.header(of: url)?.frames ?? 1) > 1 ? .animated : .image
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return .file
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, !MediaSniffer.isKnownNonVideoDocument(of: url) else { return .file }
        if MediaSniffer.supplementalVideoExtension(of: url) != nil { return .video }
        if VideoPlaybackFile.extensionForMime(mime) != nil { return .video }
        if let fileName, !fileName.isEmpty {
            let ext = (fileName as NSString).pathExtension.lowercased()
            if VideoPlaybackFile.recognizedExtensions.contains(ext) { return .video }
        }
        return .file
    }

    private func download(_ item: AttachmentRecord) {
        guard mediaTasks[item.id] == nil else { return }
        state.media[item.id] = .downloading
        let current = epoch
        mediaTasks[item.id] = Task { [weak self, repository, account] in
            let result = await repository.download(account: account, attachment: item)
            guard let self, self.epoch == current, !Task.isCancelled else { return }
            self.mediaTasks[item.id] = nil
            self.state.media[item.id] = result
            if self.pendingPreviewID == item.id {
                self.pendingPreviewID = nil
                if case .ready(let url) = result {
                    self.openPreview(for: item, url: url)
                }
            }
        }
    }

    // MARK: Send

    /// Photos are normalised (metadata stripped, 2,560 px, JPEG 0.82); files keep their exact
    /// bytes. Both are staged in the protected outbox before anything reaches the SDK.
    private func stage(_ picked: [PickedMedia]) {
        guard !picked.isEmpty, mediaTasks["send"] == nil, state.mediaDraft == nil else { for item in picked { try? FileManager.default.removeItem(at: item.url) }; return }
        let current = epoch
        let operationID = UUID().uuidString
        state.staging = true
        mediaTasks["send"] = Task { [weak self, repository, account] in
            guard let outbox = await repository.mediaOutbox(account: account) else {
                for item in picked { try? FileManager.default.removeItem(at: item.url) }
                guard let self, self.epoch == current else { return }
                self.state.failure = repository.unavailable(.attachmentTransfer); self.mediaTasks["send"] = nil; self.state.staging = false
                return
            }
            let staged = await ChatMediaStager.stage(picked, into: outbox)
            guard let self, self.epoch == current else {
                if case .success(let staged) = staged { for upload in staged.uploads { try? FileManager.default.removeItem(at: upload.file) } }
                return
            }
            self.mediaTasks["send"] = nil; self.state.staging = false
            switch staged {
            case .success(let staged): self.state.mediaDraft = MediaDraft(operationID: operationID, items: staged.uploads, fileItems: staged.files)
            case .failure(let error): self.state.failure = error
            }
        }
    }

    private func discardDraft() {
        guard let draft = state.mediaDraft else { return }
        state.mediaDraft = nil
        for item in draft.items { try? FileManager.default.removeItem(at: item.file) }
    }

    /// Sends a bundled sticker directly through the outbox/media pipeline, bypassing
    /// `ImageNormalizer` so RGBA WebP transparency, `rf-sticker-*` filename, and pre-baked
    /// `image/webp` inline thumbnail are preserved verbatim (`STICKER-MEDIA-SPEC-01` §2).
    public func sendSticker(packID: String, stickerID: String) {
        guard !state.staging, !state.sending, state.held == nil else { return }
        let current = epoch
        let operationID = UUID().uuidString
        mediaTasks["sticker:" + operationID] = Task { [weak self, repository, account] in
            guard let outbox = await repository.mediaOutbox(account: account) else {
                guard let self, self.epoch == current else { return }
                self.mediaTasks["sticker:" + operationID] = nil
                self.state.failure = repository.unavailable(.attachmentTransfer)
                return
            }
            let staged = await ChatMediaStager.stageSticker(packID: packID, stickerID: stickerID, into: outbox)
            guard let self, self.epoch == current else {
                if case .success(let upload) = staged { try? FileManager.default.removeItem(at: upload.file) }
                return
            }
            self.mediaTasks["sticker:" + operationID] = nil
            switch staged {
            case .success(let upload):
                self.enqueueMedia([upload], caption: "", operationID: operationID)
            case .failure(let error):
                self.state.failure = error
            }
        }
    }

    /// Queues staged files as one send in the persistent outbox; it is drawn as a local row with
    /// per-item state and resumed with the same operation id after a relaunch.
    func enqueueMedia(_ uploads: [MediaUpload], caption: String, operationID: String) {
        let current = epoch
        let groupID = self.groupID
        // The send shows as a local row at once; progress events fill in how far it is.
        if !rawOutbox.contains(where: { $0.operationID == operationID }) {
            let ts = nextOutboxTimestamp()
            registerLocalOutbox(OutboxEntry(operationID: operationID, text: caption, created: ts.seconds, createdMillis: ts.millis, state: .sending, groupID: groupID, media: uploads))
        }
        mediaTasks["queue:" + operationID] = Task { [weak self, repository, account, conversation] in
            let result = await repository.enqueueMedia(account: account, conversation: conversation, groupID: groupID, caption: caption, items: uploads, operationID: operationID)
            if case .failure = result { for upload in uploads { try? FileManager.default.removeItem(at: upload.file) } }
            guard let self, self.epoch == current else { return }
            self.mediaTasks["queue:" + operationID] = nil
            self.finishLocalOutbox(operationID)
            switch result {
            case .success(let admitted): await self.mirrorOutbox(admitted)
            case .failure(let error):
                self.baselineBeforeOutbox.removeValue(forKey: operationID)
                self.rawOutbox.removeAll { $0.operationID == operationID }
                self.reprojectOutbox()
                self.state.failure = error
            }
        }
    }

    /// Follows the progress of this conversation's media sends into their outbox rows while the
    /// chat is on screen.
    func followSendProgress() {
        guard mediaTasks["progress"] == nil else { return }
        let current = epoch
        mediaTasks["progress"] = Task { [weak self, repository, account, conversation] in
            let updates = await repository.sendProgress(account: account, conversation: conversation)
            for await update in updates {
                guard let self, self.epoch == current, !Task.isCancelled else { return }
                self.applySendProgress(update)
            }
        }
    }

    func applySendProgress(_ update: MediaSendProgress) {
        // A send that was paused while it uploaded ended out of the queue's order: mirror the queue
        // and follow the message it produced.
        if update.isEnd {
            let current = epoch
            mediaTasks["end:" + update.operationID] = Task { [weak self] in
                guard let self, self.epoch == current else { return }
                self.mediaTasks["end:" + update.operationID] = nil
                await self.mirrorOutbox(update.ended.map { [$0] } ?? [])
            }
            return
        }
        if let rawIndex = rawOutbox.firstIndex(where: { $0.operationID == update.operationID }),
           rawOutbox[rawIndex].state == .sending || rawOutbox[rawIndex].state == .queued {
            rawOutbox[rawIndex].state = .sending
            rawOutbox[rawIndex].progress = update.progress
        }
        if let pendingIndex = pendingLocalOutbox.firstIndex(where: { $0.operationID == update.operationID }),
           pendingLocalOutbox[pendingIndex].state == .sending || pendingLocalOutbox[pendingIndex].state == .queued {
            pendingLocalOutbox[pendingIndex].state = .sending
            pendingLocalOutbox[pendingIndex].progress = update.progress
        }
        guard let index = state.outbox.firstIndex(where: { $0.operationID == update.operationID }) else {
            reprojectOutbox()
            return
        }
        guard state.outbox[index].state == .sending || state.outbox[index].state == .queued else { return }
        state.outbox[index].state = .sending
        // The engine keeps the percentage from going back within one upload generation.
        state.outbox[index].progress = update.progress
    }

    /// Opens the share sheet with a temporary copy named after the original file (sanitised).
    private func share(_ id: String) {
        guard case .ready(let url)? = state.media[id], let item = attachment(id) else { return }
        let shareName = Self.shareFileName(for: item, file: url)
        let current = epoch
        mediaTasks["share"] = Task { [weak self, repository, account] in
            let copy = await repository.shareCopy(account: account, file: url, name: shareName)
            guard let self, self.epoch == current else { if copy != nil { await repository.removeShareCopy(account: account) }; return }
            self.mediaTasks["share"] = nil
            if let copy { self.state.shareFile = copy } else { self.state.failure = .localStorage }
        }
    }

    private static func shareFileName(for item: AttachmentRecord, file: URL) -> String {
        let base = ChatFileNames.sendable(item.name)
        if !(base as NSString).pathExtension.isEmpty { return base }
        if let safeExt = MediaPreviewFile.resolvedExtension(for: file, declaredMime: item.mime, declaredFileName: item.name) {
            return base + "." + safeExt
        }
        return base
    }

    /// Re-sends a message's text and media to another conversation through the SDK (new
    /// upload and keys); the target's outbox resumes it if the connection is down.
    private func forward(_ id: String, to target: String, groupID: String?) {
        guard let message = state.messages.first(where: { $0.id == id }), message.kind != .deleted, !target.isEmpty else { return }
        let text = if case .text(let body) = message.kind { body } else { "" }
        guard !message.attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let current = epoch
        let operationID = UUID().uuidString
        mediaTasks["forward:" + operationID] = Task { [weak self, repository, account] in
            let result = await repository.forward(account: account, text: text, attachments: message.attachments, to: target, groupID: groupID, operationID: operationID)
            guard let self, self.epoch == current else { return }
            self.mediaTasks["forward:" + operationID] = nil
            switch result {
            case .success(let admitted):
                for outcome in admitted where outcome.state == .submitted {
                    if let messageID = outcome.messageID, !messageID.isEmpty { self.emit(.messageSubmitted(messageID)) }
                }
                if target == self.conversation { await self.mirrorOutbox([]) }
            case .failure(let error): self.state.failure = error
            }
        }
    }

    private func savePhoto(_ url: URL, mime: String?, fileName: String?) {
        let current = epoch
        mediaTasks["save"] = Task { [weak self] in
            let saved = await PhotoLibrarySaver.save(url, mime: mime, fileName: fileName)
            guard let self, self.epoch == current else { return }
            self.mediaTasks["save"] = nil
            self.state.photoSaved = saved
        }
    }
}

extension MediaMetadata {
    /// The finish fields of a staged item as the media library derived them.
    init(_ extracted: ExtractedMetadata) {
        self.init(width: extracted.width, height: extracted.height, durationMs: extracted.durationMs, animated: extracted.animated,
                  thumbnail: extracted.thumbnail.map { Thumbnail(width: $0.width, height: $0.height, jpeg: $0.jpeg) })
    }
}

/// Shared media normaliser and stager for direct and MLS group chats: strips metadata from photos and
/// animated images, transcodes videos, enforces size limits, and always removes picked temp files.
public enum ChatMediaStager {
    /// Stages a bundled sticker straight into the media outbox without invoking `ImageNormalizer`.
    public static func stageSticker(
        packID: String,
        stickerID: String,
        catalog: StickerCatalog = .shared,
        into directory: URL
    ) async -> Result<MediaUpload, AppFailure> {
        await Task.detached(priority: .userInitiated) { () -> Result<MediaUpload, AppFailure> in
            guard let payload = catalog.loadPayload(packID: packID, stickerID: stickerID) else {
                return .failure(.invalidInput)
            }
            let target = directory.appendingPathComponent(UUID().uuidString)
            do {
                try payload.mainData.write(to: target, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: target)
                return .failure(.localStorage)
            }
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
            return .success(MediaUpload(file: target, fileName: payload.fileName, mime: "image/webp", metadata: metadata))
        }.value
    }

    public static func stage(_ picked: [PickedMedia], into directory: URL) async -> Result<(uploads: [MediaUpload], files: Set<URL>), AppFailure> {
        await Task.detached { () -> Result<(uploads: [MediaUpload], files: Set<URL>), AppFailure> in
            var uploads: [MediaUpload] = []
            var files: Set<URL> = []
            defer { for item in picked { try? FileManager.default.removeItem(at: item.url) } }
            if picked.contains(where: \.tooLarge) { return .failure(.typedRefusal("file_too_large")) }
            for item in picked.prefix(16) {
                do {
                    let size = Int64((try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max)
                    let animated = item.kind == .photo ? ChatMediaLimits.animatedFormat(item.url) : nil
                    switch item.kind {
                    case .photo where animated != nil:
                        guard let format = animated else { throw ImageNormalizer.Failure.notAnImage }
                        let target = directory.appendingPathComponent(UUID().uuidString)
                        guard MediaSanitizer.strip(file: item.url, to: target) else { throw ChatMediaLimits.Refusal.metadata }
                        if size > ChatMediaLimits.animatedBytes {
                            uploads.append(MediaUpload(file: target, fileName: ImageNormalizer.generatedName(ext: format.ext), mime: format.mime))
                            files.insert(target)
                        } else {
                            uploads.append(MediaUpload(file: target, fileName: ImageNormalizer.generatedName(ext: format.ext), mime: format.mime,
                                                       metadata: MediaMetadataExtractor.image(file: target, animated: true).map(MediaMetadata.init)))
                        }
                    case .photo:
                        let result = try ImageNormalizer.normalize(source: item.url, into: directory)
                        var metadata = MediaMetadataExtractor.image(file: result.file, animated: false).map(MediaMetadata.init) ?? MediaMetadata(animated: false)
                        metadata.width = result.width; metadata.height = result.height
                        uploads.append(MediaUpload(file: result.file, fileName: result.fileName, mime: result.mime, metadata: metadata))
                    case .video:
                        let result = try await VideoMedia.transcode(source: item.url, into: directory)
                        uploads.append(MediaUpload(file: result.file, fileName: result.fileName, mime: result.mime,
                                                   metadata: await MediaMetadataExtractor.video(file: result.file).map(MediaMetadata.init)))
                    case .file:
                        guard size <= ChatMediaLimits.fileBytes else { throw ImageNormalizer.Failure.tooLarge }
                        let target = directory.appendingPathComponent(UUID().uuidString)
                        try FileManager.default.copyItem(at: item.url, to: target)
                        uploads.append(MediaUpload(file: target, fileName: ChatFileNames.sendable(item.name), mime: ChatFileNames.mime(for: target, name: item.name)))
                        files.insert(target)
                    }
                } catch ImageNormalizer.Failure.tooLarge, VideoMedia.Failure.tooLarge, VideoMedia.Failure.tooLong {
                    for upload in uploads { try? FileManager.default.removeItem(at: upload.file) }
                    return .failure(.typedRefusal("file_too_large"))
                } catch ChatMediaLimits.Refusal.metadata {
                    for upload in uploads { try? FileManager.default.removeItem(at: upload.file) }
                    return .failure(.unavailableResource("chat.media.metadataNotRemoved"))
                } catch {
                    for upload in uploads { try? FileManager.default.removeItem(at: upload.file) }
                    return .failure(.invalidInput)
                }
            }
            return .success((uploads, files))
        }.value
    }
}

/// Send-side caps for media.
public enum ChatMediaLimits {
    /// Why staging refused a picked item.
    public enum Refusal: Error { case metadata }
    /// Animated images keep their bytes up to 15 MB; larger ones are sent as files (still cleaned).
    public static let animatedBytes: Int64 = 15 * 1_048_576
    /// Files ("send as file") up to 2 GiB.
    public static let fileBytes: Int64 = 2 * 1_073_741_824
    /// GIF always, and PNG or WebP with more than one frame: kept as bytes, never re-encoded.
    public static func animatedFormat(_ url: URL) -> (mime: String, ext: String)? {
        switch MediaSniffer.format(of: url) {
        case .gif: ("image/gif", "gif")
        case .png where (MediaSniffer.header(of: url)?.frames ?? 1) > 1: ("image/png", "png")
        case .webp where (MediaSniffer.header(of: url)?.frames ?? 1) > 1: ("image/webp", "webp")
        default: nil
        }
    }
}

/// File names and declared types for files sent as they are.
public enum ChatFileNames {
    /// Control and directional characters removed, at most 255 bytes, never empty.
    public static func sendable(_ name: String) -> String { MediaFileName.sanitized(name) }
    public static func mime(for file: URL, name: String) -> String {
        switch MediaSniffer.format(of: file) {
        case .jpeg: "image/jpeg"
        case .png: "image/png"
        case .gif: "image/gif"
        case .webp: "image/webp"
        case .heic: "image/heic"
        case .avif: "image/avif"
        case .mp4: "video/mp4"
        case .quicktime: "video/quicktime"
        case .unknown: name.lowercased().hasSuffix(".pdf") ? "application/pdf" : "application/octet-stream"
        }
    }
}

/// Bridges FeatureChat's network queries onto the app-wide `NetworkReachability` monitor.
final class ChatNetwork: Sendable {
    static let shared = ChatNetwork()
    var current: MediaPolicy.Network { NetworkReachability.shared.current }
    var isOffline: Bool { NetworkReachability.shared.isOffline }
}
