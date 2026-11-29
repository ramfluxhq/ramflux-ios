// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import XCTest

/// The beta flows against the local node, in the order of the real-run brief. Method names sort in run order.
final class RealRunFlowTests: RealRunTestCase {

    // MARK: Flow 1: custom node, account, recovery phrase, account code, lock, unlock

    func test01_onboardingCustomNodeAccountLockUnlock() {
        // A second pass after the operator re-keyed the node (RAMFLUX_REALRUN_KEY_CHANGED=1) captures the key-changed states.
        if Self.variant.nodeKeyChanged { keyChangedCapturePass(); return }
        flow("01-onboarding") {
            try tap(element("shell-accounts"), "Accounts button on the empty shell")
            try tap(element("picker-add-account"), "Add account")
            // S02: change the node to the local origin, typed in full with its http scheme.
            try openNodeAddress()
            let field = try require(textField("onboarding-address"), "node address field")
            field.tap(); field.typeText(config.origin)
            snap("01-address-typed")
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
            // The keyboard checks of this page mean nothing without the on-screen keyboard: a simulator that took
            // typed text as a hardware keyboard hides it, and the run is then blocked rather than passed.
            // With a hardware keyboard the system still lists a keyboard element (a short bar), so the height is checked too.
            guard app.keyboards.firstMatch.waitForExistence(timeout: 5), app.keyboards.firstMatch.frame.height >= 150 else {
                throw FlowStop.blocked("the on-screen keyboard did not come up for the operator-key field (the simulator treats input as a hardware keyboard); reboot the simulator and run again")
            }
            // With the keyboard up the operator-key field is in view, above the pinned Trust and Cancel.
            Thread.sleep(forTimeInterval: 1); snap("01-operator-key-keyboard")
            keyInput.typeText(config.operatorKey)
            let print = try require(element("onboarding-node-fingerprint"), "node fingerprint", timeout: 30)
            let shown = (print.label + " " + (print.value as? String ?? "")).lowercased().filter { $0.isHexDigit }
            snap("01-fingerprint")
            guard shown.contains(config.fingerprint) else { throw FlowStop.fail("fingerprint shown (\(shown)) differs from node-facts \(config.fingerprint)") }
            // The page itself brings the confirmation above the keyboard once the typed key matches: no driver scrolling.
            try tap(hostConfirm(), "fingerprint confirmation")
            try tap(button(t("Create an account", "创建账户")), "Create an account (node saved)", timeout: 30)
            // N01: display name, then create.
            let nameInput = try require(textField("n01-name"), "display name field")
            nameInput.tap(); nameInput.typeText(RunSecrets.displayName)
            snap("01-create-n01")
            // Opt-in: at accessibility text sizes the name step's actions scroll with the content, below the name field.
            try tap(element("n01-create"), "Create account", scrollAboveKeyboard: true)
            Self.sensitive = true
            try tap(button("Show recovery phrase once"), "Show recovery phrase once", timeout: 60)
            let phrase = try require(app.otherElements["Private recovery phrase display"], "recovery phrase display", timeout: 30)
            // Debug builds started with -RFRealRunPhraseAccess expose the words as the display's accessibility
            // value (never in release builds); the words stay in this process and are never logged.
            var words: [String] = []
            guard eventually(10, every: 0.5, {
                words = (phrase.value as? String ?? "").split(separator: " ").map(String.init)
                return words.count == 24
            }) else { throw FlowStop.fail("the recovery phrase display exposed \(words.count) words to the debug accessibility seam, not 24") }
            guard words.allSatisfy({ (3...8).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLetter } }) else {
                throw FlowStop.fail("the recovery phrase display exposed malformed words (lengths only: \(words.map(\.count)))")
            }
            RunSecrets.words = words
            try tap(button("I saved it. Hide and continue"), "Hide and continue")
            Self.sensitive = false
            // Confirm: the challenge lists word positions; the form asks for them in that order.
            try require(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding-word-'")).firstMatch,
                        "confirmation word positions", timeout: 30)
            let positions = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'onboarding-word-'"))
                .allElementsBoundByIndex.compactMap { Int($0.identifier.dropFirst("onboarding-word-".count)) }
            var seen = Set<Int>(); let ordered = positions.filter { seen.insert($0).inserted }
            guard !ordered.isEmpty, ordered.allSatisfy({ (1...24).contains($0) }) else { throw FlowStop.fail("unexpected word positions \(ordered)") }
            snap("01-confirm-positions")
            try tap(button("Set account code"), "Set account code")
            // Step 1: the account code and its repeat. Step 2: the requested recovery words, then Create account.
            let code = try require(element("secure-entry-passphrase"), "new account code")
            guard app.secureTextFields.matching(identifier: "secure-entry-passphrase").firstMatch.exists else {
                throw FlowStop.fail("the account code field is not exposed as a secure text field")
            }
            // Step 1 (labelled Account code and Repeat) with the keyboard up, before anything is typed.
            code.tap(); Thread.sleep(forTimeInterval: 1); snap("01-create-step1-keyboard")
            code.typeText(RunSecrets.accountCode)
            let repeatCode = try require(element("secure-entry-passphraseRepeat"), "repeat account code")
            repeatCode.tap(); repeatCode.typeText(RunSecrets.accountCode)
            try tap(element("secure-entry-submit"), "Continue to the recovery words")
            // Step 2, the masked word fields and the single-try line, keyboard up, nothing typed yet.
            let firstWord = try require(element("secure-entry-word1"), "word field 1")
            firstWord.tap(); Thread.sleep(forTimeInterval: 1); snap("01-create-step2-keyboard")
            for (index, position) in ordered.enumerated() {
                let wordField = try require(element("secure-entry-word\(index + 1)"), "word field \(index + 1)")
                wordField.tap(); wordField.typeText(words[position - 1])
            }
            // Secret fields present as secure text fields to accessibility and automation, without their text.
            guard app.secureTextFields.matching(identifier: "secure-entry-word1").firstMatch.exists else {
                throw FlowStop.fail("the recovery word fields are not exposed as secure text fields")
            }
            try tap(element("secure-entry-submit"), "Create account")
            let connected = text(containing: "Connected")
            let pending = text(containing: "Network connection has not been confirmed")
            let connecting = text(containing: "Connecting to the network")
            guard eventually(90, { connected.exists || pending.exists || connecting.exists }) else { throw FlowStop.fail("account completion did not appear: \(visibleFailure())") }
            let firstShown = connected.exists ? "Connected" : connecting.exists ? "Connecting" : "not confirmed"
            // The completion step follows the SDK's networking state and turns to Connected when it is live.
            _ = eventually(90, { connected.exists || pending.exists })
            let networking = connected.exists ? "completion showed \(firstShown), then Connected (SDK networking live)" : "completion showed \(firstShown) and ended not confirmed after 90 s"
            snap("01-complete")
            // The completion step shows the name and the network line only; the id is read from Settings > Account > Details.
            try tap(button("Continue"), "Continue after completion")
            try require(element("app-shell"), "app shell", timeout: 30)
            RunSecrets.accountID = try readAccountID()
            control.log("phone account \(RunSecrets.accountID ?? "?") named \(RunSecrets.displayName)")
            // Lock with "Lock now" on the App lock page (the one manual lock); the lock page names the account; unlock asks only for the code.
            let turnedOn = try lockAccount()
            guard knownAccountUnlock().waitForExistence(timeout: 20) else { throw FlowStop.fail("after lock the lock page does not name the account: \(visibleFailure())") }
            snap("01-locked")
            try unlockIfNeeded()
            try require(element("tab-messages"), "Messages tab after unlock", timeout: 30)
            guard !element("secure-entry-passphrase").waitForExistence(timeout: 3) else { throw FlowStop.fail("unlock form still visible after submit: \(visibleFailure())") }
            // Later flows run with the app lock off, as before.
            if turnedOn { try restoreAppLockOff() }
            // The Messages header names the account by its display name, not its id.
            try openTab("messages")
            guard text(containing: RunSecrets.displayName).waitForExistence(timeout: 20) else { throw FlowStop.fail("Messages header does not show the display name: \(visibleFailure())") }
            if let id = RunSecrets.accountID, !id.isEmpty, text(containing: id).exists { throw FlowStop.fail("the raw account id is still shown on Messages") }
            snap("01-header-name")
            return "node \(config.origin) accepted as typed, fingerprint matched, 24 words confirmed, code set, \(networking); secret fields are secure text fields; after Lock now on the App lock page the lock page names \(RunSecrets.displayName) and asks only for the code; Messages shows the display name (relaunch without a prompt: flow 04d)"
        }
    }

    // MARK: Flow 6: add alice by principal id, alice accepts, safety number, verified

    func test02_contactsAddAliceAndVerify() {
        flow("06-contacts") {
            try ensureReady()
            try openMore()
            try tap(element("more-contacts"), "Contacts in More")
            try tap(element("contacts-add"), "Add contact")
            let address = try require(element("contacts-add-address"), "account address field")
            address.tap(); address.typeText(config.alice.principal)
            try tap(element("contacts-add-send"), "Send contact request")
            snap("06-request-sent")
            // Peer side: the request from this run's phone account reaches alice.
            var request: [String: Any]?
            guard eventually(90, every: 3, {
                request = aliceContacts().first { ($0["display_name"] as? String) == RunSecrets.displayName }
                return request != nil
            }) else {
                throw FlowStop.fail("alice never saw a contact request from \(RunSecrets.displayName); phone shows: \(visibleFailure())")
            }
            guard let principal = request?["principal_id"] as? String,
                  let commitment = (request?["root_commitment"] as? String) ?? (request?["requester_id"] as? String) else {
                throw FlowStop.fail("alice's request row lacks ids: \(request ?? [:])")
            }
            let requestID = (request?["request_id"] as? String) ?? (request?["link_id"] as? String) ?? principal
            RunSecrets.phonePrincipal = principal; RunSecrets.phoneCommitment = commitment
            control.log("alice sees request \(requestID) state=\(request?["state"] ?? "?") from \(principal)")
            if (request?["state"] as? String) != "accepted" {
                var accepted = control.rf("alice", ["contact", "accept", "--principal", principal])
                if accepted.exit != 0, let link = request?["link_id"] as? String {
                    control.log("accept by principal failed (exit \(accepted.exit)): \(accepted.stderr.suffix(300)); trying --link")
                    accepted = control.rf("alice", ["contact", "accept", "--link", link])
                }
                guard accepted.exit == 0 else { throw FlowStop.blocked("alice: rf contact accept failed (exit \(accepted.exit)): \(accepted.stderr.suffix(400))") }
            }
            // Phone: alice becomes a contact.
            let row = element(config.alice.principal)
            guard eventually(90, every: 3, {
                if row.exists { return true }
                element("contacts-header").buttons["Refresh"].firstMatch.tapIfExists(); return false
            }) else { throw FlowStop.fail("alice did not appear in the phone's contacts after she accepted: \(visibleFailure())") }
            snap("06-contact-listed")
            try tap(row, "alice contact row")
            try tap(element("contact-safety"), "View safety number")
            let number = try require(element("contacts-safety-number"), "safety number", timeout: 30)
            let phoneDigits = number.label.filter(\.isNumber)
            let peer = control.rf("alice", ["contact", "safety-number", "--contact", commitment])
            let peerText = (peer.json.map { "\($0)" } ?? peer.stdout)
            let peerDigits = String(describing: peer.json?["safety_number"] ?? peerText).filter(\.isNumber)
            snap("06-safety-number")
            guard !phoneDigits.isEmpty else { throw FlowStop.fail("safety number has no digits") }
            let matches = peer.exit == 0 && peerDigits.contains(phoneDigits)
            try tap(element("contact-verify"), "I compared this number")
            try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm:'")).firstMatch, "verify confirmation")
            guard eventually(30, { self.text(containing: "You marked this number verified").exists || self.text(containing: "Identity verified").exists }) else {
                throw FlowStop.fail("contact not shown as verified after confirming: \(visibleFailure())")
            }
            guard matches else {
                throw FlowStop.fail("safety number on the phone (\(phoneDigits.count) digits) does not match alice's (exit \(peer.exit)): phone \(phoneDigits) peer \(peerDigits.prefix(80))")
            }
            return "request by principal id reached alice (\(requestID)); accepted with rf; alice listed; safety number equals alice's; marked verified"
        }
    }

    // MARK: Flow 3: the conversation list shows the real direct conversation with alice

    func test03_conversationListShowsAlice() {
        flow("03-conversations") {
            try ensureReady()
            guard let phone = RunSecrets.phoneCommitment else { throw FlowStop.blocked("needs flow 6 (contact with alice)") }
            let derived = control.post("dm-conversation", json: ["first": phone, "second": config.alice.commitment])["conversation"] as? String ?? ""
            guard derived.hasPrefix("dm:") else { throw FlowStop.fail("could not derive the dm conversation id") }
            RunSecrets.aliceConversation = derived
            try openTab("messages")
            let row = element(derived)
            if !row.waitForExistence(timeout: 10) {
                // A conversation row may need a first message; alice sends one.
                let sent = control.rf("alice", ["conversation", "send", "--conversation", derived, "--text", "realrun hello from alice"])
                control.log("alice conversation send exit \(sent.exit) \(sent.stderr.suffix(300))")
            }
            guard row.waitForExistence(timeout: 60) else {
                let ids = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dm:'")).allElementsBoundByIndex.map(\.identifier)
                throw FlowStop.fail("no conversation row with the derived id \(derived); dm rows shown: \(ids)")
            }
            snap("03-conversation-row")
            // The row is titled with alice's contact name, not the raw dm id.
            let titled = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", config.alice.displayName)).firstMatch
            guard titled.waitForExistence(timeout: 30) else {
                throw FlowStop.fail("the direct conversation row is not titled with alice's name \(config.alice.displayName): \(visibleFailure())")
            }
            return "Messages lists the direct conversation with alice under the client-derived id \(derived), titled with her contact name"
        }
    }

    // MARK: Flow 4: direct chat with alice both ways

    func test04_directChatWithAlice() {
        flow("04-direct-chat") {
            try ensureReady()
            guard let conversation = RunSecrets.aliceConversation else { throw FlowStop.blocked("needs flow 3 (conversation id)") }
            try openConversation(conversation)
            var notes: [String] = []
            // The chat header names alice, not the dm id.
            guard element(conversation).label.contains(config.alice.displayName) || text(containing: config.alice.displayName).exists else {
                throw FlowStop.fail("the chat header does not show alice's name: \(visibleFailure())")
            }
            // Send from the phone; alice reads it in the same conversation id.
            let first = "rr-phone-" + token()
            try send(first)
            try require(text(containing: first), "own message bubble", timeout: 30)
            guard eventually(90, every: 3, { self.aliceMessage(conversation, containing: first) != nil }) else {
                throw FlowStop.fail("alice did not receive the phone's message in \(conversation): \(visibleFailure())")
            }
            snap("04-sent")
            // Accessibility: the attach control is a labelled button and the own bubble states its receipt.
            let attach = app.buttons["chat-composer-attach"].firstMatch
            guard attach.exists, attach.label == "Attach" else { throw FlowStop.fail("the attach control is not a button labelled Attach (\(attach.debugDescription.prefix(200)))") }
            let ownBubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-own' AND label CONTAINS %@", first)).firstMatch
            let receipt = (ownBubble.value as? String ?? "") + " " + ownBubble.label
            guard ["Sent", "Delivered", "Read"].contains(where: { receipt.contains($0) }) else { throw FlowStop.fail("the own bubble does not state its receipt (\(receipt.prefix(160)))") }
            notes.append("attach is a labelled button; own bubble receipt reads \(["Read", "Delivered", "Sent"].first { receipt.contains($0) } ?? "?")")
            // Receive live from alice, without a manual refresh.
            let incoming = "rr-alice-" + token()
            let sent = control.rf("alice", ["conversation", "send", "--conversation", conversation, "--text", incoming])
            guard sent.exit == 0 else { throw FlowStop.blocked("alice: rf conversation send failed (exit \(sent.exit)): \(sent.stderr.suffix(300))") }
            var liveFailure: String?
            if !text(containing: incoming).waitForExistence(timeout: 60) {
                // Delivered but not shown live? Reopen the conversation and look again.
                back(); try openConversation(conversation)
                control.post("device-log", json: ["name": "device-events-live-receive", "minutes": 4])
                liveFailure = text(containing: incoming).waitForExistence(timeout: 20)
                    ? "alice's message was not shown live in the open chat within 60 s; it is there after reopening the conversation"
                    : "alice's message never appeared on the phone, even after reopening"
                guard text(containing: incoming).exists else { throw FlowStop.fail(liveFailure!) }
            }
            snap("04-received")
            // The phone marks alice's message read (message.receipt.read): does alice see a read receipt?
            var aliceReceipts = "none"
            _ = eventually(60, every: 4, {
                let states = (self.aliceMessage(conversation, containing: incoming)?["receipts"] as? [[String: Any]] ?? []).map { "\($0["state"] ?? "?")" }
                aliceReceipts = states.isEmpty ? "none" : states.joined(separator: ",")
                return states.contains("read")
            })
            notes.append("receipts alice sees on her message after the phone displayed it: \(aliceReceipts)")
            // Typing from alice, if the phone shows it.
            let typing = control.rf("alice", ["conversation", "typing", "start", "--conversation", conversation])
            notes.append(typing.exit == 0 ? (text(containing: "Typing").waitForExistence(timeout: 10) ? "typing shown" : "typing not shown within 10 s")
                                          : "typing start refused on alice (exit \(typing.exit))")
            // Reply to alice's message.
            let reply = "rr-reply-" + token()
            try openActions(on: text(containing: incoming), "alice's message")
            try tap(button("Reply"), "Reply action")
            try send(reply)
            guard eventually(90, every: 3, { self.aliceMessage(conversation, containing: reply) != nil }) else { throw FlowStop.fail("alice did not receive the reply") }
            // The own reply sits on the own (trailing) side like any own message.
            let replyBubble = try require(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", reply)).firstMatch, "own reply bubble", timeout: 30)
            guard replyBubble.identifier == "message-own" else { throw FlowStop.fail("own reply is drawn on the incoming side (\(replyBubble.identifier))") }
            notes.append("own reply drawn on the own side")
            if let row = aliceMessage(conversation, containing: reply) {
                let message = (row["content"] as? [String: Any])?["message"] as? [String: Any] ?? [:]
                notes.append(message.keys.contains { $0.lowercased().contains("reply") } || row.keys.contains { $0.lowercased().contains("reply") }
                             ? "reply reference present on alice" : "reply arrived without a reply reference on alice (keys: \(message.keys.sorted()))")
            }
            // A long press on an own bubble opens the app's actions; "Select text" shows the text selectable.
            try openActions(on: text(containing: first), "own first message")
            try tap(button("Select text"), "Select text action")
            guard element("chat-select-text").waitForExistence(timeout: 10) else { throw FlowStop.fail("Select text did not show the message text") }
            snap("04-select-text")
            try tap(element("chat-select-text-header").buttons["Back"].firstMatch, "close the text selection")
            notes.append("long press opens the message actions on own and incoming bubbles; Select text works")
            // Edit the first message.
            let edited = first + "-edited"
            try openActions(on: text(containing: first), "own first message")
            try tap(button("Edit"), "Edit action")
            let input = try require(element("chat-composer-input"), "composer input")
            input.replaceText(edited)
            try tap(element("chat-composer-send"), "send edit")
            guard eventually(90, every: 3, { (self.aliceMessage(conversation, containing: edited)?["edited"] as? Bool) == true }) else {
                throw FlowStop.fail("alice did not see the edit (text and edited flag)")
            }
            try require(text(containing: edited), "edited bubble on the phone", timeout: 30)
            snap("04-edited")
            // Erase the reply for everyone.
            try openActions(on: text(containing: reply), "own reply")
            try tap(button("Delete for everyone"), "Delete for everyone action")
            try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm:'")).firstMatch, "delete confirmation")
            guard eventually(90, every: 3, {
                let rows = self.aliceMessages(conversation)
                return !rows.contains { self.messageText($0).contains(reply) } || rows.contains { self.messageText($0).contains(reply) && !($0["erasure"] is NSNull) && $0["erasure"] != nil }
            }) else { throw FlowStop.fail("alice still shows the reply after delete for everyone") }
            snap("04-erased")
            // Receipts as alice sees them for the phone's first message (the phone sends delivered and read receipts).
            if let row = aliceMessage(conversation, containing: first) {
                let receipts = (row["receipts"] as? [[String: Any]] ?? []).map { "\($0["state"] ?? "?")" }
                notes.append("receipts on alice for the phone's message: \(receipts.isEmpty ? "none" : receipts.joined(separator: ","))")
            }
            if let liveFailure { throw FlowStop.fail(liveFailure + "; otherwise: send, reply, edit and erase for everyone reached the peer in \(conversation); " + notes.joined(separator: "; ")) }
            return "send, live receive, reply, edit and erase for everyone all reached the peer in \(conversation); " + notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 7, media M1: receive an image and a file from alice, view them, send an image

    func test04m_mediaReceiveAndSend() {
        flow("07-media") {
            try ensureReady()
            guard let conversation = RunSecrets.aliceConversation, let phoneCommitment = RunSecrets.phoneCommitment else {
                throw FlowStop.blocked("needs flows 3 and 6 (conversation with alice)")
            }
            // Hand the phone's own contact card to alice, so her record of the phone names its home node
            // (a principal lookup alone left her with "no home node is pinned for this contact").
            var notes: [String] = []
            let added = control.rf("alice", ["contact", "add", "--card", try phoneCard(snapshot: "07-my-card")])
            notes.append(added.exit == 0 ? "alice added the phone's contact card" : "alice: rf contact add --card exit \(added.exit): \(added.stderr.suffix(200))")
            try ensureReady()
            notes.append(try addPeerCard(config.alice))
            try ensureReady()
            // The phone's device id, from Settings, My devices; alice's attachment send addresses it directly.
            try openMore()
            try tap(element("more-settings"), "Settings in More")
            try tap(element("settings-devices"), "My devices")
            let deviceRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'device-'")).firstMatch
            try require(deviceRow, "this device's row", timeout: 30)
            let phoneDevice = String(deviceRow.identifier.prefix { $0 != " " })
            let targetJSON = try JSONSerialization.data(withJSONObject: [phoneCommitment, phoneDevice])
            let target = "root~" + targetJSON.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let peers = control.get("config")["peers"] as? [String: [String: Any]] ?? [:]
            guard let aliceDevice = peers["alice"]?["device_id"] as? String else { throw FlowStop.fail("peer config lacks alice's device id") }
            var receiveBlocked: String?
            for (name, kind, size) in [("rr-image.png", "png", 60000), ("rr-file.txt", "text", 3000)] {
                let made = control.post("make-file", json: ["name": name, "kind": kind, "size": size])
                guard let path = made["path"] as? String else { throw FlowStop.fail("could not create \(name)") }
                let caption = "rr-media-\(name)-" + token()
                let id = "rr-msg-" + token()
                let sent = control.rf("alice", ["dm", "send", "--conversation", conversation, "--message", id, "--envelope", id,
                                                "--source-principal", config.alice.principal, "--sender", aliceDevice, "--recipient-device", phoneDevice,
                                                "--recipient-principal-commitment", phoneCommitment, "--target", target, "--body", caption, "--attach", path], timeout: 120)
                guard sent.exit == 0 else { receiveBlocked = "alice: rf dm send --attach \(name) failed (exit \(sent.exit)): \(sent.stderr.suffix(300))"; break }
                notes.append("alice sent \(name)")
                RunSecrets.mediaCaptions.append(caption)
            }
            try ensureReady()
            try openConversation(conversation)
            if receiveBlocked == nil {
            for caption in RunSecrets.mediaCaptions {
                guard text(containing: caption).waitForExistence(timeout: 90) else { throw FlowStop.fail("message \(caption) from alice did not appear") }
            }
            // rf dm send --attach declares the image's media type, so the image arrives as a photo (shown inline
            // and downloaded by policy for a contact) and the text file as a file card.
            if let caption = RunSecrets.mediaCaptions.first(where: { $0.contains("rr-image.png") }) {
                let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo' AND label CONTAINS %@", caption)).firstMatch
                guard photo.waitForExistence(timeout: 60) else { throw FlowStop.fail("the image rr-image.png is not shown as a photo") }
                notes.append("phone received rr-image.png as a photo (\(photo.label.components(separatedBy: ", ").prefix(2).joined(separator: ", ")))")
            }
            for name in ["rr-file.txt"] {
                let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (identifier BEGINSWITH 'message-')", name)).firstMatch
                guard card.waitForExistence(timeout: 30) else { throw FlowStop.fail("the attachment \(name) is not shown") }
                try tap(card, "download \(name)")
                guard eventually(90, every: 2, { !card.exists || !card.label.contains("Tap to download") && !card.label.contains("Downloading") }) else {
                    throw FlowStop.fail("\(name) did not finish downloading: \(card.label)")
                }
                notes.append("phone received and downloaded \(name) (\(card.exists ? card.label : "opened"))")
                Thread.sleep(forTimeInterval: 2)
                if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
                else if app.buttons["Close"].firstMatch.exists { app.buttons["Close"].firstMatch.tap() }
                // A file that is already stored (auto-download) opens the in-app preview on this tap. Its sheet has no
                // close control, so drag it down from its top edge.
                let preview = element("QLPreviewControllerView")
                if preview.exists {
                    preview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).press(forDuration: 0.1, thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.0)))
                    guard preview.waitForNonExistence(timeout: 10) else { throw FlowStop.fail("the file preview did not close") }
                }
                if !element("chat-composer-input").exists { back() }
            }
            snap("07-received")
            }
            // Send the test image from the photo library.
            if !element("chat-composer-input").exists { try openConversation(conversation) }
            guard try sendLibraryPhoto() else { throw FlowStop.blocked("the system photo picker exposed no images to the UI test; \(([receiveBlocked].compactMap { $0 } + notes).joined(separator: "; "))") }
            // The photo-library image the phone sends, as the harness decodes it (format and pixel size).
            let source = ProcessInfo.processInfo.environment["RF_PHONE_PHOTO"].map { control.post("file-info", json: ["path": $0])["image"] as? [String: Any] } ?? nil
            var imported: [String: Any] = [:]
            guard eventually(120, every: 4, {
                guard let row = self.aliceMessages(conversation).last(where: { ($0["is_own"] as? Bool) == false && !((($0["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [Any] ?? []).isEmpty }),
                      let id = row["id"] as? String, !RunSecrets.mediaCaptions.contains(self.messageText(row)) else { return false }
                let out = (self.control.post("fresh-path", json: ["name": "alice-import.bin"])["path"] as? String) ?? ""
                let result = self.control.rf("alice", ["attachment", "import", "--message", id, "--index", "0", "--output", out], timeout: 120)
                guard result.exit == 0 else { return false }
                imported = self.control.post("file-info", json: ["path": out]); return true
            }) else {
                control.post("device-log", json: ["name": "device-events-media-send", "minutes": 5])
                let detail = ([receiveBlocked].compactMap { $0 } + notes).joined(separator: "; ")
                let offline = text(containing: "messages will be sent when the connection returns").exists
                if retryShown() && !offline {
                    // The SDK refused the send; its typed cause is in device-events-media-send.log.
                    snap("07-not-sent-retry")
                    throw FlowStop.fail("receive works (\(detail)); phone-to-alice image send was refused by the SDK, see device-events-media-send.log for the typed cause; the entry reads not sent with a Retry and no offline banner")
                }
                throw FlowStop.fail("alice never received an importable image from the phone; \(detail)")
            }
            // A photo is sent in compressed mode (media design): re-encoded as JPEG, or PNG when it has alpha,
            // with the long edge capped at 2,560 px. Alice must receive a decodable image of that kind and size.
            guard let source, let width = source["width"] as? Int, let height = source["height"] as? Int else {
                throw FlowStop.fail("the harness could not decode the photo-library image; \(notes.joined(separator: "; "))")
            }
            let scale = min(1.0, 2560.0 / Double(max(width, height)))
            let expectedSize = (Int((Double(width) * scale).rounded()), Int((Double(height) * scale).rounded()))
            let received = imported["image"] as? [String: Any]
            let format = received?["format"] as? String ?? "none"
            let size = (received?["width"] as? Int ?? 0, received?["height"] as? Int ?? 0)
            let matches = ["jpeg", "png"].contains(format) && size == expectedSize
            notes.append("alice imported a decodable \(format) image of \(size.0)x\(size.1) px (\(imported["size"] ?? "?") bytes) for the phone's \(width)x\(height) px photo; expected JPEG or PNG at \(expectedSize.0)x\(expectedSize.1) px")
            guard matches else { throw FlowStop.fail(notes.joined(separator: "; ")) }
            if let receiveBlocked { throw FlowStop.blocked("receive: " + receiveBlocked + "; send: " + notes.joined(separator: "; ")) }
            return notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 7n, media M1 send: cancel while preparing, send again, a file byte for byte, the viewer

    func test04n_mediaSendCancelAndFile() {
        flow("07n-media-send") {
            try ensureReady()
            guard let conversation = RunSecrets.aliceConversation else { throw FlowStop.blocked("needs flows 3, 6 and 7 (conversation with alice, cards exchanged)") }
            var notes: [String] = []
            try openConversation(conversation)
            try assertNoErrorElement("the chat with the composer")
            capture("07n-composer")
            let mediaBefore = aliceMediaMessages(conversation).count

            // 1. A photo: cancel it while it is prepared when the row still offers Cancel, then send it again.
            guard try sendLibraryPhoto() else { throw FlowStop.blocked("the system photo picker exposed no images to the UI test") }
            try assertNoErrorElement("the chat after the photo picker returned")
            let cancel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'outbox-cancel-'")).firstMatch
            if cancel.waitForExistence(timeout: 5) && cancel.isHittable {
                capture("07n-preparing")
                cancel.tap()
                let again = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'outbox-send-again-'")).firstMatch
                if again.waitForExistence(timeout: 20) {
                    try require(text(containing: t("Cancelled", "已取消")), "the cancelled status", timeout: 5)
                    try assertNoErrorElement("the chat with a cancelled photo")
                    capture("07n-cancelled")
                    // Nothing of a cancelled send may reach alice.
                    Thread.sleep(forTimeInterval: 5)
                    guard aliceMediaMessages(conversation).count == mediaBefore else { throw FlowStop.fail("alice received media from a cancelled send") }
                    try tap(again, "Send again")
                    notes.append("the photo was cancelled while it was prepared, nothing reached alice, then it was sent again")
                } else {
                    notes.append("the photo passed the preparing step before the cancel landed; it was sent as usual")
                }
            } else {
                notes.append("the photo was prepared before Cancel could be tapped (small image); cancel not exercised")
            }
            guard eventually(120, every: 4, { self.aliceMediaMessages(conversation).count > mediaBefore }) else {
                throw FlowStop.fail("alice did not receive the phone's photo; " + notes.joined(separator: "; "))
            }
            try assertNoErrorElement("the chat after the photo was sent")
            capture("07n-photo-sent")

            // 2. A file: placed in On My iPhone, picked with the system file picker, sent with its exact bytes.
            let name = "rr-send-" + token() + ".txt"
            let made = control.post("make-file", json: ["name": name, "kind": "text", "size": 1_200_000])
            guard let path = made["path"] as? String, let digest = made["sha256"] as? String else { throw FlowStop.fail("could not create \(name)") }
            guard control.post("place-file", json: ["path": path])["name"] as? String == name else { throw FlowStop.blocked("the harness could not place \(name) in On My iPhone") }
            try tap(element("chat-composer-attach"), "attach control")
            try tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", t("File", "文件"))).firstMatch, "File in the attach sheet")
            let browse = app.buttons.matching(NSPredicate(format: "label == 'Browse' OR label == '浏览'")).firstMatch
            if browse.waitForExistence(timeout: 10) { browse.tap() }
            let onPhone = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'On My iPhone' OR label == '我的 iPhone'")).firstMatch
            if onPhone.waitForExistence(timeout: 10) { onPhone.tap() }
            let fileCell = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", String(name.dropLast(4)))).firstMatch
            guard fileCell.waitForExistence(timeout: 20) else { throw FlowStop.blocked("the file picker did not list \(name) from On My iPhone") }
            fileCell.tap()
            let open = app.buttons.matching(NSPredicate(format: "label == 'Open' OR label == '打开'")).firstMatch
            if open.waitForExistence(timeout: 3) { open.tap() }
            try assertNoErrorElement("the send preview after the file picker returned")
            try tap(element("media-draft-send").exists ? element("media-draft-send") : button(t("Send", "发送")), "send the file draft", timeout: 30)
            var imported: [String: Any] = [:]
            guard eventually(180, every: 4, {
                guard let row = self.aliceMediaMessages(conversation).last(where: { (((($0["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [[String: Any]])?.first?["file_name"] as? String ?? "") == name
                    || ((($0["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [[String: Any]])?.first?["fileName"] as? String == name }),
                      let id = row["id"] as? String else { return false }
                let out = (self.control.post("fresh-path", json: ["name": "alice-file.bin"])["path"] as? String) ?? ""
                guard self.control.rf("alice", ["attachment", "import", "--message", id, "--index", "0", "--output", out], timeout: 120).exit == 0 else { return false }
                imported = self.control.post("file-info", json: ["path": out]); return true
            }) else { throw FlowStop.fail("alice never received an importable \(name); " + notes.joined(separator: "; ")) }
            guard imported["sha256"] as? String == digest else { throw FlowStop.fail("alice's copy of \(name) differs from the sent bytes (\(imported["size"] ?? "?") bytes)") }
            notes.append("alice imported \(name) byte for byte (\(imported["size"] ?? "?") bytes, SHA-256 equal)")
            try assertNoErrorElement("the chat after the file was sent")
            capture("07n-file-sent")

            // 3. The phone opens its own sent photo in the viewer.
            let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo' OR label BEGINSWITH '照片'")).allElementsBoundByIndex.last
            if let photo, photo.exists {
                photo.tap()
                if app.buttons[t("Done", "完成")].firstMatch.waitForExistence(timeout: 30) {
                    try assertNoErrorElement("the photo viewer")
                    capture("07n-viewer")
                    app.buttons[t("Done", "完成")].firstMatch.tap()
                    notes.append("the sent photo opened in the viewer")
                } else {
                    notes.append("the sent photo did not open a viewer within 30 s (\(photo.label))")
                }
            }
            return notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 7v, media M2: home-relay enable, album with metadata, video, pause and resume, resume after termination

    func test04v_mediaM2() {
        flow("07v-media-m2") {
            try ensureReady()
            guard let conversation = RunSecrets.aliceConversation else { throw FlowStop.blocked("needs flows 3, 6 and 7 (conversation with alice, cards exchanged)") }
            var notes: [String] = []
            var unexercised: [String] = []

            // Step 1: the account enables attachments against its own home relay with its first media action; alice too.
            let aliceEnable = control.rf("alice", ["attachment", "enable", "--from-node"])
            notes.append("step 1: alice attachment enable exit \(aliceEnable.exit)")
            try openConversation(conversation)
            try assertNoErrorElement("step 1: the chat before the first media send")
            snap("07v-chat")

            // Step 2: an album of three photos (one with GPS) and an animated GIF, with a caption.
            let added = control.post("add-media", json: ["kinds": ["photo-gps", "photo", "photo", "gif"]])["media"] as? [[String: Any]] ?? []
            guard added.count == 4, let gif = added.first(where: { $0["kind"] as? String == "gif" }) else { throw FlowStop.blocked("the harness could not add the album fixtures to Photos") }
            let mediaBefore = aliceMediaMessages(conversation).count
            let caption = "rr-album-" + token()
            guard try pickLibraryItems(4) else { throw FlowStop.blocked("the system photo picker did not offer four library items") }
            try assertNoErrorElement("step 2: the send preview of the album")
            snap("07v-album-preview")
            let captionField = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
            if captionField.waitForExistence(timeout: 5) { captionField.tap(); captionField.typeText(caption) }
            try tap(element("media-draft-send"), "send the album", timeout: 20)
            if let percent = waitForDeterminateStatus(within: 60) { notes.append("step 2: the album row showed \(percent)%") ; snap("07v-album-sending") }
            try assertNoErrorElement("step 2: the chat while the album is sent")
            guard eventually(240, every: 4, { self.aliceMediaMessages(conversation).count > mediaBefore }) else { throw FlowStop.fail("step 2: alice did not receive the album; " + notes.joined(separator: "; ")) }
            guard let album = aliceMediaMessages(conversation).last, let id = album["id"] as? String else { throw FlowStop.fail("step 2: alice has no album row") }
            let items = (((album["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [[String: Any]]) ?? []
            guard items.count == 4 else { throw FlowStop.fail("step 2: alice's album has \(items.count) items, expected 4") }
            for (index, item) in items.enumerated() {
                let has = { (camel: String, snake: String) in item[camel] != nil || item[snake] != nil }
                guard has("width", "width"), has("height", "height"), has("animated", "animated"), has("inlineThumbnail", "inline_thumbnail") else {
                    throw FlowStop.fail("step 2: alice's item \(index) lacks width, height, animated or the thumbnail: keys \(item.keys.sorted())")
                }
                let out = (control.post("fresh-path", json: ["name": "alice-album-\(index).bin"])["path"] as? String) ?? ""
                guard control.rf("alice", ["attachment", "import", "--message", id, "--index", String(index), "--output", out], timeout: 120).exit == 0 else { throw FlowStop.fail("step 2: alice could not import item \(index)") }
                let info = control.post("file-info", json: ["path": out])
                let mime = (item["mimeType"] ?? item["mime_type"]) as? String ?? ""
                if mime == "image/gif" {
                    guard info["sha256"] as? String == gif["sha256"] as? String else { throw FlowStop.fail("step 2: the GIF alice imported differs from the library GIF") }
                } else {
                    guard (info["image"] as? [String: Any]) != nil, info["jpeg_gps"] as? Bool != true else { throw FlowStop.fail("step 2: item \(index) (\(mime)) is not a clean decodable image (GPS \(info["jpeg_gps"] ?? "?"))") }
                }
            }
            notes.append("step 2: alice imported all four: the GIF byte for byte, the photos re-encoded without GPS; every item carries width, height, animated and a thumbnail")
            try assertNoErrorElement("step 2: the chat after the album was sent")
            snap("07v-album-sent")

            // Step 3: a 30 s video with a location item.
            let videos = control.post("add-media", json: ["kinds": ["video-location"]])["media"] as? [[String: Any]] ?? []
            guard !videos.isEmpty else { throw FlowStop.blocked("the harness could not add the video fixture to Photos") }
            let videoBefore = aliceMediaMessages(conversation).count
            guard try pickLibraryItems(1) else { throw FlowStop.blocked("the system photo picker did not offer the video") }
            try tap(element("media-draft-send"), "send the video", timeout: 120)
            if let percent = waitForDeterminateStatus(within: 120) { notes.append("step 3: the video row showed \(percent)%"); snap("07v-video-sending") }
            guard eventually(300, every: 4, { self.aliceMediaMessages(conversation).count > videoBefore }) else { throw FlowStop.fail("step 3: alice did not receive the video; " + notes.joined(separator: "; ")) }
            guard let clip = aliceMediaMessages(conversation).last, let clipID = clip["id"] as? String,
                  let clipItem = ((((clip["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [[String: Any]]) ?? []).first else { throw FlowStop.fail("step 3: alice has no video row") }
            guard clipItem["durationMs"] != nil || clipItem["duration_ms"] != nil, clipItem["inlineThumbnail"] != nil || clipItem["inline_thumbnail"] != nil else {
                throw FlowStop.fail("step 3: alice's video lacks the duration or the thumbnail: keys \(clipItem.keys.sorted())")
            }
            let clipOut = (control.post("fresh-path", json: ["name": "alice-video.mp4"])["path"] as? String) ?? ""
            guard control.rf("alice", ["attachment", "import", "--message", clipID, "--index", "0", "--output", clipOut], timeout: 300).exit == 0 else { throw FlowStop.fail("step 3: alice could not import the video") }
            let mp4 = control.post("file-info", json: ["path": clipOut])["mp4"] as? [String: Any] ?? [:]
            guard let edge = mp4["long_edge"] as? Int, (1...1_280).contains(edge), mp4["location"] as? Bool == false else { throw FlowStop.fail("step 3: alice's video is not a clean MP4 of at most 1,280 px: \(mp4)") }
            notes.append("step 3: alice's video is an MP4 with a \(edge) px long edge and no location item; her read shows the duration and a thumbnail")
            try assertNoErrorElement("step 3: the chat after the video was sent")
            snap("07v-video-sent")

            // Step 4: a 120 MB file, paused at 10 % or more for 5 s, then resumed.
            let pausedName = "rr-pause-" + token() + ".bin"
            let pausedFile = control.post("make-file", json: ["name": pausedName, "kind": "bulk", "size": 120 * 1_048_576])
            guard let pausedPath = pausedFile["path"] as? String, let pausedDigest = pausedFile["sha256"] as? String,
                  control.post("place-file", json: ["path": pausedPath])["name"] as? String == pausedName else { throw FlowStop.blocked("the harness could not make and place \(pausedName)") }
            try pickOnMyIPhoneFile(pausedName)
            try tap(element("media-draft-send"), "send the 120 MB file", timeout: 30)
            if let reached = waitForDeterminateStatus(within: 300, atLeast: 10), outboxButton("outbox-pause-").exists {
                try tap(outboxButton("outbox-pause-"), "Pause")
                try require(outboxButton("outbox-resume-"), "Resume after Pause", timeout: 10)
                let held = outboxPercent()
                Thread.sleep(forTimeInterval: 5)
                guard let held, outboxPercent() == held else { throw FlowStop.fail("step 4: the paused row did not hold its percentage (\(held.map(String.init) ?? "none") then \(outboxPercent().map(String.init) ?? "none"))") }
                try assertNoErrorElement("step 4: the chat with a paused upload")
                snap("07v-file-paused")
                // A text sent while the upload is paused is not held behind it: alice receives it
                // while the paused row still shows its percentage.
                let behind = "rr-behind-pause-" + token()
                try send(behind)
                guard eventually(60, every: 2, { self.aliceMessage(conversation, containing: behind) != nil }) else {
                    throw FlowStop.fail("step 4: a text sent while the upload was paused did not reach alice within 60 s")
                }
                guard outboxButton("outbox-resume-").exists, outboxPercent() == held else {
                    throw FlowStop.fail("step 4: the paused row changed while the text was sent (\(outboxPercent().map(String.init) ?? "none")%, resume \(outboxButton("outbox-resume-").exists))")
                }
                try assertNoErrorElement("step 4: the chat after a text was sent past the paused upload")
                snap("07v-text-past-paused")
                try tap(outboxButton("outbox-resume-"), "Resume")
                notes.append("step 4: paused at \(held)% (reached \(reached)%), held for 5 s; a text sent meanwhile reached alice while the row stayed paused; resumed")
            } else {
                unexercised.append("step 4 pause (the upload finished before it reached a pausable 10 %)")
            }
            try requireAliceFile(conversation, name: pausedName, digest: pausedDigest, step: "step 4")
            notes.append("step 4: alice imported \(pausedName) byte for byte")
            try assertNoErrorElement("step 4: the chat after the file was sent")
            snap("07v-file-sent")

            // Step 5: a 120 MB file; terminate the app at about 30 %, relaunch, unlock: it continues, not from zero.
            let resumedName = "rr-resume-" + token() + ".bin"
            let resumedFile = control.post("make-file", json: ["name": resumedName, "kind": "bulk", "size": 120 * 1_048_576])
            guard let resumedPath = resumedFile["path"] as? String, let resumedDigest = resumedFile["sha256"] as? String,
                  control.post("place-file", json: ["path": resumedPath])["name"] as? String == resumedName else { throw FlowStop.blocked("the harness could not make and place \(resumedName)") }
            try pickOnMyIPhoneFile(resumedName)
            try tap(element("media-draft-send"), "send the second 120 MB file", timeout: 30)
            if let before = waitForDeterminateStatus(within: 300, atLeast: 25) {
                snap("07v-before-terminate")
                app.terminate()
                app.launch()
                try ensureReady()
                try openConversation(conversation)
                guard let after = waitForDeterminateStatus(within: 120) else { throw FlowStop.fail("step 5: after the relaunch the row showed no percentage (it was at \(before)%)") }
                guard after >= before - 5 else { throw FlowStop.fail("step 5: after the relaunch the upload restarted at \(after)% (it was at \(before)% before termination)") }
                try assertNoErrorElement("step 5: the chat after the relaunch")
                snap("07v-after-relaunch")
                notes.append("step 5: terminated at \(before)%, continued at \(after)% after relaunch and unlock")
            } else {
                unexercised.append("step 5 termination (the upload finished before it reached 25 %)")
            }
            try requireAliceFile(conversation, name: resumedName, digest: resumedDigest, step: "step 5")
            notes.append("step 5: alice imported \(resumedName) byte for byte")
            try assertNoErrorElement("step 5: the chat after the resumed file was sent")
            snap("07v-resumed-sent")

            // Step 6: delete for everyone before the upload finished. Each send carries a fresh caption token that
            // only the harness knows (never printed); "alice has it" means a message in her own list whose text holds it.
            // 6a (strict): paused at 10-90 %, then Cancel and "Delete for everyone": the row goes, alice never has it.
            // 6b (strict): paused, the app terminated and relaunched, then the delete on the restored row: the same.
            // 6c (consistency): Cancel and confirm at 20-60 % without a pause: the final row and alice agree.
            var deletedTokens: [String] = []
            for variant in ["6a", "6b"] {
                let token = captionToken()
                guard let held = try sendAndPauseForDelete(conversation, token: token, step: variant) else {
                    notes.append("step \(variant) not exercised: the upload never held a pause between 10 and 90 %")
                    continue
                }
                if variant == "6b" {
                    app.terminate()
                    app.launch()
                    try ensureReady()
                    try openConversation(conversation)
                    try require(outboxButton("outbox-resume-"), "step 6b: the restored paused row", timeout: 60)
                }
                snap("07v-\(variant)-before-delete")
                try confirmDeleteWhileSending(step: variant)
                let after = outboxPercent()
                let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'outbox-status-' OR identifier BEGINSWITH 'outbox-delete-not-done-'"))
                guard eventually(30, every: 1, { !rows.firstMatch.exists }) else {
                    throw FlowStop.fail("step \(variant): the row is still shown 30 s after the delete (\(rowState()))")
                }
                try assertNoErrorElement("step \(variant): the chat after the delete for everyone")
                snap("07v-\(variant)-after-delete")
                guard !eventually(60, every: 3, { self.aliceMessage(conversation, containing: token) != nil }) else {
                    throw FlowStop.fail("step \(variant): peer received the deleted message: 1")
                }
                deletedTokens.append(token)
                notes.append("step \(variant): paused at \(held)%\(after.map { ", \($0)% after the confirm" } ?? ""); the row went and alice never received it within 60 s")
            }
            let running = captionToken()
            try sendWithCaption(conversation, token: running, name: "rr-delete-running-" + token() + ".bin", step: "6c")
            if let reached = waitForDeterminateStatus(within: 300, atLeast: 20), reached <= 60, outboxButton("outbox-delete-").exists {
                snap("07v-6c-before-delete")
                try confirmDeleteWhileSending(step: "6c")
                let undecided = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'outbox-delete-not-done-'"))
                let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'outbox-status-'"))
                guard eventually(60, every: 1, { undecided.firstMatch.exists || !rows.firstMatch.exists }) else {
                    throw FlowStop.fail("step 6c: the delete still runs 60 s after the confirm (\(rowState()))")
                }
                snap("07v-6c-after-delete")
                if undecided.firstMatch.exists {
                    let aliceHas = aliceMessage(conversation, containing: running) != nil
                    notes.append("step 6c undecided, not exercised strictly: \"Not deleted for everyone\" shown at \(reached)%; alice has the message: \(aliceHas)")
                } else {
                    // Deleted for everyone or never delivered: alice ends without the message either way.
                    guard eventually(120, every: 4, { self.aliceMessage(conversation, containing: running) == nil }) else {
                        throw FlowStop.fail("step 6c: the row went but peer still has the deleted message: 1")
                    }
                    try assertNoErrorElement("step 6c: the chat after the delete for everyone")
                    notes.append("step 6c: deleted at \(reached)% without a pause; the row went and alice has no message")
                }
            } else {
                notes.append("step 6c not exercised: the upload never showed 20-60 % with Cancel offered")
            }

            // Step 7: a 120 MB file; "Lock now" while it uploads, unlock, then a text: the text reaches alice and the file arrives
            // byte for byte (the upload the lock drained resumes on its own).
            let lockedName = "rr-lock-" + token() + ".bin"
            let lockedFile = control.post("make-file", json: ["name": lockedName, "kind": "bulk", "size": 120 * 1_048_576])
            guard let lockedPath = lockedFile["path"] as? String, let lockedDigest = lockedFile["sha256"] as? String,
                  control.post("place-file", json: ["path": lockedPath])["name"] as? String == lockedName else { throw FlowStop.blocked("the harness could not make and place \(lockedName)") }
            try pickOnMyIPhoneFile(lockedName)
            try tap(element("media-draft-send"), "send the file to lock during", timeout: 30)
            if let before = waitForDeterminateStatus(within: 300, atLeast: 5) {
                let turnedOn = try lockAccount()
                snap("07v-locked-during-upload")
                try unlockIfNeeded()
                if turnedOn { try restoreAppLockOff() }
                try openConversation(conversation)
                let meanwhile = "rr-after-lock-" + token()
                try send(meanwhile)
                guard eventually(120, every: 2, { self.aliceMessage(conversation, containing: meanwhile) != nil }) else {
                    throw FlowStop.fail("step 7: a text sent after the unlock did not reach alice within 120 s while the upload resumed")
                }
                try assertNoErrorElement("step 7: the chat after the unlock")
                snap("07v-after-unlock")
                notes.append("step 7: locked at \(before)%, unlocked; a text sent then reached alice")
            } else {
                unexercised.append("step 7 lock during the upload (the upload finished before it reached 5 %)")
            }
            try requireAliceFile(conversation, name: lockedName, digest: lockedDigest, step: "step 7")
            notes.append("step 7: alice imported \(lockedName) byte for byte")
            try assertNoErrorElement("step 7: the chat after the file sent across the lock")
            snap("07v-lock-sent")

            // Step 8: a 120 MB file; the app goes to the background for 30 s during the upload and comes back: it completes.
            let backgroundName = "rr-background-" + token() + ".bin"
            let backgroundFile = control.post("make-file", json: ["name": backgroundName, "kind": "bulk", "size": 120 * 1_048_576])
            guard let backgroundPath = backgroundFile["path"] as? String, let backgroundDigest = backgroundFile["sha256"] as? String,
                  control.post("place-file", json: ["path": backgroundPath])["name"] as? String == backgroundName else { throw FlowStop.blocked("the harness could not make and place \(backgroundName)") }
            try pickOnMyIPhoneFile(backgroundName)
            try tap(element("media-draft-send"), "send the file to background during", timeout: 30)
            if let before = waitForDeterminateStatus(within: 300, atLeast: 5) {
                XCUIDevice.shared.press(.home)
                Thread.sleep(forTimeInterval: 30)
                app.activate()
                try unlockIfNeeded()
                if !element("chat-composer-input").waitForExistence(timeout: 10) { try openConversation(conversation) }
                if let after = waitForDeterminateStatus(within: 120) { notes.append("step 8: backgrounded at \(before)%, \(after)% after the return") }
                try assertNoErrorElement("step 8: the chat after the return to the foreground")
                snap("07v-after-background")
            } else {
                unexercised.append("step 8 background during the upload (the upload finished before it reached 5 %)")
            }
            try requireAliceFile(conversation, name: backgroundName, digest: backgroundDigest, step: "step 8")
            notes.append("step 8: alice imported \(backgroundName) byte for byte")
            try assertNoErrorElement("step 8: the chat after the file sent across the background")
            snap("07v-background-sent")
            control.post("device-log", json: ["name": "device-events-media-m2", "minutes": 30])
            // A send deleted while it was held paused never reaches alice, not even by the end of the flow.
            let late = deletedTokens.filter { aliceMessage(conversation, containing: $0) != nil }.count
            guard late == 0 else { throw FlowStop.fail("step 6a/6b: peer received the deleted message: \(late)") }
            if !unexercised.isEmpty { throw FlowStop.blocked("not exercised: " + unexercised.joined(separator: "; ") + "; otherwise: " + notes.joined(separator: "; ")) }
            return notes.joined(separator: "; ")
        }
    }

    /// Selects the newest `count` items in the system photo picker from the open chat and confirms; false when it shows too few.
    func pickLibraryItems(_ count: Int) throws -> Bool {
        try tap(element("chat-composer-attach"), "attach control")
        try tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", t("Photos", "照片"))).firstMatch, "Photos in the attach sheet")
        guard app.images.firstMatch.waitForExistence(timeout: 20) else { return false }
        var thumbnails: [XCUIElement] = []
        _ = eventually(10, every: 0.5, {
            thumbnails = self.app.images.allElementsBoundByIndex.filter { $0.frame.width >= 60 && $0.frame.height >= 60 && $0.isHittable }
            return thumbnails.count >= count
        })
        guard thumbnails.count >= count else { return false }
        // The picker lists the newest first; the harness added the fixtures last.
        for thumbnail in thumbnails.prefix(count) { thumbnail.tap() }
        let add = app.buttons.matching(NSPredicate(format: "label == 'Add' OR label == 'Done' OR label == '添加' OR label == '完成'")).firstMatch
        if add.waitForExistence(timeout: 5) { add.tap() }
        return element("media-draft-send").waitForExistence(timeout: 120)
    }

    /// Picks a file the harness placed in On My iPhone with the system file picker.
    func pickOnMyIPhoneFile(_ name: String) throws {
        try tap(element("chat-composer-attach"), "attach control")
        try tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", t("File", "文件"))).firstMatch, "File in the attach sheet")
        let browse = app.buttons.matching(NSPredicate(format: "label == 'Browse' OR label == '浏览'")).firstMatch
        if browse.waitForExistence(timeout: 10) { browse.tap() }
        let onPhone = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'On My iPhone' OR label == '我的 iPhone'")).firstMatch
        if onPhone.waitForExistence(timeout: 10) { onPhone.tap() }
        let cell = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", String(name.dropLast(4)))).firstMatch
        guard cell.waitForExistence(timeout: 20) else { throw FlowStop.blocked("the file picker did not list \(name) from On My iPhone") }
        cell.tap()
        let open = app.buttons.matching(NSPredicate(format: "label == 'Open' OR label == '打开'")).firstMatch
        if open.waitForExistence(timeout: 3) { open.tap() }
        try require(element("media-draft-send"), "the send preview of \(name)", timeout: 120)
    }

    /// A fresh caption token of 12 hex characters; it stays in the harness and never appears in output.
    func captionToken() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased() }

    /// Makes, places and picks a 120 MB file, types a caption holding `token`, and sends it.
    func sendWithCaption(_ conversation: String, token: String, name: String, step: String) throws {
        let made = control.post("make-file", json: ["name": name, "kind": "bulk", "size": 120 * 1_048_576])
        guard let path = made["path"] as? String, control.post("place-file", json: ["path": path])["name"] as? String == name else {
            throw FlowStop.blocked("step \(step): the harness could not make and place the file")
        }
        try pickOnMyIPhoneFile(name)
        try tap(element("media-draft-caption"), "step \(step): the caption field", timeout: 10)
        element("media-draft-caption").typeText("rr " + token)
        try tap(element("media-draft-send"), "step \(step): send the file to delete", timeout: 30)
    }

    /// Sends a captioned 120 MB file and pauses it between 10 and 90 %; the percentage it held for 3 s,
    /// or nil when the upload never offered a pause in that window (the caller notes "not exercised").
    func sendAndPauseForDelete(_ conversation: String, token: String, step: String) throws -> Int? {
        try sendWithCaption(conversation, token: token, name: "rr-delete-\(step)-" + self.token() + ".bin", step: step)
        guard let reached = waitForDeterminateStatus(within: 300, atLeast: 10), reached <= 90, outboxButton("outbox-pause-").exists else { return nil }
        try tap(outboxButton("outbox-pause-"), "step \(step): Pause")
        try require(outboxButton("outbox-resume-"), "step \(step): Resume after Pause", timeout: 10)
        var held: Int?
        let steady = eventually(30, every: 0.5, {
            guard let first = self.outboxPercent() else { return false }
            Thread.sleep(forTimeInterval: 3)
            held = first
            return self.outboxPercent() == first
        })
        guard steady, let held, (10...90).contains(held) else { return nil }
        return held
    }

    /// Taps Cancel on the newest uploading or paused row and confirms "Delete for everyone".
    func confirmDeleteWhileSending(step: String) throws {
        try tap(outboxButton("outbox-delete-"), "step \(step): Cancel while sending")
        snap("07v-\(step)-delete-confirm")
        try tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Confirm:' OR label BEGINSWITH '确认'")).firstMatch, "step \(step): Delete for everyone confirmation")
    }

    /// The newest outbox row's state for a failure message: its status words only (no ids, no caption).
    func rowState() -> String {
        if outboxButton("outbox-delete-not-done-").exists { return "not deleted for everyone" }
        let status = outboxButton("outbox-status-")
        return status.exists ? status.label.replacingOccurrences(of: "[0-9]+", with: "n", options: .regularExpression) : "no row"
    }

    /// The newest outbox control whose identifier starts with `prefix`.
    func outboxButton(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex.last ?? app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// The percentage on the newest outbox status line ("Sending 42%", "Paused at 42%"), if it shows one.
    func outboxPercent() -> Int? {
        let label = outboxButton("outbox-status-").label
        guard let range = label.range(of: "[0-9]+(?=\\s?%)", options: .regularExpression) else { return nil }
        return Int(label[range])
    }

    /// Waits until the newest outbox row shows "Sending n%" with n at least `atLeast`; nil when it never does.
    func waitForDeterminateStatus(within seconds: TimeInterval, atLeast: Int = 0) -> Int? {
        var seen: Int?
        _ = eventually(seconds, every: 0.5, {
            let label = self.outboxButton("outbox-status-").label
            guard label.contains(self.t("Sending", "正在发送")) || label.contains(self.t("Paused", "已暂停")), let percent = self.outboxPercent() else { return false }
            seen = percent
            return percent >= atLeast
        })
        return seen.flatMap { $0 >= atLeast ? $0 : nil }
    }

    /// Alice receives the named file from the phone and imports it with the same SHA-256.
    func requireAliceFile(_ conversation: String, name: String, digest: String, step: String) throws {
        var imported: [String: Any] = [:]
        guard eventually(600, every: 5, {
            guard let row = self.aliceMediaMessages(conversation).last(where: { row in
                let media = (((row["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [[String: Any]])?.first
                return (media?["file_name"] ?? media?["fileName"]) as? String == name
            }), let id = row["id"] as? String else { return false }
            let out = (self.control.post("fresh-path", json: ["name": "alice-" + step.replacingOccurrences(of: " ", with: "-") + ".bin"])["path"] as? String) ?? ""
            guard self.control.rf("alice", ["attachment", "import", "--message", id, "--index", "0", "--output", out], timeout: 600).exit == 0 else { return false }
            imported = self.control.post("file-info", json: ["path": out]); return true
        }) else { throw FlowStop.fail("\(step): alice never received an importable \(name)") }
        guard imported["sha256"] as? String == digest else { throw FlowStop.fail("\(step): alice's copy of \(name) differs from the sent bytes (\(imported["size"] ?? "?") bytes)") }
    }

    /// Alice's rows in the conversation that carry media and come from the phone.
    func aliceMediaMessages(_ conversation: String) -> [[String: Any]] {
        aliceMessages(conversation).filter { ($0["is_own"] as? Bool) == false && !((($0["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [Any] ?? []).isEmpty }
    }

    /// No failure line, error banner, refusal text or "unavailable" placeholder on the current page.
    func assertNoErrorElement(_ page: String) throws {
        let markers = [t("Not sent", "未发送"), t("Download failed", "下载失败"), t("Request could not complete", "请求未能完成"), t("Not available yet", "暂不可用"),
                       t("Unable to connect", "无法连接"), t("Check your input", "请检查输入内容"), t("Attachment transfer requires", "附件传输需要"),
                       t("Could not send", "无法发送"), t("needs to update Ramflux", "需要更新 Ramflux"), t("Too many devices", "接收设备过多"), t("Too many items", "项目过多"),
                       t("storage on the server", "服务器上的存储空间"), t("Not enough storage", "存储空间不足"), t("Media is not available", "暂时无法使用媒体"),
                       t("Could not verify", "无法验证"), t("No longer available", "已不可用"), t("Not deleted for everyone", "未能为所有人删除"),
                       t("could not be removed", "无法移除")]
        for marker in markers where text(containing: marker).exists {
            snap("error-on-page")
            throw FlowStop.fail("\(page) shows an error element: \(marker)")
        }
    }

    // MARK: Flow 4r: read receipts both ways (the SDK routes message.receipt.read itself)

    func test04r_readReceipts() {
        flow("04r-read-receipts") {
            try ensureReady()
            guard let conversation = RunSecrets.aliceConversation else { throw FlowStop.blocked("needs flow 3 (conversation id)") }
            try openConversation(conversation)
            var notes: [String] = []
            // Alice writes; the phone shows it in the open chat and marks it read; alice sees read.
            let incoming = "rr-read-alice-" + token()
            let sent = control.rf("alice", ["conversation", "send", "--conversation", conversation, "--text", incoming])
            guard sent.exit == 0 else { throw FlowStop.blocked("alice: rf conversation send failed (exit \(sent.exit)): \(sent.stderr.suffix(300))") }
            try require(text(containing: incoming), "alice's message on the phone", timeout: 60)
            var seen = "none"
            let aliceSeesRead = eventually(90, every: 4, {
                let states = (self.aliceMessage(conversation, containing: incoming)?["receipts"] as? [[String: Any]] ?? []).map { "\($0["state"] ?? "?")" }
                seen = states.isEmpty ? "none" : states.joined(separator: ",")
                return states.contains("read")
            })
            guard aliceSeesRead else { throw FlowStop.fail("alice never saw the phone's read receipt on her message (receipts: \(seen))") }
            notes.append("alice sees read on her message after the phone displayed it (receipts: \(seen))")
            // The phone writes; alice marks it read; the phone's own bubble turns to Read.
            let outgoing = "rr-read-phone-" + token()
            try send(outgoing)
            var row: [String: Any]?
            guard eventually(90, every: 3, { row = self.aliceMessage(conversation, containing: outgoing); return row != nil }) else {
                throw FlowStop.fail("alice did not receive the phone's message; \(notes.joined(separator: "; "))")
            }
            let peers = control.get("config")["peers"] as? [String: [String: Any]] ?? [:]
            guard let message = (row?["message_id"] as? String) ?? (row?["id"] as? String), let reader = peers["alice"]?["device_id"] as? String else {
                throw FlowStop.blocked("alice's message row has no id (keys \(row?.keys.sorted() ?? []))")
            }
            let read = control.rf("alice", ["dm", "receipt", "read", "--conversation", conversation, "--message", message, "--reader", reader])
            guard read.exit == 0 else { throw FlowStop.fail("alice: rf dm receipt read failed (exit \(read.exit)): \(read.stderr.suffix(300)); \(notes.joined(separator: "; "))") }
            let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message-own' AND label CONTAINS %@", outgoing)).firstMatch
            var shown = ""
            guard eventually(90, every: 2, {
                shown = (bubble.value as? String ?? "") + " " + bubble.label
                return shown.contains("Read")
            }) else { throw FlowStop.fail("the phone's own bubble never showed Read after alice read it (shows: \(shown.suffix(120))); \(notes.joined(separator: "; "))") }
            snap("04r-read")
            notes.append("the phone's own bubble shows Read after alice read it")
            back()
            return notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 5: groups with alice and bob

    func test05_groupsWithAliceAndBob() {
        flow("05-groups") {
            try ensureReady()
            guard RunSecrets.phoneCommitment != nil else { throw FlowStop.blocked("needs flow 6 (contact with alice)") }
            var notes: [String] = []
            // Bob becomes a second contact, the same way as alice.
            try addContact(config.bob)
            notes.append("bob added as a contact")
            try ensureReady()
            // Create the group from the phone.
            let name = "rr-group-" + token()
            try openTab("groups")
            if element("groups-empty-create").waitForExistence(timeout: 5) { try tap(element("groups-empty-create"), "Create group") }
            else { try tap(button("Create group"), "Create group in the Groups header") }
            let field = try require(textField("group-name"), "group name field")
            field.tap(); field.typeText(name)
            try tap(button("Review group creation"), "Review group creation")
            try confirmHost("group creation confirmation")
            // After creation the app opens the new group's conversation.
            let composer = element("chat-composer-input"), refused = text(containing: "could not be accepted")
            guard eventually(90, { composer.exists || refused.exists }) else { throw FlowStop.fail("group creation was not acknowledged: \(visibleFailure())") }
            if !composer.exists {
                control.post("device-log", json: ["name": "device-events-group-create", "minutes": 4])
                throw FlowStop.fail("the group was created but opening it failed: \(visibleFailure())")
            }
            snap("05-group-created")
            notes.append("group created; the app opened its conversation")
            back()
            // Detail, from the Groups list row.
            try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch, "the new group's row", timeout: 30)
            // Members: add alice and bob from the known contacts.
            try tap(button("Members and permissions"), "Members and permissions")
            for peer in [config.alice, config.bob] {
                let add = app.buttons.matching(NSPredicate(format: "label == %@", peer.displayName)).firstMatch
                try require(add, "add \(peer.name) to the group", timeout: 30)
                scrollIntoView(add)
                try tap(add, "add \(peer.name) to the group", timeout: 30)
                try confirmHost("member add confirmation for \(peer.name)")
                guard text(containing: peer.principal.replacingOccurrences(of: "principal-", with: "")).waitForExistence(timeout: 60) || text(containing: peer.principal).exists else {
                    throw FlowStop.fail("\(peer.name) is not listed as a member after the add: \(visibleFailure())")
                }
            }
            snap("05-group-members")
            notes.append("members list shows alice and bob")
            // The group as alice sees it: its group_id and conversation id.
            var group: [String: Any]?
            guard eventually(120, every: 4, {
                group = (self.control.rf("alice", ["group", "list"]).json?["groups"] as? [[String: Any]] ?? []).first { ($0["name"] as? String) == name || ($0["title"] as? String) == name }
                return group != nil
            }) else { throw FlowStop.fail("alice never listed the group \(name); \(notes.joined(separator: "; "))") }
            let groupID = group?["group_id"] as? String ?? ""
            let conversation = group?["conversation_id"] as? String ?? groupID
            notes.append("alice lists the group (group_id \(groupID), conversation \(conversation))")
            RunSecrets.groupName = name; RunSecrets.groupID = groupID; RunSecrets.groupConversation = conversation
            // Phone sends; alice and bob read it.
            back()
            if !button("Open group conversation").waitForExistence(timeout: 5) {
                try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch, "the group's row", timeout: 30)
            }
            try tap(button("Open group conversation"), "Open group conversation", timeout: 30)
            let fromPhone = "rr-gphone-" + token()
            try send(fromPhone)
            for peer in ["alice", "bob"] {
                guard eventually(120, every: 4, { self.groupTexts(peer, group: groupID, conversation: conversation).contains { $0.contains(fromPhone) } }) else {
                    throw FlowStop.fail("\(peer) did not receive the phone's group message; \(notes.joined(separator: "; "))")
                }
            }
            notes.append("alice and bob received the phone's group message")
            // Bob sends; the phone shows it.
            let peers = control.get("config")["peers"] as? [String: [String: Any]] ?? [:]
            let fromBob = "rr-gbob-" + token()
            let sent = control.rf("bob", ["group", "send", "--group", groupID, "--conversation", conversation, "--message", "rr-gmsg-" + token(),
                                          "--sender", peers["bob"]?["device_id"] as? String ?? "", "--body", fromBob], timeout: 120)
            guard sent.exit == 0 else { throw FlowStop.blocked("bob: rf group send failed (exit \(sent.exit)): \(sent.stderr.suffix(300)); \(notes.joined(separator: "; "))") }
            guard text(containing: fromBob).waitForExistence(timeout: 90) else { throw FlowStop.fail("bob's group message did not appear on the phone; \(notes.joined(separator: "; "))") }
            snap("05-group-chat")
            notes.append("bob's group message appeared on the phone")
            return notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 5b: an image in the group

    func test05b_groupImage() {
        flow("05b-group-image") {
            try ensureReady()
            guard let name = RunSecrets.groupName, let groupID = RunSecrets.groupID, let conversation = RunSecrets.groupConversation else {
                throw FlowStop.blocked("needs flow 5 (a group with alice and bob)")
            }
            try openTab("groups")
            try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch, "the group's row", timeout: 30)
            try tap(button("Open group conversation"), "Open group conversation", timeout: 30)
            try require(element("chat-composer-input"), "group chat composer", timeout: 20)
            guard try sendLibraryPhoto() else { throw FlowStop.blocked("the system photo picker exposed no images to the UI test") }
            snap("05b-image-sent")
            // Alice's group read lists a message with media from the phone.
            var found = false
            _ = eventually(120, every: 4, {
                let rows = self.control.rf("alice", ["group", "read", "--group", groupID, "--conversation", conversation]).json?["messages"] as? [[String: Any]] ?? []
                found = rows.contains { !((($0["content"] as? [String: Any])?["message"] as? [String: Any])?["media"] as? [Any] ?? []).isEmpty }
                return found
            })
            if found { return "the phone's image reached alice in the group (a message with media in \(conversation))" }
            control.post("device-log", json: ["name": "device-events-group-image", "minutes": 4])
            let offline = text(containing: "messages will be sent when the connection returns").exists
            if retryShown() && !offline {
                throw FlowStop.fail("the SDK refused the group image send, see device-events-group-image.log for the typed cause; the entry reads not sent with a Retry and no offline banner")
            }
            throw FlowStop.fail("alice did not receive the phone's group image within 120 s; \(offline ? "the chat shows the offline banner although the node is reachable" : "no not-sent entry with a Retry is shown") (device-events-group-image.log)")
        }
    }

    /// The phone's own contact card text, read from Contacts, My contact card.
    private func phoneCard(snapshot name: String) throws -> String {
        try openMore()
        try tap(element("more-contacts"), "Contacts in More")
        try tap(element("contacts-my-card"), "My contact card")
        let cardText = try require(element("contacts-my-card-text"), "contact card text", timeout: 30)
        snap(name)
        let shownCard = cardText.label + " " + (cardText.value as? String ?? "")
        guard let range = shownCard.range(of: "ramflux-card:v3:[A-Za-z0-9_=.-]+", options: .regularExpression) else {
            throw FlowStop.fail("My contact card shows no card text: \(visibleFailure())")
        }
        return String(shownCard[range])
    }

    // MARK: Flow 5c: a group invitation from someone who was never a contact, accepted on the phone

    func test05c_groupInvitationAccepted() {
        flow("05c-group-invitation") {
            try ensureReady()
            guard let phone = RunSecrets.phonePrincipal else { throw FlowStop.blocked("needs flow 6 (the phone's principal)") }
            guard let carol = config.carol else { throw FlowStop.blocked("needs a third peer account (carol) in the peers file, who was never a contact of the phone") }
            var notes: [String] = []
            // A group from an accepted contact joins at once (implicit consent); from anyone else it waits as an
            // invitation. The core drops an invitation from a contact that was removed, so the inviter is carol,
            // who the phone never added or accepted. A peer can only add a member it knows, so the step is one way:
            // carol takes the phone's contact card first; the phone never takes carol's.
            let carded = control.rf("carol", ["contact", "add", "--card", try phoneCard(snapshot: "05c-my-card")])
            guard carded.exit == 0 else { throw FlowStop.blocked("carol: rf contact add --card failed (exit \(carded.exit)): \(carded.stderr.suffix(300))") }
            notes.append("carol took the phone's contact card (the phone has not accepted carol)")
            try ensureReady()
            let name = "rr-invite-" + token()
            let group = UUID().uuidString.lowercased()
            let created = control.rf("carol", ["group", "create", "--group", group, "--creator", carol.principal, "--member", phone], timeout: 120)
            guard created.exit == 0 else { throw FlowStop.blocked("carol: rf group create with the phone as member failed (exit \(created.exit)): \(created.stderr.suffix(400))") }
            let renamed = control.rf("carol", ["group", "rename", "--group", group, "--name", name], timeout: 60)
            notes.append(renamed.exit == 0 ? "carol created group \(group) named \(name) with the phone as member" : "carol created group \(group) with the phone as member (rename exit \(renamed.exit))")
            RunSecrets.invitedGroupID = group
            try ensureReady()
            try openTab("groups")
            let invitation = element("group-invitation-" + group)
            guard eventually(120, every: 3, {
                if invitation.exists { return true }
                self.app.buttons["Refresh"].firstMatch.tapIfExists(); return false
            }) else { throw FlowStop.fail("the invitation to carol's group never appeared on the phone's Groups tab: \(visibleFailure())") }
            snap("05c-invitation-listed")
            notes.append("the invitation is listed on the Groups tab")
            scrollIntoView(invitation)
            try tap(invitation, "carol's invitation")
            try tap(element("group-invitation-accept"), "Review acceptance")
            try confirmHost("invitation acceptance confirmation")
            let row = element(group)
            guard eventually(120, every: 3, {
                if row.exists { return true }
                self.app.buttons["Refresh"].firstMatch.tapIfExists(); return false
            }) else { throw FlowStop.fail("after accepting, carol's group is not in the phone's group list: \(visibleFailure())") }
            snap("05c-invitation-accepted")
            notes.append("accepted; the group is in the phone's list")
            if invitation.exists { throw FlowStop.fail("the invitation is still listed after accepting; \(notes.joined(separator: "; "))") }
            return notes.joined(separator: "; ")
        }
    }

    // MARK: Flow 5d: leave the accepted group (group.leave)

    func test05d_leaveGroup() {
        flow("05d-leave-group") {
            try ensureReady()
            guard let group = RunSecrets.invitedGroupID else { throw FlowStop.blocked("needs flow 5c (a group the phone joined as a member)") }
            guard let phone = RunSecrets.phonePrincipal else { throw FlowStop.blocked("needs flow 6 (the phone's principal)") }
            try openTab("groups")
            try tap(element(group), "the joined group's row", timeout: 30)
            let leave = try require(element("group-leave"), "Leave group", timeout: 30)
            scrollIntoView(leave)
            try tap(leave, "Leave group")
            try confirmHost("leave confirmation")
            let row = element(group)
            guard eventually(60, every: 2, { !row.exists || !row.isHittable }) || { self.back(); return eventually(30, { !row.exists }) }() else {
                throw FlowStop.fail("the group is still listed on the phone after leaving: \(visibleFailure())")
            }
            snap("05d-left")
            var members = ""
            let gone = eventually(120, every: 4, {
                let value = self.control.rf("carol", ["group", "members", "--group", group])
                members = value.stdout
                return value.exit == 0 && !value.stdout.contains(phone)
            })
            guard gone else { throw FlowStop.fail("carol still lists the phone as a member after it left (members: \(members.prefix(300)))") }
            return "group.leave accepted; the group left the phone's list; carol no longer lists the phone as a member"
        }
    }

    /// Removes `peer` as a contact on the phone (contact.remove, scope me) through the contact's profile.
    func removeContact(_ peer: RealRunConfig.Peer) throws {
        try openMore()
        try tap(element("more-contacts"), "Contacts in More")
        let row = element(peer.principal)
        guard row.waitForExistence(timeout: 20) else { back(); return }
        try tap(row, "\(peer.name) contact row")
        try tap(element("contact-remove"), "Remove contact")
        try confirmHost("contact removal confirmation")
        _ = eventually(30, { !self.element("contact-remove").exists })
        back(); back()
    }

    /// The not-sent media entry offers its retry (the media outbox's Retry button).
    func retryShown() -> Bool { app.buttons.matching(NSPredicate(format: "label == 'Retry'")).firstMatch.waitForExistence(timeout: 30) }

    /// Picks the first photo-library image and sends it from the open chat; false when the picker shows no images.
    func sendLibraryPhoto() throws -> Bool {
        try tap(element("chat-composer-attach"), "attach control")
        try tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Photos'")).firstMatch, "Photos in the attach sheet")
        // The picker may open with its "Private Access to Photos" note, whose icon is also an image: take the
        // first large, hittable thumbnail.
        guard app.images.firstMatch.waitForExistence(timeout: 20) else { return false }
        var thumbnail: XCUIElement?
        _ = eventually(10, every: 0.5, {
            thumbnail = self.app.images.allElementsBoundByIndex.first { $0.frame.width >= 80 && $0.frame.height >= 80 && $0.isHittable }
            return thumbnail != nil
        })
        guard let thumbnail else { return false }
        thumbnail.tap()
        let add = app.buttons.matching(NSPredicate(format: "label == 'Add' OR label == 'Done'")).firstMatch
        if add.waitForExistence(timeout: 5) { add.tap() }
        try tap(element("media-draft-send").exists ? element("media-draft-send") : button("Send"), "send the media draft", timeout: 30)
        return true
    }

    /// Adds `peer` as a contact by principal id and lets the peer accept with rf.
    func addContact(_ peer: RealRunConfig.Peer) throws {
        try openMore()
        try tap(element("more-contacts"), "Contacts in More")
        if element(peer.principal).waitForExistence(timeout: 5) { _ = try addPeerCard(peer); return }
        try tap(element("contacts-add"), "Add contact")
        let address = try require(element("contacts-add-address"), "account address field")
        address.tap(); address.typeText(peer.principal)
        try tap(element("contacts-add-send"), "Send contact request")
        var request: [String: Any]?
        guard eventually(90, every: 3, {
            request = (self.control.rf(peer.name, ["contact", "list"]).json?["contacts"] as? [[String: Any]] ?? []).first { ($0["display_name"] as? String) == RunSecrets.displayName }
            return request != nil
        }) else { throw FlowStop.fail("\(peer.name) never saw a contact request from \(RunSecrets.displayName)") }
        if (request?["state"] as? String) != "accepted", let principal = request?["principal_id"] as? String {
            let accepted = control.rf(peer.name, ["contact", "accept", "--principal", principal])
            guard accepted.exit == 0 else { throw FlowStop.blocked("\(peer.name): rf contact accept failed (exit \(accepted.exit)): \(accepted.stderr.suffix(300))") }
        }
        back()
        try tap(element("more-contacts"), "Contacts in More")
        guard eventually(90, every: 3, {
            if self.element(peer.principal).exists { return true }
            self.element("contacts-header").buttons["Refresh"].firstMatch.tapIfExists(); return false
        }) else { throw FlowStop.fail("\(peer.name) did not appear in the phone's contacts after accepting") }
        _ = try addPeerCard(peer)
    }
    /// Adds `peer`'s contact card on the phone for the accepted contact. Attachments need the contact's home
    /// node, which only its card pins; a contact known by principal id alone has none (requests R42, R44).
    func addPeerCard(_ peer: RealRunConfig.Peer) throws -> String {
        guard let card = control.rf(peer.name, ["contact", "card"]).json?["card"] as? String, card.hasPrefix("ramflux-card:") else {
            throw FlowStop.blocked("\(peer.name): rf contact card returned no card")
        }
        try ensureReady()
        try openMore()
        try tap(element("more-contacts"), "Contacts in More")
        try tap(element("contacts-add"), "Add contact")
        let address = try require(element("contacts-add-address"), "account address field")
        address.tap(); address.typeText(card)
        try tap(element("contacts-add-send"), "Add \(peer.name)'s contact card")
        Thread.sleep(forTimeInterval: 2)
        // The add is finished when the screen leaves the add form or its button is enabled again.
        let send = element("contacts-add-send")
        guard eventually(60, { !send.exists || send.isEnabled }) else { throw FlowStop.fail("adding \(peer.name)'s card did not finish: \(visibleFailure())") }
        let labels = app.staticTexts.allElementsBoundByIndex.prefix(40).map(\.label)
        let failure = labels.first { $0.contains("could not") || $0.contains("refused") }
        // A card whose home is already pinned (an earlier run of this step) is refused as an existing contact.
        let pinned = labels.contains { $0.localizedCaseInsensitiveContains("already") }
        snap("card-\(peer.name)")
        back()
        if pinned { return "\(peer.name)'s card is already on the phone (home node pinned)" }
        if let failure { throw FlowStop.fail("the phone refused \(peer.name)'s contact card: \(failure)") }
        return "the phone added \(peer.name)'s contact card (home node pinned for attachments)"
    }
    func groupTexts(_ peer: String, group: String, conversation: String) -> [String] {
        let value = control.rf(peer, ["group", "read", "--group", group, "--conversation", conversation])
        let rows = value.json?["messages"] as? [[String: Any]] ?? []
        return rows.map(messageText) + [value.stdout]
    }

    func openConversation(_ id: String) throws {
        try openTab("messages")
        try tap(element(id), "conversation row \(id)", timeout: 30)
        try require(element("chat-composer-input"), "chat composer", timeout: 20)
    }
    func send(_ text: String) throws {
        let input = try require(element("chat-composer-input"), "composer input")
        input.tap(); input.typeText(text)
        try tap(element("chat-composer-send"), "send button")
    }
    func openActions(on bubble: XCUIElement, _ what: String) throws {
        try require(bubble, what, timeout: 20)
        bubble.press(forDuration: 1.0)
        guard element("chat-actions").waitForExistence(timeout: 5) || button("Reply").waitForExistence(timeout: 3) else {
            throw FlowStop.fail("message actions did not open on \(what)")
        }
    }
    func token() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
    func aliceMessages(_ conversation: String) -> [[String: Any]] {
        control.rf("alice", ["dm", "read", "--conversation", conversation, "--limit", "100"]).json?["messages"] as? [[String: Any]] ?? []
    }
    func messageText(_ row: [String: Any]) -> String {
        ((row["content"] as? [String: Any])?["message"] as? [String: Any])?["text"] as? String ?? (row["text"] as? String ?? "")
    }
    func aliceMessage(_ conversation: String, containing fragment: String) -> [String: Any]? {
        aliceMessages(conversation).first { messageText($0).contains(fragment) }
    }

    /// Brings the app to an unlocked shell; FlowStop when flow 1 never produced an account.
    func ensureReady() throws {
        dismissPrompts()
        // A failed chat step can leave the message actions or the text selection sheet open.
        if element("chat-actions").exists { app.buttons["Cancel"].firstMatch.tapIfExists() }
        if element("chat-select-text").exists { element("chat-select-text-header").buttons["Back"].firstMatch.tapIfExists() }
        // Leave any pushed screen first; pushed screens hide the tab bar.
        closeLeftoverSheet()
        for _ in 0..<6 where !element("tab-messages").isHittable { back(); Thread.sleep(forTimeInterval: 0.6) }
        try unlockIfNeeded()
        dismissPrompts()
        for _ in 0..<6 where !element("tab-messages").isHittable { back(); Thread.sleep(forTimeInterval: 0.6) }
        guard element("tab-messages").waitForExistence(timeout: 20) else { throw FlowStop.blocked("no unlocked account (flow 1 did not complete)") }
    }

    func aliceContacts() -> [[String: Any]] {
        control.rf("alice", ["contact", "list"]).json?["contacts"] as? [[String: Any]] ?? []
    }

    /// "Lock now" on the App lock page (`account.app_lock.lock`; Account and security has no separate lock any more). Returns
    /// whether the app lock had to be turned on for it, so the caller turns it off again after the unlock.
    @discardableResult
    func lockAccount() throws -> Bool {
        let turnedOn = try lockNowFromSettings()
        // The locked account shows its lock page in place of the tabs, so there is no Messages tab to open.
        try require(knownAccountUnlock(), "lock page of the account after Lock now", timeout: 30)
        return turnedOn
    }

    // MARK: Key-changed capture pass

    /// Precondition (operator): flow 1 pinned the local node on this app, then the node was restarted with a new identity key
    /// at the same discovery origin, and the node facts (node_public_key, node_key_fingerprint) now name the new key. The pass
    /// runs with RAMFLUX_REALRUN_KEY_CHANGED=1 on the same app (`run`, no reset) and only takes screenshots; it trusts nothing.
    func keyChangedCapturePass() {
        flow("01k-key-changed-captures") {
            try ensureReady()
            // The node list as a new account sees it: the key-changed row ("Key changed", not selectable), the warning naming the node.
            try openMore()
            try tap(element("more-accounts"), "Accounts in More")
            try tap(element("picker-add-account"), "Add another account")
            if element("s02-continue").waitForExistence(timeout: 8) { snap("01k-node-step-s02"); try tap(element("s02-continue"), "Continue on the node step") }
            try tap(element("s18-create"), "Create an account", timeout: 30)
            try require(textField("n01-name"), "display name field", timeout: 30)
            let warning = element("onboarding-listed-node-key-changed")
            guard warning.waitForExistence(timeout: 30) else {
                throw FlowStop.blocked("no key-changed node is listed: re-key the node after flow 1 pinned it (see the pass's precondition): \(visibleFailure())")
            }
            scrollIntoView(element("onboarding-listed-node-operator-key"))
            snap("01k-onboarding-node-list")
            // The way on: "Enter operator key" opens the address step prefilled with that node, then the key-changed trust step.
            try tap(element("onboarding-listed-node-operator-key"), "Enter operator key under the warning")
            let address = try require(textField("onboarding-address"), "prefilled address field", timeout: 20)
            guard (address.value as? String ?? "").contains(URLComponents(string: config.origin)?.host ?? config.origin) else {
                throw FlowStop.fail("the address step is not prefilled with the node's address (value: \(address.value ?? "nil"))")
            }
            snap("01k-address-prefilled")
            // Strict (no opt-in): the address step keeps its primary above the keyboard at every text size.
            try tap(element("onboarding-address-check-hit"), "Continue (check address)")
            Thread.sleep(forTimeInterval: 1)
            try tap(element("onboarding-address-connect-hit"), "Continue (connect to the origin)", timeout: 30)
            try require(element("onboarding-node-key-changed"), "key-changed warning on the trust step", timeout: 40)
            snap("01k-trust-key-changed")
            let keyInput = try require(textField("onboarding-operator-key"), "operator key field", timeout: 20)
            keyInput.tap(); Thread.sleep(forTimeInterval: 1)
            snap("01k-trust-key-changed-keyboard")
            keyInput.typeText(config.operatorKey)
            Thread.sleep(forTimeInterval: 1)
            snap("01k-trust-key-changed-typed")
            // Nothing is trusted in this pass: Cancel, then leave the setup.
            try tap(button("Cancel"), "Cancel on the key-changed trust step")
            for _ in 0..<4 where !element("tab-messages").isHittable { back(); Thread.sleep(forTimeInterval: 0.6) }
            // Settings › Nodes: the row says "Key changed"; the node page shows the warning and why "Use as default" is unavailable.
            try openMore()
            try tap(element("more-settings"), "Settings in More")
            try tap(element("settings-nodes"), "Nodes")
            // The row's accessibility label is the address; its "Key changed" subtitle is on screen.
            let host = URLComponents(string: config.origin)?.host ?? config.origin
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'settings-node-' AND label CONTAINS %@", host)).firstMatch
            try require(row, "the node row of \(host)", timeout: 30)
            snap("01k-settings-nodes")
            try tap(row, "the key-changed node")
            try require(element("settings-node-key-changed"), "key-changed warning on the node page", timeout: 20)
            try require(element("settings-node-use-default-reason"), "reason under the disabled Use as default", timeout: 10)
            guard !element("settings-node-use-default").isEnabled else { throw FlowStop.fail("Use as default is enabled for a node whose key changed") }
            snap("01k-settings-node-page")
            for _ in 0..<3 { back(); Thread.sleep(forTimeInterval: 0.6) }
            return "key-changed node: onboarding row and warning with Enter operator key, prefilled address, key-changed trust step with the operator-key field above the keyboard, Settings › Nodes row and node page with the reason; nothing trusted"
        }
    }
}
