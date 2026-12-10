// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureCards
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromPackageCatalog() {
        let english = FeatureCardsStrings.text("cards.sending", locale: Locale(identifier: "en"))
        let chinese = FeatureCardsStrings.text("cards.sending", locale: Locale(identifier: "zh-CN"))
        let expanded = FeatureCardsStrings.text("cards.sending", locale: Locale(identifier: "en-XA"))
        #expect(english != "cards.sending"); #expect(chinese != english); #expect(expanded.count > english.count)
    }
    @Test func unavailableReasonResolvesAtPresentationInChineseAndExpandedLocale() {
        let reason = AppFailure.unavailableResource("cards.unavailable")
        let en = reason.message(locale: Locale(identifier: "en")), zh = reason.message(locale: Locale(identifier: "zh-CN")), pseudo = reason.message(locale: Locale(identifier: "en-XA"))
        #expect(en != zh); #expect(pseudo.count > en.count); #expect(!en.contains("unavailableResource"))
    }
}
