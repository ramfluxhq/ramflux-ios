// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AVFoundation
import CoreVideo
import Foundation
import Testing
import AppData
import FeatureChat
@testable import FeatureMlsGroups

private final class StubMlsMentionVideoRepo: MlsGroupRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var group: MlsGroupInfo
    private var memberRows: [MlsMemberRow]
    private var posts: [MlsPost]
    private var blobsByKey: [String: Data]
    private var downloadDelayMs: UInt64
    private(set) var membersFetchCount = 0
    private(set) var sentTexts: [(text: String, mentions: [String])] = []

    init(
        groupID: String,
        name: String,
        state: MlsGroupState = .active,
        members: [MlsMemberRow] = [],
        posts: [MlsPost] = [],
        blobs: [String: Data] = [:],
        downloadDelayMs: UInt64 = 0
    ) {
        self.group = MlsGroupInfo(groupID: groupID, name: name, members: max(1, members.count), myRole: .owner, lastLogSeq: Int64(posts.count), lastActivityAt: 1_000, state: state)
        self.memberRows = members
        self.posts = posts
        self.blobsByKey = blobs
        self.downloadDelayMs = downloadDelayMs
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
        lock.withLock {
            membersFetchCount += 1
            return .success(MlsMemberPage(rows: memberRows, cursor: nil))
        }
    }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        lock.withLock {
            sentTexts.append((text, mentions))
            let seq = Int64(posts.count + sentTexts.count)
            return .success(MlsSendReceipt(postID: "p-\(seq)", state: .sent(logSeq: seq)))
        }
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        lock.withLock {
            let last = posts.compactMap(\.logSeq).max() ?? 0
            return .success(MlsHistoryPage(posts: posts, floorLogSeq: 0, lastLogSeq: last, more: false))
        }
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> { .success(MlsRequestsPage(rows: [], cursor: nil)) }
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
    func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> { .success(MlsGroupAvatarResult(avatar: nil, path: nil)) }
    func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
    func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> { .failure(.unavailable) }
    func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> {
        let delay = lock.withLock { downloadDelayMs }
        if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
        return lock.withLock {
            guard let data = blobsByKey["\(postID)#\(index)"] else { return .failure(.unavailable) }
            return .success(data)
        }
    }
    func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { _ in } }
}

@Suite(.timeLimit(.minutes(1))) @MainActor
struct MlsMentionAndVideoTests {
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeRealMP4Bytes() async throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mls-mp4-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("clip.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ])
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<4 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            #expect(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer) == kCVReturnSuccess)
            let pb = try #require(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                memset(base, Int32(60 + frame * 30), CVPixelBufferGetBytesPerRow(pb) * 64)
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            #expect(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return try Data(contentsOf: url)
    }

    @Test func inlineMentionReplacesSpanTracksAnchorsAndExcludesSelfAndDeletedMentions() async {
        let me = MlsMemberRow(anchor: "anchor-me", display: "Me", role: .owner, isMe: true)
        let alice = MlsMemberRow(anchor: "anchor-alice", display: "Alice", role: .member)
        let bot = MlsMemberRow(anchor: "anchor-bot", display: "Helper Bot", role: .member, aiFlag: true, handle: "helper_bot")
        let repo = StubMlsMentionVideoRepo(groupID: "grp-mention", name: "Ops", members: [me, alice, bot])
        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let model = MlsGroupChatModel(session: session, groupID: "grp-mention", title: "Ops", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.timelineState.mls?.mentionCandidates.count == 2 }
        let candidates = model.timelineState.mls?.mentionCandidates ?? []
        #expect(candidates.map(\.anchor) == ["anchor-alice", "anchor-bot"])
        #expect(!candidates.contains { $0.isMe })

        // Typing "@he" and selecting anchor-bot replaces ONLY "@he" with "@Helper Bot ".
        model.send(.draftChanged("Hey @he"))
        model.send(.mlsMention("anchor-bot"))
        #expect(model.composerDraft.text == "Hey @Helper Bot ")

        // Selecting a second mention in the same draft preserves the first and appends inline.
        model.send(.draftChanged(model.composerDraft.text + "and @al"))
        model.send(.mlsMention("anchor-alice"))
        #expect(model.composerDraft.text == "Hey @Helper Bot and @Alice ")

        // Negative control: attempting to mention self does nothing.
        model.send(.mlsMention("anchor-me"))
        #expect(model.composerDraft.text == "Hey @Helper Bot and @Alice ")

        model.send(.draftChanged(model.composerDraft.text + "please review"))
        model.send(.send)
        await waitUntil { repo.sentTexts.count == 1 }
        #expect(repo.sentTexts[0].text == "Hey @Helper Bot and @Alice please review")
        #expect(repo.sentTexts[0].mentions == ["anchor-alice", "anchor-bot"])
        #expect(model.composerDraft.text.isEmpty)

        // Negative control: if user deletes "@Helper Bot" before sending, its anchor is omitted.
        model.send(.draftChanged("@he"))
        model.send(.mlsMention("anchor-bot"))
        #expect(model.composerDraft.text == "@Helper Bot ")
        model.send(.draftChanged("Changed my mind"))
        model.send(.send)
        await waitUntil { repo.sentTexts.count == 2 }
        #expect(repo.sentTexts[1].text == "Changed my mind")
        #expect(repo.sentTexts[1].mentions.isEmpty)
    }

    @Test func mlsInboundAndOutboundVideoTapDownloadsWithExtensionAndAutoOpens() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-video-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let mp4Bytes = try await makeRealMP4Bytes()
        let inboundAtt = MlsAttachment(
            attachmentID: "att-in-video",
            index: 0,
            name: "video", // deliberately extensionless attachment name
            mime: "video/mp4",
            size: Int64(mp4Bytes.count),
            expired: false
        )
        let outboundAtt = MlsAttachment(
            attachmentID: "att-out-video",
            index: 0,
            name: "outbound.mov",
            mime: "application/octet-stream",
            size: Int64(mp4Bytes.count),
            expired: false
        )
        let inboundPost = MlsPost(
            logSeq: 1,
            postID: "post-in",
            author: MlsAuthor(anchor: "anchor-peer", display: "Peer", aiFlag: false, isMe: false),
            appendedAt: 1_000,
            kind: .attachment,
            body: .media(caption: nil),
            state: .sent,
            attachments: [inboundAtt]
        )
        let outboundPost = MlsPost(
            logSeq: 2,
            postID: "post-out",
            author: MlsAuthor(anchor: "anchor-me", display: "Me", aiFlag: false, isMe: true),
            appendedAt: 2_000,
            kind: .attachment,
            body: .media(caption: nil),
            state: .sent,
            attachments: [outboundAtt]
        )

        let repo = StubMlsMentionVideoRepo(
            groupID: "grp-video",
            name: "Media",
            posts: [inboundPost, outboundPost],
            blobs: [
                "post-in#0": mp4Bytes,
                "post-out#0": mp4Bytes,
            ]
        )
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-video", title: "Media", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.state.messages.count == 2 }
        #expect(model.state.preview == nil)

        // Inbound video: tap downloads and auto-opens MediaPreview(.video) with .mp4 extension added.
        model.send(.mediaTapped("att-in-video"))
        await waitUntil { model.state.preview?.attachmentID == "att-in-video" }
        let inPreview = try #require(model.state.preview)
        #expect(inPreview.kind == .video)
        #expect(inPreview.isFullScreen)
        #expect(inPreview.file.pathExtension == "mp4")

        model.send(.closePreview)
        #expect(model.state.preview == nil)

        // Outbound video (even with application/octet-stream MIME): tap downloads and auto-opens as .video.
        model.send(.mediaTapped("att-out-video"))
        await waitUntil { model.state.preview?.attachmentID == "att-out-video" }
        let outPreview = try #require(model.state.preview)
        #expect(outPreview.kind == .video)
        #expect(outPreview.isFullScreen)
    }

    @Test func cancellingMlsVideoDownloadPreventsAutoOpen() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-cancel-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let mp4Bytes = try await makeRealMP4Bytes()
        let att = MlsAttachment(
            attachmentID: "att-slow",
            index: 0,
            name: "slow.mp4",
            mime: "video/mp4",
            size: Int64(mp4Bytes.count),
            expired: false
        )
        let post = MlsPost(
            logSeq: 1,
            postID: "post-slow",
            author: MlsAuthor(anchor: "anchor-peer", display: "Peer", aiFlag: false, isMe: false),
            appendedAt: 1_000,
            kind: .attachment,
            body: .media(caption: nil),
            state: .sent,
            attachments: [att]
        )
        let repo = StubMlsMentionVideoRepo(
            groupID: "grp-cancel",
            name: "Cancel",
            posts: [post],
            blobs: ["post-slow#0": mp4Bytes],
            downloadDelayMs: 120
        )
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-cancel", title: "Cancel", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.state.media["att-slow"] == .idle }
        model.send(.mediaTapped("att-slow"))
        #expect(model.state.media["att-slow"] == .downloading)
        model.send(.cancelMedia("att-slow"))
        #expect(model.state.media["att-slow"] == .idle)
        try? await Task.sleep(for: .milliseconds(180))
        #expect(model.state.preview == nil)
    }

    @Test func mlsDownloadAppendsSafeExtensionForPDFAndBlocksExecutableFilenames() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mls-docs-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mediaRoot) }
        let pdfBytes = Data("%PDF-1.4\n%%EOF\n".utf8)
        let rawBytes = Data([0x01, 0x02, 0x03, 0x04])
        let pdfAtt = MlsAttachment(
            attachmentID: "att-pdf",
            index: 0,
            name: "quarterly-report",
            mime: "application/pdf",
            size: Int64(pdfBytes.count),
            expired: false
        )
        let evilAtt = MlsAttachment(
            attachmentID: "att-evil",
            index: 0,
            name: "../../evil.sh",
            mime: "application/octet-stream",
            size: Int64(rawBytes.count),
            expired: false
        )
        let pdfPost = MlsPost(logSeq: 1, postID: "post-pdf", author: MlsAuthor(anchor: "peer", display: "Peer", aiFlag: false, isMe: false), appendedAt: 1_000, kind: .attachment, body: .media(caption: nil), state: .sent, attachments: [pdfAtt])
        let evilPost = MlsPost(logSeq: 2, postID: "post-evil", author: MlsAuthor(anchor: "peer", display: "Peer", aiFlag: false, isMe: false), appendedAt: 2_000, kind: .attachment, body: .media(caption: nil), state: .sent, attachments: [evilAtt])

        let repo = StubMlsMentionVideoRepo(
            groupID: "grp-docs",
            name: "Docs",
            posts: [pdfPost, evilPost],
            blobs: ["post-pdf#0": pdfBytes, "post-evil#0": rawBytes]
        )
        let session = MlsGroupSession(account: "acc-1", repository: repo, mediaRoot: mediaRoot)
        let model = MlsGroupChatModel(session: session, groupID: "grp-docs", title: "Docs", openInfo: {})
        model.send(.appeared)
        defer { model.send(.disappeared) }

        await waitUntil { model.state.messages.count == 2 }

        // Positive control: extensionless PDF download receives safe .pdf extension for Quick Look.
        model.send(.mediaTapped("att-pdf"))
        await waitUntil { model.state.preview?.attachmentID == "att-pdf" }
        let pdfPreview = try #require(model.state.preview)
        #expect(pdfPreview.kind == .file)
        #expect(pdfPreview.file.pathExtension == "pdf")
        #expect(try Data(contentsOf: pdfPreview.file) == pdfBytes)
        model.send(.closePreview)

        // Negative control: malicious ../../evil.sh filename never escapes temp dir or gets .sh extension.
        model.send(.mediaTapped("att-evil"))
        await waitUntil { model.state.preview?.attachmentID == "att-evil" }
        let evilPreview = try #require(model.state.preview)
        #expect(evilPreview.file.pathExtension.isEmpty)
        #expect(!evilPreview.file.lastPathComponent.contains(".."))
    }
}
