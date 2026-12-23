// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
import FeatureCards

/// Isolated observable holder for composer draft text so typing in `ChatScreen` only invalidates
/// the composer subview and never re-evaluates `ChatTimeline` or the header `KitAvatar`.
@Observable @MainActor public final class ChatComposerDraft {
    public var text: String
    public init(text: String = "") { self.text = text }
}

/// Isolated observable holder for live typing indicators so peer typing transients never
/// invalidate `ChatTimeline` or `KitChatHeader`.
@Observable @MainActor public final class ChatTypingIndicator {
    public var peerTyping: Bool
    public var activeAgentTurn: String?
    public var stoppingAgentTurn: Bool
    public init(peerTyping: Bool = false, activeAgentTurn: String? = nil, stoppingAgentTurn: Bool = false) {
        self.peerTyping = peerTyping
        self.activeAgentTurn = activeAgentTurn
        self.stoppingAgentTurn = stoppingAgentTurn
    }
}
public enum ComposerIntent: Equatable, Sendable {
    case reply(messageID: String, preview: String)
    case edit(messageID: String, previousDraft: String)
}
public struct PendingMessageDelete: Equatable, Sendable {
    public let messageID: String
    public let scope: MessageDeleteScope
    public init(messageID: String, scope: MessageDeleteScope) { self.messageID = messageID; self.scope = scope }
}
public enum HeldMutation: Equatable, Sendable {
    case revision(operationID: String, messageID: String, text: String, reply: Bool)
    case reaction(operationID: String, messageID: String, token: String, remove: Bool)
    case deletion(operationID: String, messageID: String, scope: MessageDeleteScope)
}
/// The conversation details sheet (members, mute, safety).
public struct ChatDetailsState: Equatable, Sendable {
    public var loading = true
    public var details: ChatDetails?
    public var failure: AppFailure?
    public var muting = false
    /// Bytes of downloaded media of this conversation on this device; nil until measured.
    public var storage: Int64?
    public var confirmClear = false
    public init(loading: Bool = true, details: ChatDetails? = nil, failure: AppFailure? = nil) { self.loading = loading; self.details = details; self.failure = failure }
}
/// A file the user picked, copied by the view layer into the app's temporary directory.
public struct PickedMedia: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case photo, video, file }
    public let url: URL
    public let kind: Kind
    /// The original file name; sent unchanged only for files, never for compressed photos.
    public let name: String
    /// The picked file is over the send limit; it was not copied (`url` names no file).
    public let tooLarge: Bool
    public init(url: URL, kind: Kind, name: String, tooLarge: Bool = false) { self.url = url; self.kind = kind; self.name = name; self.tooLarge = tooLarge }
}
/// Picked media staged in the outbox and shown in the send preview; nothing is queued until the
/// user sends. Cancel, removal and leaving the chat erase the staged files.
public struct MediaDraft: Equatable, Sendable {
    public let operationID: String
    public var items: [MediaUpload]
    public var caption: String
    /// Staged files of the items sent as files (exact bytes). Each goes as its own message; the
    /// other items go together as one message (an album when there are several).
    public var fileItems: Set<URL>
    public init(operationID: String, items: [MediaUpload], caption: String = "", fileItems: Set<URL> = []) { self.operationID = operationID; self.items = items; self.caption = caption; self.fileItems = fileItems }
}
/// What the full-screen viewer or Quick Look shows.
public struct MediaPreview: Equatable, Sendable {
    /// Decided from the stored bytes, never from the declared type.
    public enum Kind: Equatable, Sendable { case image, animated, video, file }
    public let attachmentID: String
    public let file: URL
    public let kind: Kind
    public let mime: String?
    public let fileName: String?
    public var isFullScreen: Bool { kind != .file }
    public init(attachmentID: String, file: URL, kind: Kind, mime: String? = nil, fileName: String? = nil) {
        self.attachmentID = attachmentID; self.file = file; self.kind = kind; self.mime = mime; self.fileName = fileName
    }
}
public struct ChatState: Equatable, Sendable {
    public var isGroup = false
    public var displayTitle = ""
    /// The direct peer is a participant the SDK verified as an AI agent (the header's AI marker).
    public var peerIsAgent = false
    /// Account anchors and principal ids of known participants the SDK verified as AI agents; incoming
    /// messages from them carry the AI marker.
    public var agentAuthors: Set<String> = []
    public var conversationID = ""
    /// The bounded window of read-model rows, newest first.
    public var messages: [MessageRecord] = []
    /// Sends the SDK has not admitted yet, oldest first; merged chronologically into the timeline.
    public var outbox: [OutboxEntry] = []
    /// The first unread message; the timeline draws the unread divider above it. Nil while the
    /// SDK supplies no read position (the read model has none today).
    public var unreadAnchorID: String?
    /// True while the read model has older history before the window.
    public var olderAvailable = false
    public var loadingOlder = false
    /// True when the window dropped newer rows while paging back; "Jump to latest" reloads.
    public var detached = false
    public var draft = ""
    /// A peer is typing (from `message.transient`).
    public var peerTyping = false
    /// The agent anchor currently replying in this conversation (from `message.transient` when the typing peer is a verified agent).
    public var activeAgentTurn: String?
    /// True while `agent.turn.stop` is in flight for `activeAgentTurn`.
    public var stoppingAgentTurn = false
    /// The PRX agent history erase after a delete for everyone: running, done, or stopped for good (with Retry).
    public var historyErase: HistoryEraseStatus?
    public var loading = false
    public var sending = false
    /// The last flush could not reach the account service; queued sends wait for it.
    public var offline = false
    public var failure: AppFailure?
    public var pendingDelete: PendingMessageDelete?
    /// The uploading media send the user asked to stop; the delete-for-everyone confirmation is open.
    public var pendingOutboxDelete: String?
    /// The stopped delete for everyone the user asked to remove from this phone; its confirmation is open.
    public var pendingOutboxRemove: String?
    public var composer: ComposerIntent?
    /// The message whose action menu (reactions, reply, copy, edit, delete) is open.
    public var actionTarget: String?
    /// The message whose text is shown selectable (the "Select text" action).
    public var textSelectionTarget: String?
    public var reactionTarget: String?
    public var reactionRemove = false
    public var held: HeldMutation?
    public var details: ChatDetailsState?
    /// The direct peer's identity: banner, review sheet, encryption section and service lines. Empty in a group.
    public var identity = IdentityPanel()
    /// Decoded PNG avatar of the direct peer; nil in a group or when unavailable.
    public var peerAvatar: Data?
    /// MLS group extras (M2); nil in a direct chat.
    public var mls: MlsChatState?
    /// Transfer state per attachment id, only for attachments in the window.
    public var media: [String: MediaTransferState] = [:]
    /// Untrusted senders' thumbnails the user chose to show.
    public var revealed: Set<String> = []
    public var preview: MediaPreview?
    public var attachSheet = false
    /// True after the camera permission is granted; the screen presents the system camera.
    public var cameraActive = false
    /// True while picked media is normalised and staged in the outbox.
    public var staging = false
    public var mediaDraft: MediaDraft?
    public var gallery: ChatGalleryState?
    /// Agent surfaces of the conversation by the id of the message that carried them.
    public var cards: [String: CardMessageState] = [:]
    /// The message whose whole album is open.
    public var album: String?
    /// A temporary copy under the original file name while the share sheet is open.
    public var shareFile: URL?
    /// The result of the last "save to Photos"; nil when nothing to report.
    public var photoSaved: Bool?
    /// The SDK refused a send because the peer's changed identity is not accepted: a failed outbox row or the last failure.
    /// Nothing is sent again by itself; the user reviews the change and sends by hand.
    public var sendBlock: SendBlock? {
        for entry in outbox { if case .failed(let failure) = entry.state, let block = SendBlock(failure: failure) { return block } }
        return failure.flatMap(SendBlock.init(failure:))
    }
    /// The composer prompt shows while a block is on record and the identity is not known to be settled.
    public var showsSendBlockPrompt: Bool { sendBlock != nil && (identity.state == nil || identity.isChanged) }
    public init(messages: [MessageRecord] = [], loading: Bool = false, failure: AppFailure? = nil) { self.messages = messages; self.loading = loading; self.failure = failure }
}
