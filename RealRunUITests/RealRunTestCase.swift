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
        // -RFRealRunPhraseAccess: the debug-only accessibility seam of the recovery phrase display (flow 1).
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-RFRealRunPhraseAccess", "YES"]
        if app.state == .notRunning || app.state == .unknown { app.launch() } else { app.activate() }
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
        let safe = Self.stamp() + String(format: "-%03d-", Self.shots) + name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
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
        let prompt = app.staticTexts["Turn on notifications?"]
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
            let notNow = app.buttons["Not now"].firstMatch
            let cancel = notNow.exists ? notNow : app.buttons["Cancel"].firstMatch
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

    func tap(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 20) throws {
        dismissPrompts()
        try require(element, what, timeout: timeout)
        let deadline = Date().addingTimeInterval(timeout)
        let started = Date()
        while !element.isEnabled || !element.isHittable {
            // XCUITest sometimes reports an enabled, visible control as not hittable (seen with the keyboard
            // up under an overlay); after a few seconds an enabled control on screen is tapped at its centre.
            if element.isEnabled, Date().timeIntervalSince(started) > 4, app.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return
            }
            guard Date() < deadline else { throw FlowStop.fail("\(what) never became enabled and hittable") }
            dismissPrompts()
            Thread.sleep(forTimeInterval: 0.3)
        }
        element.tap()
    }
    /// Taps the host confirmation ("Confirm: ..."); a long review sheet keeps it below the fold, so scroll first.
    func confirmHost(_ what: String, timeout: TimeInterval = 30) throws {
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm:'")).firstMatch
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
            guard shown.label.contains(RunSecrets.displayName), shown.label.contains("Locked") else {
                throw FlowStop.fail("the lock page does not name the account with Locked (label: \(shown.label))")
            }
            guard code.waitForExistence(timeout: 15) else { throw FlowStop.fail("no unlock form: \(visibleFailure())") }
        }
        code.tap(); code.typeText(RunSecrets.accountCode)
        try tap(element("secure-entry-submit"), "unlock submit")
        guard code.waitForNonExistence(timeout: 30) else { throw FlowStop.fail("unlock form still shown after submit: \(visibleFailure())") }
        // A completion page may follow the unlock.
        let done = button("Continue")
        if done.waitForExistence(timeout: 5) && !element("tab-messages").isHittable { done.tap() }
    }
    /// The account id from Settings > Account > Details, the one place it is shown (inside its disclosure, with a Copy action).
    func readAccountID() throws -> String {
        try openMore()
        try tap(element("more-settings"), "Settings in More")
        try tap(element("settings-account"), "Account and security")
        try tap(element("settings-account-details"), "Account details")
        try tap(button("Account ID"), "Account ID disclosure", timeout: 15)
        let id = try require(element("settings-account-id"), "account id on the details page", timeout: 15)
        let shown = String(id.label.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        for _ in 0..<3 { back(); Thread.sleep(forTimeInterval: 0.6) }
        return shown
    }

    func openMore() throws { try openTab("more") }
    /// Tabs by their hit tags: messages, groups, agents, more.
    func openTab(_ name: String) throws { try tap(element("tab-" + name), "\(name) tab") }
    /// Kit page headers and the system bar both label their back control "Back".
    func back() {
        dismissBanner()
        let backButton = app.buttons.matching(NSPredicate(format: "label == 'Back'")).allElementsBoundByIndex.first { $0.isHittable }
        backButton?.tap()
    }
}
