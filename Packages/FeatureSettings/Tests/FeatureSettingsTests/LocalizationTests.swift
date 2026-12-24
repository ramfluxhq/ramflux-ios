// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import FeatureSettings
struct LocalizationTests {
    @Test func englishChineseAndExpandedCopyResolveFromPackageCatalog() {
        let key = "settings.devices.link"
        let english = FeatureSettingsStrings.text(key, locale: Locale(identifier: "en"))
        let chinese = FeatureSettingsStrings.text(key, locale: Locale(identifier: "zh-CN"))
        let expanded = FeatureSettingsStrings.text(key, locale: Locale(identifier: "en-XA"))
        #expect(english != key); #expect(chinese != key); #expect(chinese != english); #expect(expanded.count > english.count)
    }
    @Test func expandedVariablesAreFormattedBeforeExpansion() {
        let english = FeatureSettingsStrings.format("settings.backup.job.title", "Restore", "Done", locale: Locale(identifier: "en"))
        let expanded = FeatureSettingsStrings.format("settings.backup.job.title", "Restore", "Done", locale: Locale(identifier: "en-XA"))
        #expect(expanded == "［" + english + " · " + english + "］")
    }
    /// The shared backup and restore glossary: account code, backup passphrase, recovery phrase, backup, networking pending.
    @Test func backupCopyFollowsTheSharedGlossary() {
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-CN")
        #expect(FeatureSettingsStrings.text("settings.backup.install.code.help", locale: en) == "This account code works only on this device. It is not your backup passphrase or your recovery phrase.")
        #expect(FeatureSettingsStrings.text("settings.backup.install.code.help", locale: zh) == "这个账户码只在本设备上使用，它不是备份口令，也不是恢复短语。")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.title", locale: zh) == "内容已恢复")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.body", locale: en) == "Networking pending. Unlock with the new account code, then recover networking with your recovery phrase.")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.body", locale: zh) == "网络连接待恢复。请先用新的账户码解锁，再用恢复短语恢复网络连接。")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.action", locale: en) == "Unlock with new code")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.action", locale: zh) == "用新的账户码解锁")
        #expect(FeatureSettingsStrings.text("settings.backup.restored.recoverNetworking", locale: zh) == "恢复网络连接")
        #expect(FeatureSettingsStrings.text("settings.networkingRecovery.confirm.fact", locale: en).contains("sign out"))
        // No backup copy uses the retired terms.
        let keys = ["settings.backup.create.body", "settings.backup.restore.title", "settings.backup.restore.newInstall", "settings.backup.passphrase.title",
                    "settings.backup.passphrase.new", "settings.backup.verify.body", "settings.backup.install.code.body", "settings.backup.restored.merged"]
        for key in keys {
            #expect(!FeatureSettingsStrings.text(key, locale: en).localizedCaseInsensitiveContains("archive"), "\(key)")
            let chinese = FeatureSettingsStrings.text(key, locale: zh)
            #expect(!chinese.contains("归档") && !chinese.contains("密码"), "\(key)")
        }
    }

    @Test func aboutLegalAndSupportLinksResolveAcrossAllBetaLocales() {
        let keys = [
            "settings.about.legal",
            "settings.about.privacyPolicy",
            "settings.about.termsOfUse",
            "settings.about.support",
            "settings.devices.primaryRequired",
        ]
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"]
        for identifier in locales {
            let locale = Locale(identifier: identifier)
            for key in keys {
                let text = FeatureSettingsStrings.text(key, locale: locale)
                #expect(!text.isEmpty && text != key, "\(identifier): \(key)")
            }
        }
        #expect(SettingsScreen.privacyPolicyURL.absoluteString == "https://ramflux.org/privacy")
        #expect(SettingsScreen.termsOfUseURL.absoluteString == "https://ramflux.org/terms")
        #expect(SettingsScreen.supportURL.absoluteString == "https://ramflux.org/support")
        #expect(!SettingsScreen.privacyPolicyURL.path.hasSuffix(".html"))
        #expect(!SettingsScreen.termsOfUseURL.path.hasSuffix(".html"))
        #expect(!SettingsScreen.supportURL.path.hasSuffix(".html"))
    }
}
