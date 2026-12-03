// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
/// The chat's conversation id of an MLS group. Group timelines are read and written with `group.*` (keyed by the group
/// id), not with the direct-message read model, so a group conversation carries this prefix and the chat routes on it.
/// The group id stays opaque: it is never parsed, only carried.
public enum GroupConversationID {
    static let prefix = "mls-group:"
    /// Group ids are 32 bytes in hex or base64url; the cap leaves room for the prefix in a 256-byte conversation id.
    static let maxGroupBytes = 200
    public static func make(_ group: String) -> String { prefix + group }
    /// The group id of a group conversation id, or nil for any other conversation.
    public static func group(of conversation: String) -> String? {
        guard conversation.hasPrefix(prefix) else { return nil }
        let group = String(conversation.dropFirst(prefix.count))
        return group.isEmpty || group.utf8.count > maxGroupBytes ? nil : group
    }
}
