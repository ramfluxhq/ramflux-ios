// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private final class CapturedCode: Sendable { let value = Mutex<String?>(nil) }

@Suite(.timeLimit(.minutes(1))) struct PairingRepositoryTests {
    static let operation = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    static let token: JSONValue = .object([
        "version": .number(2), "schema": .string("ramflux.pairing.InviteToken.v2"), "recipient_token": .string("rt"),
        "invitation": .object(["signature": .string("sig"), "body": .object(["request_id": .string(operation), "expires_at": .number(1_900_000_300), "capabilities": .array([.string("message"), .string("sync")]), "node_key": .string("nk")])]),
    ])
    static func update(_ phase: String, extra: [String: JSONValue] = [:]) -> JSONValue {
        var value: [String: JSONValue] = ["schema": .string("ramflux.pairing.Update.v2"), "version": .number(2), "operation_id": .string(operation), "generation": .number(1),
            "phase": .string(phase), "expires_at": .number(1_900_000_300), "transcript_hash": .null, "emoji_indices": .null, "peer_ref": .null, "peer_name": .null,
            "capabilities": .array([.string("message"), .string("register"), .string("sync")]), "lease_not_before": .number(1_900_000_000), "lease_expires_at": .number(1_902_592_000),
            "proposal_hash": .null, "record_hash": .null, "result": .null, "cleanup": .string("none")]
        for (key, item) in extra { value[key] = item }
        return .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2), "outcome": .object(["tag": .string("update"), "value": .object(value)])])
    }
    static let peer: [String: JSONValue] = ["transcript_hash": .string("TH"), "peer_name": .string("Desk ‮evil"), "peer_ref": .object(["account_anchor": .string("acc"), "device_id": .string("DEV2"), "device_epoch": .number(1)])]

    @Test func beginSendsTheReferenceBodyAndKeepsOnlyTheCanonicalToken() async throws {
        let transport = ProxyTransport { request in
            #expect(request.method == "device.pair.begin")
            return .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2), "outcome": .object(["tag": .string("begin"), "value": .object([
                "schema": .string("ramflux.pairing.BeginResult.v2"), "version": .number(2), "operation_id": .string(Self.operation), "generation": .number(3),
                "expires_at": .number(1_900_000_300), "invite_token": Self.token])])])
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport), now: { Date(timeIntervalSince1970: 1_900_000_000) })
        guard case .success(let invitation) = await repository.begin(account: "a", deviceName: "  Office Mac ", operationID: "op-1") else { Issue.record("begin failed"); return }
        let body = try #require(transport.calls.withLock { $0.last?.body })
        #expect(body["display_name"] == .string("Office Mac"))
        #expect(body["device_label"] == .string("iPhone") && body["platform"] == .string("ios"))
        #expect(body["capabilities"] == .array([.string("call"), .string("group"), .string("message"), .string("register"), .string("sync")]))
        #expect(body["lease_not_before"] == .unsigned(1_900_000_000) && body["lease_expires_at"] == .unsigned(1_902_592_000))
        #expect(body["rendezvous_qr"] == nil)
        #expect(invitation.operation == PairingOperation(id: Self.operation, generation: 3))
        #expect(invitation.expiresAt == Date(timeIntervalSince1970: 1_900_000_300))
        let canonical = invitation.withToken { String(decoding: $0, as: UTF8.self) }
        #expect(canonical == #"{"invitation":{"body":{"capabilities":["message","sync"],"expires_at":1900000300,"node_key":"nk","request_id":"\#(Self.operation)"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#)
        #expect("\(invitation)" == "PairingInvitation")
        invitation.erase()
        #expect(invitation.isErased && invitation.withToken { _ in true } == nil)
    }
    @Test func beginRefusesBadNamesLocallyAndMapsTypedErrors() async {
        let transport = ProxyTransport { _ in .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2), "outcome": .object(["tag": .string("error"), "error": .object(["code": .string("PrimaryRequired")])])]) }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        for name in ["", "   ", String(repeating: "x", count: 129), "a\u{202E}b", "tab\u{7}"] {
            guard case .failure(.pairing(.deviceName)) = await repository.begin(account: "a", deviceName: name, operationID: "op") else { Issue.record("accepted \(name.debugDescription)"); return }
        }
        #expect(transport.calls.withLock { $0.isEmpty })
        guard case .failure(.pairing(.primaryRequired)) = await repository.begin(account: "a", deviceName: "Mac", operationID: "op") else { Issue.record("typed error lost"); return }
    }
    @Test func beginRefusesATokenBoundToAnotherOperation() async {
        let transport = ProxyTransport { _ in .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2), "outcome": .object(["tag": .string("begin"), "value": .object([
            "operation_id": .string("OTHER"), "generation": .number(1), "expires_at": .number(1), "invite_token": Self.token])])]) }
        guard case .failure(.invalidData) = await NativePairingRepository(client: RamfluxClient(transport: transport)).begin(account: "a", deviceName: "Mac", operationID: "op") else { Issue.record("mismatched token accepted"); return }
    }
    @Test func statusMapsPhasesPeerFactsAndSymbols() async throws {
        let transport = ProxyTransport { _ in Self.update("sas_pending", extra: Self.peer.merging(["emoji_indices": .array((0..<7).map { .number(Double($0 * 9)) })]) { $1 }) }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        guard case .success(let progress) = await repository.status(account: "a", operation: PairingOperation(id: Self.operation, generation: 1)) else { Issue.record("status failed"); return }
        #expect(progress.phase == .sasPending && progress.canCompare && !progress.canApprove)
        #expect(progress.emoji == [0, 9, 18, 27, 36, 45, 54] && progress.peerDeviceID == "DEV2" && progress.peerName == "Desk ‮evil")
        #expect(progress.leaseExpiresAt == Date(timeIntervalSince1970: 1_902_592_000))
        let request = try #require(transport.calls.withLock { $0.last })
        #expect(request.method == "device.pair.status" && request.body["schema"] == .string("ramflux.pairing.StatusRequest.v2") && request.body["generation"] == .unsigned(1))
    }
    @Test func positiveConfirmationRechecksTheTranscript() async {
        let calls = ProxyTransport { request in
            if request.method == "device.pair.status" { return Self.update("sas_pending", extra: Self.peer.merging(["transcript_hash": .string("CHANGED"), "emoji_indices": .array((0..<7).map { _ in .number(1) })]) { $1 }) }
            return Self.update("mutually_confirmed", extra: Self.peer)
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: calls))
        let shown = PairingProgress(operation: PairingOperation(id: Self.operation, generation: 1), phase: .sasPending, expiresAt: .distantFuture, transcriptHash: "TH", emoji: Array(repeating: 1, count: 7), peerDeviceID: "DEV2", peerName: "Desk")
        guard case .failure(.pairing(.comparisonChanged)) = await repository.confirm(account: "a", shown: shown, matches: true, operationID: "c1") else { Issue.record("changed transcript confirmed"); return }
        #expect(!calls.calls.withLock { $0.contains { $0.method == "device.pair.confirm" } })
        guard case .success = await repository.confirm(account: "a", shown: shown, matches: false, operationID: "c2") else { Issue.record("mismatch report failed"); return }
        let confirm = calls.calls.withLock { $0.last }
        #expect(confirm?.method == "device.pair.confirm" && confirm?.body["match"] == .bool(false) && confirm?.body["transcript_hash"] == .string("TH"))
    }
    @Test func approvalCarriesTheReviewedHashesOnly() async throws {
        let transport = ProxyTransport { request in
            if request.method == "device.pair.status" {
                return Self.update("proposal_pending", extra: Self.peer.merging(["proposal_hash": .string("PH")]) { $1 })
            }
            return Self.update("prepared", extra: Self.peer.merging(["proposal_hash": .string("PH")]) { $1 })
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        let unready = PairingProgress(operation: PairingOperation(id: Self.operation, generation: 1), phase: .mutuallyConfirmed, expiresAt: .distantFuture, transcriptHash: "TH")
        guard case .failure(.invalidInput) = await repository.approve(account: "a", reviewed: unready, approved: true, operationID: "x") else { Issue.record("approved without a proposal"); return }
        let reviewed = PairingProgress(operation: PairingOperation(id: Self.operation, generation: 1), phase: .proposalPending, expiresAt: .distantFuture, transcriptHash: "TH", peerDeviceID: "DEV2", peerName: "Desk", proposalHash: "PH")
        guard case .success(let after) = await repository.approve(account: "a", reviewed: reviewed, approved: true, operationID: "ap") else { Issue.record("approve failed"); return }
        #expect(after.phase == .prepared)
        let request = try #require(transport.calls.withLock { $0.last })
        #expect(request.method == "device.pair.approve" && request.body["proposal_hash"] == .string("PH") && request.body["approved"] == .bool(true) && request.operationID?.rawValue == "ap")

        let changed = ProxyTransport { _ in Self.update("proposal_pending", extra: Self.peer.merging(["proposal_hash": .string("OTHER")]) { $1 }) }
        guard case .failure(.pairing(.comparisonChanged)) = await NativePairingRepository(client: RamfluxClient(transport: changed)).approve(account: "a", reviewed: reviewed, approved: true, operationID: "ap2") else {
            Issue.record("changed proposal hash approved"); return
        }
        #expect(!changed.calls.withLock { $0.contains { $0.method == "device.pair.approve" } })
    }
    @Test func terminalResultsAndCancel() async {
        let transport = ProxyTransport { _ in Self.update("expired", extra: ["result": .string("Expired")]) }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        guard case .success(let progress) = await repository.cancel(account: "a", operation: PairingOperation(id: Self.operation, generation: 1), operationID: "cx") else { Issue.record("cancel failed"); return }
        #expect(progress.phase.isTerminal && progress.result == "Expired")
        #expect(transport.calls.withLock { $0.last?.method } == "device.pair.cancel")
    }
    @Test func canonicalReaderRefusesFractionsAndDuplicateKeys() throws {
        for source in [#"{"a":1.5}"#, #"{"a":1,"a":2}"#, #"{"a":"x"#] {
            var bytes = Array(source.utf8)
            let refused = bytes.withUnsafeMutableBufferPointer { buffer -> Bool in
                let reader = SealedPairingFrame.Reader(bytes: UnsafeBufferPointer(buffer))
                var out: [UInt8] = []
                do { try reader.canonical(try reader.value(at: 0), into: &out); return false } catch { return true }
            }
            #expect(refused, "accepted \(source)")
        }
    }
    @Test func joinInputParsesLinkCodeAndRawJSONAndRejectsExpiredOrMalformed() throws {
        let canonical = #"{"invitation":{"body":{"capabilities":["message","sync"],"expires_at":1900000300,"node_key":"nk","request_id":"\#(Self.operation)"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        let base64url = Data(canonical.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        guard case .success(let fromCode) = PairingJoinInput.parse("ramflux-pair-v2:" + base64url, now: now) else { Issue.record("link code rejected"); return }
        #expect("\(fromCode)" == "PairingJoinInput")
        #expect(fromCode.expiresAt == Date(timeIntervalSince1970: 1_900_000_300))
        let taken = try #require(fromCode.takeToken())
        let text = try taken.consume { String(decoding: $0, as: UTF8.self) }
        #expect(text == canonical)
        #expect(fromCode.takeToken() == nil)

        guard case .success(let fromJSON) = PairingJoinInput.parse(canonical, now: now) else { Issue.record("raw json rejected"); return }
        fromJSON.erase()
        #expect(fromJSON.takeToken() == nil)

        guard case .failure(.expired) = PairingJoinInput.parse(canonical, now: Date(timeIntervalSince1970: 1_900_000_301)) else { Issue.record("expired token accepted"); return }
        for bad in ["", "not-a-code", "ramflux-pair-v2:!!!", #"{"schema":"other"}"#] {
            guard case .failure(.invalidInput) = PairingJoinInput.parse(bad, now: now) else { Issue.record("accepted bad input \(bad)"); return }
        }
    }
    @Test func joinSendsCanonicalBodyAndSuppliesSetupAccountCode() async throws {
        let canonical = #"{"invitation":{"body":{"capabilities":["message","sync"],"expires_at":1900000300,"node_key":"nk","request_id":"\#(Self.operation)"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        guard case .success(let invitation) = PairingJoinInput.parse(canonical, now: Date(timeIntervalSince1970: 1_900_000_000)) else { Issue.record("parse failed"); return }
        let capturedCode = CapturedCode()
        let transport = ProxyTransport(onAttendedSecret: { request, credentials in
            #expect(request.request.method == "device.pair.join")
            #expect(request.request.accountID == "acct-join-test")
            #expect(request.request.body["schema"] == .string("ramflux.pairing.Join.v2"))
            #expect(request.request.body["version"] == .number(2))
            #expect(request.request.body["display_name"] == .string("My iPhone"))
            let sema = DispatchSemaphore(value: 0)
            Task.detached {
                if let secret = await credentials(.setup) {
                    let value = try? secret.consume { String(decoding: $0, as: UTF8.self) }
                    capturedCode.value.withLock { $0 = value }
                }
                sema.signal()
            }
            _ = sema.wait(timeout: .now() + 2)
            return Self.update("sas_pending", extra: Self.peer.merging(["emoji_indices": .array((0..<7).map { .number(Double($0)) })]) { $1 })
        }) { _ in Self.update("sas_pending") }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        let submission = SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)
        guard case .success(let progress) = await repository.join(account: "acct-join-test", invitation: invitation, submission: submission, deviceName: "  My iPhone ", operationID: "op-join") else {
            Issue.record("join failed"); return
        }
        #expect(progress.phase == .sasPending && progress.canCompare)
        #expect(capturedCode.value.withLock { $0 } == "482915")
        #expect(invitation.takeToken() == nil)
        #expect(submission.takeAccountCode() == nil)
    }
    @Test func joinRecoversFromOutcomeUnknownByPollingStatus() async throws {
        let canonical = #"{"invitation":{"body":{"capabilities":["message","sync"],"expires_at":1900000300,"node_key":"nk","request_id":"\#(Self.operation)"},"signature":"sig"},"recipient_token":"rt","schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        guard case .success(let invitation) = PairingJoinInput.parse(canonical, now: Date(timeIntervalSince1970: 1_900_000_000)) else { Issue.record("parse failed"); return }
        #expect(invitation.requestID == Self.operation)
        let statusAttempts = Mutex(0)
        let transport = ProxyTransport(onAttendedSecret: { request, _ in
            throw CoreFailure(code: 10, effect: .unknown, operationID: request.request.operationID?.rawValue)
        }) { request in
            #expect(request.method == "device.pair.status")
            #expect(request.body["operation_id"] == .string(Self.operation))
            #expect(request.body["generation"] == .unsigned(1))
            let n = statusAttempts.withLock { count -> Int in count += 1; return count }
            if n == 1 {
                return .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2),
                                "outcome": .object(["tag": .string("error"), "error": .object(["code": .string("NotFound")])])])
            }
            return Self.update("sas_pending", extra: Self.peer.merging(["emoji_indices": .array((0..<7).map { .number(Double($0)) })]) { $1 })
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        let submission = SensitiveSubmission(values: ["passphrase": "482915", "passphraseRepeat": "482915"], accountCode: .new)
        guard case .success(let progress) = await repository.join(account: "acct-join-recover", invitation: invitation, submission: submission, deviceName: "My iPhone", operationID: "op-join") else {
            Issue.record("join recovery failed"); return
        }
        #expect(progress.phase == .sasPending && progress.canCompare)
        #expect(statusAttempts.withLock { $0 } == 2)
    }

    private static func makeRendezvousQR(json: String, prefix: String = PairingRendezvousQR.prefix, padded: Bool = false) -> String {
        var encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        if !padded {
            encoded = encoded.replacingOccurrences(of: "=", with: "")
        }
        return prefix + encoded
    }

    static let sampleRendezvousJSON = #"{"exp":1765872000,"jpk":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE","nk":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI","o":"https://node.ramflux.org","rid":"AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM","v":2}"#

    @Test func beginSerializesRendezvousQROnlyWhenProvidedAndRejectsInvalidLocally() async throws {
        let validQR = Self.makeRendezvousQR(json: Self.sampleRendezvousJSON)
        let transport = ProxyTransport { request in
            #expect(request.method == "device.pair.begin")
            return .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2), "outcome": .object(["tag": .string("begin"), "value": .object([
                "schema": .string("ramflux.pairing.BeginResult.v2"), "version": .number(2), "operation_id": .string(Self.operation), "generation": .number(1),
                "expires_at": .number(1_900_000_300), "invite_token": Self.token])])])
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport), now: { Date(timeIntervalSince1970: 1_900_000_000) })

        guard case .failure(.pairing(.invalidRendezvousQR)) = await repository.begin(account: "a", deviceName: "iPhone", operationID: "op-bad", rendezvousQR: "ramflux-card:not-pairing") else {
            Issue.record("invalid rendezvous QR was not rejected locally"); return
        }
        #expect(transport.calls.withLock { $0.isEmpty })

        guard case .success(let invitation) = await repository.begin(account: "a", deviceName: "iPhone", operationID: "op-qr", rendezvousQR: "  \(validQR)\n") else {
            Issue.record("begin with rendezvous QR failed"); return
        }
        invitation.erase()
        let body = try #require(transport.calls.withLock { $0.last?.body })
        #expect(body["rendezvous_qr"] == .string(validQR))
        #expect(body["display_name"] == .string("iPhone"))
    }

    @Test func rendezvousQRValidatorAcceptsValidAndRejectsMalformedOrWrongPrefix() throws {
        let validQR = Self.makeRendezvousQR(json: Self.sampleRendezvousJSON)
        let parsed = try #require(PairingRendezvousQR.parse(" \n\t\(validQR)  "))
        #expect(parsed.rawPayload == validQR)
        #expect(parsed.origin == "https://node.ramflux.org")
        #expect(parsed.expiresAt == Date(timeIntervalSince1970: 1_765_872_000))
        // Never leak the raw payload into logs or string interpolation.
        #expect("\(parsed)" == "PairingRendezvousQR")
        #expect(String(reflecting: parsed) == "PairingRendezvousQR")
        #expect(!parsed.description.contains(validQR))

        // Tolerate ramflux://pair-qr wrapper when carrying a valid payload.
        let wrapped = try #require(PairingRendezvousQR.parse("ramflux://pair-qr?qr=\(validQR)"))
        #expect(wrapped.rawPayload == validQR)

        let invalidSamples: [String] = [
            "",
            "   ",
            "ramflux-pair-qr-v2:",
            "ramflux-pair-v2:" + validQR.dropFirst(PairingRendezvousQR.prefix.count),
            "ramflux-card:abc123",
            "https://node.ramflux.org",
            Self.makeRendezvousQR(json: Self.sampleRendezvousJSON + " ", padded: true),
            validQR + "=",
            "ramflux-pair-qr-v2:not+valid/base64",
            "ramflux-pair-qr-v2:!!!",
            Self.makeRendezvousQR(json: "not json"),
            Self.makeRendezvousQR(json: Self.sampleRendezvousJSON + " trailing"),
            // Wrong version
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":1}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":true}"#),
            // Missing required fields
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","nk":"AgI","rid":"AwM","v":2}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","v":2}"#),
            Self.makeRendezvousQR(json: #"{"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            // Extra unknown field (closed schema)
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"extra":1,"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            // Zero expiry or empty fields
            Self.makeRendezvousQR(json: #"{"exp":0,"jpk":"AQE","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"","nk":"AgI","o":"https://node.ramflux.org","rid":"AwM","v":2}"#),
            Self.makeRendezvousQR(json: #"{"exp":1765872000,"jpk":"AQE","nk":"AgI","o":"","rid":"AwM","v":2}"#),
        ]
        for sample in invalidSamples {
            #expect(PairingRendezvousQR.parse(sample) == nil, "unexpectedly accepted invalid rendezvous QR")
        }
    }

    @Test func nodeMismatchMapsToTypedPairingIssueAndLocalizedCopy() async {
        #expect(PairingIssue.sdk("NodeMismatch") == .nodeMismatch)
        let byReason = CoreFailure(code: 16, effect: .refused, reasonCode: "NodeMismatch")
        #expect(NativePairingRepository.failure(byReason) == .pairing(.nodeMismatch))
        let byMessage = CoreFailure(code: 16, effect: .refused, response: .object(["error": .object(["message": .string("pairing NodeMismatch")])]))
        #expect(NativePairingRepository.failure(byMessage) == .pairing(.nodeMismatch))

        let transport = ProxyTransport { _ in
            .object(["schema": .string("ramflux.pairing.LocalResult.v2"), "version": .number(2),
                     "outcome": .object(["tag": .string("error"), "error": .object(["code": .string("NodeMismatch")])])])
        }
        let repository = NativePairingRepository(client: RamfluxClient(transport: transport))
        let validQR = Self.makeRendezvousQR(json: Self.sampleRendezvousJSON)
        guard case .failure(.pairing(.nodeMismatch)) = await repository.begin(account: "a", deviceName: "iPhone", operationID: "op-nm", rendezvousQR: validQR) else {
            Issue.record("NodeMismatch outcome not mapped"); return
        }

        for localeID in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let text = AppFailure.pairing(.nodeMismatch).message(locale: Locale(identifier: localeID))
            #expect(!text.isEmpty && text != "pairing.failure.NodeMismatch", "missing NodeMismatch copy for \(localeID)")
        }
    }

    private static func secretBytes(_ json: String) throws -> SecretBytes {
        let bytes = Array(json.utf8)
        return try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
    }

    @Test func sealedCoreFailuresMapPairingTokensInsteadOfOutcomeUnknown() async throws {
        // 1. Direct reasonCode extracted by CRamflux on sealed CoreFailure (effect: .unknown, operationID != nil, response: nil).
        let reasonCases: [(Int32, String, AppFailure)] = [
            (28, "Busy", .pairing(.busy)),
            (28, "NodeMismatch", .pairing(.nodeMismatch)),
            (29, "Expired", .pairing(.expired)),
            (9, "ResumeRequired", .offline),
            (28, "UntrustedPeer", .nodeKeyMismatch),
            (28, "credential_input_refused", .pairing(.credentialInputRefused)),
        ]
        for (code, token, expected) in reasonCases {
            let sealed = try Self.secretBytes(#"{"code":\#(code),"reason_code":"\#(token)","response":{"error":{"code":"\#(token)","reason_code":"\#(token)"}}}"#)
            let failure = CoreFailure(code: code, effect: .unknown, operationID: "op-sealed", reasonCode: token, response: nil, sealedResponse: sealed)
            #expect(NativePairingRepository.failure(failure) == expected, "token \(token) should map to \(expected)")
            sealed.erase()
        }

        // 2. Fallback extraction from sealedResponse when reasonCode is nil and response is nil.
        let sealedFrameCases: [(Int32, String, AppFailure)] = [
            (28, #"{"code":28,"response":{"kind":"error","error":{"code":"Busy"}}}"#, .pairing(.busy)),
            (28, #"{"code":28,"response":{"kind":"error","error":{"code":"NodeMismatch"}}}"#, .pairing(.nodeMismatch)),
            (29, #"{"code":29,"reason_code":"Expired"}"#, .pairing(.expired)),
            (9, #"{"code":9,"response":{"kind":"error","error":{"code":"PairingCode","details":{"pairing":"ResumeRequired"}}}}"#, .offline),
            (28, #"{"code":28,"response":{"kind":"error","error":{"code":"PairingCode","details":{"pairing":"UntrustedPeer"}}}}"#, .nodeKeyMismatch),
            (28, #"{"code":28,"response":{"kind":"error","error":{"message":"pairing credential_input_refused"}}}"#, .pairing(.credentialInputRefused)),
        ]
        for (code, json, expected) in sealedFrameCases {
            let sealed = try Self.secretBytes(json)
            let failure = CoreFailure(code: code, effect: .unknown, operationID: "op-sealed-fallback", reasonCode: nil, response: nil, sealedResponse: sealed)
            #expect(NativePairingRepository.failure(failure) == expected, "sealed frame should map to \(expected)")
            #expect(throws: BridgeError.secretConsumed) { try sealed.consume { _ in () } }
        }

        // 3. Unknown peer-controlled sealed error still maps to .outcomeUnknown without leaking, and consumes/erases secret bytes.
        let unknownSealed = try Self.secretBytes(#"{"code":16,"response":{"error":{"code":"UnknownPeerError","message":"secret-peer-prose"}}}"#)
        let unknownFailure = CoreFailure(code: 16, effect: .unknown, operationID: "op-unknown", reasonCode: nil, response: nil, sealedResponse: unknownSealed)
        #expect(NativePairingRepository.failure(unknownFailure) == .outcomeUnknown)
        #expect(throws: BridgeError.secretConsumed) { try unknownSealed.consume { _ in () } }

        // 4. Sealed AccountCodeIssue throttle wait (`unlock_retry_later`) keeps sealedResponse intact for AppFailure.map to read `retry_after_ms`.
        let throttleSealed = try Self.secretBytes(#"{"code":15,"reason_code":"unlock_retry_later","response":{"error":{"reason_code":"unlock_retry_later","retry_after_ms":12000}}}"#)
        let throttleFailure = CoreFailure(code: 15, effect: .unknown, operationID: "op-throttle", reasonCode: "unlock_retry_later", response: nil, sealedResponse: throttleSealed)
        if case .accountCodeWait(let seconds, _) = NativePairingRepository.failure(throttleFailure) {
            #expect(seconds == 12)
        } else {
            Issue.record("expected .accountCodeWait preserving retry_after_ms from sealedResponse")
        }

        // 5. End-to-end repository.begin with rendezvousQR throwing sealed CoreFailure surfaces .pairing(.nodeMismatch) and .offline cleanly.
        let validQR = Self.makeRendezvousQR(json: Self.sampleRendezvousJSON)
        let mismatchTransport = ProxyTransport { _ in
            throw CoreFailure(code: 28, effect: .unknown, operationID: "op-nm", reasonCode: "NodeMismatch", response: nil, sealedResponse: try Self.secretBytes(#"{"code":28,"reason_code":"NodeMismatch"}"#))
        }
        let mismatchRepo = NativePairingRepository(client: RamfluxClient(transport: mismatchTransport))
        guard case .failure(.pairing(.nodeMismatch)) = await mismatchRepo.begin(account: "a", deviceName: "iPhone", operationID: "op-nm", rendezvousQR: validQR) else {
            Issue.record("sealed NodeMismatch on begin was swallowed"); return
        }

        let resumeTransport = ProxyTransport { _ in
            throw CoreFailure(code: 9, effect: .unknown, operationID: "op-resume", reasonCode: "ResumeRequired", response: nil, sealedResponse: try Self.secretBytes(#"{"code":9,"reason_code":"ResumeRequired"}"#))
        }
        let resumeRepo = NativePairingRepository(client: RamfluxClient(transport: resumeTransport))
        guard case .failure(.offline) = await resumeRepo.begin(account: "a", deviceName: "iPhone", operationID: "op-resume", rendezvousQR: validQR) else {
            Issue.record("sealed ResumeRequired on begin was swallowed"); return
        }

        // 6. Both .offline (ResumeRequired) and .nodeKeyMismatch (UntrustedPeer) are retryable and localized across all 6 shipped locales.
        #expect(AppFailure.offline.canRetry)
        #expect(AppFailure.nodeKeyMismatch.canRetry)
        for localeID in ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"] {
            let locale = Locale(identifier: localeID)
            let offlineMessage = AppFailure.offline.message(locale: locale)
            let untrustedMessage = AppFailure.nodeKeyMismatch.message(locale: locale)
            #expect(!offlineMessage.isEmpty && offlineMessage != "failure.offline.message")
            #expect(!untrustedMessage.isEmpty && untrustedMessage != "onboarding.nodeKeyMismatch")
        }
    }
}
