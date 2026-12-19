// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import RamfluxCore

@Suite(.timeLimit(.minutes(1))) struct CredentialProviderTests {
    @Test func setupCallbackCopiesSecretToBothOutputAndConfirmationBuffers() throws {
        let code = Array("482915".utf8)
        let exchange = CredentialExchange(accountID: "acct-join-1") { action in
            guard action == .setup else { return nil }
            return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let retained = Unmanaged.passRetained(exchange)
        defer { retained.release() }
        let metadata = Array(#"{"action":"setup","local_account_id":"acct-join-1"}"#.utf8)
        var out = [UInt8](repeating: 0, count: 64)
        var confirm = [UInt8](repeating: 0, count: 64)
        var outLen = 0
        var confirmLen = 0
        let status = metadata.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(status == 0)
        #expect(outLen == code.count && confirmLen == code.count)
        #expect(Array(out.prefix(outLen)) == code)
        #expect(Array(confirm.prefix(confirmLen)) == code)
    }

    @Test func unlockCallbackLeavesConfirmationEmptyAndRejectsUnknownActions() throws {
        let code = Array("482915".utf8)
        let exchange = CredentialExchange(accountID: "acct-1") { action in
            guard action == .unlock else { return nil }
            return try? code.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let retained = Unmanaged.passRetained(exchange)
        defer { retained.release() }
        let unlockMeta = Array(#"{"action":"unlock","local_account_id":"acct-1"}"#.utf8)
        var out = [UInt8](repeating: 0, count: 64)
        var confirm = [UInt8](repeating: 0, count: 64)
        var outLen = 0
        var confirmLen = 99
        let status = unlockMeta.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(status == 0)
        #expect(outLen == code.count && confirmLen == 0)
        #expect(Array(out.prefix(outLen)) == code)

        let badMeta = Array(#"{"action":"phrase","local_account_id":"acct-1"}"#.utf8)
        let rejected = badMeta.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(rejected == 1)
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

    @Test func phraseCallbackSupportsAccountDeleteAndRecoverySentinel() throws {
        let phrase = Array("alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray".utf8)
        let exchange = CredentialExchange(accountID: nil, allowRecoveryDeleteSentinel: true) { action in
            guard action == .phrase else { return nil }
            return try? phrase.withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let retained = Unmanaged.passRetained(exchange)
        defer { retained.release() }
        var out = [UInt8](repeating: 0, count: 512)
        var confirm = [UInt8](repeating: 0, count: 64)
        var outLen = 0
        var confirmLen = 99
        let goodMeta = Array(#"{"action":"phrase","local_account_id":"recovery-account-delete"}"#.utf8)
        let okStatus = goodMeta.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(okStatus == 0)
        #expect(outLen == phrase.count && confirmLen == 0)
        #expect(Array(out.prefix(outLen)) == phrase)

        let wrongAccount = Array(#"{"action":"phrase","local_account_id":"acct-1"}"#.utf8)
        let wrongStatus = wrongAccount.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(wrongStatus == 1)

        let wrongAction = Array(#"{"action":"unlock","local_account_id":"recovery-account-delete"}"#.utf8)
        let wrongActionStatus = wrongAction.withUnsafeBufferPointer { meta in
            out.withUnsafeMutableBufferPointer { o in
                confirm.withUnsafeMutableBufferPointer { c in
                    credentialProviderCallback(meta.baseAddress, meta.count, o.baseAddress, o.count, &outLen, c.baseAddress, c.count, &confirmLen, retained.toOpaque())
                }
            }
        }
        #expect(wrongActionStatus == 1)
    }
}
