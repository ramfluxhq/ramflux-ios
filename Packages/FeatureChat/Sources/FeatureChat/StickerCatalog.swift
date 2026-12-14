// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
import RFMedia

/// Root manifest parsed from `Stickers/manifest.json` inside `Bundle.module`.
public struct StickerManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let packs: [StickerPack]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case packs
    }
}

/// One curated open-source sticker pack.
public struct StickerPack: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let license: String
    public let sourceRepo: String
    public let names: [String: String]
    public let iconID: String
    public let stickers: [StickerItem]

    enum CodingKeys: String, CodingKey {
        case id
        case license
        case sourceRepo = "source_repo"
        case names
        case iconID = "icon_id"
        case stickers
    }

    public func localizedName(for locale: Locale) -> String {
        let key = StickerCatalog.localeKey(for: locale)
        return names[key] ?? names["en"] ?? id
    }

    public var iconSticker: StickerItem? {
        stickers.first { $0.id == iconID } ?? stickers.first
    }
}

/// One static RGBA WebP sticker + pre-baked inline thumbnail entry.
public struct StickerItem: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let file: String
    public let thumb: String
    public let width: Int
    public let height: Int
    public let bytes: Int
    public let thumbBytes: Int
    public let sha256: String
    public let emoji: String
    public let labels: [String: String]

    enum CodingKeys: String, CodingKey {
        case id
        case file
        case thumb
        case width
        case height
        case bytes
        case thumbBytes = "thumb_bytes"
        case sha256
        case emoji
        case labels
    }

    public func localizedLabel(for locale: Locale) -> String {
        let key = StickerCatalog.localeKey(for: locale)
        return labels[key] ?? labels["en"] ?? id
    }
}

/// Stable reference to a sticker in a pack, used for local Recents persistence.
public struct StickerRef: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let packID: String
    public let stickerID: String
    public var id: String { packID + "/" + stickerID }

    public init(packID: String, stickerID: String) {
        self.packID = packID
        self.stickerID = stickerID
    }
}

/// Ready-to-stage sticker bytes loaded directly from the bundled assets.
public struct StickerPayload: Sendable, Equatable {
    public let packID: String
    public let item: StickerItem
    public let fileName: String
    public let mainData: Data
    public let thumbData: Data
}

/// Loads the bundled offline sticker packs and resolves localized labels and asset URLs.
public final class StickerCatalog: Sendable {
    public static let shared = StickerCatalog()
    public static let subdirectory = "Stickers"
    public static let supportedLocaleKeys = ["en", "zh-CN", "zh-TW", "ja", "ko", "es"]

    public let manifest: StickerManifest
    private let rootURL: URL?

    public convenience init() {
        self.init(bundle: .module)
    }

    public init(bundle: Bundle) {
        let stickersRoot = Self.resolveStickersRoot(in: bundle)
        self.rootURL = stickersRoot
        if let manifestURL = stickersRoot?.appendingPathComponent("manifest.json"),
           let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode(StickerManifest.self, from: data) {
            self.manifest = decoded
        } else {
            self.manifest = StickerManifest(schemaVersion: 1, packs: [])
        }
    }

    private static func resolveStickersRoot(in bundle: Bundle) -> URL? {
        if let direct = bundle.url(forResource: "manifest", withExtension: "json", subdirectory: subdirectory) {
            return direct.deletingLastPathComponent()
        }
        if let resourceURL = bundle.resourceURL {
            let candidate = resourceURL.appendingPathComponent(subdirectory, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) {
                return candidate
            }
        }
        return nil
    }

    public var packs: [StickerPack] { manifest.packs }

    public func pack(id: String) -> StickerPack? {
        manifest.packs.first { $0.id == id }
    }

    public func sticker(packID: String, stickerID: String) -> StickerItem? {
        pack(id: packID)?.stickers.first { $0.id == stickerID }
    }

    public func fileName(packID: String, stickerID: String) -> String {
        "rf-sticker-\(packID)-\(stickerID).webp"
    }

    /// Resolves a manifest-relative asset path (e.g. `packs/fluent3d/rofl.webp`) inside the
    /// bundled `Stickers/` directory. Rejects absolute paths or traversal components.
    public func assetURL(relativePath: String) -> URL? {
        guard let rootURL, !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        let resolved = components.reduce(rootURL) { $0.appendingPathComponent($1, isDirectory: false) }
        return FileManager.default.fileExists(atPath: resolved.path) ? resolved : nil
    }

    public func mainURL(for item: StickerItem) -> URL? { assetURL(relativePath: item.file) }
    public func thumbURL(for item: StickerItem) -> URL? { assetURL(relativePath: item.thumb) }

    /// Loads main and thumbnail WebP bytes directly from the bundle without re-encoding.
    public func loadPayload(packID: String, stickerID: String) -> StickerPayload? {
        guard let item = sticker(packID: packID, stickerID: stickerID),
              let mainURL = mainURL(for: item),
              let thumbURL = thumbURL(for: item),
              let mainData = try? Data(contentsOf: mainURL),
              let thumbData = try? Data(contentsOf: thumbURL),
              !mainData.isEmpty,
              !thumbData.isEmpty,
              thumbData.count <= StickerMessageGuard.maxThumbnailBytes,
              MediaSniffer.format(of: mainData) == .webp,
              MediaSniffer.format(of: thumbData) == .webp else { return nil }
        let name = fileName(packID: packID, stickerID: stickerID)
        guard StickerMessageGuard.isValidFileName(name) else { return nil }
        return StickerPayload(packID: packID, item: item, fileName: name, mainData: mainData, thumbData: thumbData)
    }

    /// Maps an Apple `Locale` (including `zh-Hant` / `zh-HK` / `zh-TW`) onto the manifest's locale keys.
    public static func localeKey(for locale: Locale) -> String {
        let normalized = locale.identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        let language = locale.language.languageCode?.identifier.lowercased() ?? normalized.split(separator: "-").first.map(String.init) ?? "en"
        switch language {
        case "zh":
            let script = locale.language.script?.identifier.lowercased()
            let region = locale.region?.identifier.lowercased()
            if script == "hant"
                || normalized.contains("hant")
                || region == "tw" || region == "hk" || region == "mo"
                || normalized.hasSuffix("-tw") || normalized.hasSuffix("-hk") || normalized.hasSuffix("-mo") {
                return "zh-TW"
            }
            return "zh-CN"
        case "ja": return "ja"
        case "ko": return "ko"
        case "es": return "es"
        default: return "en"
        }
    }
}

/// Persists up to 16 recently used `(packID, stickerID)` pairs in local `UserDefaults`.
@MainActor
public final class StickerRecentsStore {
    public static let maxItems = 16
    public static let defaultKey = "org.ramflux.chat.stickers.recents.v1"

    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = StickerRecentsStore.defaultKey) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load(validatingAgainst catalog: StickerCatalog = .shared) -> [StickerRef] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([StickerRef].self, from: data) else {
            return []
        }
        return Array(decoded.filter { catalog.sticker(packID: $0.packID, stickerID: $0.stickerID) != nil }.prefix(Self.maxItems))
    }

    @discardableResult
    public func record(packID: String, stickerID: String, catalog: StickerCatalog = .shared) -> [StickerRef] {
        guard catalog.sticker(packID: packID, stickerID: stickerID) != nil else { return load(validatingAgainst: catalog) }
        var items = load(validatingAgainst: catalog)
        let ref = StickerRef(packID: packID, stickerID: stickerID)
        items.removeAll { $0 == ref }
        items.insert(ref, at: 0)
        if items.count > Self.maxItems { items = Array(items.prefix(Self.maxItems)) }
        if let encoded = try? JSONEncoder().encode(items) {
            defaults.set(encoded, forKey: storageKey)
        }
        return items
    }
}
