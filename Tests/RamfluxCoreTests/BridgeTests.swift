// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import Security
import Synchronization
import CABIFixture
@testable import RamfluxCore

@Suite(.serialized, .timeLimit(.minutes(1)))
struct BridgeTests {
    private func context(mutation: Bool = false) throws -> RequestContext {
        RequestContext(accountID: "account", operationID: mutation ? try OperationID("stable-operation") : nil,
                       deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 5_000)
    }
    private func open() async throws -> (NativeCore, RamfluxClient) {
        let core = try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        let client = RamfluxClient(transport: core); try await client.start(); return (core, client)
    }
    private func secret(_ text: String) throws -> SecretBytes {
        try Array(text.utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
    }
    private func frame(_ secret: SecretBytes) throws -> JSONValue {
        try secret.consume { bytes in
            let value = try JSONValue.decode(Data(bytes))
            return value["response"] ?? value
        }
    }
    private func requestBytes() -> Data {
        var bytes = [CChar](repeating: 0, count: CoreLimits.frameBytes)
        let count = rf_fixture_copy_request(&bytes, bytes.count)
        return bytes.withUnsafeBytes { Data($0.prefix(count)) }
    }
    private func awaitFixture(_ condition: @Sendable () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(1)
        while !condition(), Date() < deadline { await Task.yield() }
        try #require(condition(), "Fixture did not reach its semantic barrier")
    }
    @Test func negotiatedPolicyMustExactlyMatchPinnedFlagsAndInventory() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/sdk-method-policy.json")
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let original = try #require(manifest["methods"] as? [[String: Any]])
        for kind in 0..<10 {
            rf_fixture_reset()
            var rows = original
            switch kind {
            case 0: rows[0]["secret_input"] = !(rows[0]["secret_input"] as? Bool ?? false)
            case 1: rows[0]["secret_output"] = !(rows[0]["secret_output"] as? Bool ?? false)
            case 2: rows[0]["show_once"] = !(rows[0]["show_once"] as? Bool ?? false)
            case 3: rows[0]["capability"] = "wrong"
            // Drop a callable row; the bridge compares the callable inventory, and the pinned policy ends with a denied one.
            case 4: if let last = rows.lastIndex(where: { $0["bridge_allowed"] as? Bool == true }) { rows.remove(at: last) }
            case 5: rows.append(original[0])
            case 6: rows[0].removeValue(forKey: "secret_output")
            case 7: rows[0]["key_export"] = !(rows[0]["key_export"] as? Bool ?? false)
            case 8: manifest["policy_version"] = 1
            default:
                if let index = rows.firstIndex(where: { $0["name"] as? String == "daemon.stop" }) { rows[index]["bridge_allowed"] = true }
                else { rows.append(["name": "daemon.stop", "bridge_allowed": true, "capability": "daemon", "key_export": false, "secret_input": true, "secret_output": false, "show_once": false]) }
            }
            manifest["methods"] = rows
            if kind != 8 { manifest["policy_version"] = 2 }
            let json = try JSONSerialization.data(withJSONObject: manifest)
            rf_fixture_set_policy(String(decoding: json, as: UTF8.self))
            #expect(throws: BridgeError.incompatibleABI) { try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) }
            #expect(rf_fixture_opens() == 0)
        }
        rf_fixture_reset(); rf_fixture_set_policy("{}")
        #expect(throws: BridgeError.incompatibleABI) { try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) }
        #expect(SDKOperation(rawValue: "daemon.stop") == nil)
        #expect(SDKOperation.conversationEdit.requiresKeyExport == false)
    }
    @Test func conversationActionsRoundTripThroughTheRealAbi() async throws {
        rf_fixture_reset()
        let (_, client) = try await open()
        let proxy = SDKProxy(client: client)
        let ctx = try context(mutation: true)
        let cases: [(String, JSONValue)] = [
            ("conversation.send", .object(["conversation_id": .string("c"), "text": .string("Hello")])),
            ("conversation.reply", .object(["conversation_id": .string("c"), "message_id": .string("m"), "text": .string("Reply")])),
            ("conversation.edit", .object(["conversation_id": .string("c"), "message_id": .string("m"), "text": .string("Edited")])),
            ("conversation.react", .object(["conversation_id": .string("c"), "message_id": .string("m"), "token": .string("👍"), "remove": .bool(true)])),
            ("conversation.delete", .object(["conversation_id": .string("c"), "message_id": .string("m"), "scope": .string("everyone")])),
        ]
        for (method, body) in cases {
            let secret: SecretBytes
            switch method {
            case "conversation.send": secret = try await proxy.conversationSend(context: ctx, body: body)
            case "conversation.reply": secret = try await proxy.conversationReply(context: ctx, body: body)
            case "conversation.edit": secret = try await proxy.conversationEdit(context: ctx, body: body)
            case "conversation.react": secret = try await proxy.conversationReact(context: ctx, body: body)
            default: secret = try await proxy.conversationDelete(context: ctx, body: body)
            }
            secret.erase()
            let request = try JSONValue.decode(requestBytes())
            #expect(request["method"] == .string(method))
            #expect(request["body"] == body)
            #expect(request["operation_id"] == .string("stable-operation"))
        }
        rf_fixture_set_terminal(#"{"code":1,"response":{"kind":"error","method":"conversation.edit","error":{"code":"edit_conflict","message":"diagnostic prose"},"body":{"code":7,"name":"edit_conflict","message":"diagnostic prose"}}}"#)
        do { _ = try await proxy.conversationEdit(context: ctx, body: .object(["conversation_id": .string("c"), "message_id": .string("m"), "text": .string("Edited")])); Issue.record("Expected typed refusal") }
        catch let failure as CoreFailure {
            #expect(failure.typedName == "edit_conflict")
            #expect(failure.effect == .unknown)
            #expect(!String(describing: failure).contains("diagnostic prose"))
            failure.sealedResponse?.erase()
        }
        try await client.close()
    }
    @Test func subscriptionSlotRemainsFencedUntilCloseAcknowledged() async throws {
        rf_fixture_reset(); let (core, client) = try await open()
        let filter = try SubscriptionFilter(topics: ["message"])
        let subscription = try await client.events(filter)
        rf_fixture_set_release_busy(2)
        rf_fixture_set_ack_pending(1)
        let stop = Task { await subscription.stop() }
        try await awaitFixture { rf_fixture_ack_polls() > 0 }
        #expect(throws: BridgeError.invalidInput) { try core.resetEvents() }
        #expect(throws: BridgeError.invalidInput) { try core.subscribe(filter) }
        rf_fixture_set_ack_pending(0)
        await stop.value
        try core.resetEvents()
        let next = try await client.events(filter)
        await next.stop(); try await client.close()
    }
    private func runOnWorkerThread(_ work: @escaping @Sendable () throws -> Void) -> Task<Void, any Error> {
        Task {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue(label: "org.ramflux.test.bridge-worker").async {
                    continuation.resume(with: Result { try work() })
                }
            }
        }
    }
    @Test func blockingOpenAndCloseDoNotHoldStateMutex() async throws {
        rf_fixture_reset()
        let core = try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        rf_fixture_set_block_open(1)
        let opening = runOnWorkerThread { try core.start() }
        try await awaitFixture { rf_fixture_io_entered() == 1 }
        #expect(throws: BridgeError.closed) { try core.currentHandle() }
        #expect(throws: BridgeError.closed) { try core.start() }
        #expect(rf_fixture_io_waiting() == 1)
        rf_fixture_unblock_io(); try await opening.value
        let queue = try core.subscribe(SubscriptionFilter(topics: ["message"]))
        rf_fixture_set_block_close(1)
        let closing = runOnWorkerThread { try core.close() }
        try await awaitFixture { rf_fixture_closes() > 0 }
        queue.cancel()
        #expect(throws: BridgeError.closed) { try core.currentHandle() }
        #expect(throws: BridgeError.lockStillHeld) { try core.close() }
        #expect(rf_fixture_io_waiting() == 1)
        rf_fixture_unblock_io(); try await closing.value
        try core.start(); try core.close()
    }
    @Test func terminalShutdownErrorIsReportedAndHandleReleasedForReopen() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let lifecycle = PhoneLifecycle(client: client, dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        try await lifecycle.foreground()
        rf_fixture_set_close_code(8)
        do { try await lifecycle.close(); Issue.record("Expected terminal shutdown failure") }
        catch let failure as CoreFailure { #expect(failure.rawCode == 8); #expect(failure.writerReleaseConfirmed) }
        #expect(rf_fixture_client_releases() == 1)
        #expect(await lifecycle.state == .stopped)
        rf_fixture_set_close_code(0)
        try await lifecycle.foreground(); try await lifecycle.close()
        #expect(rf_fixture_opens() == 2)
    }
    @Test func nativeRequestPreservesIdentityAndReleasesBuffers() async throws {
        rf_fixture_reset()
        let (_, client) = try await open()
        let response = try frame(await SDKProxy(client: client).accountList(context: context()))
        #expect(response["kind"] == .string("response"))
        let request = try JSONValue.decode(requestBytes())
        #expect(request["account_id"] == .string("account"))
        #expect(request["method"] == .string("account.list"))
        #expect(rf_fixture_submissions() == 1)
        #expect(rf_fixture_releases() == 1)
        #expect(rf_fixture_live_buffers() == 0)
        try await client.close()
    }
    @Test func cancellationAfterSubmissionRetainsUnknownEffectAndOperationID() async throws {
        rf_fixture_reset(); rf_fixture_set_pending(1)
        let (_, client) = try await open()
        let request = try CoreRequest(method: "account.unlock", sdkAPI: "account", operationID: OperationID("stable-operation"),
            deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 5_000)
        let task = Task { try await client.executeSecretRequestResponse(SecretRequest(request: request, fields: [:])) }
        // Semantic barrier: wait for observed C submission, with a fixed wall-clock deadline.
        let deadline = ContinuousClock.now + .seconds(2)
        while rf_fixture_submissions() == 0 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(rf_fixture_submissions() == 1)
        task.cancel()
        do { _ = try await task.value; Issue.record("Cancelled waiter unexpectedly succeeded") }
        catch let failure as CoreFailure {
            #expect(failure.effect == .unknown)
            #expect(failure.operationID == "stable-operation")
        }
        #expect(rf_fixture_submissions() == 1)
        #expect(rf_fixture_cancellations() >= 1)
        #expect(rf_fixture_releases() == 1)
        try await client.close()
    }
    @Test func longSecretRequestsStayPendingWithoutHoldingAWorker() async throws {
        rf_fixture_reset(); rf_fixture_set_hold("conversation.send")
        let (_, client) = try await open()
        let proxy = SDKProxy(client: client)
        func send(_ index: Int) throws -> Task<SecretBytes, any Error> {
            let context = RequestContext(accountID: "account", operationID: try OperationID("upload-\(index)"),
                                         deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 30_000)
            return Task { try await proxy.performLongSecretRequestResponse(.conversationSend, context: context, body: .object(["conversation_id": .string("c")]), secrets: [:]) }
        }
        // Twice as many pending uploads (paused or slow) as the bridge has workers.
        let uploads = try (0..<8).map(send)
        try await awaitFixture { rf_fixture_held() == 8 }
        // Every ordinary call is answered while all of them are still pending.
        for _ in 0..<12 { #expect(try frame(await proxy.accountList(context: context()))["kind"] == .string("response")) }
        #expect(rf_fixture_submissions() == 20)
        #expect(rf_fixture_releases() == 12)
        // A cancelled upload ends with an unknown effect and gives its operation back.
        uploads[0].cancel()
        do { _ = try await uploads[0].value; Issue.record("Cancelled upload unexpectedly succeeded") }
        catch let failure as CoreFailure { #expect(failure.rawCode == 25); #expect(failure.effect == .unknown); #expect(failure.operationID == "upload-0") }
        #expect(rf_fixture_cancellations() >= 1)
        rf_fixture_release_holds()
        for upload in uploads.dropFirst() { #expect(try frame(await upload.value)["kind"] == .string("response")) }
        #expect(rf_fixture_releases() == 20)
        #expect(rf_fixture_live_buffers() == 0)
        try await client.close()
    }
    @Test func preCancelledHandleProvesNoSubmission() async throws {
        rf_fixture_reset(); let (core, client) = try await open()
        let cancellation = try core.newCancellation(); cancellation.cancel()
        let request = try CoreRequest(method: "account.list", sdkAPI: "account",
            deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 5_000)
        #expect(throws: CoreFailure.self) { try core.executeSecretResponse(request, cancellation: cancellation) }
        #expect(rf_fixture_submissions() == 0)
        try await client.close()
    }
    @Test func secretRequestEscapesAndConsumesItsInputs() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let passphrase = try secret("a\"b\\c\n")
        _ = try await SDKProxy(client: client).accountUnlock(context: context(mutation: true), secrets: ["passphrase": .text(passphrase)])
        let decoded = try JSONValue.decode(requestBytes())
        #expect(decoded["body"]?["passphrase"] == .string("a\"b\\c\n"))
        #expect(throws: BridgeError.secretConsumed) { try passphrase.consume { _ in () } }
        #expect(String(describing: passphrase) == "SecretBytes")
        try await client.close()
    }
    @Test func sealedNativeCompletionExtractsOnlyAllowlistedVaultRefusals() async throws {
        for reason in ["vault_permission", "vault_locked", "vault_missing", "vault_corrupt", "vault_busy", "vault_primary_unavailable"] {
            rf_fixture_reset()
            let terminal = "{\"code\":16,\"response\":{\"error\":{\"reason_code\":\"\(reason)\",\"message\":\"private-test-text\"}}}"
            rf_fixture_set_terminal(terminal)
            let (_, client) = try await open()
            do { _ = try await SDKProxy(client: client).accountList(context: context()); Issue.record("Expected sealed native refusal") }
            catch let failure as CoreFailure {
                #expect(failure.rawCode == 16); #expect(failure.reasonCode == reason)
                #expect(failure.response == nil); #expect(failure.sealedResponse != nil)
                #expect(!String(describing: failure).contains("private-test-text"))
                failure.sealedResponse?.erase()
            }
            #expect(rf_fixture_live_buffers() == 0)
            try await client.close()
        }
    }
    @Test func sealedNativeCompletionExtractsAllowlistedPairingRefusalsAndEffects() async throws {
        let cases: [(Int32, String, String)] = [
            (28, "Busy", #"{"code":28,"name":"Busy","reason":"Busy","reason_code":"Busy","response":{"kind":"error","error":{"code":"Busy","name":"Busy","reason":"Busy","reason_code":"Busy","details":{}}}}"#),
            (28, "NodeMismatch", #"{"code":28,"name":"NodeMismatch","reason":"NodeMismatch","reason_code":"NodeMismatch","response":{"kind":"error","error":{"code":"NodeMismatch","name":"NodeMismatch","reason":"NodeMismatch","reason_code":"NodeMismatch","details":{}}}}"#),
            (29, "Expired", #"{"code":29,"name":"Expired","reason":"Expired","reason_code":"Expired","response":{"kind":"error","error":{"code":"Expired","name":"Expired","reason":"Expired","reason_code":"Expired","details":{}}}}"#),
            (9, "ResumeRequired", #"{"code":9,"name":"ResumeRequired","reason":"ResumeRequired","reason_code":"ResumeRequired","response":{"kind":"error","error":{"code":"ResumeRequired","name":"ResumeRequired","reason":"ResumeRequired","reason_code":"ResumeRequired","details":{"pairing":"ResumeRequired"}}}}"#),
            (28, "UntrustedPeer", #"{"code":28,"name":"UntrustedPeer","reason":"UntrustedPeer","reason_code":"UntrustedPeer","response":{"kind":"error","error":{"code":"UntrustedPeer","name":"UntrustedPeer","reason":"UntrustedPeer","reason_code":"UntrustedPeer","details":{"pairing":"UntrustedPeer"}}}}"#),
            (28, "credential_input_refused", #"{"code":28,"name":"credential_input_refused","reason":"credential_input_refused","reason_code":"credential_input_refused","response":{"kind":"error","error":{"code":"credential_input_refused","details":{"pairing":"credential_input_refused"},"message":"private-prose"}}}"#),
        ]
        for (statusCode, expectedReason, terminal) in cases {
            rf_fixture_reset()
            rf_fixture_set_terminal(terminal)
            let (_, client) = try await open()
            do {
                _ = try await SDKProxy(client: client).performSecretRequestResponse(
                    .devicePairBegin,
                    context: context(mutation: true),
                    body: .object(["schema": .string("ramflux.pairing.Begin.v2"), "version": .number(2)]),
                    secrets: [:]
                )
                Issue.record("Expected sealed pairing refusal for \(expectedReason)")
            } catch let failure as CoreFailure {
                #expect(failure.rawCode == statusCode)
                #expect(failure.reasonCode == expectedReason)
                #expect(failure.effect == .unknown)
                #expect(failure.operationID == "stable-operation")
                #expect(failure.response == nil)
                #expect(failure.sealedResponse != nil)
                #expect(!String(describing: failure).contains("private-prose"))
                failure.sealedResponse?.erase()
            }
            #expect(rf_fixture_live_buffers() == 0)
            try await client.close()
        }

        // Pre-admission `"effects":"none"` is preserved on sealed completions too.
        rf_fixture_reset()
        rf_fixture_set_terminal(#"{"code":10,"effects":"none"}"#)
        let (_, client) = try await open()
        do {
            _ = try await SDKProxy(client: client).performSecretRequestResponse(
                .devicePairBegin,
                context: context(mutation: true),
                body: .object(["schema": .string("ramflux.pairing.Begin.v2"), "version": .number(2)]),
                secrets: [:]
            )
            Issue.record("Expected sealed timeout refusal")
        } catch let failure as CoreFailure {
            #expect(failure.rawCode == 10)
            #expect(failure.effect == .none)
            #expect(failure.reasonCode == nil)
            failure.sealedResponse?.erase()
        }
        #expect(rf_fixture_live_buffers() == 0)
        try await client.close()
    }
    @Test func businessFailurePreservesSDKErrorFrame() async throws {
        rf_fixture_reset()
        rf_fixture_set_terminal("{\"code\":23,\"response\":{\"error\":{\"reason_code\":\"schema_reset_required\",\"details\":{\"generation\":\"18446744073709551615\"}}}}")
        let (_, client) = try await open()
        do { _ = try await SDKProxy(client: client).accountList(context: context()); Issue.record("Schema error was lost") }
        catch let error as CoreFailure {
            #expect(error.code == .schemaResetRequired)
            let preserved = try #require(error.sealedResponse)
            let response = try frame(preserved)
            #expect(response["error"]?["reason_code"] == .string("schema_reset_required"))
            #expect(response["error"]?["details"]?["generation"] == .string("18446744073709551615"))
        }
        #expect(rf_fixture_live_buffers() == 0)
        try await client.close()
    }
    @Test func eventOverflowRequiresResyncAndDoesNotConsumeCompletions() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let subscription = try await client.events(SubscriptionFilter(topics: ["messages"]))
        rf_fixture_set_event_status(27)
        var iterator = subscription.stream.makeAsyncIterator()
        await #expect(throws: BridgeError.resyncRequired) { try await iterator.next() }
        _ = try await SDKProxy(client: client).accountList(context: context())
        await subscription.stop(); try await client.close()
    }
    @Test func ceremonyRequiresHideAndAllowsOneConfirmationAttempt() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let ceremony = AccountCeremony(proxy: SDKProxy(client: client), kind: .creation)
        _ = try await ceremony.begin(context: context(mutation: true), body: .object(["display_name": .string("Alex")]))
        let phrase = try await ceremony.showPhraseOnce(context: context(mutation: true))
        await #expect(throws: BridgeError.invalidCeremonyState) { try await ceremony.challenge(context: context()) }
        try await ceremony.hidePhrase()
        #expect(throws: BridgeError.secretConsumed) { try phrase.consume { _ in () } }
        _ = try await ceremony.challenge(context: context())
        let fields: [String: SecretField] = ["words": .words([try secret("one"), try secret("two"), try secret("three")]),
                                           "passphrase": .text(try secret("passphrase"))]
        _ = try await ceremony.confirm(context: context(mutation: true), fields: fields)
        #expect(await ceremony.state == .finished)
        await #expect(throws: BridgeError.invalidCeremonyState) { try await ceremony.confirm(context: context(mutation: true), fields: [:]) }
        try await client.close()
    }
    @Test func unavailableCapabilityAndMissingOperationKeyRefuseBeforeEffects() async throws {
        rf_fixture_reset(); rf_fixture_set_methods("[\"account.list\"]")
        #expect(throws: BridgeError.incompatibleABI) { try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root")) }
        rf_fixture_reset()
        let (_, client) = try await open()
        let proxy = SDKProxy(client: client)
        await #expect(throws: BridgeError.invalidInput) { try await proxy.contactBlock(context: context()) }
        #expect(rf_fixture_submissions() == 0)
        try await client.close()
    }
    @Test func appStorageRejectsSymlinksAndExcludesDirectoryBackup() throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = try AppStorage.prepare(groupContainer: temp, appGroup: nil)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let link = temp.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temp)
        #expect(throws: BridgeError.unsafeStoragePath) { try AppStorage.prepare(groupContainer: link, appGroup: nil) }
    }
    @Test func exactJournalCursorAndParserLimits() throws {
        let filter = try SubscriptionFilter(topics: ["message"], afterSequence: "18446744073709551615")
        let encoded = try filter.body.encoded()
        #expect(String(decoding: encoded, as: UTF8.self).contains("18446744073709551615"))
        #expect(try JSONValue.decode(encoded)["since_seq"] == .unsigned(UInt64.max))
        let deep = Data((String(repeating: "[", count: 129) + "0" + String(repeating: "]", count: 129)).utf8)
        #expect(throws: BridgeError.invalidResponse) { try JSONValue.decode(deep) }
        let wide = Data(("[" + Array(repeating: "0", count: 4097).joined(separator: ",") + "]").utf8)
        let decoded = try JSONValue.decode(wide)
        #expect(throws: BridgeError.invalidResponse) { try decoded.encodedRequest() }
    }
    @Test func deferredFeaturesReturnTypedUnavailableWithoutNativeCalls() async throws {
        rf_fixture_reset()
        let unavailable = UnavailableFeatures()
        await #expect(throws: UnavailableCapability.localSearch) { try await unavailable.search(query: "query", context: context()) }
        await #expect(throws: UnavailableCapability.agentConfiguration) { try await unavailable.createAgent(configuration: .object([:]), context: context(mutation: true)) }
        await #expect(throws: UnavailableCapability.strangerReporting) { try await unavailable.reportStranger(conversationID: "conversation", report: .object([:]), context: context(mutation: true)) }
        #expect(rf_fixture_submissions() == 0)
    }
    private final class BurstQueue: EventQueue {
        let initialSnapshot: JSONValue = .object(["snapshot": .bool(true)])
        let polls = Mutex(0)
        private let cancelled = Mutex(false)
        let value: JSONValue
        init(value: JSONValue) { self.value = value }
        func poll() throws -> [JSONValue] {
            guard !cancelled.withLock({ $0 }) else { throw BridgeError.closed }
            polls.withLock { $0 += 1 }
            return [value]
        }
        func cancel() { cancelled.withLock { $0 = true } }
    }
    @Test func streamCountAndByteOverflowAreTerminal() async throws {
        for (capacity, value) in [(1, JSONValue.string("event")), (64, .string(String(repeating: "x", count: 900_000)))] {
            let queue = BurstQueue(value: value)
            let subscription = EventSubscription(queue: queue, capacity: capacity)
            #expect(subscription.initialSnapshot["snapshot"] == .bool(true))
            let deadline = ContinuousClock.now + .seconds(2)
            while queue.polls.withLock({ $0 }) < (capacity == 1 ? 2 : 5) && ContinuousClock.now < deadline { await Task.yield() }
            // The producer has exhausted either count or byte credit without a consumer.
            await subscription.stop()
            var iterator = subscription.stream.makeAsyncIterator()
            var received = 0
            do {
                while try await iterator.next() != nil { received += 1 }
                Issue.record("Overflow ended without a resync error")
            } catch let error as BridgeError { #expect(error == .resyncRequired) }
            #expect(received <= (capacity == 1 ? 1 : 4))
        }
    }

    @Test func descriptorSkewAndMalformedCompletionDoNotClaimSuccess() async throws {
        rf_fixture_reset()
        #expect(throws: BridgeError.incompatibleABI) {
            try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root"), expectedDescriptorFingerprint: String(repeating: "1", count: 64))
        }
        let (_, client) = try await open()
        rf_fixture_set_terminal("{not-json}")
        do { _ = try await SDKProxy(client: client).accountList(context: context(mutation: true)); Issue.record("Malformed completion was accepted") }
        catch let failure as CoreFailure {
            #expect(failure.effect == .unknown)
            #expect(failure.operationID == "stable-operation")
        }
        #expect(rf_fixture_releases() == 1)
        #expect(rf_fixture_live_buffers() == 0)
        try await client.close()
    }

    @Test func closeJoinsEventPumpBeforeClosingSupervisor() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let subscription = try await client.events(SubscriptionFilter(accountID: "account", topics: ["messages"]))
        try await client.close()
        var iterator = subscription.stream.makeAsyncIterator()
        #expect(try await iterator.next() == nil)
        #expect(rf_fixture_live_buffers() == 0)
    }

    @Test func ceremonyRejectsReentrantStepsUntilReply() async throws {
        rf_fixture_reset(); rf_fixture_set_pending(1)
        let (_, client) = try await open()
        let ceremony = AccountCeremony(proxy: SDKProxy(client: client), kind: .creation)
        let task = Task { try await ceremony.begin(context: context(mutation: true), body: .object([:])) }
        let deadline = ContinuousClock.now + .seconds(2)
        while rf_fixture_submissions() == 0 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(await ceremony.state == .beginning)
        await #expect(throws: BridgeError.invalidCeremonyState) { try await ceremony.showPhraseOnce(context: context(mutation: true)) }
        #expect(rf_fixture_submissions() == 1)
        rf_fixture_set_pending(0)
        _ = try await task.value
        #expect(await ceremony.state == .pending)
        try await ceremony.cancel(context: context(mutation: true))
        try await client.close()
    }

    @Test func failedCeremonyCancelDoesNotClaimRemoteCancellation() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let ceremony = AccountCeremony(proxy: SDKProxy(client: client), kind: .creation)
        _ = try await ceremony.begin(context: context(mutation: true), body: .object([:]))
        rf_fixture_set_terminal("{\"code\":10,\"effects\":\"unknown\"}")
        await #expect(throws: CoreFailure.self) { try await ceremony.cancel(context: context(mutation: true)) }
        #expect(await ceremony.state == .failed)
        try await client.close()
    }

    @Test func subscriptionTokenLivesUntilStopAndReleasesOnce() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let subscription = try await client.events(SubscriptionFilter(accountID: "account", topics: ["message"]))
        #expect(rf_fixture_subscription_releases() == 0)
        rf_fixture_set_event("{\"body\":{\"event\":\"delivered\"}}")
        var iterator = subscription.stream.makeAsyncIterator()
        #expect(try await iterator.next()?["body"]?["event"] == .string("delivered"))
        await subscription.stop(); await subscription.stop()
        #expect(rf_fixture_subscription_cancels() == 1)
        #expect(rf_fixture_subscription_releases() == 1)
        #expect(try await iterator.next() == nil)
        try await client.close()
    }
    @Test func overflowResetAndFailedOpenPermitResubscription() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let filter = try SubscriptionFilter(accountID: "account", topics: ["message"])
        let first = try await client.events(filter)
        rf_fixture_set_event_status(27)
        var iterator = first.stream.makeAsyncIterator()
        await #expect(throws: BridgeError.resyncRequired) { try await iterator.next() }
        try await client.resetEvents()
        #expect(rf_fixture_resets() == 1)
        rf_fixture_set_terminal("{\"code\":15,\"effects\":\"none\"}")
        await #expect(throws: CoreFailure.self) { try await client.events(filter) }
        rf_fixture_set_terminal("{\"code\":0,\"response\":{\"body\":{}}}")
        let second = try await client.events(filter)
        rf_fixture_set_event("{\"body\":{\"event\":\"resumed\"}}")
        var next = second.stream.makeAsyncIterator()
        #expect(try await next.next()?["body"]?["event"] == .string("resumed"))
        await second.stop(); try await client.close()
    }
    @Test func busyOpenRetriesAndTimedOutCloseRetainsWriterHandle() async throws {
        rf_fixture_reset(); rf_fixture_set_open_code(18)
        let core = try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        let client = RamfluxClient(transport: core)
        let lifecycle = PhoneLifecycle(client: client, dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        // Transient `AccountBusy` (18) during foreground open (e.g. NSE lease) is retried automatically.
        try await lifecycle.foreground()
        #expect(await lifecycle.state == .running)
        #expect(rf_fixture_opens() == 2)
        rf_fixture_set_close_code(24)
        await #expect(throws: BridgeError.lockStillHeld) { try await lifecycle.close() }
        #expect(throws: BridgeError.closed) { try core.start() }
        #expect(rf_fixture_opens() == 2)
        rf_fixture_set_close_code(0)
        try await lifecycle.close()
        #expect(rf_fixture_closes() == 2)
        try await lifecycle.foreground()
        #expect(rf_fixture_opens() == 3)
        try await lifecycle.close()
    }
    @Test func openConfigAdmitsShowOnceAndLeavesRawMessagesDisabled() async throws {
        rf_fixture_reset()
        let (_, client) = try await open()
        var bytes = [CChar](repeating: 0, count: 8192)
        let count = rf_fixture_copy_open_config(&bytes, bytes.count)
        let config = try JSONValue.decode(bytes.withUnsafeBytes { Data($0.prefix(count)) })
        #expect(config["allow_secret_exports"] == .bool(true))
        #expect(config["allow_raw_messages"] == nil)
        #expect(config["data_root"]?.string == "/unused-fixture-root")
        try await client.close()
    }
    @Test func showOnceUsesSealedBytesAndHideErasesOnlyBridgeCopy() async throws {
        rf_fixture_reset(); let (core, client) = try await open()
        let ceremony = AccountCeremony(proxy: SDKProxy(client: client), kind: .creation)
        let begin = try await ceremony.begin(context: context(mutation: true), body: .object([:]))
        begin.erase()
        rf_fixture_set_terminal("{\"code\":0,\"response\":{\"body\":{\"phrase\":\"sentinel mnemonic\"}}}")
        rf_fixture_set_secret_terminal(1)
        let phrase: SecretBytes = try await ceremony.showPhraseOnce(context: context(mutation: true))
        #expect(!phrase.isErased)
        #expect(rf_fixture_live_buffers() == 0)
        let plain = try CoreRequest(method: "account.create.show_once", sdkAPI: "account",
            operationID: OperationID("never-plain"), deadlineUnixMilliseconds: context().deadlineUnixMilliseconds)
        #expect(throws: BridgeError.invalidInput) { try core.execute(plain, cancellation: core.newCancellation()) }
        try await ceremony.hidePhrase()
        #expect(phrase.isErased)
        #expect(throws: BridgeError.secretConsumed) { try phrase.consume { _ in () } }
        #expect(SDKOperation.accountCreateShowOnce.showOnce)
        #expect(SDKOperation.accountCreateShowOnce.requiresSecureOutput)
        try await client.close()
    }
    @Test func largeSuccessfulMutationCompletionIsNotUnknown() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let row = JSONValue.object(Dictionary(uniqueKeysWithValues: (0..<40).map { ("k\($0)", .string("v")) }))
        let terminal = JSONValue.object(["code": .number(0), "response": .object(["body": .object(["rows": .array(Array(repeating: row, count: 2000))])])])
        let encoded = try terminal.encoded()
        #expect(encoded.count < CoreLimits.frameBytes)
        rf_fixture_set_terminal(String(decoding: encoded, as: UTF8.self))
        let response = try await SDKProxy(client: client).accountBackupCancel(context: context(mutation: true))
        let body = try #require(response["body"])
        let value = try #require(body["rows"])
        if case .array(let rows) = value { #expect(rows.count == 2000) }
        else { Issue.record("Successful rows lost") }
        try await client.close()
    }
    @Test func generatedMethodsExactlyMatchNegotiatedInventoryAndSecretFlags() async throws {
        rf_fixture_reset(); let (core, client) = try await open()
        #expect(Set(SDKOperation.allCases.map(\.rawValue)) == core.methods)
        #expect(SDKOperation.devicePairJoin.requiresSecureInput)
        #expect(SDKOperation.accountCustodyShowOnce.showOnce)
        try await client.close()
    }
    @Test func streamOwnsSubscriptionAfterHandleIsDropped() async throws {
        rf_fixture_reset(); let (_, client) = try await open()
        let stream = try await client.events(SubscriptionFilter(accountID: "account", topics: ["message"])).stream
        #expect(rf_fixture_subscription_releases() == 0)
        rf_fixture_set_event("{\"body\":{\"event\":\"still-live\"}}")
        var iterator = stream.makeAsyncIterator()
        #expect(try await iterator.next()?["body"]?["event"] == .string("still-live"))
        try await client.close()
        #expect(try await iterator.next() == nil)
        #expect(rf_fixture_subscription_releases() == 1)
    }
    @Test func subscriptionOpeningHasReservedWorkerCredit() async throws {
        rf_fixture_reset(); rf_fixture_set_pending(1)
        let (_, client) = try await open()
        let request = try CoreRequest(method: "daemon.status", sdkAPI: "daemon",
            deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 10_000)
        let tasks = (0..<4).map { _ in Task { try await client.execute(request) } }
        let deadline = ContinuousClock.now + .seconds(2)
        while rf_fixture_submissions() < 4 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(rf_fixture_submissions() == 4)
        let subscription = try await client.events(SubscriptionFilter(accountID: "account", topics: ["message"]))
        #expect(rf_fixture_submissions() == 5)
        await subscription.stop()
        for task in tasks { task.cancel(); _ = try? await task.value }
        try await client.close()
    }
    @Test func nestedStorageFilesAreProtectedAndSymlinksRefused() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let owned = root
        let nested = owned.appendingPathComponent("account/nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: owned) }
        let database = nested.appendingPathComponent("store.db")
        try Data([0]).write(to: database)
        try AppStorage.protectDatabaseFiles(in: root)
        let attributes = try FileManager.default.attributesOfItem(atPath: database.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #if os(iOS)
        #expect(attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
        #endif
        try FileManager.default.createSymbolicLink(at: nested.appendingPathComponent("link"), withDestinationURL: database)
        #expect(throws: BridgeError.unsafeStoragePath) { try AppStorage.protectDatabaseFiles(in: root) }
    }
    private final class MemoryKeychain: KeychainAccess {
        let entries = Mutex([String: Data]())
        let policyValid = Mutex(true)
        private func fields(_ query: CFDictionary) -> [String: Any] { query as! [String: Any] }
        private func inspect(_ values: [String: Any]) {
            let valid = values[kSecUseDataProtectionKeychain as String] as? Bool == true
                && values[kSecAttrSynchronizable as String] as? Bool == false
            policyValid.withLock { $0 = $0 && valid }
        }
        func add(_ query: CFDictionary) -> OSStatus {
            let values = fields(query); inspect(values)
            guard let account = values[kSecAttrAccount as String] as? String,
                  let input = values[kSecValueData as String] as? Data else { return errSecParam }
            policyValid.withLock { $0 = $0 && (values[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String) }
            let copy = input.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
            return entries.withLock { if $0[account] != nil { return errSecDuplicateItem }; $0[account] = copy; return errSecSuccess }
        }
        func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
            let values = fields(query); inspect(values)
            guard let account = values[kSecAttrAccount as String] as? String,
                  let input = fields(attributes)[kSecValueData as String] as? Data else { return errSecParam }
            let copy = input.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
            entries.withLock { $0[account] = copy }; return errSecSuccess
        }
        func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
            let values = fields(query); inspect(values)
            guard let account = values[kSecAttrAccount as String] as? String,
                  let data = entries.withLock({ $0[account] }) else { return errSecItemNotFound }
            if let result { result.pointee = data as CFData }
            return errSecSuccess
        }
        func delete(_ query: CFDictionary) -> OSStatus {
            let values = fields(query); inspect(values)
            guard let account = values[kSecAttrAccount as String] as? String else { return errSecParam }
            return entries.withLock { $0.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess }
        }
    }
    @Test func keychainStoreLoadUpdateAndOrphanPolicy() async throws {
        let backend = MemoryKeychain()
        let vault = KeychainVault(service: "unit-test", keychain: backend)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let database = temp.appendingPathComponent("db")
        try Data([0]).write(to: database)
        let input = try secret("first")
        try await vault.store(input, account: "account")
        #expect(input.isErased)
        try await vault.store(secret("second"), account: "account")
        let loaded = try await vault.load(account: "account", existingDatabase: database)
        let matches = try loaded.consume { Array($0) == Array("second".utf8) }
        #expect(matches)
        #expect(loaded.isErased)
        try FileManager.default.removeItem(at: database)
        await #expect(throws: BridgeError.orphanedVault) { try await vault.load(account: "account", existingDatabase: database) }
        try await vault.remove(account: "account")
        await #expect(throws: BridgeError.missingVault) { try await vault.load(account: "account", existingDatabase: database) }
        #expect(backend.policyValid.withLock { $0 })
    }

    @Test func secretRequestUsesFrameLimitAndExactAdmissionSize() throws {
        let context = try context(mutation: true)
        let request = try CoreRequest(method: "account.backup.cancel", sdkAPI: "account", operationID: context.operationID,
            body: .object(["metadata": .string(String(repeating: "x", count: 25_000))]), deadlineUnixMilliseconds: context.deadlineUnixMilliseconds)
        let secret = try SecretRequest(request: request, fields: [:])
        #expect(secret.json.byteCount > 25_000)
        #expect(secret.json.byteCount < CoreLimits.frameBytes)
        secret.json.erase()
    }

}

struct EventGenerationTests {
    @Test func exactGenerationAndAccountAreBothRequired() throws {
        let identity = try EventIdentity(snapshot: .object(["subscription_generation": .string("18446744073709551615")]), accountID: "account")
        #expect(identity.accepts(.object(["subscription_generation": .string("18446744073709551615"), "account_id": .string("account")])))
        #expect(!identity.accepts(.object(["subscription_generation": .string("18446744073709551614"), "account_id": .string("account")])))
        #expect(!identity.accepts(.object(["subscription_generation": .string("18446744073709551615"), "account_id": .string("other")])))
        for value in [JSONValue.string("0"), .string("01"), .number(1), .string("18446744073709551616")] {
            #expect(throws: BridgeError.invalidResponse) { try EventIdentity(snapshot: .object(["subscription_generation": value]), accountID: nil) }
        }
    }
    @Test func connectionFramesIgnoreGenerationAndSubscriptionEventsDoNot() throws {
        let identity = try EventIdentity(snapshot: .object(["subscription_generation": .string("7")]), accountID: "account")
        for generation in ["0", "6", "7"] {
            #expect(identity.accepts(.object(["method": .string("account.app_lock.changed"), "subscription_generation": .string(generation), "account_id": .string("account")])))
        }
        #expect(identity.accepts(.object(["method": .string("account.app_lock.changed"), "subscription_generation": .string("0"), "account_id": .string("other")])))
        #expect(identity.accepts(.object(["method": .string("account.session.changed"), "body": .object(["local_account_id": .string("other")])])))
        #expect(!identity.accepts(.object(["method": .string("message.received"), "subscription_generation": .string("6"), "account_id": .string("account")])))
        #expect(!identity.accepts(.object(["method": .string("message.received"), "subscription_generation": .string("0"), "account_id": .string("account")])))
    }
}

extension BridgeTests {
    @Test func nativeQueueDropsStaleSubscriptionEventsButKeepsConnectionFrames() async throws {
        rf_fixture_reset(); let (core, client) = try await open()
        let filter = try SubscriptionFilter(accountID: "account", topics: ["message"])
        let first = try core.subscribe(filter)
        rf_fixture_set_event("{\"subscription_generation\":\"0\",\"account_id\":\"account\",\"body\":{\"value\":\"stale\"}}")
        #expect(try first.poll().isEmpty)
        rf_fixture_set_event("{\"subscription_generation\":\"1\",\"account_id\":\"other\",\"body\":{\"value\":\"wrong-account\"}}")
        #expect(try first.poll().isEmpty)
        rf_fixture_set_event("{\"subscription_generation\":\"1\",\"account_id\":\"account\",\"body\":{\"value\":\"current\"}}")
        #expect(try first.poll().first?["body"]?["value"] == .string("current"))
        try first.finish(); try core.resetEvents()
        let next = try core.subscribe(filter)
        rf_fixture_set_event("{\"subscription_generation\":\"1\",\"account_id\":\"account\",\"body\":{\"value\":\"old-open\"}}")
        #expect(try next.poll().isEmpty)
        rf_fixture_set_event("{\"subscription_generation\":\"2\",\"account_id\":\"account\",\"body\":{\"value\":\"new-open\"}}")
        #expect(try next.poll().first?["body"]?["value"] == .string("new-open"))
        // Control and session frames are connection-wide: an older or zero generation does not drop them.
        rf_fixture_set_event("{\"kind\":\"event\",\"method\":\"account.app_lock.changed\",\"subscription_generation\":\"1\",\"account_id\":\"account\",\"body\":{\"engaged\":true}}")
        #expect(try next.poll().first?["body"]?["engaged"] == .bool(true))
        rf_fixture_set_event("{\"kind\":\"event\",\"method\":\"account.app_lock.changed\",\"subscription_generation\":\"0\",\"account_id\":\"account\",\"body\":{\"engaged\":false}}")
        #expect(try next.poll().first?["body"]?["engaged"] == .bool(false))
        rf_fixture_set_event("{\"kind\":\"event\",\"method\":\"account.session.changed\",\"account_id\":\"account\",\"body\":{\"local_account_id\":\"account\",\"state\":\"locked\",\"reason\":\"app_lock\",\"generation\":3}}")
        let session = try next.poll().first
        #expect(session?["method"] == .string("account.session.changed"))
        #expect(session?["body"]?["local_account_id"] == .string("account"))
        #expect(session?["body"]?["state"] == .string("locked"))
        #expect(session?["body"]?["reason"] == .string("app_lock"))
        #expect(session?["body"]?["generation"] != nil)
        rf_fixture_set_event("{\"kind\":\"event\",\"method\":\"message.received\",\"subscription_generation\":\"1\",\"account_id\":\"account\",\"body\":{\"value\":\"old-generation\"}}")
        #expect(try next.poll().isEmpty)
        try next.finish(); try await client.close()
        #expect(rf_fixture_live_buffers() == 0)
    }

    @Test func notifyNetworkChangedMapsKindsLabelsAndGuardsLifecycle() async throws {
        rf_fixture_reset()
        func copiedLabel() -> String {
            var buffer = [CChar](repeating: 0, count: 512)
            let count = rf_fixture_copy_last_network_label(&buffer, buffer.count)
            return buffer.withUnsafeBytes { String(decoding: $0.prefix(count), as: UTF8.self) }
        }

        // Before start() (handle == 0), notifyNetworkChanged is a safe non-blocking no-op.
        let core = try NativeCore(dataRoot: URL(fileURLWithPath: "/unused-fixture-root"))
        let client = RamfluxClient(transport: core)
        client.notifyNetworkChanged(kind: .available, label: "wifi")
        #expect(rf_fixture_network_changes() == 0)

        try await client.start()

        // available (0) with interface label bytes.
        client.notifyNetworkChanged(kind: .available, label: "wifi")
        #expect(rf_fixture_network_changes() == 1)
        #expect(rf_fixture_last_network_kind() == 0)
        #expect(rf_fixture_last_network_label_was_null() == 0)
        #expect(copiedLabel() == "wifi")

        // changed (1) with switched interface label bytes.
        client.notifyNetworkChanged(kind: .changed, label: "cellular")
        #expect(rf_fixture_network_changes() == 2)
        #expect(rf_fixture_last_network_kind() == 1)
        #expect(rf_fixture_last_network_label_was_null() == 0)
        #expect(copiedLabel() == "cellular")

        // lost (2) always passes NULL / 0 even if a non-nil label was provided.
        client.notifyNetworkChanged(kind: .lost, label: "cellular")
        #expect(rf_fixture_network_changes() == 3)
        #expect(rf_fixture_last_network_kind() == 2)
        #expect(rf_fixture_last_network_label_was_null() == 1)
        #expect(copiedLabel().isEmpty)

        // Nil or empty label on available passes NULL / 0.
        client.notifyNetworkChanged(kind: .available, label: nil)
        #expect(rf_fixture_network_changes() == 4)
        #expect(rf_fixture_last_network_kind() == 0)
        #expect(rf_fixture_last_network_label_was_null() == 1)
        client.notifyNetworkChanged(kind: .available, label: "")
        #expect(rf_fixture_network_changes() == 5)
        #expect(rf_fixture_last_network_label_was_null() == 1)

        // Labels longer than 256 UTF-8 bytes are capped to 256 bytes so C ABI never refuses with InvalidArgument.
        let oversized = String(repeating: "x", count: 320)
        client.notifyNetworkChanged(kind: .changed, label: oversized)
        #expect(rf_fixture_network_changes() == 6)
        #expect(rf_fixture_last_network_kind() == 1)
        #expect(copiedLabel().utf8.count == NetworkChangeKind.maxLabelBytes)

        // Safe while suspended.
        try await client.suspend()
        client.notifyNetworkChanged(kind: .lost, label: nil)
        #expect(rf_fixture_network_changes() == 7)
        #expect(rf_fixture_last_network_kind() == 2)
        try await client.resume()

        // Safe no-op after close().
        try await client.close()
        client.notifyNetworkChanged(kind: .available, label: "wired")
        #expect(rf_fixture_network_changes() == 7)
        #expect(rf_fixture_live_buffers() == 0)
    }

    @Test func failedSubscriptionCloseOrOpenNeverWedgesStreamOpenedGuard() async throws {
        rf_fixture_reset()
        let (core, client) = try await open()
        let filter = try SubscriptionFilter(accountID: "account", topics: ["conversation.send.changed"])

        // 1. If releasing the native subscription operation fails after all retries (`code: 15`),
        // `NativeEventQueue.finish()` must still clear `streamOpened` via `finishSubscription` so
        // `resetEvents()` and a subsequent `subscribe()` succeed.
        let first = try core.subscribe(filter)
        rf_fixture_set_release_busy(5)
        #expect(throws: CoreFailure.self) { try first.finish() }
        rf_fixture_set_release_busy(0)
        try core.resetEvents()

        // 2. If `bus.subscribe` fails with `suspended` (30), `streamOpened` must still be cleared
        // so a later `subscribe()` after recovery does not fail with `BridgeError.invalidInput`.
        rf_fixture_set_terminal("{\"code\":30,\"effects\":\"none\"}")
        #expect(throws: CoreFailure.self) { _ = try core.subscribe(filter) }
        rf_fixture_set_terminal("{\"code\":0,\"response\":{\"body\":{}}}")
        let recovered = try core.subscribe(filter)
        try recovered.finish()
        try await client.close()
        #expect(rf_fixture_live_buffers() == 0)
    }
}
