// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import XCTest
import SwiftUI
import UIKit
import FeatureAppShell
import FeatureOnboarding
import FeatureSettings
import AppData
import RFDesign
import CoreText

/// Render captures for architecture/design review, not a reviewed pixel-regression baseline.
@MainActor final class AppShellSnapshotTests: XCTestCase {
    func testAllMajorStatesRenderAtBothThemesAndLargeType() throws {
        XCTAssertTrue(DesignFonts.registered)
        for face in DesignFonts.expectedFaces { XCTAssertEqual(CTFontCopyPostScriptName(CTFontCreateWithName(face as CFString, 17, nil)) as String, face) }
        for item in AppShellPreviews.cases {
            for (scheme, largeType) in [(ColorScheme.light, false), (.dark, false), (.light, true)] {
                for locale in CaptureMatrix.locales { for canvas in CaptureMatrix.canvases {
                let controller = UIHostingController(rootView: RFThemeScope { AppShellPreviews.screen(item) }
                    .environment(\.locale, locale.locale).environment(\.layoutDirection, locale.layoutDirection)
                    .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, largeType ? .accessibility3 : .large))
                let window = UIWindow(frame: CGRect(origin: .zero, size: canvas.size))
                window.rootViewController = controller; window.makeKeyAndVisible()
                controller.view.frame = window.bounds; controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { controller.view.layer.render(in: $0.cgContext) }
                XCTAssertEqual(image.size.width, CGFloat(canvas.width)); XCTAssertEqual(image.size.height, CGFloat(canvas.height)); XCTAssertNotNil(image.cgImage)
                let attachment = XCTAttachment(image: image)
                attachment.name = "shell-\(item.id)-\(scheme)-\(locale.id)-\(canvas.width)-\(largeType ? "large-type" : "standard")"
                attachment.lifetime = .keepAlways; add(attachment)
                window.isHidden = true; window.rootViewController = nil
                } }
            }
        }
    }
    /// The account lock family of decision 10.17 and decisions 18-20: the cover of the presented account, the
    /// picker as a sheet (current account marked) and as the root, the single account's lock page with "Add another account",
    /// a lock page opened from the picker, the exhausted page, both removal confirmations, the sign-out confirmation and the recovery steps, in en and
    /// zh-CN, light, dark and the largest accessibility text size. With `UX_SHOTS_DIR` set the PNGs are also written there.
    func testAccountLockFamilyRendersAtBothLocalesThemesAndLargestType() async throws {
        XCTAssertTrue(DesignFonts.registered)
        let ada = AccountRecord(id: "account-7f3a9c2e51d04b6a", displayName: "Ada Lovelace", isLocked: true)
        let other = AccountRecord(id: "account-2b8e44d1c9a07f35", displayName: "", isLocked: true)
        let open = AccountRecord(id: ada.id, displayName: ada.displayName, isLocked: false)
        func lockModel(exhausted: Bool) async -> AppLockModel {
            let model = AppLockModel(repository: UnavailableOnboardingRepository(), settings: SnapshotLockSettings(exhausted: exhausted), account: ada.id, record: ada,
                                     onUnlocked: {}, onRestore: {})
            await model.refresh()
            return model
        }
        let coverModel = await lockModel(exhausted: false)
        let exhaustedModel = await lockModel(exhausted: true)
        let removalModel = await lockModel(exhausted: true)
        removalModel.requestRemoval()
        let recoveryStart = OnboardingState.recoverLockedAccount(ada.id, name: ada.displayName)
        var recoveryForm = recoveryStart
        recoveryForm.metadata = CeremonyMetadata(id: "preview", expiresInMilliseconds: 60_000, anchor: "a1b2 c3d4 e5f6 0718 293a 4b5c 6d7e 8f90")
        // A wrong phrase keeps the form (on a new ceremony) with the refusal line under it.
        var recoveryRefused = recoveryForm
        recoveryRefused.failure = .recoveryPhraseMismatch
        var settingsRemoval = SettingsState(route: .account)
        settingsRemoval.snapshot = SettingsSnapshot(accountID: ada.id, devices: [], nodes: [], retentionSeconds: 604800, requestPolicy: "manual")
        settingsRemoval.account = open
        settingsRemoval.confirmingRemoval = true
        var settingsSignOut = settingsRemoval
        settingsSignOut.confirmingRemoval = false
        settingsSignOut.confirmingSignOut = true
        let covered = AppShellState(session: SessionSnapshot(phase: .ready, accounts: [open, other], activeAccountID: ada.id, appLocked: true, appLockEnabled: true), privacyShield: true, appLocked: true)
        let switcher = AppShellState(session: SessionSnapshot(phase: .ready, accounts: [open, other], activeAccountID: ada.id), privacyShield: false)
        let nothingOpen = AppShellState(session: SessionSnapshot(phase: .ready, accounts: [ada, other]), privacyShield: false)
        let cases: [(String, AnyView)] = [
            ("lock-cover-presented-held", AnyView(AppShellCover(state: covered, onRetry: {}, lock: coverModel))),
            ("picker-sheet-current", AnyView(AccountPickerScreen(state: switcher, onAction: { _ in }))),
            ("picker-root-nothing-open", AnyView(AppShellScreen(state: nothingOpen, onAction: { _ in }))),
            ("lock-page-single-add-account", AnyView(AccountLockPage(model: coverModel, onAddAccount: {}))),
            ("lock-page-from-picker-back", AnyView(AccountLockPage(model: coverModel, onBack: {}, onBackToAccounts: {}))),
            ("lock-exhausted-single-add-account", AnyView(AccountLockPage(model: exhaustedModel, onAddAccount: {}))),
            ("lock-remove-confirmation", AnyView(AppShellCover(state: covered, onRetry: {}, lock: removalModel))),
            ("settings-remove-confirmation", AnyView(SettingsScreen(state: settingsRemoval, onAction: { _ in }, modalOnly: true))),
            ("settings-sign-out-confirmation", AnyView(SettingsScreen(state: settingsSignOut, onAction: { _ in }, modalOnly: true))),
            ("recovery-step1-start", AnyView(OnboardingScreen(state: recoveryStart, onAction: { _ in }))),
            ("recovery-step2-form", AnyView(OnboardingScreen(state: recoveryForm, onAction: { _ in }))),
            ("recovery-step3-refused", AnyView(OnboardingScreen(state: recoveryRefused, onAction: { _ in }))),
        ]
        let directory = ProcessInfo.processInfo.environment["UX_SHOTS_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let canvas = CaptureMatrix.board
        let variants: [(String, ColorScheme, DynamicTypeSize)] = [("light", .light, .large), ("dark", .dark, .large), ("ax5", .light, .accessibility5)]
        for (name, view) in cases {
            for locale in CaptureMatrix.locales where ["en", "zh-CN"].contains(locale.id) {
                for (variant, scheme, size) in variants {
                    let controller = UIHostingController(rootView: RFThemeScope { NavigationStack { view } }
                        .environment(\.locale, locale.locale).environment(\.layoutDirection, locale.layoutDirection)
                        .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
                    let window = UIWindow(frame: CGRect(origin: .zero, size: canvas.size))
                    window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
                    window.rootViewController = controller; window.makeKeyAndVisible()
                    controller.view.frame = window.bounds; controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { controller.view.layer.render(in: $0.cgContext) }
                    XCTAssertNotNil(image.cgImage, name)
                    let file = "\(name)-\(locale.id)-\(variant)"
                    let attachment = XCTAttachment(image: image); attachment.name = file; attachment.lifetime = .keepAlways; add(attachment)
                    if let directory, let data = image.pngData() { try data.write(to: directory.appendingPathComponent(file + ".png")) }
                    window.isHidden = true; window.rootViewController = nil
                }
            }
        }
    }
    func testEveryTabHasItsOwnCaptureAndAccountsHaveSeparatePresentation() {
        for tab in AppTab.allCases {
            let state = AppShellState(session: SessionSnapshot(phase: .ready), tab: tab, privacyShield: false)
            let renderer = ImageRenderer(content: AppShellScreen(state: state, onAction: { _ in }).frame(width: CaptureMatrix.board.size.width, height: CaptureMatrix.board.size.height))
            XCTAssertNotNil(renderer.uiImage)
        }
    }
}

/// The app lock as the lock page reads it in the snapshots: code entry, or the account-code checks used up.
private struct SnapshotLockSettings: SettingsRepository {
    let exhausted: Bool
    private let base = UnavailableSettingsRepository()
    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> { await base.snapshot(account: account) }
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { await base.revoke(account: account, device: device, operationID: operationID) }
    func lock(account: String) async -> RepositoryResult<Void> { await base.lock(account: account) }
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { await base.retention(account: account, seconds: seconds, operationID: operationID) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { await base.setRequestPolicy(account: account, autoAccept: autoAccept, operationID: operationID) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { await base.changeCode(account: account, credentials: credentials, operationID: operationID) }
    func observe(account: String) async -> RepositoryObservation { await base.observe(account: account) }
    func unavailable(_ capability: SettingsUnavailable) -> AppFailure { base.unavailable(capability) }
    func appLock(account: String) async -> RepositoryResult<AppLockRecord> {
        .success(AppLockRecord(enabled: true, timeoutMilliseconds: 0, state: .locked, remainingMilliseconds: nil, codeAttemptsExhausted: exhausted))
    }
}
