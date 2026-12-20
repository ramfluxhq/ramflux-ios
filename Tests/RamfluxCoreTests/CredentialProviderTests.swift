// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
@testable import RamfluxCore

@Suite(.timeLimit(.minutes(1))) struct CredentialProviderTests {
    private struct CallbackOutput: Sendable {
        let status: Int32
        let output: [UInt8]
        let confirm: [UInt8]
        let outputLength: Int
        let confirmLength: Int
    }

    /// Invokes `credentialProviderCallback` on a non-cooperative GCD worker thread, matching Core's
    /// `spawn_blocking` callback thread so blocking on `DispatchSemaphore` never starves Swift's cooperative pool.
    private func invokeCallback(
        exchange: CredentialExchange,
        metadata: String,
        outputCapacity: Int = 64,
        confirmCapacity: Int = 64,
        initialConfirmLength: Int = 0
    ) async -> CallbackOutput {
        let metadataBytes = Array(metadata.utf8)
        return await withCheckedContinuation { continuation in
            DispatchQueue(label: "org.ramflux.test.credential-callback").async {
                let retained = Unmanaged.passRetained(exchange)
                defer { retained.release() }
                var out = [UInt8](repeating: 0, count: outputCapacity)
                var confirm = [UInt8](repeating: 0, count: confirmCapacity)
                var outLen = 0
                var confirmLen = initialConfirmLength
                let status = metadataBytes.withUnsafeBufferPointer { meta in
                    out.withUnsafeMutableBufferPointer { o in
                        confirm.withUnsafeMutableBufferPointer { c in
                            credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                        }
                    }
                }
                continuation.resume(returning: CallbackOutput(
                    status: status,
                    output: Array(out.prefix(outLen)),
                    confirm: Array(confirm.prefix(confirmLen)),
                    outputLength: outLen,
                    confirmLength: confirmLen
                ))
            }
        }
    }

    @Test func setupCallbackCopiesSecretToBothOutputAndConfirmationBuffers() async throws {
        let code = Array("482915".utf8)
        let exchange = CredentialExchange(accountID: "acct-join-1") { action in
            guard action == .setup else { return nil }
            return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let result = await invokeCallback(
            exchange: exchange,
            metadata: #"{"action":"setup","local_account_id":"acct-join-1"}"#
        )
        #expect(result.status == 0)
        #expect(result.outputLength == code.count && result.confirmLength == code.count)
        #expect(result.output == code)
        #expect(result.confirm == code)
    }

    @Test func unlockCallbackLeavesConfirmationEmptyAndRejectsUnknownActions() async throws {
        let code = Array("482915".utf8)
        let askCalls = Mutex(0)
        let exchange = CredentialExchange(accountID: "acct-1") { action in
            askCalls.withLock { $0 += 1 }
            guard action == .unlock else { return nil }
            return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let result = await invokeCallback(
            exchange: exchange,
            metadata: #"{"action":"unlock","local_account_id":"acct-1"}"#,
            initialConfirmLength: 99
        )
        #expect(result.status == 0)
        #expect(result.outputLength == code.count && result.confirmLength == 0)
        #expect(result.output == code)
        #expect(askCalls.withLock { $0 } == 1)

        // Unknown actions fail metadata parsing without invoking the host callback.
        let unknownAction = await invokeCallback(
            exchange: exchange,
            metadata: #"{"action":"unknown","local_account_id":"acct-1"}"#,
            initialConfirmLength: 99
        )
        #expect(unknownAction.status == 1)
        #expect(unknownAction.outputLength == 0 && unknownAction.confirmLength == 0)
        #expect(askCalls.withLock { $0 } == 1)

        // Single-use exchange rejects a second prompt without invoking the host callback again.
        let secondPrompt = await invokeCallback(
            exchange: exchange,
            metadata: #"{"action":"unlock","local_account_id":"acct-1"}"#
        )
        #expect(secondPrompt.status == 1)
        #expect(askCalls.withLock { $0 } == 1)

        // A fresh exchange where the host rejects a disallowed action returns failure.
        let freshExchange = CredentialExchange(accountID: "acct-1") { action in
            guard action == .unlock else { return nil }
            return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let refusedPhrase = await invokeCallback(
            exchange: freshExchange,
            metadata: #"{"action":"phrase","local_account_id":"acct-1"}"#
        )
        #expect(refusedPhrase.status == 1)
    }

    @Test func rawJSONSecretFieldEmbedsObjectVerbatimAndRejectsNonObjects() throws {
        let rawToken = #"{"schema":"ramflux.pairing.InviteToken.v2","version":2}"#
        let secret = try Array(rawToken.utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        let req = try CoreRequest(method: "device.pair.join", sdkAPI: "device", accountID: "acct-1", operationID: try OperationID("op-1"),
                                  body: .object(["schema": .string("ramflux.pairing.Join.v2"), "version": .number(2), "display_name": .string("iPhone")]),
                                  deadlineUnixMilliseconds: 9_999_999_999_999)
        let built = try SecretRequest(request: req, fields: ["token": .rawJSON(secret)])
        let decoded = try built.json.consume { bytes in
            try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
        }
        #expect(decoded["body"]?["token"]?["schema"] == .string("ramflux.pairing.InviteToken.v2"))
        #expect(decoded["body"]?["token"]?["version"] == .number(2))
        #expect(decoded["body"]?["display_name"] == .string("iPhone"))

        let badSecret = try Array("not-json".utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        #expect(throws: BridgeError.invalidInput) {
            _ = try SecretRequest(request: req, fields: ["token": .rawJSON(badSecret)])
        }
    }

    @Test func coreRequestEncodesDeadlineMsAsExactUnsignedInteger() throws {
        let deadline: UInt64 = 1_797_665_000_123
        let req = try CoreRequest(method: "account.delete", sdkAPI: "account", accountID: "acct-1",
                                  operationID: try OperationID("op-del-1"),
                                  body: .object(["confirmation": .string("acct-1")]),
                                  deadlineUnixMilliseconds: deadline)
        let bytes = try req.envelope().encodedRequest()
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(text.contains(#""deadline_ms":1797665000123"#))
        #expect(!text.contains("1.797"))
        #expect(!text.contains("1797665000123.0"))
    }

    @Test func phraseCallbackSupportsAccountDeleteAndRecoverySentinel() async throws {
        let phrase = Array("alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray".utf8)
        let exchange = CredentialExchange(accountID: nil, allowRecoveryDeleteSentinel: true) { action in
            guard action == .phrase else { return nil }
            return try? phrase.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let okResult = await invokeCallback(
            exchange: exchange,
            metadata: #"{"action":"phrase","local_account_id":"recovery-account-delete"}"#,
            outputCapacity: 512,
            initialConfirmLength: 99
        )
        #expect(okResult.status == 0)
        #expect(okResult.outputLength == phrase.count && okResult.confirmLength == 0)
        #expect(okResult.output == phrase)

        let wrongAccount = await invokeCallback(
            exchange: CredentialExchange(accountID: nil, allowRecoveryDeleteSentinel: true) { action in
                guard action == .phrase else { return nil }
                return try? phrase.withUnsafeBytes { try SecretBytes(copying: $0) }
            },
            metadata: #"{"action":"phrase","local_account_id":"acct-1"}"#,
            outputCapacity: 512
        )
        #expect(wrongAccount.status == 1)

        let wrongAction = await invokeCallback(
            exchange: CredentialExchange(accountID: nil, allowRecoveryDeleteSentinel: true) { action in
                guard action == .phrase else { return nil }
                return try? phrase.withUnsafeBytes { try SecretBytes(copying: $0) }
            },
            metadata: #"{"action":"unlock","local_account_id":"recovery-account-delete"}"#,
            outputCapacity: 512
        )
        #expect(wrongAction.status == 1)
    }

    @Test func concurrentCallbacksOnWorkerThreadsNeverStarveCooperativePool() async throws {
        let code = Array("739201".utf8)
        let count = 32
        await withTaskGroup(of: CallbackOutput.self) { group in
            for i in 0..<count {
                group.addTask {
                    let account = "acct-concurrent-\(i)"
                    let exchange = CredentialExchange(accountID: account) { action in
                        await Task.yield()
                        guard action == .unlock else { return nil }
                        return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
                    }
                    return await invokeCallback(
                        exchange: exchange,
                        metadata: #"{"action":"unlock","local_account_id":"\#(account)"}"#
                    )
                }
            }
            var succeeded = 0
            for await result in group {
                #expect(result.status == 0)
                #expect(result.output == code)
                succeeded += 1
            }
            #expect(succeeded == count)
        }
    }
}
