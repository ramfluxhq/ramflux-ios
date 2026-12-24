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
    @Test func borrowedScannerExtractsAllowlistedPairingCodesAndRejectsUnknowns() {
        let closedPairingTokens = [
            "Busy", "InvalidInput", "Expired", "Retired", "WrongRole", "WrongContext", "Replay",
            "HeadChanged", "PrimaryRequired", "SasMismatch", "PublicationPending", "UpdateRequired",
            "VaultUnavailable", "NotFound", "NodeMismatch", "TransferCapacity",
            "TransferFloorsTooLarge", "ResumeRequired", "UntrustedPeer", "credential_input_refused",
        ]
        for token in closedPairingTokens {
            // Exact Core C ABI v2 completion shape (top-level + response.error reason_code).
            #expect(reason(#"{"code":28,"name":""# + token + #"","reason":""# + token + #"","reason_code":""# + token + #"","response":{"kind":"error","error":{"code":""# + token + #"","name":""# + token + #"","reason":""# + token + #"","reason_code":""# + token + #"","details":{}}}}"#) == token)
            // Top-level completion root reason_code fallback (no nested response.error).
            #expect(reason(#"{"code":29,"name":""# + token + #"","reason_code":""# + token + #""}"#) == token)
            // Unprojected error.code without reason_code.
            #expect(reason(#"{"code":28,"response":{"kind":"error","error":{"code":""# + token + #""}}}"#) == token)
            // Nested details.pairing token (e.g. ResumeRequired / UntrustedPeer / credential_input_refused).
            #expect(reason(#"{"code":9,"response":{"kind":"error","error":{"code":"PairingCode","details":{"pairing":""# + token + #""}}}}"#) == token)
            // Bus prose fallback "pairing <Code>".
            #expect(reason(#"{"code":28,"response":{"kind":"error","error":{"message":"pairing "# + token + #""}}}"#) == token)
        }
        // Reject unknown / peer-controlled / malformed / non-error frames.
        #expect(reason(#"{"code":0,"response":{"error":{"code":"Busy","reason_code":"Busy"}}}"#) == nil)
        #expect(reason(#"{"code":28,"reason_code":"Busy","response":{"error":{"reason_code":"peer-controlled"}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"code":"UnknownPairingToken"}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"details":{"pairing":"UnknownPairingToken"}}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"message":"pairing UnknownPairingToken"}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"message":"pairing Busy extra"}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"message":"pairing "}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"code":"Busy","code":"Expired"}}}"#) == nil)
        #expect(reason(#"{"code":28,"response":{"error":{"code":"Busy"}}"#) == nil)
    }
    private func effects(_ frame: String) -> String? {
        var data = Array(frame.utf8)
        return data.withUnsafeMutableBufferPointer { bytes in
            var buffer = RamfluxBuffer(ptr: bytes.baseAddress, len: bytes.count)
            return rf_completion_effects(&buffer).map { String(cString: $0) }
        }
    }
    @Test func completionEffectsReadsOnlyClosedEffectTokens() {
        #expect(effects(#"{"code":10,"effects":"none"}"#) == "none")
        #expect(effects(#"{"code":28,"effects":"refused"}"#) == "refused")
        #expect(effects(#"{"code":30,"effects":"unknown"}"#) == "unknown")
        #expect(effects(#"{"code":0,"effects":"none"}"#) == nil)
        #expect(effects(#"{"code":28,"effects":"peer-controlled"}"#) == nil)
        #expect(effects(#"{"code":28,"response":{"error":{"code":"Busy"}}}"#) == nil)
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
    @Test func borrowedScannerExtractsAccountDeleteAndUnlinkRefusals() {
        let tokens = [
            "mobile_client_required", "account_delete_mobile_primary_required",
            "primary_device_cannot_unlink_self", "primary_mobile_or_recovery_phrase_required",
            "confirmation_required", "invalid_recovery_phrase", "recovery_anchor_not_found",
            "stale_authority_epoch", "home_node_unreachable", "unlock_retry_later",
            "unlock_attempts_exhausted", "account_deleted", "account_busy",
            "credential_unavailable", "node_key_changed", "rate_limited",
            "agent_account_requires_owner", "invalid_argument",
        ]
        for token in tokens {
            #expect(reason(#"{"code":28,"reason_code":""# + token + #"","response":{"kind":"error","error":{"reason_code":""# + token + #""}}}"#) == token)
        }
        #expect(reason(#"{"code":28,"response":{"error":{"reason_code":"unlisted_delete_token"}}}"#) == nil)
    }
    @Test func borrowedScannerExtractsContactHomeProfileAndPresenceRefusals() {
        let reasonTokens = [
            "home_profile_stale", "home_profile_missing", "home_unpinned",
            "contact_request_pending", "ContactRequestPending", "presence_required",
            "account_command_backpressure", "NetworkingPending", "already_contact",
        ]
        for token in reasonTokens {
            #expect(reason(#"{"code":16,"effects":"unknown","reason_code":""# + token + #"","response":{"kind":"error","error":{"reason_code":""# + token + #""}}}"#) == token)
            #expect(reason(#"{"code":16,"effects":"unknown","response":{"kind":"error","error":{"code":""# + token + #""}}}"#) == token)
        }
        for typed in ["home_profile_stale", "home_profile_missing", "home_unpinned", "contact_request_pending"] {
            #expect(typedName(#"{"code":16,"response":{"kind":"error","error":{"code":""# + typed + #""}}}"#) == typed)
        }
        // Negative controls: ok completion or unallowlisted token yields nil.
        #expect(reason(#"{"code":0,"reason_code":"home_profile_stale","response":{"error":{"reason_code":"home_profile_stale"}}}"#) == nil)
        #expect(reason(#"{"code":16,"response":{"error":{"code":"unlisted_profile_error"}}}"#) == nil)
        #expect(typedName(#"{"code":16,"response":{"error":{"code":"unlisted_profile_error"}}}"#) == nil)
    }
}
