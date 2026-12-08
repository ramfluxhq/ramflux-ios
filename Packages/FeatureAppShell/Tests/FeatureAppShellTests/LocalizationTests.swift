// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureAppShell
@Suite(.timeLimit(.minutes(1)))
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromPackageCatalog() {
        let key = "shell.loading.accountServices"
        let english = FeatureAppShellStrings.text(key, locale: Locale(identifier: "en"))
        let chinese = FeatureAppShellStrings.text(key, locale: Locale(identifier: "zh-CN"))
        let expanded = FeatureAppShellStrings.text(key, locale: Locale(identifier: "en-XA"))
        #expect(english != key); #expect(chinese != key); #expect(chinese != english); #expect(expanded.count > english.count)
    }
    @Test func unavailableTitleAndEveryReasonResolveWithTheScreenLocale() {
        for reason in [UnavailableReason.nativeCoreMissing, .featureNotInstalled, .custodyProviderPending] {
            let en = reason.message(locale: Locale(identifier: "en")), zh = reason.message(locale: Locale(identifier: "zh-CN")), pseudo = reason.message(locale: Locale(identifier: "en-XA"))
            #expect(zh != en); #expect(pseudo.count > en.count)
        }
        let key = "shell.unavailable.title"
        #expect(FeatureAppShellStrings.text(key, locale: Locale(identifier: "zh-CN")) != FeatureAppShellStrings.text(key, locale: Locale(identifier: "en")))
    }
}
