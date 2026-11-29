// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import XCTest

/// Shared driver for the real-run flows. Each flow records PASS, FAIL or BLOCKED with the control server,
/// which writes the table; screenshots go there too. The app keeps running between flows (the simulator
/// is reset once by scripts/realrun.sh before the suite), so later flows build on the account of flow 1.
class RealRunTestCase: XCTestCase {
    nonisolated(unsafe) static var config: RealRunConfig?
    nonisolated(unsafe) static var shots = 0
    /// True while the recovery phrase is on screen: no screenshot is taken or sent then.
    nonisolated(unsafe) static var sensitive = false
    var config: RealRunConfig { Self.config! }
    var control: PeerControl { PeerControl(base: config.control) }
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = true
        if Self.config == nil { Self.config = try RealRunConfig.load(); RunSecrets.load(from: control) }
        // -RFRealRunPhraseAccess: the debug-only accessibility seam of the recovery phrase display (flow 1). Language,
        // appearance and text size come from the capture variant scripts/realrun.sh passes through (default en, light, default size).
        app.launchArguments = Self.variant.launchArguments + ["-RFRealRunPhraseAccess", "YES"]
        if app.state == .notRunning || app.state == .unknown { app.launch() } else { app.activate() }
    }

    // MARK: Capture variant

    /// The launch configuration of a capture pass, from `TEST_RUNNER_RF_APP_*` (scripts/realrun.sh passes
    /// RAMFLUX_REALRUN_LANGUAGE, _APPEARANCE, _CONTENT_SIZE, _CAPTURE and _KEY_CHANGED through).
    struct Variant {
        /// `en` or `zh-CN`.
        let language: String
        /// `light`, `dark` or nil (the app follows the system).
        let appearance: String?
        /// A simctl content size name (`extra-small` … `accessibility-extra-extra-extra-large`), or nil for the device setting.
        let contentSize: String?
        /// The capture-only detours run (screens the review asks for that a flow does not need).
        let capture: Bool
        /// The operator re-keyed the local node after the phone pinned it: flow 1 runs its key-changed capture pass.
        let nodeKeyChanged: Bool
        var chinese: Bool { language == "zh-CN" }
        /// The app runs at an accessibility text size, where most pages scroll their actions with the content.
        var accessibilityText: Bool { (contentSize ?? "").hasPrefix("accessibility") }
        static func load() -> Variant {
            let env = ProcessInfo.processInfo.environment
            let language = env["RF_APP_LANGUAGE"] == "zh-CN" ? "zh-CN" : "en"
            let appearance = ["light", "dark"].contains(env["RF_APP_APPEARANCE"] ?? "") ? env["RF_APP_APPEARANCE"] : nil
            let size = env["RF_APP_CONTENT_SIZE"].flatMap { contentSizes[$0] == nil ? nil : $0 }
            return Variant(language: language, appearance: appearance, contentSize: size, capture: env["RF_CAPTURE"] == "1", nodeKeyChanged: env["RF_NODE_KEY_CHANGED"] == "1")
        }
        /// simctl content size names and the UIKit category each one sets.
        static let contentSizes = [
            "extra-small": "UICTContentSizeCategoryXS", "small": "UICTContentSizeCategoryS", "medium": "UICTContentSizeCategoryM",
            "large": "UICTContentSizeCategoryL", "extra-large": "UICTContentSizeCategoryXL", "extra-extra-large": "UICTContentSizeCategoryXXL",
            "extra-extra-extra-large": "UICTContentSizeCategoryXXXL", "accessibility-medium": "UICTContentSizeCategoryAccessibilityM",
            "accessibility-large": "UICTContentSizeCategoryAccessibilityL", "accessibility-extra-large": "UICTContentSizeCategoryAccessibilityXL",
            "accessibility-extra-extra-large": "UICTContentSizeCategoryAccessibilityXXL", "accessibility-extra-extra-extra-large": "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        var launchArguments: [String] {
            var arguments = chinese ? ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            // The app reads its appearance from the `appearance` default (Settings › Appearance); the argument domain overrides it.
            if let appearance { arguments += ["-appearance", appearance] }
            if let contentSize, let category = Self.contentSizes[contentSize] { arguments += ["-UIPreferredContentSizeCategoryName", category] }
            return arguments
        }
        /// Appended to every screenshot name, so the variant is clear from the file name (`-zh`, `-dark`, `-xl`).
        var suffix: String {
            (chinese ? "-zh" : "") + (appearance == "dark" ? "-dark" : "") + (accessibilityText ? "-xl" : "")
        }
    }
    nonisolated(unsafe) static var variant = Variant.load()
    /// The visible text in the pass's language: the flows that run in zh-CN (22, 23 and the helpers they use) find
    /// controls by these labels where no identifier exists.
    func t(_ english: String, _ chinese: String) -> String { Self.variant.chinese ? chinese : english }
    /// A screenshot the UI review asked for, taken only in a capture pass (RAMFLUX_REALRUN_CAPTURE=1).
    func capture(_ state: String) { if Self.variant.capture { snap("cap-" + state) } }
    /// A capture of a screen whose secret fields are empty or masked (no recovery word or code is readable on it): it is
    /// taken even while the flow marks the run sensitive. Never call it while the recovery phrase is shown or a field is revealed.
    func captureMasked(_ state: String) {
        guard Self.variant.capture else { return }
        let was = Self.sensitive; Self.sensitive = false; snap("cap-" + state); Self.sensitive = was
    }

    /// Runs one flow: records PASS when `body` returns, FAIL or BLOCKED with the reason when it throws.
    func flow(_ id: String, _ body: () throws -> String) {
        control.log("flow \(id) started")
        currentFlow = id
        defer { Self.sensitive = false; currentFlow = nil }
        do {
            let detail = try body()
            control.record(id, "PASS", detail)
            snap("\(id)-pass")
        } catch let stop as FlowStop {
            snap("\(id)-\(stop.status.lowercased())")
            // The element tree is never logged while the recovery phrase is on screen.
            control.log("flow \(id) \(stop.status): \(stop.description)\n\(Self.sensitive ? "(element tree withheld: recovery phrase on screen)" : String(app.debugDescription.prefix(40000)))")
            control.record(id, stop.status, stop.description)
            // The app's debug event trace (methods, topics and codes only) for every flow that did not pass.
            control.post("device-log", json: ["name": "device-events-\(id)", "minutes": 8])
            if stop.status == "FAIL" { XCTFail("\(id): \(stop.description)") }
        } catch {
            snap("\(id)-error")
            control.record(id, "FAIL", "unexpected error: \(error)")
            XCTFail("\(id): \(error)")
        }
    }

    /// The flow in progress; an XCTest issue that aborts the test (an event that cannot be synthesised)
    /// skips `flow`'s own recording, so tearDown records it as FAIL with the last issue.
    var currentFlow: String?
    var lastIssue = ""
    override func record(_ issue: XCTIssue) {
        lastIssue = issue.compactDescription
        super.record(issue)
    }
    override func tearDown() {
        if let id = currentFlow {
            snap("\(id)-interrupted")
            control.log("flow \(id) interrupted: \(lastIssue)\n\(Self.sensitive ? "(element tree withheld: recovery phrase on screen)" : String(app.debugDescription.prefix(40000)))")
            control.record(id, "FAIL", "test interrupted: \(lastIssue.prefix(500))")
            currentFlow = nil; Self.sensitive = false
        }
        if Self.config != nil { RunSecrets.save(to: control) }
        super.tearDown()
    }

    func snap(_ name: String) {
        guard !Self.sensitive else { return }
        Self.shots += 1
        // Phased runs start a new test process per phase; the time prefix keeps their shots apart and in order.
        let safe = Self.stamp() + String(format: "-%03d-", Self.shots) + (name + Self.variant.suffix).map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
        let shot = XCUIScreen.main.screenshot()
        control.screenshot(String(safe.prefix(80)), png: shot.pngRepresentation)
    }

    static func stamp() -> String {
        let formatter = DateFormatter(); formatter.dateFormat = "HHmmss"; formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }
    /// Scrolls the page until `element` is hittable and clear of the tab bar (at most `swipes` swipes).
    func scrollIntoView(_ element: XCUIElement, swipes: Int = 6) {
        let bar = app.descendants(matching: .any).matching(identifier: "shell-tabs").firstMatch
        for _ in 0..<swipes {
            let covered = bar.exists && element.frame.maxY > bar.frame.minY
            if element.exists && element.isHittable && !covered { return }
            app.swipeUp(); Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // MARK: Element helpers

    func textField(_ id: String) -> XCUIElement { app.textFields.matching(identifier: id).firstMatch }
    func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    /// A button by its label or identifier. The keyboard's keys are buttons of the same application, so a label that a key
    /// also carries (the Return key of a field with a submit label reads "Continue" or "继续") can resolve to the key: such
    /// steps use the control's own identifier instead.
    func button(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", label, label)).firstMatch }
    func text(containing fragment: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", fragment, fragment)).firstMatch
    }

    @discardableResult
    func require(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 20) throws -> XCUIElement {
        guard element.waitForExistence(timeout: timeout) else { throw FlowStop.fail("\(what) did not appear within \(Int(timeout)) s") }
        return element
    }
    /// An in-app banner (a message from a peer arrived on another screen) covers the top bar for about four
    /// seconds; a swipe up dismisses it, so it never hides a control the flow is about to use.
    func dismissBanner() {
        let banner = app.buttons["in-app-banner"]
        if banner.exists { control.log("banner on screen, swiped away"); banner.swipeUp(); _ = banner.waitForNonExistence(timeout: 5) }
    }
    /// Declines the app's notification explanation sheet (Cancel never asks the system) when it covers the screen.
    /// With RAMFLUX_REALRUN_ALLOW_NOTIFICATIONS=1 (the push preparation run) it continues and taps Allow on the
    /// system prompt instead.
    func dismissPrompts() {
        dismissBanner()
        let prompt = app.staticTexts[t("Turn on notifications?", "开启通知？")]
        if prompt.exists {
            if ProcessInfo.processInfo.environment["RF_ALLOW_NOTIFICATIONS"] == "1" {
                let proceed = app.descendants(matching: .any).matching(identifier: "Continue").firstMatch
                if proceed.waitForExistence(timeout: 3) {
                    proceed.tap()
                    let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
                    if allow.waitForExistence(timeout: 10) { allow.tap() }
                    _ = prompt.waitForNonExistence(timeout: 5)
                }
                return
            }
            // The pre-prompt sheet declines with "Not now"; older confirmations used "Cancel".
            let notNow = app.buttons[t("Not now", "以后再说")].firstMatch
            let cancel = notNow.exists ? notNow : app.buttons[t("Cancel", "取消")].firstMatch
            if cancel.exists { cancel.tap(); _ = prompt.waitForNonExistence(timeout: 5) }
        }
    }
    /// Reaches the node address field after Add account: a phone with no saved node opens the address step
    /// directly; otherwise the node step shows its "change node" row first.
    func openNodeAddress() throws {
        let field = textField("onboarding-address")
        if field.waitForExistence(timeout: 8) { return }
        try tap(element("s02-change-node"), "change node row", timeout: 30)
    }

    /// The control's and the keyboard's vertical extent in points, for the failure detail.
    func keyboardGeometry(_ element: XCUIElement) -> String {
        let top = keyboardTop() ?? app.keyboards.firstMatch.frame.minY
        return " (control y \(Int(element.frame.minY))-\(Int(element.frame.maxY)), keyboard top \(Int(top)), window height \(Int(app.frame.height)))"
    }
    /// The top edge of the area the keyboard covers, or nil when no keyboard is up. The keyboard element holds the keys only;
    /// when the system shows its suggestion bar above them (for example with more than one input language), the bar covers
    /// the page as well, so its top counts.
    func keyboardTop() -> CGFloat? {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return nil }
        var top = keyboard.frame.minY
        let bar = app.otherElements.matching(identifier: "SystemInputAssistantView").firstMatch
        if bar.exists {
            let frame = bar.frame
            if frame.height > 0, frame.minY < top, frame.maxY >= top - 1 { top = frame.minY }
        }
        return top
    }
    /// Whether the keyboard is up and the centre of `element` lies at or below its top edge (under it or scrolled past it).
    func keyboardBelowOrCovers(_ element: XCUIElement) -> Bool {
        guard let top = keyboardTop() else { return false }
        return element.frame.height > 0 && element.frame.midY >= top
    }
    /// Scrolls the page upward in the area above the keyboard (at most eight drags) until `element` sits above the keyboard.
    /// Each drag starts on plain text that lies outside every button and field (a page scrolls only from its content, and a
    /// drag that starts on a control could act on it), moves up slowly and holds at its end so the page does not keep gliding;
    /// the keyboard must still be up afterwards.
    func scrollPageAboveKeyboard(toReach element: XCUIElement, _ what: String) throws {
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 where keyboardBelowOrCovers(element) {
            let screen = app.windows.firstMatch.frame
            let top = screen.height * 0.25, bottom = (keyboardTop() ?? keyboard.frame.minY) - 12
            guard screen.height > 0, bottom - top > 60 else { return }
            // One snapshot of the page (the live queries race with the keyboard's keys): the controls, then plain text clear of them.
            guard let page = try? app.snapshot() else { return }
            var controls: [CGRect] = [], texts: [CGRect] = []
            var pending: [XCUIElementSnapshot] = [page]
            while let node = pending.popLast() {
                if [.button, .textField, .secureTextField, .key, .keyboard, .switch].contains(node.elementType) { controls.append(node.frame) }
                else if node.elementType == .staticText { texts.append(node.frame) }
                pending.append(contentsOf: node.children)
            }
            // The press point: the lowest point of a text block above the keyboard that no control covers (the keyboard's
            // suggestion bar sits above its top edge), so each drag moves the page as far as it can.
            let points = texts.filter { $0.height > 0 && $0.width > 40 }.compactMap { text -> CGPoint? in
                let lowest = min(text.maxY - 8, bottom), highest = max(text.minY + 8, top + 40)
                guard lowest >= highest else { return nil }
                return stride(from: lowest, through: highest, by: -8).lazy.map { CGPoint(x: text.midX, y: $0) }
                    .first { point in !controls.contains { $0.contains(point) } }
            }
            guard let anchor = points.max(by: { $0.y < $1.y }) else { return }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: anchor.x, dy: anchor.y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: anchor.x, dy: top)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            // The page has settled when the control stops moving.
            var last = element.frame
            for _ in 0..<6 { Thread.sleep(forTimeInterval: 0.25); let now = element.frame; if now == last { break }; last = now }
            guard keyboard.exists else { throw FlowStop.fail("the keyboard went away while the page was scrolled to reach \(what)") }
        }
    }
    /// Dismisses the keyboard with a downward drag from the page above it through it (the pages dismiss the keyboard
    /// interactively when scrolled). It uses no key, so it works for the number pad (no Return key) and in every language.
    /// Returns whether the keyboard is gone.
    @discardableResult
    func dismissKeyboardByDrag() -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return true }
        let screen = app.windows.firstMatch.frame
        guard screen.height > 0 else { return false }
        // The drag starts on plain text (never on a button or field: a drag that starts on a control can activate it) that
        // lies between the header and the keyboard.
        let top = screen.height * 0.25, bottom = keyboard.frame.minY - 20
        let anchor = app.staticTexts.allElementsBoundByIndex.prefix(40).first {
            $0.exists && $0.frame.height > 0 && $0.frame.minY >= top && $0.frame.maxY <= bottom && $0.frame.width > 40
        }
        if let anchor {
            anchor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
            if keyboard.waitForNonExistence(timeout: 2) { return true }
        }
        // No plain text above the keyboard, or the drag did not dismiss it: a drag that starts at the keyboard's top edge
        // (a key press that moves away is cancelled, so no character is typed).
        let edge = min((keyboard.frame.minY + 6) / screen.height, 0.95)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        return keyboard.waitForNonExistence(timeout: 3)
    }
    /// Taps a field and waits for it to hold the keyboard focus, tapping again (after a short pause) when it does not;
    /// `typeText` into a field without focus aborts the test.
    func focus(_ field: XCUIElement, _ what: String) throws {
        for _ in 0..<4 {
            field.tap()
            let focused = NSPredicate(format: "hasKeyboardFocus == true")
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 3) == .completed { return }
            Thread.sleep(forTimeInterval: 1)
        }
        throw FlowStop.fail("\(what) did not take the keyboard focus")
    }

    /// Strict by default: with the keyboard up the control must already lie above it, so a control under the keyboard fails
    /// the flow. A step opts in with `scrollAboveKeyboard` where the approved layout scrolls its actions with the content;
    /// the page is then scrolled above the keyboard, as a person would, but only when the app runs at an accessibility
    /// text size (at the other sizes the onboarding actions are pinned and rise with the keyboard, so scrolling there would
    /// only hide a layout defect). Every opt-in states its reason at the call.
    func tap(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 20, scrollAboveKeyboard: Bool = false) throws {
        let mayScroll = scrollAboveKeyboard && Self.variant.accessibilityText
        dismissPrompts()
        try require(element, what, timeout: timeout)
        let deadline = Date().addingTimeInterval(timeout)
        let started = Date()
        while !element.isEnabled || !element.isHittable {
            // A control at or below the keyboard's top, with the keyboard up: a step that opted in is scrolled in the area above
            // the keyboard (the keyboard stays up). A control that still lies under the keyboard is a layout defect of the page:
            // the flow fails instead of moving the keyboard out of the way.
            if keyboardBelowOrCovers(element) {
                if mayScroll { try scrollPageAboveKeyboard(toReach: element, what) }
                if keyboardBelowOrCovers(element) { throw FlowStop.fail("\(what) lies under the keyboard\(keyboardGeometry(element))") }
            }
            // A control scrolled off the screen (at the largest text size most of a page is below the fold) is scrolled
            // into view before it is queried further: swipe toward it by the side it is on. Not while the keyboard is up.
            if !app.keyboards.firstMatch.exists, element.isEnabled, !app.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) {
                if element.frame.midY >= app.frame.maxY { app.swipeUp() } else if element.frame.midY <= app.frame.minY { app.swipeDown() }
                Thread.sleep(forTimeInterval: 0.5)
            }
            // XCUITest sometimes reports an enabled, visible control as not hittable (seen with the keyboard
            // up under an overlay); after a few seconds an enabled control on screen, clear of the keyboard, is tapped at its centre.
            else if element.isEnabled, Date().timeIntervalSince(started) > 4, app.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return
            }
            guard Date() < deadline else { throw FlowStop.fail("\(what) never became enabled and hittable") }
            dismissPrompts()
            Thread.sleep(forTimeInterval: 0.3)
        }
        if keyboardBelowOrCovers(element) {
            if mayScroll { try scrollPageAboveKeyboard(toReach: element, what) }
            if keyboardBelowOrCovers(element) { throw FlowStop.fail("\(what) lies under the keyboard\(keyboardGeometry(element))") }
        }
        element.tap()
    }
    /// Taps the host confirmation ("Confirm: ..."); a long review sheet keeps it below the fold, so scroll first.
    /// The affirmative button of a host confirmation; its accessibility label starts with "Confirm:" ("确认：").
    func hostConfirm() -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", t("Confirm:", "确认："))).firstMatch }
    func confirmHost(_ what: String, timeout: TimeInterval = 30) throws {
        let confirm = hostConfirm()
        try require(confirm, what, timeout: timeout)
        for _ in 0..<4 where !(confirm.isHittable && app.frame.contains(CGPoint(x: confirm.frame.midX, y: confirm.frame.midY))) {
            app.swipeUp(); Thread.sleep(forTimeInterval: 0.5)
        }
        try tap(confirm, what, timeout: timeout)
    }
    /// Closes a review sheet a failed step left open (its Cancel, scrolled into view).
    func closeLeftoverSheet() {
        // A system photo picker a failed media step left open closes with its Cancel or Close button.
        let pickerClose = app.buttons.matching(NSPredicate(format: "label == 'Close'")).firstMatch
        if pickerClose.exists && pickerClose.isHittable { pickerClose.tap(); Thread.sleep(forTimeInterval: 1) }
        let cancel = app.buttons.matching(NSPredicate(format: "label == 'Cancel'")).firstMatch
        guard cancel.exists else { return }
        for _ in 0..<4 where !cancel.isHittable { app.swipeUp(); Thread.sleep(forTimeInterval: 0.3) }
        cancel.tapIfExists()
    }
    /// Polls until `condition` holds (UI state or a peer-side fact); false after `timeout`.
    func eventually(_ timeout: TimeInterval = 30, every: TimeInterval = 1, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat { if condition() { return true }; Thread.sleep(forTimeInterval: every) } while Date() < deadline
        return false
    }
    /// The visible failure view text, if any (for FAIL/BLOCKED details).
    func visibleFailure() -> String {
        let labels = app.staticTexts.allElementsBoundByIndex.prefix(60).map(\.label)
        return labels.joined(separator: " | ").prefix(600).description
    }

    // MARK: Session helpers

    /// The account row of the lock page ("<name>" with "Locked" under it): present while a locked account shows its lock page
    /// (the app-lock cover and the locked-account page draw the same row).
    func knownAccountUnlock() -> XCUIElement { element("app-lock-account") }
    /// Unlocks the run account: a locked account shows its lock page in place of the tabs, naming the account and asking only
    /// for the six-digit code.
    func unlockIfNeeded() throws {
        let code = element("secure-entry-passphrase")
        if !code.waitForExistence(timeout: 3) {
            guard knownAccountUnlock().waitForExistence(timeout: 3) else { return }
            let shown = knownAccountUnlock()
            guard shown.label.contains(RunSecrets.displayName), shown.label.contains(t("Locked", "已锁定")) else {
                throw FlowStop.fail("the lock page does not name the account with Locked (label: \(shown.label))")
            }
            guard code.waitForExistence(timeout: 15) else { throw FlowStop.fail("no unlock form: \(visibleFailure())") }
        }
        code.tap(); code.typeText(RunSecrets.accountCode)
        try tap(element("secure-entry-submit"), "unlock submit")
        guard code.waitForNonExistence(timeout: 30) else { throw FlowStop.fail("unlock form still shown after submit: \(visibleFailure())") }
        // A completion page may follow the unlock.
        let done = button(t("Continue", "继续"))
        if done.waitForExistence(timeout: 5) && !element("tab-messages").isHittable { done.tap() }
    }
    /// The account id from Settings > Account > Details, the one place it is shown (inside its disclosure, with a Copy action).
    func readAccountID() throws -> String {
        try openMore()
        try tap(element("more-settings"), "Settings in More")
        try tap(element("settings-account"), "Account and security")
        try tap(element("settings-account-details"), "Account details")
        capture("account-details-collapsed")
        try tap(button(t("Account ID", "账户 ID")), "Account ID disclosure", timeout: 15)
        let id = try require(element("settings-account-id"), "account id on the details page", timeout: 15)
        capture("account-details-expanded")
        let shown = String(id.label.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        for _ in 0..<3 { back(); Thread.sleep(forTimeInterval: 0.6) }
        return shown
    }

    func openMore() throws { try openTab("more") }
    /// Tabs by their hit tags: messages, groups, agents, more.
    func openTab(_ name: String) throws { try tap(element("tab-" + name), "\(name) tab") }
    /// Kit page headers and the system bar both label their back control "Back" ("返回").
    /// A Settings page's header scrolls with its content, so on a page scrolled down (at the largest text size) the page is
    /// scrolled back to the top first, as a person would, to reach its Back.
    func back() {
        dismissBanner()
        let backs = app.buttons.matching(NSPredicate(format: "label == 'Back' OR label == %@", t("Back", "返回")))
        var backButton = backs.allElementsBoundByIndex.first { $0.isHittable }
        for _ in 0..<3 where backButton == nil && backs.firstMatch.exists && !app.keyboards.firstMatch.exists {
            app.swipeDown(); Thread.sleep(forTimeInterval: 0.5)
            backButton = backs.allElementsBoundByIndex.first { $0.isHittable }
        }
        backButton?.tap()
    }

    // MARK: App lock

    /// Settings › Account › Privacy › App lock; returns the App lock switch.
    @discardableResult
    func openAppLockPage() throws -> XCUIElement {
        try openMore()
        try tap(element("more-settings"), "Settings in More")
        try tap(element("settings-account"), "Account and security")
        try tap(element("settings-privacy"), "Privacy")
        try tap(element("settings-app-lock"), "App lock row", timeout: 30)
        return try require(app.switches[t("App lock", "应用锁")], "App lock switch", timeout: 30)
    }
    /// The one manual lock (decision 10.12): "Lock now" on the App lock page, `account.app_lock.lock`. The app lock is turned
    /// on first when it is off (a strengthening change asks for no code); `restoreAppLockOff` turns it off again afterwards.
    /// Returns whether this call turned the app lock on.
    @discardableResult
    func lockNowFromSettings() throws -> Bool {
        let toggle = try openAppLockPage()
        let lockNow = element("settings-app-lock-lock-now")
        try require(lockNow, "Lock now row", timeout: 20)
        capture("app-lock-page-" + ((toggle.value as? String) == "1" ? "on" : "off"))
        var turnedOn = false
        if (toggle.value as? String) != "1" {
            guard eventually(20, { toggle.isEnabled }) else { throw FlowStop.fail("the App lock switch never became enabled") }
            try setSwitch(toggle, on: true); turnedOn = true
        }
        guard eventually(20, { lockNow.isEnabled }) else { throw FlowStop.fail("Lock now stayed disabled with the app lock on") }
        capture("app-lock-page-on")
        try tap(lockNow, "Lock now")
        return turnedOn
    }
    /// Turns the app lock off again after `lockNowFromSettings` turned it on, so later flows are not covered at every background.
    /// Core may ask for the account code for this weakening change; the sheet then takes it.
    func restoreAppLockOff() throws {
        let toggle = try openAppLockPage()
        guard (toggle.value as? String) == "1" else { return }
        guard eventually(20, { toggle.isEnabled }) else { throw FlowStop.fail("the App lock switch never became enabled to turn it off") }
        heldTap(toggle)
        let code = element("secure-entry-passphrase")
        if code.waitForExistence(timeout: 8) {
            Self.sensitive = true; defer { Self.sensitive = false }
            code.tap(); code.typeText(RunSecrets.accountCode)
            try tap(element("secure-entry-submit"), "turn off app lock with the code")
        }
        guard eventually(30, every: 0.5, { (toggle.value as? String) == "0" }) else { throw FlowStop.fail("the app lock did not turn off: \(visibleFailure())") }
        for _ in 0..<4 { back(); Thread.sleep(forTimeInterval: 0.5) }
    }

    // MARK: Switches

    /// A held touch: switches and pickers on the simulator ignore an instant tap.
    func heldTap(_ element: XCUIElement, dx: CGFloat = 0.93) {
        element.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).press(forDuration: 0.4)
    }
    func setSwitch(_ element: XCUIElement, on: Bool) throws {
        let want = on ? "1" : "0"
        if (element.value as? String) == want { return }
        heldTap(element)
        if eventually(5, every: 0.5, { (element.value as? String) == want }) { return }
        heldTap(element, dx: 0.5)
        guard eventually(5, every: 0.5, { (element.value as? String) == want }) else {
            throw FlowStop.fail("the switch '\(element.label)' did not turn \(on ? "on" : "off")")
        }
    }
    /// The short id line of an account id as the app shows it (`xxxx xxxx`: the first eight characters after the prefix).
    static func shortID(_ account: String) -> String {
        let parts = account.split(separator: "-", maxSplits: 1)
        let head = Array((parts.count == 2 ? String(parts[1]) : account).prefix(8))
        return head.count > 4 ? String(head[0..<4]) + " " + String(head[4...]) : String(head)
    }
}
