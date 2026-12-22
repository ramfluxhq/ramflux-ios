// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAgents
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromPackageCatalog() {
        let keys = [
            "agents.title",
            "agents.creation.model",
            "agents.creation.desktop",
            "agents.unnamed",
            "agents.syncing.details",
            "agents.syncing.status",
        ]
        for key in keys {
            let english = FeatureAgentsStrings.text(key, locale: Locale(identifier: "en"))
            let chinese = FeatureAgentsStrings.text(key, locale: Locale(identifier: "zh-CN"))
            let expanded = FeatureAgentsStrings.text(key, locale: Locale(identifier: "en-XA"))
            #expect(english != key); #expect(chinese != english); #expect(expanded.count > english.count)
        }
    }
    @Test func unavailableReasonResolvesAtPresentationInChineseAndExpandedLocale() {
        let reason = AppFailure.unavailableResource("agents.unavailable.creationDecision")
        let en = reason.message(locale: Locale(identifier: "en")), zh = reason.message(locale: Locale(identifier: "zh-CN")), pseudo = reason.message(locale: Locale(identifier: "en-XA"))
        #expect(en != zh); #expect(pseudo.count > en.count); #expect(!en.contains("unavailableResource"))
    }
}
