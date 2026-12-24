// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#include "secure_buffer.h"
#include <string.h>

// Borrowed spans only: never copy a secret-marked frame or return peer-controlled text.
struct span { const unsigned char *p; size_t n; };
struct parser { const unsigned char *p; size_t n, i; };
static void ws(struct parser *s) {
    while (s->i < s->n && strchr(" \r\n\t", s->p[s->i]) && s->p[s->i]) ++s->i;
}
static int string(struct parser *s, struct span *out) {
    if (s->i >= s->n || s->p[s->i++] != '"') return 0;
    size_t start = s->i;
    while (s->i < s->n) {
        unsigned char c = s->p[s->i++];
        if (c == '"') { *out = (struct span){s->p + start, s->i - start - 1}; return 1; }
        if (c < 32) return 0;
        if (c == '\\') {
            if (s->i >= s->n) return 0;
            c = s->p[s->i++];
            if (c == 'u') {
                for (unsigned j = 0; j < 4; ++j) {
                    if (s->i >= s->n || !strchr("0123456789abcdefABCDEF", s->p[s->i]) || !s->p[s->i]) return 0;
                    ++s->i;
                }
            } else if (!strchr("\"\\/bfnrt", c) || !c) return 0;
        }
    }
    return 0;
}
static int skip(struct parser *s, unsigned depth) {
    if (depth > 64) return 0;
    ws(s); if (s->i >= s->n) return 0;
    unsigned char c = s->p[s->i];
    if (c == '"') { struct span ignored; return string(s, &ignored); }
    if (c == '{' || c == '[') {
        unsigned char end = c == '{' ? '}' : ']'; ++s->i; ws(s);
        if (s->i < s->n && s->p[s->i] == end) { ++s->i; return 1; }
        for (;;) {
            if (c == '{') { struct span key; if (!string(s, &key)) return 0; ws(s); if (s->i >= s->n || s->p[s->i++] != ':') return 0; }
            if (!skip(s, depth + 1)) return 0;
            ws(s); if (s->i >= s->n) return 0;
            unsigned char next = s->p[s->i++];
            if (next == end) return 1;
            if (next != ',') return 0;
            ws(s);
        }
    }
    size_t start = s->i;
    while (s->i < s->n && !strchr(",]} \r\n\t", s->p[s->i]) && s->p[s->i]) ++s->i;
    return s->i > start;
}
static int equal(struct span s, const char *literal) { return s.n == strlen(literal) && memcmp(s.p, literal, s.n) == 0; }
static int field(struct span object, const char *name, struct span *out) {
    struct parser s = {object.p, object.n, 0}; ws(&s);
    if (s.i >= s.n || s.p[s.i++] != '{') return 0;
    int found = 0;
    for (;;) {
        ws(&s); if (s.i >= s.n) return 0;
        if (s.p[s.i] == '}') return found;
        struct span key; if (!string(&s, &key)) return 0;
        ws(&s); if (s.i >= s.n || s.p[s.i++] != ':') return 0;
        ws(&s); size_t start = s.i;
        if (!skip(&s, 0)) return 0;
        if (equal(key, name)) {
            if (found) return 0;
            *out = (struct span){s.p + start, s.i - start}; found = 1;
        }
        ws(&s); if (s.i >= s.n) return 0;
        if (s.p[s.i] == '}') return found;
        if (s.p[s.i++] != ',') return 0;
    }
}
static int parse_string(struct span encoded, struct span *out) {
    struct parser s = {encoded.p, encoded.n, 0};
    return string(&s, out) && s.i == s.n;
}
static const char *allow_pairing(struct span value) {
    static const char *const allowed[] = {
        "Busy", "InvalidInput", "Expired", "Retired", "WrongRole", "WrongContext", "Replay",
        "HeadChanged", "PrimaryRequired", "SasMismatch", "PublicationPending", "UpdateRequired",
        "VaultUnavailable", "NotFound", "NodeMismatch", "TransferCapacity",
        "TransferFloorsTooLarge", "ResumeRequired", "UntrustedPeer", "credential_input_refused"
    };
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); ++i) if (equal(value, allowed[i])) return allowed[i];
    return NULL;
}
static const char *allow_reason(struct span value) {
    static const char *const allowed[] = {"vault_permission", "vault_locked", "vault_missing", "vault_corrupt", "vault_busy", "vault_primary_unavailable",
        "not_six_digits", "trivial_code", "wrong_passphrase", "unlock_retry_later", "unlock_attempts_exhausted", "account_code_required", "device_unlock_unavailable",
        "card_session_expired", "card_session_inactive", "card_session_limit", "card_session_refused", "card_session_stale", "card_session_busy",
        "card_limit_exceeded", "app_locked", "reauth_required", "CustodyConfirmationFailed", "CustodySetupInvalid", "CustodyExpired",
        "CustodyConfirmRejected", "operation_id",
        // The task refusals a card approval answers (`task.resolve`, `grant.approve|deny` are sealed on the C ABI).
        "stale_revision", "decision_consumed", "decision_mismatch", "terminal", "not_found",
        // Mobile-only account deletion & secondary self-unlink refusals.
        "mobile_client_required", "account_delete_mobile_primary_required", "primary_device_cannot_unlink_self",
        "primary_mobile_or_recovery_phrase_required", "confirmation_required", "invalid_recovery_phrase",
        "recovery_anchor_not_found", "stale_authority_epoch", "home_node_unreachable", "account_deleted",
        "account_busy", "account_command_backpressure", "credential_unavailable", "node_key_changed", "rate_limited",
        "agent_account_requires_owner", "invalid_argument", "home_profile_stale", "home_profile_missing",
        "home_unpinned", "contact_request_pending", "ContactRequestPending", "presence_required",
        "NetworkingPending", "already_contact"};
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); ++i) if (equal(value, allowed[i])) return allowed[i];
    return allow_pairing(value);
}
const char *rf_completion_refusal_reason(const struct RamfluxBuffer *buffer) {
    int32_t code = 0;
    if (!rf_completion_code(buffer, &code) || code == 0) return NULL;
    struct span response, error, encoded, reason;
    struct parser whole = {buffer->ptr, buffer->len, 0};
    if (!skip(&whole, 0)) return NULL;
    ws(&whole); if (whole.i != whole.n) return NULL;
    struct span root = {buffer->ptr, buffer->len};
    int have_error = field(root, "response", &response) && field(response, "error", &error);
    // The nested `response.error.reason_code` wins; the completion root's own `reason_code` is the fallback (the SDK
    // writes the resolved token there for every failed completion).
    if (have_error && field(error, "reason_code", &encoded)) {
        if (parse_string(encoded, &reason)) {
            const char *matched = allow_reason(reason);
            if (matched) return matched;
        }
    } else if (field(root, "reason_code", &encoded)) {
        if (parse_string(encoded, &reason)) {
            const char *matched = allow_reason(reason);
            if (matched) return matched;
        }
    }
    if (have_error) {
        if (field(error, "code", &encoded) && parse_string(encoded, &reason)) {
            const char *matched = allow_reason(reason);
            if (matched) return matched;
        }
        struct span details;
        if (field(error, "details", &details) && field(details, "pairing", &encoded) && parse_string(encoded, &reason)) {
            const char *matched = allow_pairing(reason);
            if (matched) return matched;
        }
        if (field(error, "message", &encoded) && parse_string(encoded, &reason) && reason.n > 8 && memcmp(reason.p, "pairing ", 8) == 0) {
            struct span suffix = {reason.p + 8, reason.n - 8};
            const char *matched = allow_pairing(suffix);
            if (matched) return matched;
        }
    }
    return NULL;
}
const char *rf_completion_effects(const struct RamfluxBuffer *buffer) {
    int32_t code = 0;
    if (!rf_completion_code(buffer, &code) || code == 0) return NULL;
    struct parser whole = {buffer->ptr, buffer->len, 0};
    if (!skip(&whole, 0)) return NULL;
    ws(&whole); if (whole.i != whole.n) return NULL;
    struct span root = {buffer->ptr, buffer->len}, encoded, value;
    if (!field(root, "effects", &encoded) || !parse_string(encoded, &value)) return NULL;
    static const char *const allowed[] = {"none", "refused", "unknown"};
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); ++i) if (equal(value, allowed[i])) return allowed[i];
    return NULL;
}
static const char *allow_typed(struct span reason) {
    static const char *const allowed[] = {
        "invalid_argument", "invalid_json", "peer_upgrade_required", "storage_capacity",
        "schema_reset_required", "resync_required", "edit_conflict", "not_authorized",
        "target_not_found", "target_deleted", "payload_too_large", "rate_limited",
        "ephemeral_unavailable", "crypto_failure", "not_connected", "internal",
        "home_profile_stale", "home_profile_missing", "home_unpinned", "contact_request_pending"
    };
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); ++i) if (equal(reason, allowed[i])) return allowed[i];
    return NULL;
}
static const char *named_string(struct span object, const char *name) {
    struct span encoded, value;
    if (!field(object, name, &encoded)) return NULL;
    struct parser s = {encoded.p, encoded.n, 0};
    if (!string(&s, &value) || s.i != s.n) return NULL;
    return allow_typed(value);
}
const char *rf_completion_typed_name(const struct RamfluxBuffer *buffer) {
    int32_t code = 0;
    if (!buffer || !rf_completion_code(buffer, &code) || code == 0 || !buffer->ptr) return NULL;
    struct parser whole = {buffer->ptr, buffer->len, 0};
    if (!skip(&whole, 0)) return NULL;
    ws(&whole); if (whole.i != whole.n) return NULL;
    struct span root = {buffer->ptr, buffer->len}, response, nested;
    if (!field(root, "response", &response)) return NULL;
    if (field(response, "body", &nested)) {
        const char *name = named_string(nested, "name");
        if (name) return name;
    }
    if (!field(response, "error", &nested)) return NULL;
    const char *name = named_string(nested, "name");
    if (name) return name;
    return named_string(nested, "code");
}
// The completion root's own `reason` token, for a sealed response whose body is never decoded. The SDK writes the
// username directory's closed code set there (`directory_unavailable`, ...); anything else yields NULL.
const char *rf_completion_directory_reason(const struct RamfluxBuffer *buffer) {
    int32_t code = 0;
    if (!buffer || !buffer->ptr || !rf_completion_code(buffer, &code) || code == 0) return NULL;
    struct parser whole = {buffer->ptr, buffer->len, 0};
    if (!skip(&whole, 0)) return NULL;
    ws(&whole); if (whole.i != whole.n) return NULL;
    struct span root = {buffer->ptr, buffer->len}, encoded, reason;
    if (!field(root, "reason", &encoded)) return NULL;
    struct parser s = {encoded.p, encoded.n, 0};
    if (!string(&s, &reason) || s.i != s.n) return NULL;
    static const char *const allowed[] = {
        "authentication_required", "invalid_username", "invalid_profile", "invalid_avatar", "username_taken", "username_held",
        "username_reserved", "rate_limited", "capacity", "directory_unavailable", "unsupported_version", "operation_pending",
        "stale_epoch", "replay", "ownership_mismatch", "signature_invalid", "not_found", "key_changed", "name_changed",
        "stale_profile", "profile_rollback", "profile_equivocation", "profile_downgrade", "clock_unsafe", "migration_required",
        "account_deleted"
    };
    for (size_t i = 0; i < sizeof(allowed) / sizeof(allowed[0]); ++i) if (equal(reason, allowed[i])) return allowed[i];
    return NULL;
}
