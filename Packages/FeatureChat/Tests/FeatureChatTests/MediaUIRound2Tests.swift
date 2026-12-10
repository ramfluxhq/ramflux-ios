// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import AppData
@testable import FeatureChat

/// UI round 2 of the media review: the delete confirmations, the received-file states and the
/// label of a cancelled issued send.
@MainActor
struct MediaUIRound2Tests {
    private static let en = Locale(identifier: "en")
    private static let zh = Locale(identifier: "zh-CN")

    @Test func deleteConfirmationHasItsOwnTitleAndBodyPerScope() {
        let everyone = MessageDeleteConfirmation.copyKeys(for: .everyone)
        let mine = MessageDeleteConfirmation.copyKeys(for: .local)
        #expect(everyone.heading != mine.heading); #expect(everyone.fact != mine.fact); #expect(everyone.summary != mine.summary)
        for locale in [Self.en, Self.zh] {
            let titles = [everyone, mine].map { FeatureChatStrings.text($0.heading, locale: locale) }
            #expect(titles[0] != titles[1])
            for keys in [everyone.heading, everyone.fact, everyone.summary, mine.heading, mine.fact, mine.summary] { #expect(FeatureChatStrings.text(keys, locale: locale) != keys) }
        }
        #expect(FeatureChatStrings.text(everyone.heading, locale: Self.en) == "Delete for everyone?")
        #expect(FeatureChatStrings.text(everyone.heading, locale: Self.zh) == "要为所有人删除吗？")
        #expect(FeatureChatStrings.text(mine.heading, locale: Self.en) == "Delete from your own devices?")
        // A delete for everyone never carries the local-only title.
        #expect(everyone.heading != "chat.delete.mine.heading")
    }

    @Test func receivedFileStatesAreDistinct() {
        let states: [MediaTransferState] = [.idle, .downloading, .ready(URL(fileURLWithPath: "/dev/null")), .failed(.offline, retryable: true)]
        #expect(Set(states.map(MediaAttachmentView.fileGlyph)).count == 4, "every state has its own glyph (downloading also shows a spinner)")
        #expect(MediaAttachmentView.fileGlyph(.idle) == "download")
        #expect(MediaAttachmentView.fileGlyph(.ready(URL(fileURLWithPath: "/dev/null"))) == "file-check")
        #expect(MediaAttachmentView.fileAction(.idle)?.labelKey == "chat.media.download")
        #expect(MediaAttachmentView.fileAction(.downloading)?.cancels == true)
        #expect(MediaAttachmentView.fileAction(.failed(.offline, retryable: true))?.labelKey == "chat.outbox.retry")
        #expect(MediaAttachmentView.fileAction(.failed(.offline, retryable: false)) == nil)
        #expect(MediaAttachmentView.fileAction(.ready(URL(fileURLWithPath: "/dev/null")))?.labelKey == "chat.media.openFile")
        #expect(MediaAttachmentView.fileAction(.expired) == nil); #expect(MediaAttachmentView.fileAction(.removed) == nil)
        for locale in [Self.en, Self.zh] {
            for key in ["chat.media.download", "chat.outbox.cancel", "chat.outbox.retry", "chat.media.openFile"] { #expect(FeatureChatStrings.text(key, locale: locale) != key) }
        }
        #expect(FeatureChatStrings.text("chat.media.openFile", locale: Self.zh) == "打开")
    }

    @Test func notDownloadedFileShowsTypeAndSizeWithoutTheDownloadWord() {
        let file = AttachmentRecord(id: "f#0", name: "Quarterly report.pdf", mime: "application/pdf", messageID: "f", index: 0, size: 1_250_000)
        let unsized = AttachmentRecord(id: "f#1", name: "Quarterly report.pdf", mime: "application/pdf", messageID: "f", index: 1, size: nil)
        for locale in [Self.en, Self.zh] {
            let idle = ChatMediaText.fileMeta(file, state: .idle, locale: locale)
            #expect(idle.contains("PDF"))
            #expect(idle.contains("MB") || idle.contains("1.2"))
            #expect(ChatMediaText.fileMeta(unsized, state: .idle, locale: locale) == "PDF")
            for text in [idle, ChatMediaText.fileMeta(unsized, state: .idle, locale: locale)] {
                #expect(!text.contains(FeatureChatStrings.text("chat.media.download", locale: locale)))
            }
        }
    }

    @Test func issuedCancelledSendNeverReadsCancelled() {
        let upload = MediaUpload(file: URL(fileURLWithPath: "/dev/null"), fileName: "a.jpg", mime: "image/jpeg")
        let issued = OutboxEntry(operationID: "c", text: "", created: 1, state: .cancelled, media: [upload], prepareIDs: ["prepare-1"])
        let pending = OutboxEntry(operationID: "c", text: "", created: 1, state: .cancelled, media: [upload])
        #expect(issued.notSentAfterIssue)
        #expect(OutboxBubble.cancelledKey(issued) == "chat.media.sendStopped")
        #expect(OutboxBubble.cancelledKey(pending) == "chat.outbox.cancelled")
        for locale in [Self.en, Self.zh] {
            let cancelled = FeatureChatStrings.text("chat.outbox.cancelled", locale: locale)
            #expect(FeatureChatStrings.text(OutboxBubble.cancelledKey(issued), locale: locale) != cancelled)
        }
        #expect(FeatureChatStrings.text("chat.outbox.failed", locale: Self.en) == "Not sent")
    }
}
