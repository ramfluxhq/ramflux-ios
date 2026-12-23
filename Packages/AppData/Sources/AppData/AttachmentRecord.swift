// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
/// A small preview image the sender put into the message (`MediaRef.inline_thumbnail`).
public struct AttachmentThumbnail: Sendable, Equatable {
    public let mime: String
    public let width: Int
    public let height: Int
    public let data: Data
    public init(mime: String, width: Int, height: Int, data: Data) { self.mime = mime; self.width = width; self.height = height; self.data = data }
}
/// One item of `content.message.media[]` as the read model returns it. Key slots, grant ids and
/// read capabilities never reach this record: the SDK strips them before the read model is built.
/// `name` is sender-controlled text: render it only through the untrusted file-name primitive and
/// never use it as a path.
public struct AttachmentRecord: Identifiable, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable, Equatable { case image, animated, video, file }
    public var description: String { "AttachmentRecord(<redacted>)" }
    /// `<message id>#<index>`; stable across reloads.
    public let id: String
    public let messageID: String
    /// The conversation the message belongs to; stored originals are grouped by it so storage
    /// can be shown and cleared per conversation.
    public let conversationID: String
    public let index: Int
    public let name: String
    public let mime: String?
    public let size: Int64?
    public let thumbnail: AttachmentThumbnail?
    /// Unix seconds after which the relay refuses the import (the grant's hard deadline).
    public let availableUntil: Int64?
    /// The sender's pixel size of the item (`MediaRef.width`/`height`), both or neither.
    public let width: Int?
    public let height: Int?
    /// A video's duration in milliseconds as the sender declared it (at most a day; sender-controlled).
    public let durationMs: Int64?
    /// True when the sender declared an animated image.
    public let animated: Bool?
    public init(id: String, name: String, mime: String? = nil, messageID: String = "", conversationID: String = "", index: Int = 0, size: Int64? = nil, thumbnail: AttachmentThumbnail? = nil, availableUntil: Int64? = nil,
                width: Int? = nil, height: Int? = nil, durationMs: Int64? = nil, animated: Bool? = nil) {
        self.id = id; self.name = name; self.mime = mime; self.messageID = messageID; self.conversationID = conversationID; self.index = index; self.size = size; self.thumbnail = thumbnail; self.availableUntil = availableUntil
        let sized = width.flatMap { w in height.map { (w, $0) } }.flatMap { (1...32_768).contains($0.0) && (1...32_768).contains($0.1) ? $0 : nil }
        self.width = sized?.0; self.height = sized?.1; self.durationMs = durationMs.flatMap { (0...86_400_000).contains($0) ? $0 : nil }; self.animated = animated
    }
    /// The placeholder kind chosen from the declared type (and the declared animation flag). The
    /// bytes decide the renderer after download; a declared image that is not an image falls back
    /// to a file bubble.
    public var kind: Kind {
        let loweredMime = mime?.lowercased()
        if let loweredMime {
            if ["image/gif", "image/apng"].contains(loweredMime) { return .animated }
            if ["image/jpeg", "image/png", "image/heic", "image/heif", "image/webp", "image/avif"].contains(loweredMime) { return animated == true ? .animated : .image }
            if loweredMime.hasPrefix("video/") { return .video }
        }
        if loweredMime == nil || loweredMime == "application/octet-stream" {
            let ext = (name as NSString).pathExtension.lowercased()
            if ["mp4", "mov", "m4v", "3gp", "3g2", "webm", "mkv"].contains(ext) { return .video }
        }
        return .file
    }
    /// Width over height for the bubble box, clamped to 0.5...2.0: from the declared pixel size,
    /// else from the inline thumbnail, else nil (a fixed 4:3 box). The box comes only from data in
    /// the message, so a finished download never changes the row height.
    public var aspectRatio: Double? {
        if let width, let height { return min(2.0, max(0.5, Double(width) / Double(height))) }
        guard let thumbnail, thumbnail.width > 0, thumbnail.height > 0 else { return nil }
        return min(2.0, max(0.5, Double(thumbnail.width) / Double(thumbnail.height)))
    }
    /// The declared duration in seconds, for the chip on a video that is not downloaded yet.
    public var duration: Double? { durationMs.map { Double($0) / 1_000 } }
    public func isExpired(now: Date) -> Bool {
        guard let availableUntil else { return false }
        return Int64(now.timeIntervalSince1970) >= availableUntil
    }
}
