// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFMedia

/// Where one attachment stands on this device. The SDK reports no byte progress today, so a
/// running import is indeterminate.
public enum MediaTransferState: Sendable, Equatable {
    /// Not on this device; a tap downloads it.
    case idle
    /// From a stranger or message request: nothing is downloaded or decoded until the user asks.
    case blockedByPolicy
    case downloading
    /// The decrypted original in the private media store.
    case ready(URL)
    /// The import failed; `retryable` is false for refusals a retry cannot fix.
    case failed(AppFailure, retryable: Bool)
    /// The relay window (24 hours after the sender began the upload) has passed.
    case expired
    /// The sender erased it (`attachment_deleted`).
    case removed
    /// This device holds no key for it (`not_grantee`), for example a device paired later.
    case notAvailable
}

/// What `attachment.prepare.finish` carries besides the digest: the pixel size
/// that is sent, a video's duration, whether an image is animated, and a small JPEG preview. It is
/// derived on this device from the sender's own staged file, sealed with the outbox entry, and sent
/// unchanged on every retry because the SDK refuses a changed finish.
public struct MediaMetadata: Sendable, Equatable, Codable, CustomStringConvertible {
    public struct Thumbnail: Sendable, Equatable, Codable {
        public let width: Int
        public let height: Int
        /// The encoded preview, at most 16,384 bytes: a baseline JPEG made on this device.
        public let jpeg: Data
        /// nil for a JPEG made on this device (also for forwards); kept so sealed entries of an
        /// earlier build that carried another type still decode.
        public let mime: String?
        public init(width: Int, height: Int, jpeg: Data, mime: String? = nil) { self.width = width; self.height = height; self.jpeg = jpeg; self.mime = mime }
        public var mimeType: String { mime ?? "image/jpeg" }
    }
    public var description: String { "MediaMetadata(<redacted>)" }
    public var width: Int?
    public var height: Int?
    public var durationMs: UInt64?
    /// True for an animated image, false for a still one, nil for video and files.
    public var animated: Bool?
    public var thumbnail: Thumbnail?
    public init(width: Int? = nil, height: Int? = nil, durationMs: UInt64? = nil, animated: Bool? = nil, thumbnail: Thumbnail? = nil) {
        self.width = width; self.height = height; self.durationMs = durationMs; self.animated = animated; self.thumbnail = thumbnail
    }
    /// The SDK's limits for a preview: JPEG or WebP, long edge 1-320 px, 1-16,384 bytes.
    var validThumbnail: Thumbnail? {
        guard let thumbnail, ["image/jpeg", "image/webp"].contains(thumbnail.mimeType), (1...320).contains(thumbnail.width), (1...320).contains(thumbnail.height),
              (1...16_384).contains(thumbnail.jpeg.count) else { return nil }
        return thumbnail
    }
    /// What a forward sends for one item, derived on this device from the original's bytes (which a
    /// forward always holds before it uploads) through the same extractor as the user's own media:
    /// pixel size from the header, a preview drawn again into a bounded JPEG without metadata, a
    /// video's duration and poster. Nothing the original sender declared (preview, size, duration)
    /// is relayed. Nil for files and for bytes the extractor cannot read.
    static func forwarding(file: URL, mime: String) async -> MediaMetadata? {
        let format = MediaSniffer.format(of: file)
        let extracted: ExtractedMetadata?
        if format.isVideo { extracted = await MediaMetadataExtractor.video(file: file) }
        else if format.isImage, mime.lowercased().hasPrefix("image/") {
            extracted = MediaMetadataExtractor.image(file: file, animated: (MediaSniffer.header(of: file)?.frames ?? 1) > 1)
        } else { extracted = nil }
        guard let extracted else { return nil }
        let metadata = MediaMetadata(width: extracted.width, height: extracted.height, durationMs: extracted.durationMs, animated: extracted.animated,
                                     thumbnail: extracted.thumbnail.map { Thumbnail(width: $0.width, height: $0.height, jpeg: $0.jpeg) })
        return metadata == MediaMetadata() ? nil : metadata
    }
    /// Budget for all previews of one message while the node publishes no limit of its own.
    static let thumbnailCeiling = 98_304
    /// Drops previews, largest first, until the previews of the message fit the budget: the
    /// ceiling minus the caption's UTF-8 bytes minus 1,024 bytes per item.
    static func fitThumbnails(_ items: [MediaUpload], caption: String, ceiling: Int = thumbnailCeiling) -> [MediaUpload] {
        var items = items
        let budget = ceiling - caption.utf8.count - 1_024 * items.count
        func total() -> Int { items.reduce(0) { $0 + ($1.metadata?.thumbnail?.jpeg.count ?? 0) } }
        while total() > max(0, budget), let largest = items.indices.filter({ items[$0].metadata?.thumbnail != nil }).max(by: { (items[$0].metadata?.thumbnail?.jpeg.count ?? 0) < (items[$1].metadata?.thumbnail?.jpeg.count ?? 0) }) {
            items[largest].metadata?.thumbnail = nil
        }
        return items
    }
}

/// A normalised file in the account's media outbox, ready to stream into `attachment.prepare`.
public struct MediaUpload: Sendable, Equatable, CustomStringConvertible {
    public var description: String { "MediaUpload(<redacted>)" }
    public let file: URL
    /// The name the recipient sees: generated for compressed images, the original for files.
    public let fileName: String
    public let mime: String
    /// Sent with `attachment.prepare.finish`; nil for files sent as they are.
    public var metadata: MediaMetadata?
    public init(file: URL, fileName: String, mime: String, metadata: MediaMetadata? = nil) { self.file = file; self.fileName = fileName; self.mime = mime; self.metadata = metadata }
}

/// Bytes this device holds in its private media store.
public struct MediaUsage: Sendable, Equatable {
    public let originals: Int64
    public let outbox: Int64
    public init(originals: Int64, outbox: Int64) { self.originals = originals; self.outbox = outbox }
}

/// Auto-download decision (media design 6.3). Untrusted senders never download or decode
/// anything without a tap; groups and cellular use smaller caps.
public enum MediaPolicy {
    public enum Sender: Sendable { case contact, group, untrusted }
    public enum Network: Sendable { case wifi, cellular, constrained }
    public static func autoDownload(_ attachment: AttachmentRecord, sender: Sender, network: Network) -> Bool {
        guard sender != .untrusted else { return false }
        let size = attachment.size ?? Int64.max
        let megabyte: Int64 = 1_048_576
        switch (sender, network, attachment.kind) {
        case (.contact, .wifi, .image), (.contact, .wifi, .animated): return true
        case (.contact, .wifi, .video): return size <= 50 * megabyte
        case (.contact, .wifi, .file): return size <= 25 * megabyte
        case (.contact, .cellular, .image), (.contact, .cellular, .animated), (.contact, .cellular, .file): return size <= 5 * megabyte
        case (.contact, .constrained, .image): return size <= 2 * megabyte
        case (.group, .wifi, .image), (.group, .wifi, .animated), (.group, .wifi, .file): return size <= 10 * megabyte
        case (.group, .cellular, .image): return size <= 2 * megabyte
        default: return false
        }
    }
}

/// Maps the SDK's attachment refusal codes (`attachment_send/codes.rs`, plus `integrity_failed`)
/// to user states, one table for uploads and downloads.
enum MediaRefusal {
    static let known: Set<String> = ["path_refused", "file_too_large", "manifest_too_large", "stream_closed", "stream_offset", "digest_mismatch", "quota_exceeded", "disk_full",
                                     "peer_upgrade_required", "recipient_limit", "authority_unavailable", "recipient_empty", "not_grantee", "layout_invalid", "seal_failed",
                                     "upload_rejected", "expired", "stale_generation", "not_owner", "not_ready", "cancelled", "duplicate_operation", "attachment_deleted",
                                     "retirement_pending", "large_attachments", "integrity_failed", "home_unpinned"]
    /// Download side. `expired` reaches here only once the attachment's own window has passed
    /// (the lease rule runs first); `large_attachments` only after the one re-enable.
    static func state(_ code: String?, failure: AppFailure) -> MediaTransferState {
        switch code {
        case "expired"?: .expired
        case "attachment_deleted"?, "retirement_pending"?: .removed
        case "not_grantee"?: .notAvailable
        case "cancelled"?: .idle
        case "disk_full"?, "integrity_failed"?, "large_attachments"?: .failed(.typedRefusal(code ?? ""), retryable: true)
        case "authority_unavailable"?, "not_ready"?, "stream_closed"?: .failed(.offline, retryable: true)
        default: .failed(failure, retryable: failure.canRetry || code != nil)
        }
    }
    /// Upload side. Refusals a retry of the same send cannot fix are typed (shown with their own
    /// text); a lost connection keeps the send queued; `cancelled` makes it a cancelled row;
    /// `stale_generation` is retried quietly on the next flush.
    static func sendFailure(_ code: String?, failure: AppFailure) -> AppFailure {
        switch code {
        case "peer_upgrade_required"?, "recipient_limit"?, "file_too_large"?, "manifest_too_large"?, "disk_full"?, "quota_exceeded"?, "expired"?, "large_attachments"?, "upload_rejected"?, "home_unpinned"?: .typedRefusal(code ?? "")
        case "authority_unavailable"?, "stream_closed"?, "not_ready"?: .offline
        case "cancelled"?: .typedRefusal(OutboxEntry.userCancelled)
        case "stale_generation"?: .outcomeUnknown
        default: failure
        }
    }
}

/// File names for sending and sharing: control and directional characters and path separators
/// removed, no leading dot, at most 255 bytes, never empty.
public enum MediaFileName {
    public static func sanitized(_ name: String) -> String {
        var clean = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) && $0 != "/" && $0 != "\\" && $0 != ":"
        }))
        while clean.hasPrefix(".") { clean.removeFirst() }
        while clean.utf8.count > 255 { clean.removeFirst() }
        return clean.isEmpty ? "file" : clean
    }
}
