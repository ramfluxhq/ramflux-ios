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
    private var storedBlobs: [String: Data] = [:]

    init(groupID: String, name: String, state: MlsGroupState = .active) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: 2, myRole: .owner, lastLogSeq: 0, lastActivityAt: 1_000, state: state)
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
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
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
        let repo = StubMlsAttachmentRepository(groupID: "grp-1", name: "Design")
        let session = MlsGroupSession(account: "acc-1", repository: repo)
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

        // 4. Conceal wipes transient media state and temporary files
        let downloadedFile = preview.file
        model.send(.conceal)
        #expect(!model.state.attachSheet)
        #expect(model.state.mediaDraft == nil)
        #expect(model.state.media.isEmpty)
        #expect(model.state.preview == nil)
        #expect(!FileManager.default.fileExists(atPath: downloadedFile.path))
    }

    @Test @MainActor func readOnlyGroupBlocksAttachSheet() async {
        let repo = StubMlsAttachmentRepository(groupID: "grp-ro", name: "Archived", state: .dissolved)
        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let model = MlsGroupChatModel(session: session, groupID: "grp-ro", title: "Archived", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }
        await waitUntil { model.state.mls?.readOnly != nil }

        model.send(.attachRequested)
        #expect(!model.state.attachSheet, "Read-only MLS group must not open attach sheet")
    }

    @Test @MainActor func stickerSendAndQuickReactionWorkInMlsGroup() async throws {
        let repo = StubMlsAttachmentRepository(groupID: "grp-sticker", name: "Stickers")
        let session = MlsGroupSession(account: "acc-1", repository: repo)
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
        let repo = StubMlsAttachmentRepository(groupID: "grp-pdf", name: "Docs")
        let session = MlsGroupSession(account: "acc-1", repository: repo)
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
}
