// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private final class SweepEventQueue: EventQueue {
    let initialSnapshot: JSONValue = .object([:])
    private let pending = Mutex<[[JSONValue]]>([])
    private let closed = Mutex(false)
    private let signal = DispatchSemaphore(value: 0)
    func push(_ frames: [JSONValue]) { pending.withLock { $0.append(frames) }; signal.signal() }
    func poll() throws -> [JSONValue] {
        while true {
            if closed.withLock({ $0 }) { throw BridgeError.closed }
            if let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return next }
            _ = signal.wait(timeout: .now() + 0.02)
        }
    }
    func cancel() { closed.withLock { $0 = true }; signal.signal() }
    func finish() throws {}
}

@Suite(.timeLimit(.minutes(1))) struct ContactsAndHomeProfileTests {
    @Test func contactListParsesRequestStateAndRequestID() async {
        let transport = ProxyTransport { request in
            #expect(request.method == "contact.list")
            return .object([
                "contacts": .array([
                    .object([
                        "principal_id": .string("p-pending"),
                        "display_name": .string("Pending Peer"),
                        "link_id": .string("link-1"),
                        "request_state": .string("pending"),
                        "request_id": .string("req-101"),
                    ]),
                    .object([
                        "principal_id": .string("p-accepted"),
                        "display_name": .string("Accepted Peer"),
                        "link_id": .string("link-2"),
                        "request_state": .string("accepted"),
                        "request_id": .string("req-102"),
                    ]),
                    .object([
                        "principal_id": .string("p-null"),
                        "display_name": .string("Direct Peer"),
                        "link_id": .string("link-3"),
                        "request_state": .null,
                        "request_id": .null,
                    ]),
                ]),
            ])
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeContactsRepository(client: client, updates: NativeUpdateSource(client: client))
        guard case .success(let contacts) = await repo.contacts(account: "acc") else {
            Issue.record("Expected parsed contacts"); return
        }
        #expect(contacts.count == 3)
        #expect(contacts[0].requestState == "pending")
        #expect(contacts[0].requestID == "req-101")
        #expect(contacts[0].isPendingOutgoingRequest == true)
        #expect(contacts[1].requestState == "accepted")
        #expect(contacts[1].requestID == "req-102")
        #expect(contacts[1].isPendingOutgoingRequest == false)
        #expect(contacts[2].requestState == nil)
        #expect(contacts[2].requestID == nil)
        #expect(contacts[2].isPendingOutgoingRequest == false)
    }

    @Test func contactListCollapsesHistoricalFriendLinksPerPrincipalFiltersRemovedAndFailsClosedOnDuplicateLinkIDs() async {
        let mode = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "contact.list":
                switch mode.withLock({ $0 }) {
                case 0:
                    // Oldest-first friend_link_projection history:
                    // - p-readded: old removed link-1 superseded by fresh accepted link-2 -> visible with link-2
                    // - p-removed: old accepted link-3 superseded by newer removed link-4 -> excluded (no zombie)
                    // - p-inbound-stranger: inbound pending link-5 without outgoing request_state -> excluded from Contacts
                    // - p-outgoing-pending: pending link-6 with outgoing request_state:"pending" -> visible as Pending
                    return .object([
                        "contacts": .array([
                            .object(["principal_id": .string("p-readded"), "display_name": .string("Readded Old"), "link_id": .string("link-1"), "state": .string("removed")]),
                            .object(["principal_id": .string("p-removed"), "display_name": .string("Removed Peer"), "link_id": .string("link-3"), "state": .string("accepted")]),
                            .object(["principal_id": .string("p-readded"), "display_name": .string("Readded Fresh"), "link_id": .string("link-2"), "state": .string("accepted")]),
                            .object(["principal_id": .string("p-removed"), "display_name": .string("Removed Peer"), "link_id": .string("link-4"), "state": .string("removed")]),
                            .object(["principal_id": .string("p-inbound-stranger"), "display_name": .string("Stranger"), "link_id": .string("link-5"), "state": .string("pending")]),
                            .object(["principal_id": .string("p-outgoing-pending"), "display_name": .string("Outgoing"), "link_id": .string("link-6"), "state": .string("pending"), "request_state": .string("pending"), "request_id": .string("req-6")]),
                        ]),
                    ])
                case 1:
                    // Negative control A: duplicate `link_id` must fail closed with `.invalidData`.
                    return .object([
                        "contacts": .array([
                            .object(["principal_id": .string("p-1"), "link_id": .string("dup-link"), "state": .string("accepted")]),
                            .object(["principal_id": .string("p-2"), "link_id": .string("dup-link"), "state": .string("accepted")]),
                        ]),
                    ])
                default:
                    // Negative control B: duplicate unlinked `principal_id` must also fail closed with `.invalidData`.
                    return .object([
                        "contacts": .array([
                            .object(["principal_id": .string("p-unlinked")]),
                            .object(["principal_id": .string("p-unlinked")]),
                        ]),
                    ])
                }
            case "contact.requests.list":
                return .object([
                    "requests": .array([
                        .object(["request_id": .string("shared-req"), "principal_id": .string("p-a"), "display_name": .string("Inbound Pending"), "direction": .string("inbound"), "state": .string("pending")]),
                        .object(["request_id": .string("accepted-in"), "principal_id": .string("p-b"), "display_name": .string("Inbound Accepted"), "direction": .string("inbound"), "state": .string("accepted")]),
                        .object(["request_id": .string("shared-req"), "principal_id": .string("p-a"), "display_name": .string("Outbound Expired"), "direction": .string("outbound"), "state": .string("expired")]),
                    ]),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeContactsRepository(client: client, updates: NativeUpdateSource(client: client))

        guard case .success(let collapsed) = await repo.contacts(account: "acc") else {
            Issue.record("Expected multi-link contact.list to collapse cleanly without invalidData"); return
        }
        #expect(collapsed.map(\.id) == ["p-readded", "p-outgoing-pending"])
        #expect(collapsed[0].linkID == "link-2")
        #expect(collapsed[0].displayName == "Readded Fresh")
        #expect(collapsed[1].linkID == "link-6")
        #expect(collapsed[1].isPendingOutgoingRequest == true)

        // Inbound Strangers page filters out already-accepted inbound rows while allowing distinct (direction, request_id) pairs.
        guard case .success(let strangers) = await repo.requestsPage(account: "acc", direction: "inbound", cursor: nil, limit: 20),
              case .success(let sent) = await repo.requestsPage(account: "acc", direction: "outbound", cursor: nil, limit: 20) else {
            Issue.record("Expected requestsPage to decode"); return
        }
        #expect(strangers.rows.map(\.id) == ["shared-req"])
        #expect(sent.rows.map(\.id) == ["shared-req"])

        // Negative controls: malformed duplicate link_id or duplicate unlinked principal_id must fail closed.
        mode.withLock { $0 = 1 }
        #expect(await repo.contacts(account: "acc") == .failure(.invalidData))
        mode.withLock { $0 = 2 }
        #expect(await repo.contacts(account: "acc") == .failure(.invalidData))
    }

    @Test func contactDecideAndChangeMintPresenceProofOnPresenceRequiredAndFailClosedWhenStillRefused() async {
        let mintedRefs = Mutex<[String]>([])
        let proofsByCall = Mutex<[String: String?]>([:])
        let alwaysRefuseID = "req-always-refused"

        let transport = ProxyTransport { request in
            switch request.method {
            case "account.presence.note":
                let ref = request.body["reference"]?.string ?? ""
                mintedRefs.withLock { $0.append(ref) }
                return .object(["presence_proof": .string("proof-for-" + ref), "reference": .string(ref), "decision": .string("approved")])
            case "contact.accept", "contact.decline":
                let id = request.body["request_id"]?.string ?? ""
                let proof = request.body["presence_proof"]?.string
                proofsByCall.withLock { $0[request.method + ":" + id] = proof }
                if proof == nil || id == alwaysRefuseID {
                    throw CoreFailure(code: 12, effect: .refused, operationID: request.operationID?.rawValue, reasonCode: "presence_required")
                }
                return .object(["state": .string("accepted")])
            case "contact.remove", "contact.block", "contact.unblock":
                let id = request.body["link_id"]?.string ?? request.body["request_id"]?.string ?? ""
                let proof = request.body["presence_proof"]?.string
                proofsByCall.withLock { $0[request.method + ":" + id] = proof }
                if proof == nil {
                    throw CoreFailure(code: 12, effect: .refused, operationID: request.operationID?.rawValue, reasonCode: "presence_required")
                }
                return .object(["ok": .bool(true)])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeContactsRepository(client: client, updates: NativeUpdateSource(client: client))
        let peer = ContactRecord(id: "peer-1", displayName: "Peer", subtitle: "peer-1", linkID: "link-peer-1")

        func isOK(_ result: RepositoryResult<Void>) -> Bool {
            if case .success = result { return true }
            return false
        }
        #expect(isOK(await repo.decide(account: "acc", request: "req-accept-1", decision: .accept, operationID: "op-ca-1")))
        #expect(isOK(await repo.decide(account: "acc", request: "req-decline-1", decision: .decline, operationID: "op-cd-1")))
        #expect(isOK(await repo.change(account: "acc", contact: peer, change: .remove, operationID: "op-cr-1")))
        #expect(isOK(await repo.change(account: "acc", contact: peer, change: .block, operationID: "op-cb-1")))
        #expect(isOK(await repo.change(account: "acc", contact: peer, change: .unblock, operationID: "op-cu-1")))

        // Negative control: persistent `presence_required` retries once and fails closed without looping.
        if case .success = await repo.decide(account: "acc", request: alwaysRefuseID, decision: .accept, operationID: "op-ca-bad") {
            Issue.record("Expected persistent presence_required on contact.accept to fail closed")
        }

        #expect(mintedRefs.withLock { $0 } == ["req-accept-1", "req-decline-1", "link-peer-1", "link-peer-1", "link-peer-1", alwaysRefuseID])
        let recorded = proofsByCall.withLock { $0 }
        #expect(recorded["contact.accept:req-accept-1"] == "proof-for-req-accept-1")
        #expect(recorded["contact.decline:req-decline-1"] == "proof-for-req-decline-1")
        #expect(recorded["contact.remove:link-peer-1"] == "proof-for-link-peer-1")
        #expect(recorded["contact.block:link-peer-1"] == "proof-for-link-peer-1")
        #expect(recorded["contact.unblock:link-peer-1"] == "proof-for-link-peer-1")
    }

    @Test func homeProfileStaleProbesHomeNodeAndRetriesOnceForOwnCardAndContactAdd() async {
        let probedNodes = Mutex<[String]>([])
        let exportAttempts = Mutex(0)
        let addAttempts = Mutex(0)
        let usernameAddAttempts = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "contact.card.export":
                let count = exportAttempts.withLock { c -> Int in c += 1; return c }
                if count == 1 {
                    throw CoreFailure(code: 16, effect: .unknown, operationID: "op-export", reasonCode: "home_profile_stale")
                }
                return .object(["card": .string("ramflux-card:v3:fresh"), "link": .string("ramflux://contact/v3/fresh")])
            case "contact.add":
                let count = addAttempts.withLock { c -> Int in c += 1; return c }
                if count == 1 {
                    throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "home_profile_stale")
                }
                return .object(["ok": .bool(true)])
            case "username.contact.add":
                let count = usernameAddAttempts.withLock { c -> Int in c += 1; return c }
                if count == 1 {
                    throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "home_profile_stale")
                }
                return .object(["ok": .bool(true)])
            case "account.status":
                if request.accountID == "acc-status" {
                    return .object(["node_id": .string("vd2-home")])
                }
                return .object([:])
            case "node.list":
                return .object([
                    "default_node_id": .string("vd2-default"),
                    "nodes": .array([
                        .object(["node_id": .string("vd2-default"), "discovery_url": .string("https://vd2.example:8443"), "enabled": .bool(true)]),
                    ]),
                ])
            case "node.probe":
                if let nodeID = request.body["node_id"]?.string {
                    probedNodes.withLock { $0.append(nodeID) }
                }
                return .object(["ok": .bool(true)])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeContactsRepository(client: client, updates: NativeUpdateSource(client: client))

        // 1. `ownCard` resolves `node_id` from `account.status`, probes once, and retries transparently.
        let cardResult = await repo.ownCard(account: "acc-status")
        #expect(cardResult == .success(ContactCardExport(card: "ramflux-card:v3:fresh", link: "ramflux://contact/v3/fresh")))
        #expect(exportAttempts.withLock { $0 } == 2)

        // 2. `contact.add` falls back to `node.list` when `account.status` lacks `node_id`, probes once, and retries.
        if case .failure(let err) = await repo.add(account: "acc-fallback", principal: "principal-peer", operationID: "op-add-1") {
            Issue.record("Expected contact.add probe+retry to succeed, got \(err)")
        }
        #expect(addAttempts.withLock { $0 } == 2)

        // 3. `@username` `username.contact.add` also probes + retries once on `home_profile_stale`.
        if case .failure(let err) = await repo.add(account: "acc-status", principal: "@alice", operationID: "op-add-user") {
            Issue.record("Expected @username add probe+retry to succeed, got \(err)")
        }
        #expect(usernameAddAttempts.withLock { $0 } == 2)
        #expect(probedNodes.withLock { $0 } == ["vd2-home", "vd2-default", "vd2-home"])
    }

    @Test func persistentHomeProfileStaleStopsAfterSingleRetryAndNeverMapsToOutcomeUnknown() async {
        let exportAttempts = Mutex(0)
        let probeAttempts = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "contact.card.export":
                exportAttempts.withLock { $0 += 1 }
                throw CoreFailure(code: 16, effect: .unknown, operationID: "op-export-fail", reasonCode: "home_profile_stale")
            case "account.status":
                return .object(["node_id": .string("vd2-home")])
            case "node.probe":
                probeAttempts.withLock { $0 += 1 }
                return .object(["ok": .bool(true)])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeContactsRepository(client: client, updates: NativeUpdateSource(client: client))

        // Negative control: persistent `home_profile_stale` tries at most twice (1 probe + 1 retry) and maps to dedicated typed refusal.
        let result = await repo.ownCard(account: "acc")
        #expect(result == .failure(.typedRefusal("home_profile_stale")))
        #expect(result != .failure(.outcomeUnknown))
        #expect(exportAttempts.withLock { $0 } == 2)
        #expect(probeAttempts.withLock { $0 } == 1)

        // Verify dedicated localization & retryability for `home_profile_stale`, `home_profile_missing`, and `contact_request_pending` across all 6 shipped beta locales.
        let stale = AppFailure.map(CoreFailure(code: 16, effect: .unknown, operationID: "op", reasonCode: "home_profile_stale"))
        let missing = AppFailure.map(CoreFailure(code: 16, effect: .unknown, operationID: "op", reasonCode: "home_profile_missing"))
        let pendingUpper = AppFailure.map(CoreFailure(code: 16, effect: .unknown, operationID: "op", reasonCode: "ContactRequestPending"))
        let pendingLower = SendChangedEvent.failure(for: "ContactRequestPending")
        #expect(stale == .typedRefusal("home_profile_stale") && stale.canRetry == true)
        #expect(missing == .typedRefusal("home_profile_missing"))
        #expect(pendingUpper == .typedRefusal("contact_request_pending") && pendingUpper.canRetry == false)
        #expect(pendingLower == .typedRefusal("contact_request_pending"))

        for code in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let locale = Locale(identifier: code)
            let unknownTitle = AppFailure.outcomeUnknown.title(locale: locale)
            for failure in [stale, missing, pendingUpper] {
                let title = failure.title(locale: locale)
                let message = failure.message(locale: locale)
                #expect(!title.isEmpty && title != unknownTitle && !title.hasPrefix("refusal."))
                #expect(!message.isEmpty && !message.hasPrefix("refusal."))
            }
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct BurstOutboxFailureConvergenceTests {
    @Test func fiveBurstSyncContactRequestPendingTransitionsAllFiveEntriesToFailed() async {
        let sendOps = Mutex<[String]>([])
        let transport = ProxyTransport { request in
            if request.method == "conversation.send" {
                if let op = request.operationID?.rawValue { sendOps.withLock { $0.append(op) } }
                // Simulate C ABI v2 sealed completion with `effect: .unknown` and `operationID != nil`.
                throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "ContactRequestPending")
            }
            return .object([:])
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeChatRepository(client: client, updates: NativeUpdateSource(client: client), mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        for idx in 1...5 {
            let res = await repo.enqueue(account: "acc", conversation: "dm:pending", text: "\(idx)-OF-5", operationID: "op-\(idx)")
            #expect(res == .success([]))
        }

        let entries = await repo.outbox(account: "acc", conversation: "dm:pending")
        #expect(sendOps.withLock { $0 } == ["op-1", "op-2", "op-3", "op-4", "op-5"])
        #expect(entries.map(\.operationID) == ["op-1", "op-2", "op-3", "op-4", "op-5"])
        #expect(entries.allSatisfy { $0.state == .failed(.typedRefusal("contact_request_pending")) })
    }

    @Test func fiveBurstBackpressureAndDeferredStatusConvergesAllFiveEntriesToFailedAndRetriesCleanly() async throws {
        let queue = SweepEventQueue()
        let attemptsByOp = Mutex<[String: Int]>([:])
        let contactAccepted = Mutex(false)
        let replayedFailedOps = Mutex<Set<String>>([])

        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "conversation.send":
                let op = request.operationID?.rawValue ?? ""
                let count = attemptsByOp.withLock { map -> Int in
                    let next = (map[op] ?? 0) + 1
                    map[op] = next
                    return next
                }
                // Simulate Core's ledger replaying cached `delivery_state: "failed"` when an old async-failed operation_id is reused.
                if replayedFailedOps.withLock({ $0.contains(op) }) {
                    return .object([
                        "conversation_id": .string("dm:burst"),
                        "delivery_state": .string("failed"),
                        "message_id": .null,
                        "client_message_id": .string("cmi-\(op)"),
                        "error_code": .string("ContactRequestPending"),
                    ])
                }
                if contactAccepted.withLock({ $0 }) {
                    return .object([
                        "conversation_id": .string("dm:burst"),
                        "delivery_state": .string("submitted"),
                        "message_id": .string("wire-\(op)"),
                    ])
                }
                // Simulate `4-OF-5` hitting transient `account_command_backpressure` on first pass (forcing `4` and `5` into `.queued` backoff).
                if op == "op-4", count == 1 {
                    throw CoreFailure(code: 16, effect: .unknown, operationID: op, reasonCode: "account_command_backpressure")
                }
                replayedFailedOps.withLock { _ = $0.insert(op) }
                return .object([
                    "conversation_id": .string("dm:burst"),
                    "delivery_state": .string("pending"),
                    "message_id": .null,
                    "client_message_id": .string("cmi-\(op)"),
                    "reason": .string("submitting"),
                ])
            case "conversation.send.status":
                let op = request.body["operation_id"]?.string ?? ""
                if replayedFailedOps.withLock({ $0.contains(op) }) {
                    // Verbatim Core `conversation_send_status.rs` failed shape (`delivered: false`, no `error_code`).
                    return .object([
                        "phase": .string("failed"),
                        "delivered": .bool(false),
                        "message_id": .null,
                        "cancelled": .bool(false),
                        "attachments": .array([]),
                    ])
                }
                return .object(["phase": .string("delivering"), "delivered": .null])
            default:
                return .object([:])
            }
        }

        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")
        await repo.queue.setRetryDelays([.milliseconds(15), .milliseconds(25)])
        await repo.queue.setPendingStatusDelays([.milliseconds(20), .milliseconds(40)])

        let obs = await repo.observe(account: "acc")
        var obsIter = obs.stream.makeAsyncIterator()
        _ = await obsIter.next()
        let progressStream = await repo.sendProgress(account: "acc", conversation: "dm:burst")
        let endCount = Mutex(0)
        let progressTask = Task {
            for await item in progressStream where item.isEnd {
                endCount.withLock { $0 += 1 }
            }
        }

        for idx in 1...5 {
            _ = await repo.enqueue(account: "acc", conversation: "dm:burst", text: "\(idx)-OF-5", operationID: "op-\(idx)")
        }

        // Emit `conversation.send.changed` ONLY for `1..3`, simulating deferred journal notifications for `4..5`!
        for idx in 1...3 {
            queue.push([
                .object([
                    "kind": .string("event"),
                    "method": .string("conversation.send.changed"),
                    "sdk_api": .string("stream"),
                    "seq": .number(Double(idx)),
                    "body": .object([
                        "operation_id": .string("op-\(idx)"),
                        "client_message_id": .string("cmi-op-\(idx)"),
                        "conversation_id": .string("dm:burst"),
                        "delivery_state": .string("failed"),
                        "error_code": .string("ContactRequestPending"),
                    ]),
                ]),
            ])
        }

        // Wait for background retry of `4..5` + pending status reconciliation of `4..5` to converge all 5 to `.failed`.
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let snap = await repo.outbox(account: "acc", conversation: "dm:burst")
            if snap.count == 5, snap.allSatisfy({ if case .failed = $0.state { return true }; return false }) {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let failedBurst = await repo.outbox(account: "acc", conversation: "dm:burst")
        #expect(failedBurst.map(\.operationID) == ["op-1", "op-2", "op-3", "op-4", "op-5"])
        #expect(Array(failedBurst.prefix(3)).allSatisfy { $0.state == .failed(.typedRefusal("contact_request_pending")) })
        #expect(Array(failedBurst.suffix(2)).allSatisfy { $0.state == .failed(.unavailableResource("chat.send.deliveryFailed")) })
        #expect(endCount.withLock { $0 } >= 5)

        // Negative control on manual retry BEFORE contact accepts: Core replays cached `failed` on `op-1`,
        // outbox mints 1 fresh key in place, and the fresh key deterministically converges to `.failed` via status reconciliation without duplicate bubbles!
        let stillBlocked = await repo.retryOutbox(account: "acc", conversation: "dm:burst", operationID: "op-1")
        #expect(stillBlocked.isEmpty)
        let retrySettleDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < retrySettleDeadline {
            let snap = await repo.outbox(account: "acc", conversation: "dm:burst")
            if let first = snap.first, case .failed = first.state { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let afterBlockedRetry = await repo.outbox(account: "acc", conversation: "dm:burst")
        #expect(afterBlockedRetry.count == 5)
        let mintedFirstOp = try #require(afterBlockedRetry.first?.operationID)
        #expect(mintedFirstOp != "op-1")
        #expect(afterBlockedRetry.first?.text == "1-OF-5")
        if case .failed = afterBlockedRetry.first?.state {} else {
            Issue.record("Expected blocked retry to converge to .failed, got \(String(describing: afterBlockedRetry.first?.state))")
        }

        // Positive control on manual retry AFTER contact accepts: Core replays cached `failed` on `mintedFirstOp`,
        // outbox mints a fresh key in place and delivers cleanly with zero duplicate entries!
        contactAccepted.withLock { $0 = true }
        let delivered = await repo.retryOutbox(account: "acc", conversation: "dm:burst", operationID: mintedFirstOp)
        #expect(delivered.count == 1 && delivered.first?.state == .submitted)
        let remainingAfterRetry = await repo.outbox(account: "acc", conversation: "dm:burst")
        #expect(remainingAfterRetry.map(\.text) == ["2-OF-5", "3-OF-5", "4-OF-5", "5-OF-5"])

        progressTask.cancel()
        await obs.stop()
    }

    @Test func fiveBurstSynchronousValidationRefusalFailsDeterministicallyWhileAmbiguousEffectPreservesQueue() async throws {
        let mode = Mutex(0) // 0 = ValidationFailed (reason == statusName), 1 = unknown_principal, 2 = ambiguous code 10 timeout
        let transport = ProxyTransport { request in
            switch request.method {
            case "conversation.send":
                let op = request.operationID?.rawValue
                switch mode.withLock({ $0 }) {
                case 0:
                    throw CoreFailure(
                        code: 1,
                        effect: .unknown,
                        operationID: op,
                        statusName: "ValidationFailed",
                        reason: "ValidationFailed"
                    )
                case 1:
                    throw CoreFailure(
                        code: 1,
                        effect: .unknown,
                        operationID: op,
                        statusName: "ValidationFailed",
                        reason: "unknown_principal"
                    )
                default:
                    throw CoreFailure(
                        code: 10,
                        effect: .unknown,
                        operationID: op,
                        statusName: "Timeout",
                        reason: "Timeout"
                    )
                }
            default:
                return .object([:])
            }
        }

        // Negative control first: ambiguous transport/vault `effect: .unknown` with `operationID` MUST remain `.outcomeUnknown`!
        #expect(
            AppFailure.map(
                CoreFailure(code: 10, effect: .unknown, operationID: "op-timeout", statusName: "Timeout", reason: "Timeout")
            ) == .outcomeUnknown
        )
        #expect(
            AppFailure.map(
                CoreFailure(code: 1, effect: .unknown, operationID: "op-vault", reasonCode: "vault_permission", statusName: "ValidationFailed")
            ) == .outcomeUnknown
        )

        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let repo = NativeChatRepository(client: client, updates: updates, mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")

        // Positive case A: 5-burst hitting synchronous `code: 1, effect: .unknown, statusName == reason == "ValidationFailed"`
        // converges all 5/5 entries to `.failed(.invalidInput)` immediately without stalling at `.queued`!
        for idx in 1...5 {
            _ = await repo.enqueue(account: "acc", conversation: "dm:stale-principal", text: "V-\(idx)", operationID: "op-v-\(idx)")
        }
        let deadlineA = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadlineA {
            let snap = await repo.outbox(account: "acc", conversation: "dm:stale-principal")
            if snap.count == 5, snap.allSatisfy({ if case .failed = $0.state { return true }; return false }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let snapA = await repo.outbox(account: "acc", conversation: "dm:stale-principal")
        #expect(snapA.count == 5)
        #expect(snapA.allSatisfy { $0.state == .failed(.invalidInput) })

        // Positive case B: `unknown_principal` maps to `.typedRefusal("target_not_found")` across a burst!
        mode.withLock { $0 = 1 }
        for idx in 1...3 {
            _ = await repo.enqueue(account: "acc", conversation: "dm:unknown-peer", text: "U-\(idx)", operationID: "op-u-\(idx)")
        }
        let deadlineB = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadlineB {
            let snap = await repo.outbox(account: "acc", conversation: "dm:unknown-peer")
            if snap.count == 3, snap.allSatisfy({ if case .failed = $0.state { return true }; return false }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let snapB = await repo.outbox(account: "acc", conversation: "dm:unknown-peer")
        #expect(snapB.count == 3)
        #expect(snapB.allSatisfy { $0.state == .failed(.typedRefusal("target_not_found")) })
    }
}

@Suite(.timeLimit(.minutes(1))) struct PresenceProofAndTaskRefreshTests {
    @Test func presenceRequiredMintsProofAndRetriesOnceAcrossTasksCardsAndAgents() async {
        let recordedNotes = Mutex<[String]>([])
        let recordedProofs = Mutex<[String: String?]>([:])
        let failAlwaysRef = "ap-always-refused"

        let pendingApproval: JSONValue = .object([
            "approval_id": .string("ap-shell-1"),
            "server_id": .string("ramflux-prx-bridge"),
            "tool_name": .string("shell"),
            "capability": .string("shell"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
        ])
        let alwaysRefusedApproval: JSONValue = .object([
            "approval_id": .string(failAlwaysRef),
            "server_id": .string("ramflux-prx-bridge"),
            "tool_name": .string("shell"),
            "capability": .string("shell"),
            "confirmation_mode": .string("explicit"),
            "expires_at": .number(1_900_000_000),
            "status": .string("pending"),
        ])

        let transport = ProxyTransport { request in
            switch request.method {
            case "grant.list":
                return .object(["grants": .array([]), "approvals": .array([pendingApproval, alwaysRefusedApproval])])
            case "account.presence.note":
                let ref = request.body["reference"]?.string ?? ""
                recordedNotes.withLock { $0.append(ref) }
                return .object(["presence_proof": .string("proof-for-" + ref), "reference": .string(ref), "decision": .string("approved")])
            case "grant.approve":
                let id = request.body["approval_id"]?.string ?? ""
                let proof = request.body["presence_proof"]?.string
                recordedProofs.withLock { $0["grant.approve:" + id] = proof }
                if proof == nil || id == failAlwaysRef {
                    throw CoreFailure(code: 1, effect: .refused, operationID: request.operationID?.rawValue, reasonCode: "presence_required")
                }
                return .object(["status": .string("approved")])
            case "grant.deny":
                let id = request.body["approval_id"]?.string ?? ""
                recordedProofs.withLock { $0["grant.deny:" + id] = request.body["presence_proof"]?.string }
                return .object(["status": .string("denied")])
            case "task.get":
                return .object([
                    "task_id": .string("task-auth-1"),
                    "conversation_id": .string("dm:agent"),
                    "version": .unsigned(1),
                    "title": .string("Deploy"),
                    "state": .string("proposed"),
                    "requester": .null,
                    "assignee": .string("agent"),
                    "steps": .array([.object(["id": .string("s1"), "title": .string("Run"), "state": .string("proposed"), "needs_me": .null])]),
                    "pending_resolution": .null,
                ])
            case "task.accept":
                let id = request.body["task_id"]?.string ?? ""
                let proof = request.body["presence_proof"]?.string
                recordedProofs.withLock { $0["task.accept:" + id] = proof }
                if proof == nil {
                    throw CoreFailure(code: 1, effect: .refused, operationID: request.operationID?.rawValue, reasonCode: "presence_required")
                }
                return .object(["task_id": .string(id), "accepted": .bool(true), "pending": .bool(false)])
            case "task.resolve":
                return .object(["ok": .bool(true)])
            case "agent.approval.decide":
                let id = request.body["approval_id"]?.string ?? ""
                let decision = request.body["decision"]?.string ?? ""
                let proof = request.body["presence_proof"]?.string
                recordedProofs.withLock { $0["agent.approval.decide:" + id + ":" + decision] = proof }
                if decision == "approved", proof == nil {
                    throw CoreFailure(code: 1, effect: .refused, reasonCode: "presence_required")
                }
                return .object(["approval_id": .string(id), "decision": .string(decision)])
            default:
                return .object([:])
            }
        }

        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let tasksRepo = NativeTasksRepository(client: client, updates: updates)
        let cardsRepo = NativeCardsRepository(client: client, updates: updates)
        let agentsRepo = NativeAgentsRepository(client: client, updates: updates)

        // 1. `TasksRepository.decideApproval` (Authority `grant.approve`)
        guard case .success(let perms) = await tasksRepo.permissions(account: "acc"),
              case .approval(let shellApproval)? = perms.first else {
            Issue.record("Missing shell approval"); return
        }
        if case .failure(let err) = await tasksRepo.decideApproval(account: "acc", approval: shellApproval, approve: true, operationID: "op-ga-1") {
            Issue.record("Expected grant.approve with presence_proof to succeed, got \(err)")
        }

        // Negative control 1a: `grant.deny` never calls `account.presence.note`.
        if case .failure(let err) = await tasksRepo.decideApproval(account: "acc", approval: shellApproval, approve: false, operationID: "op-gd-1") {
            Issue.record("Expected grant.deny to succeed, got \(err)")
        }

        // Negative control 1b: if retry with `presence_proof` is still refused, fails closed after 1 proof mint (no loop).
        guard case .approval(let badApproval)? = perms.last else { Issue.record("Missing second approval"); return }
        if case .success = await tasksRepo.decideApproval(account: "acc", approval: badApproval, approve: true, operationID: "op-ga-bad") {
            Issue.record("Expected persistent presence_required refusal to fail closed")
        }

        // 2. `TasksRepository.mutate` (`task.accept`)
        guard case .success(let taskDetail) = await tasksRepo.detail(account: "acc", conversation: "dm:agent", task: "task-auth-1") else {
            Issue.record("Missing task detail"); return
        }
        let acceptAttempt = PendingTaskMutation(arguments: TaskMutationArguments(task: taskDetail, kind: .accept), operationID: "op-ta-1")
        #expect(await tasksRepo.mutate(account: "acc", attempt: acceptAttempt) == .success(TaskMutationOutcome(taskID: "task-auth-1", pending: false)))

        // 3. `CardsRepository.finishApproval` (`outcome == "confirm"`)
        if case .failure(let err) = await cardsRepo.finishApproval(account: "acc", outcome: "confirm", requestRef: "ap-card-1", taskResolve: .object(["task_id": .string("task-auth-1")])) {
            Issue.record("Expected finishApproval confirm to succeed, got \(err)")
        }

        // 4. `AgentsRepository.decideApproval` (`approved: true` vs negative control `approved: false`)
        guard case .success = await agentsRepo.decideApproval(account: "acc", approvalID: "ag-ap-1", approved: true) else {
            Issue.record("Expected agent.approval.decide approved to succeed with presence_proof"); return
        }
        guard case .success = await agentsRepo.decideApproval(account: "acc", approvalID: "ag-ap-2", approved: false) else {
            Issue.record("Expected agent.approval.decide denied to succeed without presence_proof"); return
        }

        #expect(recordedNotes.withLock { $0 } == ["ap-shell-1", failAlwaysRef, "task-auth-1", "ap-card-1", "ag-ap-1"])
        let proofs = recordedProofs.withLock { $0 }
        #expect(proofs["grant.approve:ap-shell-1"] == "proof-for-ap-shell-1")
        #expect(proofs.keys.contains("grant.deny:ap-shell-1") && proofs["grant.deny:ap-shell-1"] == Optional<String?>.some(nil))
        #expect(proofs["task.accept:task-auth-1"] == "proof-for-task-auth-1")
        #expect(proofs["grant.approve:ap-card-1"] == "proof-for-ap-card-1")
        #expect(proofs["agent.approval.decide:ag-ap-1:approved"] == "proof-for-ag-ap-1")
        #expect(proofs.keys.contains("agent.approval.decide:ag-ap-2:denied") && proofs["agent.approval.decide:ag-ap-2:denied"] == Optional<String?>.some(nil))
    }

    @Test func taskChangedAndApprovalEventsWakeObserversAndRefreshResidentHostSlotCards() async throws {
        let queue = SweepEventQueue()
        let updatedSessions = Mutex<[UInt64]>([])

        @Sendable func cardBatchJSON(result: String, session: UInt64, signedVersion: UInt64, treeVersion: UInt64, previousVersion: UInt64, withApprovalSlot: Bool, slotLabel: String) -> JSONValue {
            let slotArray: [JSONValue] = withApprovalSlot ? [
                .object([
                    "id": .string("slot-ap-1"),
                    "key": .string("root"),
                    "kind": .string("approval"),
                    "request_id": .string("req-1"),
                    "label": .string(slotLabel),
                    "token": .object([
                        "session": .unsigned(session),
                        "signedVersion": .unsigned(signedVersion),
                        "editSeq": .unsigned(0),
                        "treeVersion": .unsigned(treeVersion),
                        "key": .string("root"),
                    ]),
                ]),
            ] : []
            return .object([
                "result": .string(result),
                "session": .unsigned(session),
                "render_allowed": .bool(true),
                "fallback_text": .string("card"),
                "batch": .object([
                    "schema": .string(CardMutationBatch.schema),
                    "session": .unsigned(session),
                    "previous_version": .unsigned(previousVersion),
                    "version": .unsigned(treeVersion),
                    "signed_version": .unsigned(signedVersion),
                    "signed_hash": .string("hash-v1"),
                    "edit_seq": .unsigned(0),
                    "locale": .string("en"),
                    "format_locale": .string("en"),
                    "direction": .string("ltr"),
                    "mutations": .array(previousVersion == 0 ? [
                        .object([
                            "op": .string("upsert"),
                            "parent": .null,
                            "index": .unsigned(0),
                            "node": .object([
                                "key": .string("root"),
                                "component_id": .string("c-root"),
                                "parent_key": .null,
                                "children": .array([]),
                                "kind": .string("column"),
                                "scope": .string("card"),
                                "attrs": .object(["title": .string(slotLabel)]),
                            ]),
                        ]),
                    ] : []),
                    "host_slots": .array(slotArray),
                ]),
            ])
        }

        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "card.session.open":
                let ref = request.body["surface_ref"]?.string ?? ""
                if ref == "surf-approval" {
                    return cardBatchJSON(result: "opened", session: 11, signedVersion: 1, treeVersion: 1, previousVersion: 0, withApprovalSlot: true, slotLabel: "pending")
                }
                return cardBatchJSON(result: "opened", session: 22, signedVersion: 1, treeVersion: 1, previousVersion: 0, withApprovalSlot: false, slotLabel: "static")
            case "card.session.update":
                let session = CardJSON.uint(request.body["session"]) ?? 0
                updatedSessions.withLock { $0.append(session) }
                return cardBatchJSON(result: "updated", session: session, signedVersion: 1, treeVersion: 2, previousVersion: 1, withApprovalSlot: false, slotLabel: "resolved")
            default:
                return .object([:])
            }
        }

        let client = RamfluxClient(transport: transport)
        let updates = NativeUpdateSource(client: client)
        let tasksRepo = NativeTasksRepository(client: client, updates: updates)
        let agentsRepo = NativeAgentsRepository(client: client, updates: updates)
        let cardsRepo = NativeCardsRepository(client: client, updates: updates)

        let tasksObs = await tasksRepo.observe(account: "acc")
        let agentsObs = await agentsRepo.observe(account: "acc")
        var tasksIter = tasksObs.stream.makeAsyncIterator()
        var agentsIter = agentsObs.stream.makeAsyncIterator()
        #expect(await tasksIter.next() == .invalidated)
        #expect(await agentsIter.next() == .invalidated)

        // Verify `"mcp.approval.resolved"` and `"agent.approval"` classify as `.tasks` and wake both `TasksRepository` & `AgentsRepository`.
        #expect(NativeUpdateSource.classify(.object(["method": .string("mcp.approval.resolved")])) == .tasks)
        #expect(NativeUpdateSource.classify(.object(["method": .string("agent.approval")])) == .tasks)

        queue.push([
            .object(["kind": .string("event"), "method": .string("agent.approval"), "sdk_api": .string("stream"), "seq": .number(1), "body": .object([:])]),
        ])
        #expect(await tasksIter.next() == .invalidated)
        #expect(await agentsIter.next() == .invalidated)

        // Open one resident approval card (with `hostSlots`) and one resident static card (no `hostSlots`), both at `signedVersion == 1`.
        let approvalSurface = CardSurface(surfaceRef: "surf-approval", conversationID: "dm:agent", messageID: "m-1", authorPrincipalID: "p-agent", version: 1, closed: false, outOfSync: false)
        let staticSurface = CardSurface(surfaceRef: "surf-static", conversationID: "dm:agent", messageID: "m-2", authorPrincipalID: "p-agent", version: 1, closed: false, outOfSync: false)
        guard case .success(let openedApproval) = await cardsRepo.open(account: "acc", surface: approvalSurface, locale: "en", dark: false),
              case .success(let openedStatic) = await cardsRepo.open(account: "acc", surface: staticSurface, locale: "en", dark: false) else {
            Issue.record("Expected both cards to open"); return
        }
        #expect(openedApproval.tree?.hostSlots.count == 1)
        #expect(openedStatic.tree?.hostSlots.isEmpty == true)

        // Refreshing at unchanged `version: 1` updates ONLY `surf-approval` (session 11) and skips `surf-static` (session 22)!
        guard case .success(let refreshedApproval) = await cardsRepo.refresh(account: "acc", surface: approvalSurface, locale: "en", dark: false),
              case .success = await cardsRepo.refresh(account: "acc", surface: staticSurface, locale: "en", dark: false) else {
            Issue.record("Expected card refresh calls to succeed"); return
        }
        #expect(updatedSessions.withLock { $0 } == [11])
        #expect(refreshedApproval.tree?.hostSlots.isEmpty == true)

        await tasksObs.stop()
        await agentsObs.stop()
    }
}

@Suite(.timeLimit(.minutes(1))) struct HiddenPeerReadMarkAndMlsRevisionTests {
    @Test func messagePageExtractsHiddenPeerTaskAndSurfaceReadMarksAndRejectsOwnOrTombstonedRows() throws {
        let pageBody: JSONValue = .object([
            "schema": .string("ramflux.message.read_model.v1"),
            "conversation_id": .string("dm:agent"),
            "snapshot_sequence": .unsigned(42),
            "messages": .array([
                // Own trailing `task` row (negative control: `is_own: true` must NOT become peer read mark)
                .object([
                    "id": .string("task-own-new"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("task"),
                    "state": .string("content"),
                    "is_own": .bool(true),
                    "hlc_ms": .number(5000),
                ]),
                // Tombstoned peer `surface` row (negative control: tombstoned must NOT become peer read mark)
                .object([
                    "id": .string("surf-peer-deleted"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("surface"),
                    "state": .string("tombstone"),
                    "is_own": .bool(false),
                    "hlc_ms": .number(4000),
                ]),
                // Live peer `task` row (positive: highest valid incoming hidden mark)
                .object([
                    "id": .string("task-peer-live"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("task"),
                    "state": .string("content"),
                    "is_own": .bool(false),
                    "hlc_ms": .number(3000),
                    "hlc_logical": .number(2),
                ]),
                // Older live peer `surface` row
                .object([
                    "id": .string("surf-peer-older"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("surface"),
                    "state": .string("content"),
                    "is_own": .bool(false),
                    "hlc_ms": .number(2000),
                ]),
            ]),
        ])
        let page = try MessagePage.page(body: pageBody, conversation: "dm:agent")
        #expect(page.records.isEmpty)
        #expect(page.hiddenPeerReadMark == PeerReadMark(id: "task-peer-live", order: MessageOrder(milliseconds: 3000, logical: 2, sequence: "")))

        // Change batch where a live peer `task` row is superseded by a tombstone for the same id in the same batch -> nil!
        let batchTombstoned: JSONValue = .object([
            "schema": .string("ramflux.message.read_model.v1"),
            "conversation_id": .string("dm:agent"),
            "next_after": .unsigned(44),
            "more": .bool(false),
            "changes": .array([
                .object([
                    "id": .string("task-1"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("task"),
                    "state": .string("content"),
                    "is_own": .bool(false),
                    "hlc_ms": .number(3500),
                ]),
                .object([
                    "id": .string("task-1"),
                    "conversation_id": .string("dm:agent"),
                    "kind": .string("task"),
                    "state": .string("tombstone"),
                    "is_own": .bool(false),
                    "hlc_ms": .number(3500),
                ]),
            ]),
        ])
        let parsedTombstoned = try MessagePage.changes(body: batchTombstoned, conversation: "dm:agent")
        #expect(parsedTombstoned.hiddenPeerReadMark == nil)
    }

    @Test func mlsLivePostDefaultsRevisionToOneAndSupportsConsecutiveLiveEditsWithoutHistoryReload() async throws {
        // 1. Live `group.event` `"post"` omitting `revision` defaults to `revision = 1` and `editedAt = nil`.
        let omittedRevEvent = MlsGroupParsing.event(.object([
            "kind": .string("post"),
            "group_id": .string("grp-rev"),
            "post": .object([
                "log_seq": .number(1),
                "appended_at": .number(1_800_000_000_000),
                "kind": .string("text"),
                "post_id": .string("pid-1"),
                "author": .object(["anchor": .string("anchor-me"), "display": .string("Me"), "ai_flag": .bool(false), "is_me": .bool(true)]),
                "text": .string("Unedited hello"),
                "state": .string("visible"),
            ]),
        ]))
        guard case .post(_, _, _, let parsedPost) = omittedRevEvent else {
            Issue.record("Expected parsed live post event"); return
        }
        #expect(parsedPost.revision == 1)
        #expect(parsedPost.editedAt == nil)

        // 2. Live `"post_edited"` omitting `revision` defaults to `revision = 2` (never `1`).
        let omittedEditRevEvent = MlsGroupParsing.event(.object([
            "kind": .string("post_edited"),
            "group_id": .string("grp-rev"),
            "body": .object([
                "post_id": .string("pid-1"),
                "text": .string("Edited hello"),
                "edited_at": .number(1_800_000_005_000),
                "log_seq": .number(2),
            ]),
        ]))
        guard case .postEdited(_, _, _, _, let editRevision, let editStamp, _) = omittedEditRevEvent else {
            Issue.record("Expected parsed post_edited event"); return
        }
        #expect(editRevision == 2)
        #expect(editStamp == 1_800_000_005_000)

        // 3. Immediate consecutive live edits right after `group.send` without reloading `group.history`:
        // first edit sends `expected_revision == 1` (-> revision 2), second edit sends `expected_revision == 2` (-> revision 3).
        let expectedRevisions = Mutex<[Int]>([])
        let historyLoads = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "group.info":
                return .object([
                    "group_id": .string("grp-rev"),
                    "name": .string("Rev Group"),
                    "tier": .number(1000),
                    "members": .number(2),
                    "my_role": .string("owner"),
                    "last_log_seq": .number(0),
                    "last_activity_at": .number(1_800_000_000_000),
                ])
            case "group.history":
                historyLoads.withLock { $0 += 1 }
                return .object(["posts": .array([]), "floor_log_seq": .number(0), "last_log_seq": .number(0), "more": .bool(false)])
            case "group.send":
                return .object(["post_id": .string("pid-live"), "state": .string("sent"), "params": .object(["log_seq": .number(1)])])
            case "group.message.edit":
                let rev = Int(clamping: MlsGroupParsing.int(request.body["expected_revision"]) ?? -1)
                expectedRevisions.withLock { $0.append(rev) }
                let nextRev = rev + 1
                return .object([
                    "post_id": .string("pid-live"),
                    "state": .string("edited"),
                    "revision": .number(Double(nextRev)),
                    "edited_at": .number(Double(1_800_000_010_000 + nextRev)),
                    "log_seq": .number(Double(nextRev)),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeMlsGroupRepository(client: client, updates: NativeUpdateSource(client: client))
        let session = MlsGroupSession(account: "acc", repository: repo)
        await session.open("grp-rev")
        #expect(historyLoads.withLock { $0 } == 1)

        _ = await session.send("grp-rev", text: "First draft")
        let sentPost = try #require(await session.timelineSnapshot("grp-rev").entries.compactMap { entry -> MlsPost? in
            if case .post(let row) = entry { return row.post }
            return nil
        }.first)
        #expect(sentPost.postID == "pid-live")
        #expect(sentPost.revision == 1)
        #expect(sentPost.editedAt == nil)

        guard case .success = await session.editPost("grp-rev", postID: "pid-live", text: "Second draft") else {
            Issue.record("First live edit failed"); return
        }
        guard case .success = await session.editPost("grp-rev", postID: "pid-live", text: "Third draft") else {
            Issue.record("Second consecutive live edit failed"); return
        }
        #expect(expectedRevisions.withLock { $0 } == [1, 2])
        #expect(historyLoads.withLock { $0 } == 1)
        let finalPost = try #require(await session.timelineSnapshot("grp-rev").entries.compactMap { entry -> MlsPost? in
            if case .post(let row) = entry { return row.post }
            return nil
        }.first)
        #expect(finalPost.body == .text("Third draft"))
        #expect(finalPost.revision == 3)
        #expect(finalPost.editedAt != nil)
    }

    @Test("Outbox pending-status schedule covers 12s and 25s multi-device flight window and DM reactions parse mine/is_me")
    func extendedPendingStatusScheduleAndDmReactionMineFlags() async throws {
        let defaultDelays = await ChatOutbox().configuredPendingStatusDelays
        #expect(
            defaultDelays == [.milliseconds(750), .seconds(2), .seconds(5), .seconds(12), .seconds(25)],
            "default pendingStatusDelays must cover 12s and 25s multi-device refusal windows"
        )

        // Verify a 5-pass schedule catches a failure that only flips from "delivering" to "failed"
        // on the 4th status poll (where a 3-pass schedule would stop early and leave the send pending).
        let queue = SweepEventQueue()
        let statusPolls = Mutex(0)
        let transport = ProxyTransport(onSubscribe: { _ in queue }) { request in
            switch request.method {
            case "conversation.send":
                let op = request.operationID?.rawValue ?? "op-tail"
                return .object([
                    "conversation_id": .string("dm:multi-dev"),
                    "delivery_state": .string("pending"),
                    "message_id": .null,
                    "client_message_id": .string("cmi-\(op)"),
                    "reason": .string("submitting"),
                ])
            case "conversation.send.status":
                let pollNum = statusPolls.withLock { $0 += 1; return $0 }
                if pollNum < 4 {
                    return .object(["phase": .string("delivering"), "delivered": .null])
                }
                return .object([
                    "phase": .string("failed"),
                    "delivered": .bool(false),
                    "message_id": .null,
                    "cancelled": .bool(false),
                    "error_code": .string("ContactRequestPending"),
                    "attachments": .array([]),
                ])
            case "message.read":
                return .object([
                    "schema": .string("ramflux.message.read_model.v1"),
                    "conversation_id": .string("dm:multi-dev"),
                    "messages": .array([
                        .object([
                            "id": .string("m-rx-1"),
                            "conversation_id": .string("dm:multi-dev"),
                            "kind": .string("message"),
                            "state": .string("content"),
                            "is_own": .bool(false),
                            "text": .string("Reaction target"),
                            "hlc_ms": .number(1_710_000_000_000),
                            "author": .object(["device_id": .string("peer-dev")]),
                            "reactions": .array([
                                .object(["token": .string("👍"), "count": .number(2), "mine": .bool(true)]),
                                .object(["token": .string("🔥"), "count": .number(1), "is_me": .bool(true)]),
                                .object(["token": .string("❤️"), "count": .number(1), "mine": .bool(false)]),
                            ]),
                        ]),
                    ]),
                ])
            default:
                return .object([:])
            }
        }
        let client = RamfluxClient(transport: transport)
        let repo = NativeChatRepository(client: client, updates: NativeUpdateSource(client: client), mediaRoot: nil, pause: { _ in })
        await repo.media.openAccount("acc")
        await repo.queue.setPendingStatusDelays([
            .milliseconds(10),
            .milliseconds(15),
            .milliseconds(20),
            .milliseconds(25),
            .milliseconds(30),
        ])

        guard case .success(let page) = await repo.messages(account: "acc", conversation: "dm:multi-dev", before: nil) else {
            Issue.record("message.read failed"); return
        }
        let rxRow = try #require(page.records.first)
        #expect(rxRow.reactions == [
            MessageReaction(token: "👍", count: 2, mine: true),
            MessageReaction(token: "🔥", count: 1, mine: true),
            MessageReaction(token: "❤️", count: 1, mine: false),
        ])

        _ = await repo.enqueue(account: "acc", conversation: "dm:multi-dev", text: "Tail refusal", operationID: "op-tail-4")
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let snap = await repo.outbox(account: "acc", conversation: "dm:multi-dev")
            if let entry = snap.first, case .failed = entry.state { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let settled = await repo.outbox(account: "acc", conversation: "dm:multi-dev")
        #expect(settled.count == 1)
        #expect(statusPolls.withLock { $0 } >= 4)
        if let first = settled.first {
            if case .failed = first.state {} else {
                Issue.record("Expected 4th-pass status poll to transition entry to .failed, got \(first.state)")
            }
        }
        queue.cancel()
    }
}
