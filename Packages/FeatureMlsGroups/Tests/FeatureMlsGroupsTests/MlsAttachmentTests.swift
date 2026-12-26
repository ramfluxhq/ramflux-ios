// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
import FeatureChat
@testable import FeatureMlsGroups

private final class StubMlsAttachmentRepository: MlsGroupRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var group: MlsGroupInfo
    private var posts: [MlsPost] = []
    private var nextSeq: Int64 = 1
    private(set) var preparedUploads: [(groupID: String, fileName: String, mime: String, size: Int, metadata: MediaMetadata?)] = []
    private(set) var sentPrepares: [[String]] = []
    private(set) var sentCaptions: [String?] = []
    private(set) var sentReactions: [(postID: String, token: String, remove: Bool)] = []
    private(set) var importCount = 0
    private var storedBlobs: [String: Data] = [:]
    private var postBlobs: [String: Data] = [:]

    func mutatePost(postID: String, _ transform: (MlsPost) -> MlsPost) {
        lock.withLock {
            guard let idx = posts.firstIndex(where: { $0.postID == postID }) else { return }
            posts[idx] = transform(posts[idx])
            nextSeq += 1
        }
    }

    init(groupID: String, name: String, state: MlsGroupState = .active, posts: [MlsPost] = [], postBlobs: [String: Data] = [:]) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: 2, myRole: .owner, lastLogSeq: posts.compactMap(\.logSeq).max() ?? 0, lastActivityAt: 1_000, state: state)
        self.posts = posts
        self.nextSeq = (posts.compactMap(\.logSeq).max() ?? 0) + 1
        self.postBlobs = postBlobs
    }

    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> {
        lock.withLock { .success(MlsGroupPage(groups: [group], cursor: nil)) }
    }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> {
        lock.withLock { .success(group) }
    }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> {
        .success(MlsMemberPage(rows: [], cursor: nil))
    }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        await send(account: account, groupID: groupID, text: text, prepares: [], cardJSON: nil, replyTo: replyTo, mentions: mentions, operationID: nil)
    }
    func send(account: String, groupID: String, text: String?, prepares: [String], cardJSON: String?, replyTo: String?, mentions: [String], operationID: String?) async -> Result<MlsSendReceipt, MlsGroupError> {
        lock.withLock {
            sentPrepares.append(prepares)
            sentCaptions.append(text)
            let seq = nextSeq
            nextSeq += 1
            let postID = "post-\(seq)"
            let author = MlsAuthor(anchor: "me", display: "Me", aiFlag: false, isMe: true)
            let atts = prepares.enumerated().map { idx, prep in
                let meta = preparedUploads.last?.metadata
                return MlsAttachment(
                    attachmentID: "att-\(prep)",
                    index: idx,
                    name: preparedUploads.last?.fileName ?? "file.txt",
                    mime: preparedUploads.last?.mime ?? "application/octet-stream",
                    size: Int64(storedBlobs[prep]?.count ?? 0),
                    expired: false,
                    width: meta?.width,
                    height: meta?.height,
                    animated: meta?.animated,
                    thumbnail: meta?.thumbnail.map { AttachmentThumbnail(mime: $0.mimeType, width: $0.width, height: $0.height, data: $0.jpeg) }
                )
            }
            let body: MlsPostBody = prepares.isEmpty ? .text(text ?? "") : .media(caption: text)
            let kind: MlsPostKind = prepares.isEmpty ? .text : .attachment
            let post = MlsPost(
                logSeq: seq,
                postID: postID,
                author: author,
                appendedAt: 2_000 + seq,
                kind: kind,
                body: body,
                replyTo: replyTo,
                mentions: mentions,
                state: .sent,
                attachments: atts
            )
            posts.append(post)
            return .success(MlsSendReceipt(postID: postID, state: .sent(logSeq: seq)))
        }
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        lock.withLock { .success(MlsHistoryPage(posts: posts, floorLogSeq: 0, lastLogSeq: max(0, nextSeq - 1), more: false)) }
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> {
        .success(.deleted(logSeq: nextSeq))
    }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> {
        .success(MlsRequestsPage(rows: [], cursor: nil))
    }
    func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .success(push) }
    func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> {
        .success(MlsGroupAvatarResult(avatar: nil, path: nil))
    }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func reactMessage(account: String, groupID: String, postID: String, token: String, remove: Bool) async -> Result<MlsReactOutcome, MlsGroupError> {
        lock.withLock {
            sentReactions.append((postID, token, remove))
            let updated = remove ? [] : [MlsReaction(token: token, count: 1, mine: true)]
            return .success(MlsReactOutcome(postID: postID, token: token, remove: remove, reactions: updated, logSeq: nextSeq, queued: false))
        }
    }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> {
        await prepareGroupUpload(account: account, groupID: groupID, fileName: fileName, mime: mime, data: data, metadata: nil, operationID: operationID)
    }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, metadata: MediaMetadata?, operationID: String?) async -> Result<String, MlsGroupError> {
        lock.withLock {
            let prepID = "prep-\(preparedUploads.count + 1)"
            preparedUploads.append((groupID, fileName, mime, data.count, metadata))
            storedBlobs[prepID] = data
            return .success(prepID)
        }
    }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> {
        lock.withLock {
            importCount += 1
            if let blob = postBlobs["\(postID)#\(index)"] { return .success(blob) }
            guard let blob = storedBlobs["prep-\(index + 1)"] else { return .failure(.unavailable) }
            return .success(blob)
        }
    }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { _ in } }
}

struct MlsAttachmentTests {
    @MainActor private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test @MainActor func attachPickPrepareSendDownloadAndConcealFlow() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-att-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let repo = StubMlsAttachmentRepository(groupID: "grp-1", name: "Design")
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        var requestedCamera = false
        let model = MlsGroupChatModel(
            session: session,
            groupID: "grp-1",
            title: "Design",
            openInfo: {},
            requestPermission: { permission, done in
                if permission == .camera { requestedCamera = true; done(true) } else { done(false) }
            }
        )
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { !model.state.loading }

        // 1. Open and close attach sheet + camera permission forwarding
        model.send(.attachRequested)
        #expect(model.state.attachSheet)
        model.send(.cameraRequested)
        #expect(!model.state.attachSheet)
        #expect(requestedCamera)
        #expect(model.state.cameraActive)
        model.send(.permissionResolved(.camera, granted: false))
        #expect(!model.state.cameraActive)

        // 2. Stage a picked file into MediaDraft, add caption, and send via prepareGroupUpload + group.send
        let payload = Data("ramflux-group-spec".utf8)
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent("mls-test-\(UUID().uuidString).pdf")
        try payload.write(to: sourceURL)

        model.send(.attachPicked([PickedMedia(url: sourceURL, kind: .file, name: "spec.pdf")]))
        await waitUntil { model.state.mediaDraft != nil }
        let draft = try #require(model.state.mediaDraft)
        #expect(draft.items.count == 1)
        #expect(draft.items[0].fileName == "spec.pdf")
        let stagedFile = draft.items[0].file

        model.send(.draftCaptionChanged("Q4 spec"))
        model.send(.sendMediaDraft)

        await waitUntil { !model.state.sending && !model.state.messages.isEmpty }
        #expect(!FileManager.default.fileExists(atPath: stagedFile.path), "staged temp file must be removed after upload")
        #expect(repo.preparedUploads.count == 1)
        #expect(repo.preparedUploads[0].groupID == "grp-1")
        #expect(repo.preparedUploads[0].fileName == "spec.pdf")
        #expect(repo.preparedUploads[0].size == payload.count)
        #expect(repo.sentPrepares == [["prep-1"]])
        #expect(repo.sentCaptions == ["Q4 spec"])

        // 3. Tapping the attachment downloads via importGroupAttachment and opens preview
        let att = try #require(model.state.messages.first?.attachments.first)
        model.send(.mediaTapped(att.id))
        await waitUntil { model.state.preview != nil }
        let preview = try #require(model.state.preview)
        #expect(preview.attachmentID == att.id)
        #expect(try Data(contentsOf: preview.file) == payload)

        // 4. Conceal wipes transient UI media state and temporary share copies while keeping persisted originals.
        let downloadedFile = preview.file
        model.send(.shareMedia(att.id))
        let shareCopy = try #require(model.state.shareFile)
        #expect(FileManager.default.fileExists(atPath: shareCopy.path))
        model.send(.conceal)
        #expect(!model.state.attachSheet)
        #expect(model.state.mediaDraft == nil)
        #expect(model.state.media.isEmpty)
        #expect(model.state.preview == nil)
        #expect(model.state.shareFile == nil)
        #expect(!FileManager.default.fileExists(atPath: shareCopy.path), "transient share copy must be removed on conceal")
        #expect(FileManager.default.fileExists(atPath: downloadedFile.path), "persisted original must survive conceal for reopen hydration")
    }

    @Test @MainActor func downloadedMlsAttachmentHydratesOnReopenAndFallsBackWhenEvicted() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-reopen-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }

        let pdfPayload = Data("%PDF-1.7\nreopen-cache-check\n%%EOF\n".utf8)
        let att = MlsAttachment(
            attachmentID: "att-253kb",
            index: 0,
            name: "clip-spec.pdf",
            mime: "application/pdf",
            size: Int64(pdfPayload.count),
            expired: false
        )
        let incomingPost = MlsPost(
            logSeq: 78,
            postID: "post-78",
            author: MlsAuthor(anchor: "peer-1", display: "QA-Peer", aiFlag: false, isMe: false),
            appendedAt: 1_767_225_660_000,
            kind: .attachment,
            body: .media(caption: nil),
            state: .sent,
            attachments: [att]
        )
        let repo = StubMlsAttachmentRepository(
            groupID: "grp-r4",
            name: "QA-Group-R4",
            posts: [incomingPost],
            postBlobs: ["post-78#0": pdfPayload]
        )

        // 1. First open: not cached yet -> honestly starts in .idle ("Tap to download").
        let session1 = MlsGroupSession(account: "acc-r4", repository: repo, mediaRoot: mediaRoot)
        let model1 = MlsGroupChatModel(session: session1, groupID: "grp-r4", title: "QA-Group-R4", openInfo: {})
        model1.send(.appeared)
        await waitUntil { model1.state.media["att-253kb"] == .idle }
        #expect(repo.importCount == 0)

        // Tap downloads once and persists into MediaStore.
        model1.send(.mediaTapped("att-253kb"))
        await waitUntil { model1.state.preview?.attachmentID == "att-253kb" }
        guard case .ready(let cachedURL)? = model1.state.media["att-253kb"] else {
            Issue.record("Expected downloaded MLS attachment to enter .ready state")
            return
        }
        #expect(repo.importCount == 1)
        #expect(cachedURL.pathExtension == "pdf")
        #expect(try Data(contentsOf: cachedURL) == pdfPayload)
        model1.send(.disappeared)
        #expect(model1.state.media.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cachedURL.path))

        // 2. Positive control 1: reopening with a fresh MlsGroupChatModel on the same session immediately
        // hydrates .ready(cachedURL) with zero re-download and never reverts to "Tap to download".
        let model2 = MlsGroupChatModel(session: session1, groupID: "grp-r4", title: "QA-Group-R4", openInfo: {})
        model2.send(.appeared)
        await waitUntil { !model2.state.loading && model2.state.media["att-253kb"] != nil }
        #expect(model2.state.media["att-253kb"] == .ready(cachedURL))
        #expect(repo.importCount == 1, "Reopening a group must hydrate from disk cache without re-downloading")
        model2.send(.mediaTapped("att-253kb"))
        #expect(model2.state.preview?.attachmentID == "att-253kb")
        #expect(model2.state.preview?.file == cachedURL)
        model2.send(.disappeared)

        // 3. Positive control 2: fresh MlsGroupSession (simulating full app relaunch) against the same
        // persistent mediaRoot still hydrates .ready(cachedURL) immediately.
        let session2 = MlsGroupSession(account: "acc-r4", repository: repo, mediaRoot: mediaRoot)
        let model3 = MlsGroupChatModel(session: session2, groupID: "grp-r4", title: "QA-Group-R4", openInfo: {})
        model3.send(.appeared)
        await waitUntil { !model3.state.loading && model3.state.media["att-253kb"] != nil }
        #expect(model3.state.media["att-253kb"] == .ready(cachedURL))
        #expect(repo.importCount == 1)
        model3.send(.disappeared)

        // 4. Negative control 1: if the cached file is evicted/removed from disk, reopening MUST fall back
        // honestly to .idle ("Tap to download") rather than reporting a stale .ready URL.
        try FileManager.default.removeItem(at: cachedURL)
        #expect(!FileManager.default.fileExists(atPath: cachedURL.path))

        let model4 = MlsGroupChatModel(session: session2, groupID: "grp-r4", title: "QA-Group-R4", openInfo: {})
        model4.send(.appeared)
        await waitUntil { !model4.state.loading && model4.state.media["att-253kb"] != nil }
        #expect(model4.state.media["att-253kb"] == .idle, "Evicted cache file must fall back honestly to .idle")

        // Tapping after eviction downloads again cleanly.
        model4.send(.mediaTapped("att-253kb"))
        await waitUntil { model4.state.preview?.attachmentID == "att-253kb" }
        #expect(repo.importCount == 2)
        guard case .ready(let rehydratedURL)? = model4.state.media["att-253kb"] else {
            Issue.record("Expected re-downloaded attachment to reach .ready")
            return
        }
        model4.send(.closePreview)

        // 5. Negative control 2: if file is evicted while screen stays open, tapping re-downloads instead
        // of opening a dead preview URL.
        try FileManager.default.removeItem(at: rehydratedURL)
        model4.send(.mediaTapped("att-253kb"))
        await waitUntil { model4.state.preview?.attachmentID == "att-253kb" }
        #expect(repo.importCount == 3)
        #expect(FileManager.default.fileExists(atPath: rehydratedURL.path))
        model4.send(.disappeared)

        // 6. Negative control 3: deleting the post purges its cached original; locking/clearing the session
        // refuses cache reads fail-closed.
        await session2.deletePost("grp-r4", postID: "post-78")
        #expect(!FileManager.default.fileExists(atPath: rehydratedURL.path))
        await session2.clear()
        #expect(await session2.cachedAttachmentURL("grp-r4", postID: "post-78", index: 0) == nil)
    }

    @Test @MainActor func readOnlyGroupBlocksAttachSheet() async {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-ro-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let repo = StubMlsAttachmentRepository(groupID: "grp-ro", name: "Archived", state: .dissolved)
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-ro", title: "Archived", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { model.state.mls?.readOnly != nil }

        model.send(.attachRequested)
        #expect(!model.state.attachSheet, "Read-only MLS group must not open attach sheet")
    }

    @Test @MainActor func stickerSendAndQuickReactionWorkInMlsGroup() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-sticker-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let repo = StubMlsAttachmentRepository(groupID: "grp-sticker", name: "Stickers")
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-sticker", title: "Stickers", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { !model.state.loading }

        model.send(.sendSticker(packID: "fluent3d", stickerID: "rofl"))
        await waitUntil { !model.state.sending && !model.state.messages.isEmpty }

        #expect(repo.preparedUploads.count == 1)
        let upload = try #require(repo.preparedUploads.first)
        #expect(upload.fileName == "rf-sticker-fluent3d-rofl.webp")
        #expect(upload.mime == "image/webp")
        #expect(upload.metadata?.width == 256)
        #expect(upload.metadata?.height == 256)
        #expect(upload.metadata?.animated == false)
        #expect(upload.metadata?.thumbnail?.mimeType == "image/webp")
        #expect(repo.sentCaptions == [nil])

        let message = try #require(model.state.messages.first)
        #expect(message.isStickerMessage)

        // Quick reaction from action overlay (without prior .beginReact)
        model.send(.openActions(message.id))
        model.send(.chooseReaction("🔥"))
        await waitUntil { !repo.sentReactions.isEmpty }
        #expect(repo.sentReactions.count == 1)
        #expect(repo.sentReactions[0].postID == message.id)
        #expect(repo.sentReactions[0].token == "🔥")
        #expect(repo.sentReactions[0].remove == false)
    }

    @Test @MainActor func mlsPdfPreviewOpensAsFileAndOnlyClosePreviewDismissesIt() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-pdf-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let repo = StubMlsAttachmentRepository(groupID: "grp-pdf", name: "Docs")
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-pdf", title: "Docs", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { !model.state.loading }

        let pdfPayload = Data("%PDF-1.4\n%%EOF\n".utf8)
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent("mls-pdf-\(UUID().uuidString).pdf")
        try pdfPayload.write(to: sourceURL)

        model.send(.attachPicked([PickedMedia(url: sourceURL, kind: .file, name: "design-spec.pdf")]))
        await waitUntil { model.state.mediaDraft != nil }
        model.send(.sendMediaDraft)
        await waitUntil { !model.state.sending && !model.state.messages.isEmpty }

        let att = try #require(model.state.messages.first?.attachments.first)
        model.send(.mediaTapped(att.id))
        await waitUntil { model.state.preview != nil }

        let preview = try #require(model.state.preview)
        #expect(preview.attachmentID == att.id)
        #expect(preview.kind == .file)
        #expect(preview.isFullScreen == false)

        // Negative control: unrelated actions keep the PDF preview open.
        model.send(.draftChanged("reading"))
        model.send(.closeActions)
        #expect(model.state.preview == preview)

        // Positive control: closePreview dismisses the PDF preview sheet state.
        model.send(.closePreview)
        #expect(model.state.preview == nil)
        #expect(model.state.photoSaved == nil)
    }

    @Test @MainActor func cachedGroupReentryRefreshesMissedReactionsWithoutResettingDownloadedAttachmentCache() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-reentry-rx-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }

        let pdfPayload = Data("%PDF-1.7\ncached-with-reaction\n%%EOF\n".utf8)
        let att = MlsAttachment(
            attachmentID: "att-l251",
            index: 0,
            name: "r15-spec.pdf",
            mime: "application/pdf",
            size: Int64(pdfPayload.count),
            expired: false
        )
        let l251 = MlsPost(
            logSeq: 251,
            postID: "post-251",
            author: MlsAuthor(anchor: "peer-1", display: "Desktop", aiFlag: false, isMe: false),
            appendedAt: 1_798_237_992_000,
            kind: .attachment,
            body: .media(caption: "R15-MLS-PDF-CAP-1798237992"),
            state: .sent,
            reactions: [],
            attachments: [att]
        )
        let repo = StubMlsAttachmentRepository(
            groupID: "grp-r15",
            name: "QA-Group-R4",
            posts: [l251],
            postBlobs: ["post-251#0": pdfPayload]
        )
        let session = MlsGroupSession(account: "acc-r15", repository: repo, mediaRoot: mediaRoot)

        // 1. Initial entry: download attachment to cache, confirm caption & 0 reactions.
        let model1 = MlsGroupChatModel(session: session, groupID: "grp-r15", title: "QA-Group-R4", openInfo: {})
        model1.send(.appeared)
        await waitUntil { model1.state.media["att-l251"] == .idle }
        #expect(model1.state.messages.first?.kind == .text("R15-MLS-PDF-CAP-1798237992"))
        #expect(model1.state.messages.first?.reactions.isEmpty == true)

        model1.send(.mediaTapped("att-l251"))
        await waitUntil { model1.state.preview?.attachmentID == "att-l251" }
        guard case .ready(let cachedURL)? = model1.state.media["att-l251"] else {
            Issue.record("Expected downloaded attachment to reach .ready"); return
        }
        #expect(repo.importCount == 1)
        model1.send(.disappeared)

        // 2. While detached from the room (`timelines["grp-r15"]?.loaded == true` in `recentGroups = 3`),
        // Desktop adds a `👍` reaction on `post-251` without delivering a live `group.event`.
        repo.mutatePost(postID: "post-251") { existing in
            MlsPost(
                logSeq: existing.logSeq,
                postID: existing.postID,
                author: existing.author,
                appendedAt: existing.appendedAt,
                kind: existing.kind,
                body: existing.body,
                replyTo: existing.replyTo,
                mentions: existing.mentions,
                state: existing.state,
                revision: existing.revision,
                editedAt: existing.editedAt,
                reactions: [MlsReaction(token: "👍", count: 1, mine: false, by: ["peer-1"])],
                attachments: existing.attachments
            )
        }

        // 3. Re-enter cached room: `👍 1` renders AND attachment stays `.ready(cachedURL)` with zero re-downloads!
        let model2 = MlsGroupChatModel(session: session, groupID: "grp-r15", title: "QA-Group-R4", openInfo: {})
        model2.send(.appeared)
        await waitUntil {
            model2.state.messages.first?.reactions == [MessageReaction(token: "👍", count: 1, mine: false)]
                && model2.state.media["att-l251"] == .ready(cachedURL)
        }
        let msg = try #require(model2.state.messages.first)
        #expect(msg.kind == .text("R15-MLS-PDF-CAP-1798237992"))
        #expect(msg.reactions == [MessageReaction(token: "👍", count: 1, mine: false)])
        #expect(model2.state.media["att-l251"] == .ready(cachedURL))
        #expect(repo.importCount == 1)
        model2.send(.disappeared)
    }
}
