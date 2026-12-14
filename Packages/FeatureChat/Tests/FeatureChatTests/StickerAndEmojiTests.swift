// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
import RFMedia
@testable import FeatureChat

@Suite struct StickerAndEmojiTests {
    @Test func bundledManifestHasTwoPacksFortyEightStickersSixLocalesAndValidWebPAssets() throws {
        let catalog = StickerCatalog()
        #expect(catalog.manifest.schemaVersion == 1)
        #expect(catalog.packs.count == 2)
        #expect(catalog.packs.map(\.id) == ["fluent3d", "blobs"])

        let allStickers = catalog.packs.flatMap(\.stickers)
        #expect(allStickers.count == 48)

        let testLocales: [(Locale, String)] = [
            (Locale(identifier: "en"), "en"),
            (Locale(identifier: "zh-CN"), "zh-CN"),
            (Locale(identifier: "zh-Hant"), "zh-TW"),
            (Locale(identifier: "zh-TW"), "zh-TW"),
            (Locale(identifier: "ja"), "ja"),
            (Locale(identifier: "ko"), "ko"),
            (Locale(identifier: "es"), "es"),
        ]

        for (locale, expectedKey) in testLocales {
            #expect(StickerCatalog.localeKey(for: locale) == expectedKey)
        }

        for pack in catalog.packs {
            #expect(pack.stickers.count == 24)
            #expect(pack.iconSticker != nil)
            for key in StickerCatalog.supportedLocaleKeys {
                let packName = pack.names[key] ?? ""
                #expect(!packName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Missing pack name \(pack.id)/\(key)")
            }
            for sticker in pack.stickers {
                let wireName = catalog.fileName(packID: pack.id, stickerID: sticker.id)
                #expect(StickerMessageGuard.isValidFileName(wireName), "Invalid sticker filename: \(wireName)")
                #expect(sticker.width == 256 && sticker.height == 256)

                for key in StickerCatalog.supportedLocaleKeys {
                    let label = sticker.labels[key] ?? ""
                    #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Missing label \(pack.id)/\(sticker.id)/\(key)")
                }

                let mainURL = try #require(catalog.mainURL(for: sticker), "Missing main WebP: \(sticker.file)")
                let thumbURL = try #require(catalog.thumbURL(for: sticker), "Missing thumb WebP: \(sticker.thumb)")
                let mainData = try Data(contentsOf: mainURL)
                let thumbData = try Data(contentsOf: thumbURL)

                #expect(mainData.count == sticker.bytes)
                #expect(thumbData.count == sticker.thumbBytes)
                #expect(thumbData.count <= StickerMessageGuard.maxThumbnailBytes, "Thumb exceeds 16,384 bytes: \(sticker.thumb)")
                #expect(MediaSniffer.format(of: mainData) == .webp, "Main file is not WebP: \(sticker.file)")
                #expect(MediaSniffer.format(of: thumbData) == .webp, "Thumb file is not WebP: \(sticker.thumb)")
            }
        }
    }

    @Test @MainActor func stickerRecentsStoreDeduplicatesAndCapsAtSixteen() {
        let suiteName = "org.ramflux.tests.stickers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let catalog = StickerCatalog()
        let store = StickerRecentsStore(defaults: defaults, storageKey: "recents")
        #expect(store.load(validatingAgainst: catalog).isEmpty)

        let fluent = catalog.packs[0]
        for item in fluent.stickers.prefix(20) {
            store.record(packID: fluent.id, stickerID: item.id, catalog: catalog)
        }
        let loaded = store.load(validatingAgainst: catalog)
        #expect(loaded.count == 16)
        #expect(loaded.first == StickerRef(packID: fluent.id, stickerID: fluent.stickers[19].id))

        // Re-recording an existing entry moves it to front without duplicating
        let older = fluent.stickers[10].id
        store.record(packID: fluent.id, stickerID: older, catalog: catalog)
        let updated = store.load(validatingAgainst: catalog)
        #expect(updated.count == 16)
        #expect(updated.first == StickerRef(packID: fluent.id, stickerID: older))
        #expect(Set(updated).count == 16)
    }

    @Test func emojiCatalogHasSixCategoriesAndValidReactionTokens() {
        #expect(EmojiCatalog.categories.count == 6)
        #expect(EmojiCatalog.allEmojis.count >= 200)
        for emoji in EmojiCatalog.allEmojis {
            #expect(ChatReactionPalette.accepts(emoji), "Reaction palette rejected emoji: \(emoji)")
        }
        #expect(!ChatReactionPalette.accepts(""))
        #expect(!ChatReactionPalette.accepts("ab"))
        #expect(!ChatReactionPalette.accepts(" "))
    }

    @Test func directStickerStagingPreservesWebPBytesAndWebPThumbnailWithoutJPEGReencode() async throws {
        let outboxDir = FileManager.default.temporaryDirectory.appendingPathComponent("sticker-stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outboxDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outboxDir) }

        let catalog = StickerCatalog()
        let original = try #require(catalog.loadPayload(packID: "fluent3d", stickerID: "rofl"))

        let result = await ChatMediaStager.stageSticker(packID: "fluent3d", stickerID: "rofl", catalog: catalog, into: outboxDir)
        let upload = try result.get()

        #expect(upload.fileName == "rf-sticker-fluent3d-rofl.webp")
        #expect(upload.mime == "image/webp")
        #expect(upload.metadata?.width == 256)
        #expect(upload.metadata?.height == 256)
        #expect(upload.metadata?.animated == false)

        let stagedData = try Data(contentsOf: upload.file)
        #expect(stagedData == original.mainData, "Bundled WebP bytes must be preserved verbatim without ImageNormalizer re-encoding")
        #expect(MediaSniffer.format(of: stagedData) == .webp)

        let thumb = try #require(upload.metadata?.thumbnail)
        #expect(thumb.mimeType == "image/webp")
        #expect(thumb.width == 192)
        #expect(thumb.height == 192)
        #expect(thumb.jpeg == original.thumbData)
        #expect(thumb.jpeg.count <= 16_384)
        #expect(MediaSniffer.format(of: thumb.jpeg) == .webp)
    }

    @Test @MainActor func chatViewModelSendStickerBypassesDraftAndEnqueuesWebP() async throws {
        let fake = ChatFake(history: [])
        let model = ChatViewModel(repository: fake, account: "a", conversation: "c", emit: { _ in })
        model.send(.appeared)
        await model.settle()

        model.send(.sendSticker(packID: "blobs", stickerID: "happy"))
        for _ in 0..<200 where await fake.mediaSends.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        await model.settle()

        #expect(model.state.mediaDraft == nil, "Sticker send must bypass preview/caption MediaDraft")
        let sends = await fake.mediaSends
        #expect(sends.count == 1)
        let upload = try #require(sends.first?.1.first)
        #expect(upload.fileName == "rf-sticker-blobs-happy.webp")
        #expect(upload.mime == "image/webp")
        #expect(upload.metadata?.width == 256)
        #expect(upload.metadata?.height == 256)
        #expect(upload.metadata?.animated == false)
        #expect(upload.metadata?.thumbnail?.mimeType == "image/webp")
        #expect(upload.metadata?.thumbnail?.width == 192)
        #expect(upload.metadata?.thumbnail?.height == 192)
        #expect(await fake.captions == [""])

        model.send(.disappeared)
    }
}
