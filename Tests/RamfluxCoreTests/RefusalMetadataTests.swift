// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import CRamflux
@testable import RamfluxCore
struct RefusalMetadataTests {
    private func reason(_ frame: String) -> String? {
        var data = Array(frame.utf8)
        return data.withUnsafeMutableBufferPointer { bytes in
            var buffer = RamfluxBuffer(ptr: bytes.baseAddress, len: bytes.count)
            return rf_completion_refusal_reason(&buffer).map { String(cString: $0) }
        }
    }
    @Test func borrowedScannerReadsOnlyAllowlistedErrorPath() {
        #expect(reason(#"{"code":16,"response":{"error":{"message":"secret input","details":{"reason_code":"vault_locked"},"reason_code":"vault_permission"}}}"#) == "vault_permission")
        #expect(reason(#"{"code":0,"response":{"error":{"reason_code":"vault_permission"},"body":{"phrase":"not an error"}}}"#) == nil)
        #expect(reason(#"{"code":16,"reason_code":"vault_permission","response":{"error":{"reason_code":"peer-controlled message"}}}"#) == nil)
        #expect(reason(#"{"code":16,"response":{"error":{"reason_code":"vault_locked","reason_code":"vault_permission"}}}"#) == nil)
        #expect(reason(#"{"code":16,"response":{"error":{"reason_code":"vault_permission"}}"#) == nil)
        for token in ["not_six_digits", "trivial_code", "wrong_passphrase", "unlock_retry_later", "unlock_attempts_exhausted", "account_code_required", "device_unlock_unavailable"] {
            #expect(reason(#"{"code":1,"response":{"kind":"error","error":{"code":"UnlockRetryLater","reason_code":""# + token + #""}}}"#) == token)
        }
        #expect(reason(#"{"code":1,"response":{"error":{"reason_code":"unlock_retry_later_by_peer"}}}"#) == nil)
    }
    private func typedName(_ frame: String) -> String? {
        var data = Array(frame.utf8)
        return data.withUnsafeMutableBufferPointer { bytes in
            var buffer = RamfluxBuffer(ptr: bytes.baseAddress, len: bytes.count)
            return rf_completion_typed_name(&buffer).map { String(cString: $0) }
        }
    }
    @Test func typedNameIsAllowlistedAndIgnoresDiagnosticProse() {
        let frame = #"{"code":1,"response":{"kind":"error","method":"conversation.edit","error":{"code":"edit_conflict","message":"diagnostic prose","details":{"target":1}},"body":{"code":7,"name":"edit_conflict","message":"diagnostic prose","details":{"target":1}}}}"#
        #expect(typedName(frame) == "edit_conflict")
        #expect(typedName(#"{"code":1,"response":{"error":{"code":"edit_conflict","message":"diagnostic prose"}}}"#) == "edit_conflict")
        #expect(typedName(#"{"code":1,"response":{"error":{"name":"target_deleted","message":"gone"}}}"#) == "target_deleted")
        #expect(typedName(#"{"code":1,"response":{"body":{"name":"not_a_code"},"error":{"code":7,"message":"diagnostic prose"}}}"#) == nil)
        #expect(typedName(#"{"code":0,"response":{"body":{"name":"edit_conflict"}}}"#) == nil)
        #expect(!frame.contains("diagnostic prose") || typedName(frame) == "edit_conflict")
    }
}
