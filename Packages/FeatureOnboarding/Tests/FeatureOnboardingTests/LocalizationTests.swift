// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import FeatureOnboarding
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromPackageCatalog() {
        let key = "onboarding.stage.saveFailed"
        let english = FeatureOnboardingStrings.text(key, locale: Locale(identifier: "en"))
        let chinese = FeatureOnboardingStrings.text(key, locale: Locale(identifier: "zh-CN"))
        let expanded = FeatureOnboardingStrings.text(key, locale: Locale(identifier: "en-XA"))
        #expect(english != key); #expect(chinese != key); #expect(chinese != english); #expect(expanded.count > english.count)
    }

    @Test func onboardingTermsAcceptIncludesPrivacyAndMinimumAgeAcrossAllBetaLocales() {
        #expect(OnboardingState().termsAccepted == false)
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"]
        for identifier in locales {
            let locale = Locale(identifier: identifier)
            let accept = FeatureOnboardingStrings.text("onboarding.terms.accept", locale: locale)
            #expect(accept != "onboarding.terms.accept", "\(identifier)")
            #expect(accept.contains("16"), "\(identifier) must state 16+ EEA minimum age")
            #expect(accept.contains("13"), "\(identifier) must state 13+ global minimum age")
        }
        let en = FeatureOnboardingStrings.text("onboarding.terms.accept", locale: Locale(identifier: "en"))
        #expect(en.contains("Terms of Use"))
        #expect(en.contains("Privacy Policy"))
        #expect(en.contains("Community Safety"))
    }

    @Test func onboardingLegalLinksResolveToCanonicalRoutesAcrossAllBetaLocales() {
        let keys = ["onboarding.terms.link", "onboarding.privacy.link"]
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"]
        for identifier in locales {
            let locale = Locale(identifier: identifier)
            for key in keys {
                let text = FeatureOnboardingStrings.text(key, locale: locale)
                #expect(!text.isEmpty && text != key, "\(identifier): \(key)")
            }
        }
        #expect(OnboardingScreen.termsOfUseURL.absoluteString == "https://ramflux.org/terms")
        #expect(OnboardingScreen.privacyPolicyURL.absoluteString == "https://ramflux.org/privacy")
        #expect(!OnboardingScreen.termsOfUseURL.path.hasSuffix(".html"))
        #expect(!OnboardingScreen.privacyPolicyURL.path.hasSuffix(".html"))
    }
}
