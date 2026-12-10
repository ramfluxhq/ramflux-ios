// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
public enum ContactsAction: Equatable, Sendable {
    case retryPendingMutation, appeared, disappeared, refresh, loadMore, loadBefore, mode(ContactsMode), filter(String), principal(String), add
    case requestDecision(String, ContactDecision), confirmDecision, cancelDecision, unavailable(ContactUnavailable)
    case requestChange(ContactChange), confirmChange, cancelChange
    /// Identity review of the profile contact: open the sheet, close it ("Not now"), and the explicit accept.
    case identityReview, identityLater, identityAccept(anchor: String)
    /// Sends the contact request for the `@name` that was looked up, only while the field still holds that text.
    case sendUsername
    /// Updates the draft unsolicited message for an open `@name`.
    case openMessage(String)
    /// Sends an unsolicited open-account message (`conversation.start`) to the looked-up `@name`.
    case sendOpenMessage
    /// Opens the 1:1 conversation with an accepted contact.
    case message(ContactRecord)
    /// Starts a 1:1 call with an accepted contact.
    case call(ContactRecord)
}
