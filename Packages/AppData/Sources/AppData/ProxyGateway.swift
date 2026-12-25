// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore

/// Internal gateway. Only AppData knows SDK operation names, envelopes and secret policy.
struct ProxyGateway: Sendable {
    let proxy: SDKProxy
    func context(_ operation: SDKOperation, account: String? = nil, operationID: String? = nil, deadline: UInt64 = defaultDeadlineMilliseconds) throws -> RequestContext {
        let resolvedOp: OperationID? = if let operationID { try OperationID(operationID) } else if operation.requiresOperationID { .fresh() } else { nil }
        return RequestContext(accountID: account, operationID: resolvedOp,
                              deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + deadline)
    }
    /// How long the bridge waits for one call before it cancels it.
    static let defaultDeadlineMilliseconds: UInt64 = 10_000
    /// Deadline for MLS op/deadline methods (`group.join`, `group.join.cancel`, `group.requests.decline`,
    /// `group.role.set`, `group.owner.transfer`, `group.dissolve`, `agent.group.join`): at most 30 s on first submit.
    static let mlsOperationDeadlineMilliseconds: UInt64 = 30_000
    /// A media `conversation.send` uploads inside the call and stays pending while the user has paused it;
    /// it is bounded by the prepare's 24-hour hard deadline, not by the default wait.
    static let mediaSendDeadlineMilliseconds: UInt64 = 86_400_000
    /// `long` marks a call that may stay pending for hours (a media `conversation.send`): the bridge
    /// polls it without holding a worker thread, so it never delays other calls.
    func call(_ operation: SDKOperation, account: String? = nil, body: JSONValue = .object([:]),
              operationID: String? = nil, secrets: [String: SecretField] = [:], deadline: UInt64 = defaultDeadlineMilliseconds, long: Bool = false) async throws -> JSONValue {
        let ctx = try context(operation, account: account, operationID: operationID, deadline: deadline)
        if operation.requiresSecureOutput {
            let value = operation.requiresSecureInput
                ? (long ? try await proxy.performLongSecretRequestResponse(operation, context: ctx, body: body, secrets: secrets)
                        : try await proxy.performSecretRequestResponse(operation, context: ctx, body: body, secrets: secrets))
                : try await proxy.performSecretResponse(operation, context: ctx, body: body)
            do { return try Self.body(value) }
            catch { if operation.requiresOperationID { throw AppFailure.outcomeUnknown }; throw error }
        }
        let frame = operation.requiresSecureInput
            ? try await proxy.performSecret(operation, context: ctx, body: body, secrets: secrets)
            : try await proxy.perform(operation, context: ctx, body: body)
        guard frame["ok"] == .bool(true), let body = frame["body"] else {
            throw operation.requiresOperationID ? AppFailure.outcomeUnknown : .invalidData
        }
        return body
    }
    /// Executes an approval or task-acceptance call, minting a user-presence proof via `account.presence.note`
    /// and retrying once if Core refuses the initial request with `presence_required`.
    func callWithPresenceProof(
        _ operation: SDKOperation,
        account: String,
        reference: String,
        body: [String: JSONValue],
        operationID: String? = nil
    ) async throws -> JSONValue {
        do {
            return try await call(operation, account: account, body: .object(body), operationID: operationID)
        } catch {
            guard Self.isPresenceRequired(error) else { throw error }
            let resolvedReference = Self.presenceReference(from: error) ?? reference
            let note = try await call(
                .accountPresenceNote,
                account: account,
                body: .object(["reference": .string(resolvedReference)])
            )
            let proof = try Self.text(note, "presence_proof")
            var retryBody = body
            retryBody["presence_proof"] = .string(proof)
            return try await call(operation, account: account, body: .object(retryBody), operationID: operationID)
        }
    }
    static func presenceReference(from error: any Error) -> String? {
        guard let failure = error as? CoreFailure else { return nil }
        let errorObject = failure.response?["error"]
        let candidate = errorObject?["details"]?["reference"]?.string
            ?? failure.response?["details"]?["reference"]?.string
        guard let candidate, !candidate.isEmpty, candidate.utf8.count <= 512 else { return nil }
        return candidate
    }
    static func isPresenceRequired(_ error: any Error) -> Bool {
        guard let failure = error as? CoreFailure else { return false }
        let errorObject = failure.response?["error"]
        let tokens = [
            failure.reasonCode,
            failure.typedName,
            failure.reason,
            errorObject?["reason_code"]?.string,
            errorObject?["code"]?.string,
            errorObject?["name"]?.string,
        ].compactMap { $0 }
        return tokens.contains("presence_required")
    }
    /// A call that may ask the host for the account code (`account.app_lock.configure` only). The frame is read as `call` reads it.
    func callAttended(_ operation: SDKOperation, account: String, body: JSONValue, operationID: String, credentials: @escaping CredentialAsk) async throws -> JSONValue {
        // The core waits up to 60 s for the account code inside this call: the deadline must outlast that wait.
        let base = try context(operation, account: account, operationID: operationID)
        let ctx = RequestContext(accountID: base.accountID, operationID: base.operationID,
                                 deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + Self.attendedDeadlineMilliseconds)
        let frame = try await proxy.performAttended(operation, context: ctx, body: body, credentials: credentials)
        guard frame["ok"] == .bool(true), let body = frame["body"] else { throw AppFailure.outcomeUnknown }
        return body
    }
    /// Attended secret request/response (`device.pair.join`, `account.delete`, `account.delete_with_recovery`):
    /// answers the SDK's `setup`, `unlock`, or `phrase` prompt through `credentials`.
    func callAttendedSecret(_ operation: SDKOperation, account: String?, body: JSONValue, operationID: String,
                            secrets: [String: SecretField] = [:], deadline: UInt64 = Self.attendedDeadlineMilliseconds,
                            credentials: @escaping CredentialAsk) async throws -> JSONValue {
        let ctx = try context(operation, account: account, operationID: operationID, deadline: deadline)
        let frame = try await proxy.performAttendedSecretRequestResponse(operation, context: ctx, body: body, secrets: secrets, credentials: credentials)
        do { return try Self.body(frame) }
        catch { throw AppFailure.outcomeUnknown }
    }
    /// 60 s for the account code plus the configure itself.
    static let attendedDeadlineMilliseconds: UInt64 = 90_000
    /// 120 s deadline for `account.delete` and `account.delete_with_recovery`.
    static let accountDeleteDeadlineMilliseconds: UInt64 = 120_000
    /// 60 s deadline for `device.unlink_self`.
    static let unlinkSelfDeadlineMilliseconds: UInt64 = 60_000
    static func body(_ value: SecretBytes) throws -> JSONValue {
        try value.consume { bytes in
            let frame = try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
            guard frame["code"] == .number(0), frame["response"]?["ok"] == .bool(true), let body = frame["response"]?["body"] else { throw AppFailure.invalidData }
            return body
        }
    }
    /// The rows of an array field. There is no row-count ceiling: the size guard is the bridge's byte ceiling
    /// (`CoreLimits.frameBytes`, 1 MiB per response, enforced before JSON decoding in RamfluxCore), so a
    /// response can never hold more rows than fit in 1 MiB, whatever their count.
    static func rows(_ body: JSONValue, _ key: String) throws -> [JSONValue] {
        guard case .array(let values) = body[key] else { throw AppFailure.invalidData }; return values
    }
    /// Rows a snapshot path maps per decode step before it yields; bounded work between suspension points.
    static let decodeChunk = 1_024
    /// Maps the rows of an unpaged snapshot in bounded chunks, off the main actor, yielding and checking
    /// cancellation between chunks so a large roster neither blocks an executor nor outlives its reader.
    @concurrent static func mapRows<Row: Sendable>(_ body: JSONValue, _ key: String, _ transform: @Sendable (JSONValue) throws -> Row) async throws -> [Row] {
        let values = try rows(body, key)
        var mapped: [Row] = []; mapped.reserveCapacity(values.count)
        var start = 0
        while start < values.count {
            try Task.checkCancellation()
            let end = min(start + decodeChunk, values.count)
            for value in values[start..<end] { mapped.append(try transform(value)) }
            start = end
            if start < values.count { await Task.yield() }
        }
        return mapped
    }
    static func text(_ body: JSONValue, _ key: String) throws -> String {
        guard let value = body[key]?.string, !value.isEmpty, value.utf8.count <= 65_536 else { throw AppFailure.invalidData }; return value
    }
    static func integer(_ value: JSONValue?) -> Int64? {
        switch value { case .string(let v): Int64(v); case .number(let v): Int64(exactly: v); case .unsigned(let v): Int64(exactly: v); default: nil }
    }
}
