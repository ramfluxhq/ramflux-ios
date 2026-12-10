// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest

/// Flow 22: an app-locked account whose code checks are used up is recovered with its recovery phrase and
/// account code, and a second exhaustion is ended by removing the account from this device (G10b).
///
/// It is a single-account flow on a freshly prepared app (no account yet), so it never creates a second account
/// while another account's app lock is on. The recovery phrase and the account code live in this process only:
/// `Self.sensitive` is set while either is on screen or typed, so nothing is snapped or logged then. The class
/// name sorts after the other suites that need flow 1's account; run it alone:
/// `scripts/realrun.sh run --only RealRunLockRecoveryTests/test22_exhaustRecoverRemove`.
/// It takes about 45 minutes: two exhaustions (930 s of waits each) and the waits the recovery meets.
final class RealRunLockRecoveryTests: RealRunTestCase {
    /// The waits core applies after the fifth to the ninth wrong code, in seconds.
    private static let waits = [30, 60, 120, 240, 480]
    /// The wait that applies after the tenth wrong code, before the one code try a correct phrase grants.
    private static let exhaustedWait = 480

    func test22_exhaustRecoverRemove() {
        flow("22-exhaust-recover-remove") {
            // The empty shell also shows the Messages tab; an existing account shows its unlock entry or the code field.
            if knownAccountUnlock().exists || element("secure-entry-passphrase").exists {
                throw FlowStop.blocked("needs a freshly prepared app with no account; run this flow alone after `scripts/realrun.sh prepare`")
            }
            let name = "Lockrr " + String((0..<4).map { _ in "abcdefghjkmnpqrstuvwxyz".randomElement()! })
            let code = RunSecrets.newCode()
            var notes: [String] = []

            // 1. A throwaway account; the phrase and the code stay in memory.
            let (words, accountID) = try createAccount(name: name, code: code)
            control.log("lock-recovery account \(accountID) created")
            notes.append("throwaway account created (phrase and code in memory only)")

            // 2. App lock on, Immediately; lock; ten wrong codes; the exhausted page, also after a relaunch.
            try enableAppLock()
            try lockNow()
            snap("22-locked")
            // The only account's cover offers "Add another account", as the lock page after a relaunch does.
            try require(element("app-lock-add-account"), "Add another account on the cover of the only account")
            try exhaust(code: code, notes: &notes, label: "first exhaustion", captureStates: true)
            let exhaustedAt = Date()
            try expectExhaustedPage("after the tenth wrong code")
            try require(element("app-lock-add-account"), "Add another account on the exhausted cover of the only account")
            snap("22-exhausted")
            app.terminate(); app.launch()
            try expectExhaustedPage("after a relaunch")
            // After the relaunch the only account's lock page is the root, with a quiet "Add another account".
            try require(element("locked-add-account"), "Add another account on the only account's lock page after the relaunch", timeout: 20)
            snap("22-exhausted-relaunch")
            notes.append("exhausted page (restore and remove, no code field) after the tenth wrong code and after a relaunch, with Add another account")

            // 3. Recover with the phrase and a WRONG code once the wait of the tenth failure is over, so the granted try
            // reaches the code check: the wrong-code line, back on the exhausted page.
            let remaining = Double(Self.exhaustedWait + 10) - Date().timeIntervalSince(exhaustedAt)
            if remaining > 0 { control.log("waiting \(Int(remaining)) s for the wait of the tenth failure"); Thread.sleep(forTimeInterval: remaining) }
            try recover(words: words, code: wrongCode(not: code))
            guard eventually(60, every: 1, { self.text(containing: self.t("That account code is not right", "账户码不正确")).exists }) else {
                throw FlowStop.fail("recovery with the right phrase and a wrong code showed no wrong-code line: \(visibleFailure())")
            }
            try expectExhaustedPage("after recovery with a wrong code")
            snap("22-recover-wrong-code")
            notes.append("recovery with phrase and a wrong code: wrong-code line, still locked on the exhausted page")
            try wrongPhrase(words: words, code: code)

            // Background and foreground during the recover form: the inputs are cleared and the recovery is cancelled.
            try openRecoverForm()
            Self.sensitive = true
            let phrase = try require(element("secure-entry-phrase"), "recovery phrase field")
            try focus(phrase, "recovery phrase field"); phrase.typeText(words[0])
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 2)
            app.activate()
            guard eventually(30, { !self.element("secure-entry-phrase").exists && self.element("app-lock-restore").exists }) else {
                throw FlowStop.fail("the recover form was still open after background and foreground")
            }
            Self.sensitive = false
            try expectExhaustedPage("after background and foreground during recovery")
            snap("22-recover-cancelled")
            notes.append("background and foreground during the recover form: the form closed, the recovery was cancelled, the cover stayed")

            // 4. Phrase and the correct code: unlocked. The wait of the failed try may still apply: then the phrase is
            // accepted, the countdown shows and the one granted try is taken on the ordinary field after it.
            try recover(words: words, code: code)
            if lockCoverUp(), eventually(30, { self.text(containing: self.t("Recovery phrase accepted", "恢复短语已确认")).exists }) {
                let seconds = try countdownSeconds()
                Self.sensitive = false
                snap("22-phrase-accepted-countdown")
                guard !element("secure-entry-passphrase").isEnabled else { throw FlowStop.fail("the code field is enabled during the accepted-phrase countdown") }
                guard eventually(Double(seconds) + 90, every: 5, { self.element("secure-entry-passphrase").isEnabled && !self.text(containing: self.t("Recovery phrase accepted", "恢复短语已确认")).exists }) else {
                    throw FlowStop.fail("the accepted-phrase countdown never ended: \(visibleFailure())")
                }
                try typeCode(code, into: "ordinary code field")
                notes.append("correct phrase and code met the wait of the failed try: 'Recovery phrase accepted' with a \(seconds) s countdown, then the code opened the account")
            } else {
                notes.append("correct phrase and code opened the account directly")
            }
            Self.sensitive = false
            if button(t("Continue", "继续")).waitForExistence(timeout: 3), !element("tab-messages").isHittable { button(t("Continue", "继续")).tap() }
            guard element("tab-messages").waitForExistence(timeout: 60), !lockCoverUp() else {
                throw FlowStop.fail("the account did not open after recovery: \(visibleFailure())")
            }
            snap("22-recovered")
            let toggle = try openAppLockPage()
            guard (toggle.value as? String) == "1" else { throw FlowStop.fail("the app lock is not on after recovery (App lock switch value \(toggle.value ?? "nil"))") }
            snap("22-lock-still-on")
            notes.append("account unlocked; app lock still on")

            // 5. Exhaust again, then remove: the account's own name and short id, Remove needs the acknowledgement, Cancel keeps the account.
            try lockNow()
            try exhaust(code: code, notes: &notes, label: "second exhaustion")
            try expectExhaustedPage("after the second exhaustion")
            try tap(element("app-lock-remove"), "Remove from this device")
            let idLine = try require(element("app-lock-remove-account"), "account line on the removal confirmation")
            let shown = idLine.label + " " + (idLine.value as? String ?? "")
            // The row is one combined accessibility element: its label carries the display name and the short id.
            guard shown.contains(name) else { throw FlowStop.fail("the removal confirmation does not show the account name (row label: \(shown))") }
            guard shown.contains(Self.shortID(accountID)) else { throw FlowStop.fail("the removal confirmation does not show the account's short id (row label: \(shown))") }
            let confirm = hostConfirm()
            try require(confirm, "Remove confirmation button")
            guard !confirm.isEnabled else { throw FlowStop.fail("Remove is enabled before the acknowledgement") }
            snap("22-remove-confirmation")
            // At large text sizes Remove and Cancel sit below the fold: the page scrolled to them.
            if Self.variant.capture { app.swipeUp(); Thread.sleep(forTimeInterval: 0.5); capture("remove-confirmation-scrolled"); app.swipeDown(); Thread.sleep(forTimeInterval: 0.5) }
            try tap(button(t("Cancel", "取消")), "Cancel the removal")
            try require(element("app-lock-remove"), "exhausted page after Cancel")
            guard !element("app-lock-remove-account").exists else { throw FlowStop.fail("the removal confirmation stayed after Cancel") }
            notes.append("removal confirmation shows the account name and its short id; Remove is disabled until the acknowledgement; Cancel keeps the account")
            try tap(element("app-lock-remove"), "Remove from this device (again)")
            let ack = try require(element("app-lock-remove-ack"), "acknowledgement switch")
            try setSwitch(ack, on: true)
            guard eventually(10, { confirm.isEnabled }) else { throw FlowStop.fail("Remove stayed disabled after the acknowledgement") }
            // "I understand" on, the red Remove enabled.
            capture("remove-ack-on")
            try tap(confirm, "Remove")
            try require(element("app-removed-notice"), "removed notice", timeout: 30)
            snap("22-removed")
            guard eventually(30, { !self.lockCoverUp() && !self.element("tab-messages").exists }) else {
                throw FlowStop.fail("the lock cover or the account is still shown after the removal: \(visibleFailure())")
            }
            // No account left, the welcome without back or error card, the toast at the top.
            capture("after-removal-none-left")
            // The removal notice itself names the account ("<name> was removed from this device."), so it is not a leftover.
            let noticeFragment = t("was removed from this device", "已从本设备移除")
            func nameShownOutsideNotice() -> Bool {
                app.descendants(matching: .any).matching(NSPredicate(format: "(label CONTAINS %@ OR value CONTAINS %@) AND NOT (label CONTAINS %@)", name, name, noticeFragment)).firstMatch.exists
            }
            guard !nameShownOutsideNotice(), !text(containing: accountID).exists else { throw FlowStop.fail("the removed account is still shown") }
            if element("shell-accounts").waitForExistence(timeout: 10) {
                try tap(element("shell-accounts"), "Accounts after the removal")
                guard !text(containing: accountID).waitForExistence(timeout: 3), !nameShownOutsideNotice() else { throw FlowStop.fail("the removed account is still listed") }
                snap("22-accounts-after-removal")
            }
            notes.append("Remove: app-removed-notice shown, no account left")
            return notes.joined(separator: "; ")
        }
    }

    /// Flow 23: two accounts with the app lock on the first. Creating the second account while the first
    /// is open, and every switch between them, must open the target with no SDK refusal (code 16): app-lock calls for
    /// another account run with the event subscription detached. Steps R1-R7.
    ///
    /// It needs a freshly prepared app and creates both accounts in this process; both phrases and codes stay in
    /// memory (`Self.sensitive` is set while they are on screen or typed). Run it alone:
    /// `scripts/realrun.sh run --only RealRunLockRecoveryTests/test23_twoAccountsAppLock`.
    func test23_twoAccountsAppLock() {
        flow("23-two-accounts-app-lock") {
            if knownAccountUnlock().exists || element("secure-entry-passphrase").exists {
                throw FlowStop.blocked("needs a freshly prepared app with no account; run this flow alone after `scripts/realrun.sh prepare`")
            }
            let suffix = String((0..<4).map { _ in "abcdefghjkmnpqrstuvwxyz".randomElement()! })
            let nameA = "Twoa " + suffix, nameB = "Twob " + suffix
            let codeA = RunSecrets.newCode(), codeB = RunSecrets.newCode()
            var notes: [String] = []

            // R1: account A, app lock On, Immediately.
            let (_, accountA) = try createAccount(name: nameA, code: codeA)
            try enableAppLock()
            snap("23-r1-lock-on")
            notes.append("R1: account A created, app lock on (Immediately)")

            // R2: B created while A is open; it opens with no cover and no code.
            let (_, accountB) = try createAccount(name: nameB, code: codeB, additional: true)
            try expectOpen("after creating B from A")
            guard !element("secure-entry-passphrase").exists else { throw FlowStop.fail("a code prompt is shown for the new account B") }
            snap("23-r2-b-open")
            notes.append("R2: B created from A and opened without a cover or a code prompt")

            // R3 and R4: B -> A -> B -> A, each switch opens its target.
            try pickAccount(named: nameA)
            try expectOpen("after switching B to A")
            let toggle = try openAppLockPage()
            guard (toggle.value as? String) == "1" else { throw FlowStop.fail("A's app lock is not on (value \(toggle.value ?? "nil"))") }
            snap("23-r3-a-lock-still-on")
            notes.append("R3: A opened from B, app lock still on")
            for (target, step) in [(nameB, "A to B"), (nameA, "B to A")] {
                try pickAccount(named: target)
                try expectOpen("after switching \(step)")
            }
            snap("23-r4-a-open")
            notes.append("R4: B, then A: each switch opened its target")

            // R5: on A, background and return: the cover asks for the code. With two accounts the cover offers "Back to
            // accounts": the list shows A locked and named and nothing of A; A's row opens its own lock page, where the right
            // code opens A.
            try returnToTabs()
            try lockNow()
            snap("23-r5-cover")
            capture("lock-cover-named")
            try tap(element("app-lock-back-to-accounts"), "Back to accounts on the cover of A")
            guard eventually(30, every: 0.5, { self.element("account-picker-header").exists && !self.lockCoverUp() }) else {
                throw FlowStop.fail("Back to accounts on the cover did not show the account list: \(visibleFailure())")
            }
            guard !element("tab-messages").exists, !element("messages-header").exists else {
                throw FlowStop.fail("a screen of an account is shown after leaving the cover: \(visibleFailure())")
            }
            let rowA = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-' AND label CONTAINS %@", Self.shortID(accountA))).firstMatch
            try require(rowA, "the row of A in the account list after leaving the cover")
            guard rowA.label.contains(t("Locked", "已锁定")), rowA.label.contains(nameA) else {
                throw FlowStop.fail("after leaving the cover A's row is not named and marked Locked (label: \(rowA.label))")
            }
            snap("23-r5-back-to-accounts")
            // Nothing of A is behind the list: a back gesture keeps the list.
            back(); Thread.sleep(forTimeInterval: 1)
            guard element("account-picker-header").exists, !element("messages-header").exists, !lockCoverUp() else {
                throw FlowStop.fail("a back gesture on the account list reached another screen: \(visibleFailure())")
            }
            try tap(rowA, "the locked row of A after leaving the cover")
            try require(element("secure-entry-passphrase"), "lock page of A opened from its row", timeout: 30)
            try require(element("locked-back-to-accounts"), "Back to accounts on A's lock page")
            snap("23-r5-row-lock-page")
            try typeCode(codeA, into: "code of A")
            if button(t("Continue", "继续")).waitForExistence(timeout: 3), !element("tab-messages").isHittable { button(t("Continue", "继续")).tap() }
            try expectOpen("after the code of A on its lock page")
            notes.append("R5: background and return on A raised the cover; Back to accounts listed A locked and named with nothing of A behind it; A's row opened its lock page and the code opened A")

            // R6: background (A engages), terminate and relaunch: no code 16, no stuck cover.
            try lockNow()
            app.terminate(); app.launch()
            guard eventually(90, every: 1, { self.element("tab-messages").exists || self.lockCoverUp() }) else {
                throw FlowStop.fail("after the relaunch neither a shell nor a lock cover is shown: \(visibleFailure())")
            }
            guard !text(containing: "code 16").exists, !text(containing: "refused this request").exists else {
                throw FlowStop.fail("an SDK refusal is shown after the relaunch: \(visibleFailure())")
            }
            // A closed account never covers an open one: a relaunch starts with no presented account, so A (closed, app lock
            // on) must not cover B (open, app lock off). The shell shows B; a cover here fails the flow. The check is repeated
            // after a pause, since a cover would be raised only once the activation has read the accounts.
            Thread.sleep(forTimeInterval: 3)
            guard element("tab-messages").exists, !lockCoverUp() else {
                throw FlowStop.fail("after the relaunch the open account B is not shown, or a lock cover is up: \(visibleFailure())")
            }
            snap("23-r6-relaunch")
            notes.append("R6: relaunch with A engaged showed B's shell, no cover")
            // B is open while A is app-locked: the review's Settings screens of B in that state.
            if Self.variant.capture { try captureSettings(prefix: "b-while-a-locked", nodesWithheld: true) }

            // R7: open A from its Locked row and its own lock page, then B without a code.
            // After a relaunch A's row shows the name the app reads for an app-locked account with A in the request
            // header (or "Account" when it has none) with its short id and "Locked". The row is picked by the short id, as
            // a person tells two accounts apart.
            try pickLockedAccount(shortID: Self.shortID(accountA))
            try typeCode(codeA, into: "code of A after the relaunch")
            if button("Continue").waitForExistence(timeout: 3), !element("tab-messages").isHittable { button("Continue").tap() }
            try expectOpen("after the code of A after the relaunch")
            snap("23-r7-a-open")
            try pickAccount(named: nameB)
            try expectOpen("after switching A to B")
            guard !element("secure-entry-passphrase").exists else { throw FlowStop.fail("a code prompt is shown when opening B") }
            snap("23-r7-b-open")
            notes.append("R7: A opened with its code, then B without a code")
            if Self.variant.capture {
                notes.append(try captureTail(accounts: (accountA, accountB), codes: (codeA, codeB)))
            }
            return notes.joined(separator: "; ")
        }
    }

    /// Flow 24: a fresh account without app lock never shows a lock page. The account is created as flow 1 creates it, app
    /// lock is left off (the App lock switch must read off by default), and the app is sent to the background for longer than
    /// any lock timeout, brought back, then terminated and launched cold: each time the conversation list is shown at once and
    /// still 3 s later, with no lock cover, code field or locked row. The account is removed at the end.
    ///
    /// It needs a freshly prepared app with no account; the phrase and the code stay in memory. Run it alone:
    /// `scripts/realrun.sh run --only RealRunLockRecoveryTests/test24_noAppLockNoLockPage`.
    func test24_noAppLockNoLockPage() {
        flow("24-no-app-lock-no-lock-page") {
            if knownAccountUnlock().exists || element("secure-entry-passphrase").exists {
                throw FlowStop.blocked("needs a freshly prepared app with no account; run this flow alone after `scripts/realrun.sh prepare`")
            }
            let name = "Nolock " + String((0..<4).map { _ in "abcdefghjkmnpqrstuvwxyz".randomElement()! })
            var notes: [String] = []
            func step(_ text: String) { notes.append(text) }
            func failing(_ text: String) -> FlowStop { FlowStop.fail((notes + ["FAIL: " + text]).joined(separator: "; ")) }

            // 1. A fresh account, created as flow 1 does; app lock is not turned on and nothing is locked.
            let (_, accountID) = try createAccount(name: name, code: RunSecrets.newCode())
            control.log("no-lock account \(accountID) created")
            step("PASS: account created on the node, app lock left alone")

            // 2. Settings > App lock: the switch is off by default.
            let toggle = try openAppLockPage()
            guard eventually(20, { toggle.isEnabled }) else { throw failing("the App lock switch never became readable") }
            guard (toggle.value as? String) == "0" else { throw failing("the App lock switch is not off by default (value \(toggle.value ?? "nil"))") }
            snap("24-app-lock-off")
            step("PASS: the App lock switch is off by default")

            // 3. Back to the conversation list; background for longer than any lock timeout, then return without terminating.
            try returnToTabs()
            try openTab("messages")
            try expectConversationList("before the background", notes: notes)
            XCUIDevice.shared.press(.home)
            control.log("app in the background for 90 s")
            Thread.sleep(forTimeInterval: 90)
            app.activate()
            try expectConversationList("right after the return from the background", notes: notes)
            Thread.sleep(forTimeInterval: 3)
            try expectConversationList("3 s after the return from the background", notes: notes)
            snap("24-returned")
            step("PASS: after 90 s in the background the conversation list came back with no lock page, also 3 s later")

            // 4. Terminate and launch cold: the same.
            app.terminate(); app.launch()
            guard eventually(90, every: 1, { self.element("tab-messages").exists || self.lockCoverUp() }) else {
                throw failing("after the cold launch neither the app nor a lock page is shown: \(visibleFailure())")
            }
            try expectConversationList("right after the cold launch", notes: notes)
            Thread.sleep(forTimeInterval: 3)
            try expectConversationList("3 s after the cold launch", notes: notes)
            snap("24-cold-launch")
            step("PASS: after a cold launch the conversation list came back with no lock page, also 3 s later")

            // 5. Clean up: remove the account from this device.
            try returnToTabs()
            try openMore()
            try tap(element("more-settings"), "Settings in More")
            try tap(element("settings-account"), "Account and security")
            try tap(element("settings-remove-local"), "Remove from this device in Settings")
            let ack = try require(element("settings-remove-ack"), "acknowledgement switch in Settings", timeout: 20)
            try setSwitch(ack, on: true)
            guard eventually(10, { self.hostConfirm().isEnabled }) else { throw failing("Remove in Settings stayed disabled after the acknowledgement") }
            try tap(hostConfirm(), "Remove in Settings")
            try require(element("app-removed-notice"), "removed notice after the removal", timeout: 30)
            step("PASS: the account was removed from this device")
            return notes.joined(separator: "; ")
        }
    }

    /// The Messages tab shows the conversation list, and nothing of a lock: no cover, no code field, no locked row.
    private func expectConversationList(_ when: String, notes: [String]) throws {
        let stop = { (text: String) in FlowStop.fail((notes + ["FAIL: " + text]).joined(separator: "; ")) }
        guard eventually(30, every: 0.5, { self.element("tab-messages").exists && self.element("messages-header").exists }) else {
            throw stop("the conversation list is not shown \(when): \(visibleFailure())")
        }
        guard !lockCoverUp() else { throw stop("a lock page is shown \(when): \(visibleFailure())") }
        let lockedRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'locked-screen' OR identifier == 'locked-back-to-accounts' OR identifier == 'locked-add-account' OR (identifier BEGINSWITH 'account-row-' AND label CONTAINS %@)", t("Locked", "已锁定"))).firstMatch
        guard !lockedRow.exists else { throw stop("a locked account is shown \(when): \(visibleFailure())") }
    }

    // MARK: Account

    /// Flow 1's creation path with this flow's own name and code. Returns the 24 words and the account id.
    /// With `additional`, another account is created while an account is open: the node is already saved, so the
    /// flow goes from More > Accounts > Add another account straight to the creation choice.
    /// Controls are found by identifier, or by their label in the pass's language (en or zh-CN). In a capture pass it
    /// takes the review's create-account states: step 1 empty and on a mismatch, step 2 masked, one field revealed
    /// with a placeholder (never a recovery word), the single-try line and the enabled Create account, keyboard up.
    private func createAccount(name: String, code: String, additional: Bool = false) throws -> ([String], String) {
        if additional {
            try openAccountPicker()
            capture("account-picker")
            try tap(element("picker-add-account"), "Add another account")
            if element("s02-continue").waitForExistence(timeout: 8) { capture("node-step-s02"); try tap(element("s02-continue"), "Continue on the node step") }
            try tap(element("s18-create"), "Create an account (node already saved)", timeout: 30)
        } else {
            try tap(element("shell-accounts"), "Accounts button on the empty shell", timeout: 60)
            try tap(element("picker-add-account"), "Add account")
            try openNodeAddress()
            let field = try require(textField("onboarding-address"), "node address field")
            field.tap(); field.typeText(config.origin)
            // Strict (no opt-in): the address step keeps its primary above the keyboard at every text size.
            try tap(element("onboarding-address-check-hit"), "Continue (check address)")
            Thread.sleep(forTimeInterval: 1)
            try tap(element("onboarding-address-connect-hit"), "Continue (connect to the origin)", timeout: 30)
            // Trust this node: the details hold the operator key entry and the key fingerprint.
            try tap(element("onboarding-node-details"), "node details", timeout: 40)
            capture("trust-details-open")
            try tap(element("onboarding-operator-key-action"), "Enter operator key")
            let keyInput = try require(textField("onboarding-operator-key"), "operator key field", timeout: 20)
            keyInput.tap()
            // The operator-key field is visible above the keyboard and the pinned buttons, with the Details card unclipped.
            Thread.sleep(forTimeInterval: 1); capture("trust-operator-key-keyboard")
            keyInput.typeText(config.operatorKey)
            let print = try require(element("onboarding-node-fingerprint"), "node fingerprint", timeout: 30)
            let shown = (print.label + " " + (print.value as? String ?? "")).lowercased().filter { $0.isHexDigit }
            guard shown.contains(config.fingerprint) else { throw FlowStop.fail("fingerprint shown differs from node-facts") }
            capture("trust-operator-key-typed")
            try tap(hostConfirm(), "fingerprint confirmation")
            try tap(button(t("Create an account", "创建账户")), "Create an account (node saved)", timeout: 30)
        }
        let nameInput = try require(textField("n01-name"), "display name field")
        nameInput.tap(); nameInput.typeText(name)
        if additional {
            // Another account offers the saved nodes as choices; the saved node must be picked before Create is enabled.
            let saved = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'onboarding-node-' AND NOT (identifier BEGINSWITH 'onboarding-node-other') AND NOT (identifier BEGINSWITH 'onboarding-node-fingerprint') AND NOT (identifier BEGINSWITH 'onboarding-node-saved')")).firstMatch
            if saved.waitForExistence(timeout: 10) { try tap(saved, "saved node choice") }
        }
        capture("create-n01" + (additional ? "-additional" : ""))
        // Opt-in: at accessibility text sizes the name step's actions scroll with the content, below the name field.
        try tap(element("n01-create"), "Create account", scrollAboveKeyboard: true)
        Self.sensitive = true
        defer { Self.sensitive = false }
        try tap(button(t("Show recovery phrase once", "显示恢复短语（仅一次）")), "Show recovery phrase once", timeout: 60)
        let phrase = try require(app.otherElements[t("Private recovery phrase display", "私密恢复短语显示区域")], "recovery phrase display", timeout: 30)
        // The debug accessibility seam (-RFRealRunPhraseAccess) exposes the words to this process only.
        var words: [String] = []
        guard eventually(10, every: 0.5, {
            words = (phrase.value as? String ?? "").split(separator: " ").map(String.init)
            return words.count == 24
        }) else { throw FlowStop.fail("the recovery phrase display exposed \(words.count) words to the debug accessibility seam, not 24") }
        guard words.allSatisfy({ (3...8).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLetter } }) else {
            throw FlowStop.fail("the recovery phrase display exposed malformed words (lengths only: \(words.map(\.count)))")
        }
        try tap(button(t("I saved it. Hide and continue", "我已保存，隐藏并继续")), "Hide and continue")
        try require(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding-word-'")).firstMatch,
                    "confirmation word positions", timeout: 30)
        // The phrase is hidden: the positions page shows only "Word n" lines.
        captureMasked("create-positions")
        let positions = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding-word-'"))
            .allElementsBoundByIndex.compactMap { Int($0.identifier.dropFirst("onboarding-word-".count)) }
        var seen = Set<Int>(); let ordered = positions.filter { seen.insert($0).inserted }
        guard !ordered.isEmpty, ordered.allSatisfy({ (1...24).contains($0) }) else { throw FlowStop.fail("unexpected word positions \(ordered)") }
        try tap(button(t("Set account code", "设置账户码")), "Set account code")
        let first = try require(element("secure-entry-passphrase"), "new account code")
        first.tap()
        Thread.sleep(forTimeInterval: 1); captureMasked("create-step1-keyboard")
        first.typeText(code)
        let repeatCode = try require(element("secure-entry-passphraseRepeat"), "repeat account code")
        if Self.variant.capture {
            // A different repeat shows the mismatch line (both fields masked), then the repeat is typed again.
            repeatCode.tap(); repeatCode.typeText(wrongCode(not: code))
            if eventually(10, { self.element("secure-entry-status").exists && !self.element("secure-entry-status").label.isEmpty }) { captureMaskedWithoutFocus("create-step1-mismatch") }
            repeatCode.replaceText(code)
        } else {
            repeatCode.tap(); repeatCode.typeText(code)
        }
        try tap(element("secure-entry-submit"), "Continue to the recovery words")
        let firstWord = try require(element("secure-entry-word1"), "word field 1")
        firstWord.tap()
        // The step change animates the fields in: the capture waits for the keyboard and the last field's position label.
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 10)
        _ = element("secure-entry-word\(max(1, ordered.count))").waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1.5); captureMasked("create-step2-masked-keyboard")
        if Self.variant.capture, element("secure-entry-show-word1").exists {
            // Show is demonstrated with a placeholder that is not a recovery word, then the field is cleared.
            firstWord.typeText("zzzz")
            element("secure-entry-show-word1").tap()
            if element("secure-entry-reveal-word1").waitForExistence(timeout: 5) { captureMasked("create-step2-show-placeholder") }
            element("secure-entry-show-word1").tap()
            _ = element("secure-entry-reveal-word1").waitForNonExistence(timeout: 5)
            firstWord.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "zzzz".count))
        }
        for (index, position) in ordered.enumerated() {
            let wordField = try require(element("secure-entry-word\(index + 1)"), "word field \(index + 1)")
            wordField.tap(); wordField.typeText(words[position - 1])
        }
        // Every word is masked: the single-try line and the enabled Create account. iOS echoes the last typed character
        // of a secure field while it has focus, so the capture is taken only once the focus has left the field.
        captureMaskedWithoutFocus("create-step2-ready")
        try tap(element("secure-entry-submit"), "Create account")
        let connected = text(containing: t("Connected", "已连接"))
        let pending = text(containing: t("Network connection has not been confirmed", "网络连接尚未确认"))
        let connecting = text(containing: t("Connecting to the network", "正在连接网络"))
        guard eventually(90, { connected.exists || pending.exists || connecting.exists }) else { throw FlowStop.fail("account completion did not appear: \(visibleFailure())") }
        Self.sensitive = false
        snap("22-account-created")
        try tap(button(t("Continue", "继续")), "Continue after completion")
        try require(element("app-shell"), "app shell", timeout: 30)
        // The completion step no longer shows the id; Settings > Account > Details does.
        let accountID = try readAccountID()
        guard !accountID.isEmpty else { throw FlowStop.fail("Settings > Account > Details shows no account id") }
        return (words, accountID)
    }

    // MARK: App lock

    private func enableAppLock() throws {
        let toggle = try openAppLockPage()
        guard eventually(20, { toggle.isEnabled }) else { throw FlowStop.fail("the App lock switch never became enabled") }
        // "Lock now" sits on this page, disabled with its reason while the app lock is off.
        if (toggle.value as? String) != "1" { capture("app-lock-page-off") }
        try setSwitch(toggle, on: true)
        // The timeout picker appears once the lock is on; choose Immediately.
        let lockAfter = t("Lock after", "离开多久后锁定"), immediately = t("Immediately", "立即")
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", lockAfter)).firstMatch
        try require(picker, "Lock after picker", timeout: 20)
        if !(picker.label + " " + (picker.value as? String ?? "")).contains(immediately) {
            heldTap(picker)
            try tap(button(immediately), "Immediately option")
            guard eventually(20, { (picker.label + " " + (picker.value as? String ?? "")).contains(immediately) }) else { throw FlowStop.fail("the lock timeout did not become Immediately") }
        }
        snap("22-app-lock-on")
    }

    /// Engages the lock the way a person does: the app goes to the background and returns (timeout Immediately).
    private func lockNow() throws {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        guard eventually(30, every: 0.5, { self.lockCoverUp() }) else { throw FlowStop.fail("the app lock did not engage after background and return: \(visibleFailure())") }
    }

    /// Ten wrong codes: five free, then the waits of 30, 60, 120, 240 and 480 s, each shown as a countdown with the
    /// field disabled. Ends on the exhausted page.
    /// With `captureStates`, the code page is photographed after the first and the fourth wrong code (with the attempts-left
    /// line, asserted in the catalog's wording), after one digit is typed (the line gone), and during the 480 s wait.
    private func exhaust(code: String, notes: inout [String], label: String, captureStates: Bool = false) throws {
        for attempt in 1...10 {
            if attempt > 5 {
                // The field is back after the wait of the previous failure.
                guard eventually(Double(Self.waits[attempt - 6]) + 90, every: 5, { self.element("secure-entry-passphrase").isEnabled && !self.text(containing: self.waitFragment).exists }) else {
                    throw FlowStop.fail("\(label): the wait before wrong code \(attempt) never ended: \(visibleFailure())")
                }
            }
            try typeCode(wrongCode(not: code), into: "wrong code \(attempt)")
            Thread.sleep(forTimeInterval: 1.5)
            if attempt < 5 {
                guard eventually(30, { self.text(containing: self.t("That account code is not right", "账户码不正确")).exists }) else { throw FlowStop.fail("\(label): wrong code \(attempt) showed no wrong-code line: \(visibleFailure())") }
                if captureStates, attempt == 1 || attempt == 4 {
                    let line = attemptsLeftLine(10 - attempt)
                    guard eventually(10, { self.text(containing: line).exists }) else {
                        throw FlowStop.fail("\(label): wrong code \(attempt) does not show '\(line)': \(visibleFailure())")
                    }
                    snap("22-wrong-code-\(attempt)")
                    if attempt == 4 {
                        // Typing clears the line that described the last try.
                        let field = try require(element("secure-entry-passphrase"), "code field after wrong code 4")
                        try focus(field, "code field after wrong code 4"); field.typeText("1")
                        guard eventually(10, { !self.text(containing: line).exists }) else { throw FlowStop.fail("\(label): the attempts-left line stayed after typing") }
                        snap("22-wrong-code-edited")
                    }
                }
            } else if attempt < 10 {
                let expected = Self.waits[attempt - 5]
                guard eventually(30, { self.text(containing: self.waitFragment).exists }) else { throw FlowStop.fail("\(label): no countdown after wrong code \(attempt): \(visibleFailure())") }
                let seconds = try countdownSeconds()
                guard seconds <= expected, seconds >= expected - 20 else { throw FlowStop.fail("\(label): countdown after wrong code \(attempt) shows \(seconds) s, expected about \(expected) s") }
                guard !element("secure-entry-passphrase").isEnabled else { throw FlowStop.fail("\(label): the code field is enabled during the \(expected) s wait") }
                if attempt == 5 { snap("22-countdown") }
                if captureStates, expected == 480 { snap("22-countdown-480") }
            } else {
                guard eventually(30, { self.element("app-lock-restore").exists }) else { throw FlowStop.fail("\(label): no exhausted page after the tenth wrong code: \(visibleFailure())") }
            }
        }
        notes.append("\(label): ten wrong codes, countdown with the field disabled after the fifth to the ninth (waits 30/60/120/240/480 s), exhausted page after the tenth")
    }

    private func expectExhaustedPage(_ when: String) throws {
        guard eventually(30, every: 0.5, { self.lockCoverUp() }) else { throw FlowStop.fail("no lock cover \(when): \(visibleFailure())") }
        guard element("app-lock-restore").waitForExistence(timeout: 20), element("app-lock-remove").exists else {
            throw FlowStop.fail("the exhausted page does not offer recover and remove \(when): \(visibleFailure())")
        }
        guard !element("secure-entry-passphrase").waitForExistence(timeout: 3) else { throw FlowStop.fail("a code field is shown \(when)") }
    }

    // MARK: Recovery

    /// Restore on the exhausted page, then Continue on the neutral first step; the form is then open. There is no fingerprint to
    /// read, tick or compare: the form must not ask for one, and the fingerprint is only inside the collapsed details.
    /// In a capture pass the recovery steps are taken, each with the locked account's row at the top.
    private func openRecoverForm() throws {
        try tap(element("app-lock-restore"), "Recover with recovery phrase")
        let next = element("onboarding-recover-continue")
        try require(next, "Continue on the first recovery step", timeout: 30)
        try require(element("onboarding-recover-locked-account"), "account row on the first recovery step")
        // Step 1 is neutral on every entry: the instruction only, no refusal line (a refusal of an unrelated call must not reach it).
        try require(element("onboarding-recover-instructions"), "instruction on the first recovery step")
        Thread.sleep(forTimeInterval: 1.5)
        guard !element("onboarding-recover-failure").exists else {
            throw FlowStop.fail("the first recovery step shows a refusal line before anything was submitted: \(element("onboarding-recover-failure").label)")
        }
        capture("recover-step1")
        try tap(next, "Continue on the first recovery step", timeout: 30)
        try require(element("secure-entry-phrase"), "recovery phrase field", timeout: 30)
        try require(element("onboarding-recover-locked-account"), "account row on the recovery form")
        guard !element("onboarding-recover-fingerprint").exists else { throw FlowStop.fail("the recovery form shows the account fingerprint outside the technical details") }
        guard !app.switches[t("I checked this account fingerprint", "我已核对此账户指纹")].exists else { throw FlowStop.fail("the recovery form still asks to check the account fingerprint") }
        capture("recover-step2")
        if Self.variant.capture, element("onboarding-recover-details").exists {
            try tap(element("onboarding-recover-details"), "Technical details on the recovery form")
            _ = element("onboarding-recover-fingerprint").waitForExistence(timeout: 5)
            capture("recover-step2-details-open")
            try tap(element("onboarding-recover-details"), "close the technical details")
        }
    }
    /// A recovery with a wrong phrase (the right words in another order, typed into the masked field): the form stays on
    /// screen, its fields erased, with the phrase refusal as the one status line under it; then the flow returns to the
    /// exhausted page. A wrong phrase changes no counter.
    private func wrongPhrase(words: [String], code: String) throws {
        try openRecoverForm()
        Self.sensitive = true
        let phrase = element("secure-entry-phrase")
        try focus(phrase, "recovery phrase field"); phrase.typeText((Array(words.dropFirst()) + [words[0]]).joined(separator: " "))
        let codeField = try require(element("secure-entry-passphrase"), "account code field of the recover form")
        try focus(codeField, "account code field"); codeField.typeText(wrongCode(not: code))
        try tap(element("secure-entry-submit"), "submit the recovery with a wrong phrase")
        let refusal = element("onboarding-recover-failure")
        let refused = eventually(60, { refusal.exists })
        Self.sensitive = false
        guard refused, refusal.label.contains(t("The recovery phrase does not match this account", "恢复短语与此账户不匹配")) else {
            throw FlowStop.fail("a wrong recovery phrase showed no phrase refusal line: \(visibleFailure())")
        }
        // The form stays (a new recovery began) with its fields erased, and step 1 is not shown again.
        guard eventually(30, { self.element("secure-entry-phrase").exists && self.element("secure-entry-submit").exists }), !element("onboarding-recover-continue").exists else {
            throw FlowStop.fail("the recover form did not stay on screen after a wrong phrase: \(visibleFailure())")
        }
        Thread.sleep(forTimeInterval: 1)
        guard (element("secure-entry-phrase").value as? String ?? "").isEmpty else { throw FlowStop.fail("the recover form kept the typed phrase after a refusal") }
        capture("recover-wrong-phrase")
        for _ in 0..<3 where !element("app-lock-restore").exists { back(); Thread.sleep(forTimeInterval: 1) }
        try expectExhaustedPage("after the wrong-phrase capture")
    }

    /// Recovery with the 24 words and `code`; returns once the form has been submitted.
    private func recover(words: [String], code: String) throws {
        try openRecoverForm()
        Self.sensitive = true
        let phrase = element("secure-entry-phrase")
        try focus(phrase, "recovery phrase field"); phrase.typeText(words.joined(separator: " "))
        let codeField = try require(element("secure-entry-passphrase"), "account code field of the recover form")
        try focus(codeField, "account code field"); codeField.typeText(code)
        try tap(element("secure-entry-submit"), "submit the recovery")
        guard eventually(60, { !self.element("secure-entry-phrase").exists }) else { throw FlowStop.fail("the recover form stayed after the submit") }
        // The secret fields are gone: screenshots are allowed again.
        Self.sensitive = false
    }

    // MARK: Several accounts

    /// More > Accounts: the account picker.
    private func openAccountPicker() throws {
        try returnToTabs()
        try openMore()
        try tap(element("more-accounts"), "Accounts in More")
    }

    /// Backs out of pushed pages until the tab bar is reachable.
    private func returnToTabs() throws {
        for _ in 0..<8 where !element("tab-more").isHittable { back(); Thread.sleep(forTimeInterval: 0.5) }
        guard element("tab-more").waitForExistence(timeout: 10) else { throw FlowStop.fail("the tab bar is not reachable: \(visibleFailure())") }
    }

    /// The account is open: the shell shows the tabs, no lock cover and no SDK refusal (code 16).
    private func expectOpen(_ when: String) throws {
        guard eventually(60, every: 0.5, { self.element("tab-messages").exists && !self.lockCoverUp() }) else {
            throw FlowStop.fail("the account did not open \(when): \(visibleFailure())")
        }
        guard !text(containing: "code 16").exists, !text(containing: "refused this request").exists else {
            throw FlowStop.fail("an SDK refusal is shown \(when): \(visibleFailure())")
        }
    }

    /// Picks the account named `name` in the picker. A locked row opens its unlock step, so the caller types the code.
    /// The open account's row is marked Current.
    private func pickAccount(named name: String) throws {
        try openAccountPicker()
        let current = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-' AND label CONTAINS %@", t("Current", "当前"))).firstMatch
        guard current.waitForExistence(timeout: 10) else { throw FlowStop.fail("the account picker does not mark the open account Current: \(visibleFailure())") }
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-' AND label CONTAINS %@", name)).firstMatch
        try tap(row, "the row of \(name) in Accounts", timeout: 20)
    }

    /// Picks the locked row with the short id `shortID` in the picker: it reads "Locked" and opens that account's lock page.
    private func pickLockedAccount(shortID: String) throws {
        try openAccountPicker()
        let current = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-' AND label CONTAINS %@", t("Current", "当前"))).firstMatch
        guard current.waitForExistence(timeout: 10) else { throw FlowStop.fail("the account picker does not mark the open account Current: \(visibleFailure())") }
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-' AND label CONTAINS %@", shortID)).firstMatch
        try require(row, "the row with the short id \(shortID) in Accounts", timeout: 20)
        guard row.label.contains(t("Locked", "已锁定")) else { throw FlowStop.fail("the row with the short id \(shortID) is not marked Locked (label: \(row.label))") }
        try tap(row, "the locked row with the short id \(shortID)")
    }

    // MARK: Capture pass (RAMFLUX_REALRUN_CAPTURE=1)

    /// More, Settings root, Account and security (Sign out, no "Lock account"), My devices and Nodes of the open account.
    private func captureSettings(prefix: String, nodesWithheld: Bool, signOutAccount: String? = nil) throws {
        try returnToTabs()
        try openMore()
        capture(prefix + "-more")
        try tap(element("more-settings"), "Settings in More")
        capture(prefix + "-settings-root")
        try tap(element("settings-account"), "Account and security")
        try require(element("settings-sign-out"), "Sign out row", timeout: 20)
        guard !element("settings-lock").exists else { throw FlowStop.fail("Account and security still offers a separate Lock account") }
        capture(prefix + "-account-security")
        // Sign out asks first and names the account it closes (its row with the short id): Cancel keeps the account open.
        if Self.variant.capture, let signOutAccount {
            try tap(element("settings-sign-out"), "Sign out")
            try require(element("settings-sign-out-confirm"), "sign-out confirmation", timeout: 15)
            try require(element("confirm-sign-out"), "Sign out button of the confirmation")
            let row = try require(element("settings-sign-out-account"), "account row on the sign-out confirmation")
            guard row.label.contains(Self.shortID(signOutAccount)) else { throw FlowStop.fail("the sign-out confirmation does not show the account's short id (row label: \(row.label))") }
            capture("sign-out-confirmation")
            try tap(element("cancel-sign-out"), "Cancel the sign-out")
            guard element("settings-sign-out").waitForExistence(timeout: 10), !element("settings-sign-out-confirm").exists else { throw FlowStop.fail("the sign-out confirmation stayed after Cancel") }
        }
        back(); Thread.sleep(forTimeInterval: 0.6)
        try tap(element("settings-devices"), "My devices")
        Thread.sleep(forTimeInterval: 2); capture(prefix + "-devices")
        back(); Thread.sleep(forTimeInterval: 0.6)
        try tap(element("settings-nodes"), "Nodes")
        if nodesWithheld { _ = element("settings-nodes-withheld").waitForExistence(timeout: 15) } else { Thread.sleep(forTimeInterval: 2) }
        capture(prefix + "-nodes")
        try returnToTabs()
    }

    /// After R7 (both accounts open, A's app lock on): the node step after the cold relaunch, B's Settings, both
    /// accounts app-locked across a cold relaunch (no cover, the root picker tells them apart by the short id), and a
    /// removal from Settings with another account left.
    private func captureTail(accounts: (String, String), codes: (String, String)) throws -> String {
        var notes: [String] = []
        // The node step of a new account after the cold relaunch of R6.
        try openAccountPicker()
        try tap(element("picker-add-account"), "Add another account (node capture)")
        if element("s02-continue").waitForExistence(timeout: 8) { capture("relaunch-node-step-s02"); try tap(element("s02-continue"), "Continue on the node step (node capture)") }
        try tap(element("s18-create"), "Create an account (node capture)", timeout: 30)
        try require(textField("n01-name"), "display name field (node capture)", timeout: 30)
        Thread.sleep(forTimeInterval: 1); capture("relaunch-node-step-n01")
        let noNode = text(containing: t("No confirmed node is available", "没有可用的已确认节点")).exists
        notes.append(noNode ? "The node step after the relaunch says no confirmed node is available" : "The node step after the relaunch offers the trusted node")
        back(); Thread.sleep(forTimeInterval: 1)
        try captureSettings(prefix: "b-open", nodesWithheld: false, signOutAccount: accounts.1)

        // B's app lock on too; B engages at the background, then a cold relaunch with both accounts app-locked.
        try enableAppLock()
        try returnToTabs()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.terminate(); app.launch()
        // After a relaunch no account is presented, so neither covers: the picker is the root, every row reads
        // Locked, and each opens only on its own lock page (with Back to accounts).
        guard element("account-picker-header").waitForExistence(timeout: 90), !lockCoverUp() else {
            throw FlowStop.fail("no account picker after the relaunch with both accounts app-locked: \(visibleFailure())")
        }
        guard !element("account-picker-header-action").exists, !button(t("Done", "完成")).exists else { throw FlowStop.fail("the root picker offers Done") }
        try require(element("picker-add-account"), "Add another account on the root picker")
        capture("two-locked-root-picker")
        let shortA = Self.shortID(accounts.0), shortB = Self.shortID(accounts.1)
        // The rows name their accounts by the short id line, whatever name the core still gives.
        let rowA = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-row-' AND label CONTAINS %@", shortA)).firstMatch
        try tap(rowA, "the locked row of the first account (by its short id)", timeout: 20)
        try require(element("secure-entry-passphrase"), "lock page of the first account", timeout: 30)
        try require(element("locked-back-to-accounts"), "Back to accounts on the lock page")
        let header = element("app-lock-account")
        guard header.label.contains(shortA) else { throw FlowStop.fail("the lock page opened from the row does not name that account (label: \(header.label))") }
        capture("two-locked-row-lock-page")
        try tap(element("locked-back-to-accounts"), "Back to accounts")
        try require(element("account-picker-header"), "root picker after Back to accounts", timeout: 20)
        try tap(rowA, "the locked row of the first account again", timeout: 20)
        try typeCode(codes.0, into: "code of the first account")
        if button(t("Continue", "继续")).waitForExistence(timeout: 3), !element("tab-messages").isHittable { button(t("Continue", "继续")).tap() }
        try expectOpen("after the code of the first account picked on the root picker")
        try openAccountPicker()
        capture("two-locked-picker")
        let otherShort = shortB
        let otherRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'account-' AND label CONTAINS %@", otherShort)).firstMatch
        try tap(otherRow, "the locked row of the other account (by its short id)", timeout: 20)
        try require(element("secure-entry-passphrase"), "lock page of the other account", timeout: 30)
        capture("two-locked-other-lock-page")
        try typeCode(codes.1, into: "code of the other account")
        if button(t("Continue", "继续")).waitForExistence(timeout: 3), !element("tab-messages").isHittable { button(t("Continue", "继续")).tap() }
        try expectOpen("after the code of the other account")
        notes.append("Both accounts app-locked after a relaunch: no cover, the root picker named them by short id, each opened only on its own lock page with its code")

        // Settings › Account and security › Remove from this device with another account left.
        try returnToTabs()
        try openMore()
        try tap(element("more-settings"), "Settings in More")
        try tap(element("settings-account"), "Account and security")
        try tap(element("settings-remove-local"), "Remove from this device in Settings")
        let ack = try require(element("settings-remove-ack"), "acknowledgement switch in Settings", timeout: 20)
        capture("settings-remove-confirmation")
        try setSwitch(ack, on: true)
        guard eventually(10, { self.hostConfirm().isEnabled }) else { throw FlowStop.fail("Remove in Settings stayed disabled after the acknowledgement") }
        capture("settings-remove-ack-on")
        try tap(hostConfirm(), "Remove in Settings")
        try require(element("app-removed-notice"), "removed notice after the removal from Settings", timeout: 30)
        capture("after-removal-other-left")
        notes.append("Removal from Settings with another account left showed the notice and the remaining account")
        return notes.joined(separator: "; ")
    }

    // MARK: Helpers

    /// Whether the lock cover is up. The cover is a separate window above the app; its page and container
    /// identifiers ("app-lock-screen" on a scroll view, "app-lock-cover" on the container) are not always
    /// exposed as their own elements, so any of its own controls or its instruction line also counts. The
    /// recovery form replaces the lock page inside the cover, so its fields count too.
    private func lockCoverUp() -> Bool {
        let ids = ["app-lock-screen", "app-lock-cover", "app-lock-account", "secure-entry-passphrase", "app-lock-restore", "app-lock-remove", "app-lock-remove-ack"]
        return ids.contains { element($0).exists } || text(containing: t("Enter the account code for this account", "输入此账户的账户码")).exists
            || text(containing: t("Too many wrong account codes", "错误的账户码次数过多")).exists
    }
    /// The attempts-left line in the catalog's wording ("That account code is not right. 9 attempts left." /
    /// "账户码不正确。还可尝试 9 次。").
    private func attemptsLeftLine(_ left: Int) -> String {
        Self.variant.chinese ? "账户码不正确。还可尝试 \(left) 次。" : "That account code is not right. \(left) attempt\(left == 1 ? "" : "s") left."
    }
    /// The fragment of the wait line ("Too many tries. Try again in 0:30." / "尝试次数过多。请在 0:30 后重试。").
    private var waitFragment: String { t("Try again in", "后重试") }

    private func typeCode(_ code: String, into what: String) throws {
        Self.sensitive = true
        defer { Self.sensitive = false }
        let field = try require(element("secure-entry-passphrase"), what)
        field.replaceText(code)
        try tap(element("secure-entry-submit"), "submit \(what)")
    }

    /// `captureMasked` for a screen reached by typing into a secure field: iOS briefly echoes the last typed character of a
    /// focused secure field, so the focus is moved away first (a downward drag through the keyboard, which needs no key) and the capture waits until the keyboard is gone and the echo has timed out. If the keyboard
    /// cannot be dismissed the capture is skipped and logged, never taken with a field still focused.
    func captureMaskedWithoutFocus(_ state: String) {
        guard Self.variant.capture else { return }
        // The number pad has no Return key, and key labels differ by language: the keyboard is dragged away instead.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists { dismissKeyboardByDrag() }
        guard keyboard.waitForNonExistence(timeout: 5) else {
            control.log("capture \(state) skipped: the keyboard stayed up, so a secure field may still echo its last character")
            return
        }
        Thread.sleep(forTimeInterval: 2.5)
        captureMasked(state)
    }

    private func wrongCode(not code: String) -> String {
        var other = RunSecrets.newCode()
        while other == code { other = RunSecrets.newCode() }
        return other
    }

    /// The remaining seconds of the countdown line ("... Try again in 0:30." or "... in 7:59.").
    private func countdownSeconds() throws -> Int {
        let line = text(containing: waitFragment).exists ? text(containing: waitFragment) : text(containing: t("Recovery phrase accepted", "恢复短语已确认"))
        let label = line.label
        guard let range = label.range(of: #"\d+:\d{2}"#, options: .regularExpression) else { throw FlowStop.fail("no countdown in '\(label)'") }
        let parts = label[range].split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { throw FlowStop.fail("unreadable countdown '\(label)'") }
        return parts[0] * 60 + parts[1]
    }

}
