// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest
import SwiftUI
import UIKit
import RamfluxCore
@testable import AppData
import RFDesign
@testable import FeatureOnboarding
@testable import FeatureChat
@MainActor final class NativePresentationTests: XCTestCase {
    func testLiveRecoveryHostPropagatesLocaleAndAlternateTypographyWithoutCopyingStorage() throws {
        let bytes = Array("{\"code\":0,\"response\":{\"ok\":true,\"body\":{\"phrase\":\"alpha bravo\"}}}".utf8)
        let frame = try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
        let display = try RecoveryDisplay(frame)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "alternate-theme", withExtension: "json"))
        let alternate = try RFThemeRegistry.parse(Data(contentsOf: url)).tokens
        @MainActor func root(_ locale: String, _ theme: RFTheme) -> AnyView { AnyView(RecoveryPhraseView(display: display).environment(\.locale, Locale(identifier: locale)).environment(\.rfTheme, theme)) }
        let controller = UIHostingController(rootView: root("zh-CN", .light)); let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844)); window.rootViewController = controller; window.makeKeyAndVisible(); controller.view.layoutIfNeeded()
        defer { display.erase(); window.isHidden = true; window.rootViewController = nil }
        @MainActor func glyph(_ view: UIView) -> RecoveryGlyphView? { if let found = view as? RecoveryGlyphView { return found }; return view.subviews.lazy.compactMap { glyph($0) }.first }
        let first = try XCTUnwrap(glyph(controller.view))
        XCTAssertEqual(first.accessibilityLabel, FeatureOnboardingStrings.text("onboarding.phrase.accessibility", locale: Locale(identifier: "zh-CN"))); XCTAssertTrue(first.display === display)
        controller.rootView = root("en-XA", alternate); controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let updated = try XCTUnwrap(glyph(controller.view))
        XCTAssertTrue(updated.display === display); XCTAssertEqual(updated.fontName, DesignFonts.face(for: alternate.font_mono))
        XCTAssertEqual(updated.pointSize, UIFontMetrics(forTextStyle: .body).scaledValue(for: alternate.size_body))
        XCTAssertNotEqual(updated.pointSize, UIFontMetrics(forTextStyle: .body).scaledValue(for: RFTheme.light.size_body))
        XCTAssertEqual(updated.accessibilityLabel, FeatureOnboardingStrings.text("onboarding.phrase.accessibility", locale: Locale(identifier: "en-XA")))
        display.erase(); var accessed = false; display.withDrawingBytes { _ in accessed = true }; XCTAssertFalse(accessed)
    }
    /// At the largest text size the secure form is measured with its labels wrapped at the form's width: the helper keeps
    /// all its lines and ends above the submit button (the lock page and the account-code steps clipped it before).
    func testSecureEntryHelperIsNotClippedAtTheLargestTextSize() throws {
        let step = RFSecureEntryStep(fields: [RFSecureEntryField(id: "passphrase", label: "Account code", kind: .accountCode)],
                                     helper: "6 digits. Checked on this device only; never sent to your node.", actionLabel: "Unlock")
        let controller = UIHostingController(rootView: RFThemeScope { ScrollView { RFSecureEntryForm(steps: [step], enabled: true) { _ in }.padding(16) } })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844)); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        @MainActor func settle() { for _ in 0..<3 { controller.view.setNeedsLayout(); controller.view.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        // The text size changes while the form is on screen (Settings or Control Center), as on the device.
        controller.traitOverrides.preferredContentSizeCategory = .large; settle()
        controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge; settle()
        @MainActor func find(_ id: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == id { return view }
            return view.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        let helper = try XCTUnwrap(find("secure-entry-helper-0", in: controller.view) as? UILabel)
        let submit = try XCTUnwrap(find("secure-entry-submit", in: controller.view))
        let needed = helper.sizeThatFits(CGSize(width: helper.bounds.width, height: .greatestFiniteMagnitude)).height
        XCTAssertGreaterThan(needed, helper.font.lineHeight * 1.5, "the helper wraps at this size")
        XCTAssertGreaterThanOrEqual(helper.bounds.height + 0.5, needed, "the helper is clipped")
        XCTAssertLessThanOrEqual(helper.convert(helper.bounds, to: window).maxY, submit.convert(submit.bounds, to: window).minY + 0.5, "the button covers the helper")
    }
    func testStationaryTimelineReconfiguresForHostPresentation() {
        let controller = TimelineController(), window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844)); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let records = [MessageRecord(id: "m", sender: "peer", kind: .deleted, isOwn: false)]
        controller.update(records, theme: .light, locale: Locale(identifier: "en")); controller.view.layoutIfNeeded()
        let previous = controller.presentationRevision
        controller.update(records, theme: .dark, locale: Locale(identifier: "zh-CN")); controller.view.layoutIfNeeded()
        XCTAssertGreaterThan(controller.presentationRevision, previous)
        let stable = controller.presentationRevision; controller.update(records, theme: .dark, locale: Locale(identifier: "zh-CN")); XCTAssertEqual(controller.presentationRevision, stable)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { controller.view.layer.render(in: $0.cgContext) }
        let attachment = XCTAttachment(image: image); attachment.name = "stationary-timeline-zh-dark"; attachment.lifetime = .keepAlways; add(attachment)
    }
    /// Shrinking the timeline viewport for the keyboard (or composer growth / expression tray) must
    /// keep the newest message row cleanly above the composer rather than slicing through a row,
    /// and restoring the viewport must not leave a blank gap.
    func testTimelineShrinkKeepsLastMessageAboveBottomEdgeAndCloseLeavesNoGap() {
        let controller = TimelineController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let host = UIViewController()
        window.rootViewController = host
        host.addChild(controller)
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
        let idleFrame = CGRect(x: 0, y: 100, width: 393, height: 640)
        controller.view.frame = idleFrame
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        let records = (0..<25).map { idx in
            MessageRecord(
                id: "m-\(idx)",
                sender: idx.isMultiple(of: 2) ? "peer" : "me",
                kind: .text("Message row \(idx) with enough copy to measure real height."),
                isOwn: !idx.isMultiple(of: 2)
            )
        }
        controller.update(records, theme: .light, locale: Locale(identifier: "en"))
        for _ in 0..<5 {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let tv = controller.tableView!
        XCTAssertEqual(tv.contentInsetAdjustmentBehavior, .never)
        XCTAssertEqual(tv.adjustedContentInset.bottom, 8, accuracy: 0.5)

        // Simulate tapping the composer: keyboard shrinks the timeline viewport by 302 pt.
        controller.view.frame = CGRect(x: 0, y: 100, width: 393, height: 338)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(
            tv.contentOffset.y + tv.bounds.height,
            tv.contentSize.height + tv.adjustedContentInset.bottom,
            accuracy: 2.0,
            "Keyboard shrink must keep the newest message cleanly above the composer"
        )

        // Simulate dismissing the keyboard: viewport expands back to idle height without a stale gap.
        controller.view.frame = idleFrame
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(
            tv.contentOffset.y + tv.bounds.height,
            tv.contentSize.height + tv.adjustedContentInset.bottom,
            accuracy: 2.0,
            "Keyboard dismiss must keep the timeline cleanly anchored to the bottom"
        )
    }
}
