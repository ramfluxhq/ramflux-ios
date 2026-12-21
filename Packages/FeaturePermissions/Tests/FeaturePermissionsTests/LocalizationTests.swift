// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import FeaturePermissions
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromCatalog() {
        let en = FeaturePermissionsStrings.text("notifications.title", locale: Locale(identifier: "en"))
        let zh = FeaturePermissionsStrings.text("notifications.title", locale: Locale(identifier: "zh-CN"))
        let expanded = FeaturePermissionsStrings.text("notifications.title", locale: Locale(identifier: "en-XA"))
        let deniedEN = FeaturePermissionsStrings.text("denied", locale: Locale(identifier: "en"))
        let deniedZH = FeaturePermissionsStrings.text("denied", locale: Locale(identifier: "zh-CN"))
        #expect(deniedEN.contains("Settings › Apps › Ramflux"))
        #expect(deniedZH.contains("设置 › App › Ramflux"))
        #expect(en == "Turn on notifications?"); #expect(zh == "开启通知？"); #expect(expanded.count > en.count)
    }

    @Test func notificationScopeCopyHasNoStraySpaceBeforeCommaAcrossAllBetaLocales() {
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"]
        for id in locales {
            let scope = FeaturePermissionsStrings.text("notifications.scope", locale: Locale(identifier: id))
            #expect(!scope.isEmpty && scope != "notifications.scope", "Missing notifications.scope for \(id)")
            #expect(!scope.contains(" ,"), "Stray space before comma in \(id): \(scope)")
            #expect(!scope.contains(" ，"), "Stray space before full-width comma in \(id): \(scope)")
        }
        // English and Spanish render through bundled NotoSansSC on UI labels where CJK curly quotes U+201C/U+201D
        // are full-width (1.0em) and create a visual gap before punctuation.
        let enScope = FeaturePermissionsStrings.text("notifications.scope", locale: Locale(identifier: "en"))
        #expect(enScope == #"An alert says only "New message", without the sender or message content."#)
        #expect(!enScope.contains("\u{201C}") && !enScope.contains("\u{201D}"))
        let esScope = FeaturePermissionsStrings.text("notifications.scope", locale: Locale(identifier: "es"))
        #expect(!esScope.contains("\u{201C}") && !esScope.contains("\u{201D}"))
    }
}
