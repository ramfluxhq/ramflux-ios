// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
import FeatureCards
public enum ChatAction: Equatable, Sendable, CustomStringConvertible {
    case callRequested, videoCallRequested, appeared, disappeared, conceal, refresh
    /// The app lock engaged: the unsent rows (decoded from the sealed outbox) leave memory until `refresh` after the unlock.
    case appLocked
    /// Starts the agent history erase again after it stopped for good.
    case retryHistoryErase
    case loadOlder, jumpToLatest, displayed(String)
    case draftChanged(String), send, retrySameSend, cancelComposer
    case retryOutbox(String), discardOutbox(String)
    /// Cancels a media send that is waiting or still preparing its bytes.
    case cancelOutbox(String)
    /// Pauses or resumes a media send while it uploads.
    case pauseOutbox(String), resumeOutbox(String)
    /// Cancel of a media send whose upload has started: asks first, then deletes it for everyone.
    case requestOutboxDelete(String), confirmOutboxDelete, cancelOutboxDelete
    /// "Remove from this phone" of a delete for everyone that stopped: asks first, then removes the row locally.
    case requestOutboxRemove(String), confirmOutboxRemove, cancelOutboxRemove
    case openActions(String), closeActions
    /// Shows a message's text with system selection (from the message actions); a long press on a bubble opens the actions.
    case selectText(String), closeTextSelection
    case beginReply(String), beginEdit(String), beginReact(String), reactionMode(Bool), chooseReaction(String), removeReaction(String), cancelReaction
    case requestDelete(String, MessageDeleteScope), cancelDelete, confirmDelete
    case detailsRequested, closeDetails, setMuted(Bool)
    /// Identity review of the direct peer: open the sheet, close it ("Not now"), and the explicit accept.
    case identityReview, identityLater, identityAccept(anchor: String)
    case mediaTapped(String), revealMedia(String), cancelMedia(String), closePreview, saveToPhotos(String)
    case attachRequested, closeAttach, cameraRequested, attachPicked([PickedMedia])
    case sendSticker(packID: String, stickerID: String)
    case removeDraftItem(Int), draftCaptionChanged(String), sendMediaDraft, cancelMediaDraft, openAlbum(String), closeAlbum
    case openGallery, closeGallery, galleryTab(ChatGalleryState.Tab), galleryMore, clearMediaRequested, clearMediaConfirmed, clearMediaCancelled
    /// A host event on a node of a card's held tree, or the user's request to resync an out-of-sync card.
    case cardEvent(surfaceRef: String, key: String, event: CardHostEvent), cardResync(surfaceRef: String)
    /// The user's answer to a host slot of a card: a link confirmed or cancelled, an approval decided.
    case cardAnswer(surfaceRef: String, answer: CardAnswer)
    /// The host's colour scheme and locale (BCP 47); a change re-presents the visible cards.
    case appearance(dark: Bool, locale: String)
    case shareMedia(String), shareFinished, forwardRequested(String), forwardTo(messageID: String, conversation: String, groupID: String?)
    case permissionResolved(DevicePermission, granted: Bool), photoSaved(Bool)
    /// MLS group chat (M2): retry a not-sent bubble, drop it, delete a post for everyone (request, confirm, cancel), the mention picker.
    case mlsRetry(String), mlsDiscard(String), mlsRequestDelete(String), mlsConfirmDelete, mlsCancelDelete, mlsMentionPicker(Bool), mlsMention(String), mlsDismissError
    /// MLS group chat (M3): the catch-up skip dialog (open, keep catching up, skip), hide a banner by its code, show the
    /// undecryptable placeholder, undo a commit (request with its `log_seq`, cancel, confirm), open the invite panel.
    case mlsSkipCatchUp, mlsCancelSkip, mlsConfirmSkip, mlsHideBanner(String), mlsShowUndecryptable, mlsVoid(Int64), mlsCancelVoid, mlsConfirmVoid, mlsOpenInvite
    /// Tap on a DM Join card (`ramflux://group/join?l=...`).
    case openGroupJoinLink(String)
    /// Ask the agent host to stop the active reply turn in this conversation (`agent.turn.stop`).
    case stopAgentTurn
    public var description: String { "ChatAction" }
}
