// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFMedia

/// Strict client presentation guard for chromeless stickers (`STICKER-MEDIA-SPEC-01` §3).
/// Every condition must hold or the message falls back to standard attachment rendering.
public enum StickerMessageGuard {
    public static let maxDimension = 1024
    public static let maxBytes: Int64 = 524_288
    public static let minAspectRatio = 0.5
    public static let maxAspectRatio = 2.0
    public static let maxThumbnailBytes = 16_384

    /// Deterministic filename regex: `^rf-sticker-[a-z0-9-]+-[a-z0-9-]+\.(webp|png)$`
    /// Implemented as a strict ASCII validator to avoid regex engine backtracking or locale drift.
    public static func isValidFileName(_ name: String) -> Bool {
        guard name.hasPrefix("rf-sticker-") else { return false }
        let ext: String
        if name.hasSuffix(".webp") {
            ext = ".webp"
        } else if name.hasSuffix(".png") {
            ext = ".png"
        } else {
            return false
        }
        let bodyStart = name.index(name.startIndex, offsetBy: "rf-sticker-".count)
        let bodyEnd = name.index(name.endIndex, offsetBy: -ext.count)
        guard bodyStart < bodyEnd else { return false }
        let body = name[bodyStart..<bodyEnd]
        // Every character in `<pack>-<id>` must be lowercase ASCII a-z, 0-9, or '-'.
        guard body.unicodeScalars.allSatisfy({ scalar in
            (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar.value == 0x2D
        }) else { return false }
        // Must contain at least one '-' separating two non-empty segments (`[a-z0-9-]+-[a-z0-9-]+`).
        // Notice that leading or trailing '-' only satisfies `[a-z0-9-]+-[a-z0-9-]+` when there are
        // at least 3 characters (Wait: `[a-z0-9-]+` allows '-' itself, so verify exact regex parity!).
        // Check exact parity with `^rf-sticker-[a-z0-9-]+-[a-z0-9-]+\.(webp|png)$`:
        // A string over `[a-z0-9-]` matches `[a-z0-9-]+-[a-z0-9-]+` iff it has length >= 3 and
        // contains at least one '-' strictly between index 0 and index count-1.
        guard body.count >= 3 else { return false }
        let inner = body[body.index(after: body.startIndex)..<body.index(before: body.endIndex)]
        return inner.contains("-")
    }

    public static func isStickerAttachment(_ attachment: AttachmentRecord) -> Bool {
        guard isValidFileName(attachment.name) else { return false }
        guard let mime = attachment.mime?.lowercased(), mime == "image/webp" || mime == "image/png" else { return false }
        guard let width = attachment.width, let height = attachment.height,
              width > 0, height > 0, max(width, height) <= maxDimension else { return false }
        let ratio = Double(width) / Double(height)
        guard ratio >= minAspectRatio && ratio <= maxAspectRatio else { return false }
        guard let size = attachment.size, size > 0, size <= maxBytes else { return false }
        return true
    }

    public static func isStickerMessage(_ message: MessageRecord) -> Bool {
        guard case .text(let body) = message.kind,
              body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard message.attachments.count == 1 else { return false }
        return isStickerAttachment(message.attachments[0])
    }

    public static func isStickerUpload(_ upload: MediaUpload) -> Bool {
        guard isValidFileName(upload.fileName) else { return false }
        let mime = upload.mime.lowercased()
        guard mime == "image/webp" || mime == "image/png" else { return false }
        if let width = upload.metadata?.width, let height = upload.metadata?.height {
            guard width > 0, height > 0, max(width, height) <= maxDimension else { return false }
            let ratio = Double(width) / Double(height)
            guard ratio >= minAspectRatio && ratio <= maxAspectRatio else { return false }
        }
        return true
    }

    public static func isVerifiedStickerImage(file: URL) -> Bool {
        MediaSniffer.format(of: file).isImage
    }

    public static func rendersAsSticker(_ message: MessageRecord, transferState: MediaTransferState) -> Bool {
        guard isStickerMessage(message) else { return false }
        if case .ready(let url) = transferState {
            return isVerifiedStickerImage(file: url)
        }
        return true
    }
}

public extension AttachmentRecord {
    var isStickerAttachment: Bool { StickerMessageGuard.isStickerAttachment(self) }
}

public extension MessageRecord {
    var isStickerMessage: Bool { StickerMessageGuard.isStickerMessage(self) }
}
