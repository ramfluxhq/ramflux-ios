// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore
#if canImport(UIKit)
import UIKit
#endif

/// Device pairing for both the inviting primary device (`device.pair.begin`, `status`, `confirm`, `approve`, `cancel`)
/// and the joining new device (`device.pair.join` with attended account-code setup, followed by `status`, `confirm`, `cancel`).
public protocol PairingRepository: Sendable {
    /// Starts a ceremony for a new device labelled `deviceName`. When `rendezvousQR` is provided, delivers the
    /// sealed invitation to the joining device's rendezvous slot instead of showing a sponsor QR code.
    func begin(account: String, deviceName: String, operationID: String, rendezvousQR: String?) async -> RepositoryResult<PairingInvitation>
    /// Joins an existing account using a parsed invitation (`PairingJoinInput`) and the new local six-digit
    /// account code (`SensitiveSubmission`), erasing both inputs on every path.
    func join(account: String, invitation: PairingJoinInput, submission: SensitiveSubmission, deviceName: String, operationID: String) async -> RepositoryResult<PairingProgress>
    func status(account: String, operation: PairingOperation) async -> RepositoryResult<PairingProgress>
    /// Records whether the seven symbols on both devices match. A positive answer re-reads the status first and
    /// refuses when the transcript changed since `shown`; a negative answer ends the ceremony on both devices.
    func confirm(account: String, shown: PairingProgress, matches: Bool, operationID: String) async -> RepositoryResult<PairingProgress>
    /// Approves or declines the joining device's enrolment proposal reviewed in `reviewed`.
    func approve(account: String, reviewed: PairingProgress, approved: Bool, operationID: String) async -> RepositoryResult<PairingProgress>
    func cancel(account: String, operation: PairingOperation, operationID: String) async -> RepositoryResult<PairingProgress>
}

public extension PairingRepository {
    func begin(account: String, deviceName: String, operationID: String) async -> RepositoryResult<PairingInvitation> {
        await begin(account: account, deviceName: deviceName, operationID: operationID, rendezvousQR: nil)
    }
    func join(account: String, invitation: PairingJoinInput, submission: SensitiveSubmission, deviceName: String, operationID: String) async -> RepositoryResult<PairingProgress> {
        invitation.erase(); submission.erase()
        return .failure(.sdkUnavailable)
    }
}

public struct NativePairingRepository: PairingRepository {
    private let gateway: ProxyGateway
    /// The rights a linked device receives: every capability, so the owner's own new device can take calls and join groups.
    static let capabilities = ["call", "group", "message", "register", "sync"]
    /// The device lease: the SDK's maximum branch lease (`MAX_BRANCH_LEASE_SECONDS`, 30 days).
    static let leaseSeconds: UInt64 = 2_592_000
    private let now: @Sendable () -> Date
    private let deviceLabel: @Sendable () -> String
    public init(client: RamfluxClient, now: @escaping @Sendable () -> Date = Date.init, deviceLabel: @escaping @Sendable () -> String = Self.defaultDeviceLabel) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client)); self.now = now; self.deviceLabel = deviceLabel
    }
    public static func defaultDeviceLabel() -> String {
        #if canImport(UIKit)
        return "iPhone"
        #else
        return "iPhone"
        #endif
    }

    public func begin(account: String, deviceName: String, operationID: String, rendezvousQR: String? = nil) async -> RepositoryResult<PairingInvitation> {
        guard let name = Self.validName(deviceName) else { return .failure(.pairing(.deviceName)) }
        let validatedQR: String?
        if let rendezvousQR {
            guard let parsed = PairingRendezvousQR.parse(rendezvousQR) else { return .failure(.pairing(.invalidRendezvousQR)) }
            validatedQR = parsed.rawPayload
        } else {
            validatedQR = nil
        }
        let start = UInt64(max(0, now().timeIntervalSince1970))
        let label = Self.validName(deviceLabel()) ?? "iPhone"
        var fields: [String: JSONValue] = [
            "schema": .string("ramflux.pairing.Begin.v2"), "version": .number(2), "display_name": .string(name),
            "device_label": .string(label), "platform": .string("ios"),
            "capabilities": .array(Self.capabilities.sorted().map(JSONValue.string)),
            "lease_not_before": .unsigned(start), "lease_expires_at": .unsigned(start + Self.leaseSeconds),
        ]
        if let validatedQR {
            fields["rendezvous_qr"] = .string(validatedQR)
        }
        let body: JSONValue = .object(fields)
        do {
            let context = try gateway.context(.devicePairBegin, account: account, operationID: operationID)
            let frame = try await gateway.proxy.performSecretRequestResponse(.devicePairBegin, context: context, body: body, secrets: [:])
            return .success(try SealedPairingFrame.invitation(frame))
        } catch { return .failure(Self.failure(error)) }
    }
    public func join(account: String, invitation: PairingJoinInput, submission: SensitiveSubmission, deviceName: String, operationID: String) async -> RepositoryResult<PairingProgress> {
        let requestID = invitation.requestID
        defer { invitation.erase(); submission.erase() }
        guard let name = Self.validName(deviceName) else { return .failure(.pairing(.deviceName)) }
        guard let token = invitation.takeToken(), let accountCode = submission.takeAccountCode() else { return .failure(.invalidInput) }
        let holder = OneShotCredential(accountCode)
        defer { holder.erase() }
        let body: JSONValue = .object([
            "schema": .string("ramflux.pairing.Join.v2"),
            "version": .number(2),
            "display_name": .string(name),
        ])
        do {
            let response = try await gateway.callAttendedSecret(.devicePairJoin, account: account, body: body, operationID: operationID,
                                                                secrets: ["token": .rawJSON(token)]) { action in
                guard action == .setup || action == .unlock else { return nil }
                return holder.take()
            }
            return .success(try Self.progress(response))
        } catch {
            let mapped = Self.failure(error)
            if mapped == .outcomeUnknown, let requestID {
                let operation = PairingOperation(id: requestID, generation: 1)
                for attempt in 0..<5 {
                    if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
                    if Task.isCancelled { break }
                    switch await status(account: account, operation: operation) {
                    case .success(let progress): return .success(progress)
                    case .failure(.pairing(.notFound)), .failure(.pairing(.busy)), .failure(.outcomeUnknown): continue
                    case .failure(let statusFailure): return .failure(statusFailure)
                    }
                }
            }
            return .failure(mapped)
        }
    }
    public func status(account: String, operation: PairingOperation) async -> RepositoryResult<PairingProgress> {
        await run(.devicePairStatus, account: account, operationID: nil, body: Self.base("StatusRequest", operation))
    }
    public func confirm(account: String, shown: PairingProgress, matches: Bool, operationID: String) async -> RepositoryResult<PairingProgress> {
        guard let transcript = shown.transcriptHash else { return .failure(.invalidInput) }
        if matches {
            switch await status(account: account, operation: shown.operation) {
            case .failure(let failure): return .failure(failure)
            case .success(let current):
                guard current.canCompare, current.transcriptHash == transcript, current.emoji == shown.emoji else { return .failure(.pairing(.comparisonChanged)) }
            }
        }
        var body = Self.base("Confirm", shown.operation)
        body["transcript_hash"] = .string(transcript); body["match"] = .bool(matches)
        return await run(.devicePairConfirm, account: account, operationID: operationID, body: body)
    }
    public func approve(account: String, reviewed: PairingProgress, approved: Bool, operationID: String) async -> RepositoryResult<PairingProgress> {
        guard reviewed.canApprove, let transcript = reviewed.transcriptHash, let proposal = reviewed.proposalHash else { return .failure(.invalidInput) }
        if approved {
            switch await status(account: account, operation: reviewed.operation) {
            case .failure(let failure): return .failure(failure)
            case .success(let current):
                guard current.canApprove, current.transcriptHash == transcript, current.proposalHash == proposal else { return .failure(.pairing(.comparisonChanged)) }
            }
        }
        var body = Self.base("Approve", reviewed.operation)
        body["transcript_hash"] = .string(transcript); body["proposal_hash"] = .string(proposal); body["approved"] = .bool(approved)
        return await run(.devicePairApprove, account: account, operationID: operationID, body: body)
    }
    public func cancel(account: String, operation: PairingOperation, operationID: String) async -> RepositoryResult<PairingProgress> {
        await run(.devicePairCancel, account: account, operationID: operationID, body: Self.base("Cancel", operation))
    }

    private func run(_ operation: SDKOperation, account: String, operationID: String?, body: [String: JSONValue]) async -> RepositoryResult<PairingProgress> {
        do { return .success(try Self.progress(await gateway.call(operation, account: account, body: .object(body), operationID: operationID))) }
        catch { return .failure(Self.failure(error)) }
    }
    private static func base(_ name: String, _ operation: PairingOperation) -> [String: JSONValue] {
        ["schema": .string("ramflux.pairing.\(name).v2"), "version": .number(2), "operation_id": .string(operation.id), "generation": .unsigned(operation.generation)]
    }
    /// The SDK's display-name rule (`local_dto::name`): at most 128 bytes of free text without control or format characters.
    public static func validName(_ value: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 128,
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) else { return nil }
        return name
    }
    /// Maps a `ramflux.pairing.LocalResult.v2` body with an `update` or `error` outcome.
    static func progress(_ body: JSONValue) throws -> PairingProgress {
        guard body["schema"]?.string == "ramflux.pairing.LocalResult.v2", let outcome = body["outcome"] else { throw AppFailure.invalidData }
        if outcome["tag"]?.string == "error" { throw AppFailure.pairing(PairingIssue.sdk(outcome["error"]?["code"]?.string) ?? .other) }
        guard outcome["tag"]?.string == "update", let value = outcome["value"] else { throw AppFailure.invalidData }
        guard let phase = value["phase"]?.string.flatMap(PairingPhase.init(rawValue:)), let generation = unsigned(value["generation"]), generation >= 1,
              let expires = unsigned(value["expires_at"]) else { throw AppFailure.invalidData }
        let emoji: [Int]? = try value["emoji_indices"].flatMap { indices in
            guard case .array(let rows) = indices else { return nil }
            let values = try rows.map { row -> Int in guard let index = unsigned(row), index <= 63 else { throw AppFailure.invalidData }; return Int(index) }
            guard values.count == 7 else { throw AppFailure.invalidData }
            return values
        }
        let capabilities = try ProxyGateway.rows(value, "capabilities").map { row -> String in guard let text = row.string else { throw AppFailure.invalidData }; return text }
        let peerName = value["peer_name"]?.string, peerDevice = value["peer_ref"]?["device_id"]?.string
        return PairingProgress(operation: PairingOperation(id: try ProxyGateway.text(value, "operation_id"), generation: generation), phase: phase,
            expiresAt: date(expires), transcriptHash: value["transcript_hash"]?.string, emoji: emoji, peerDeviceID: peerDevice, peerName: peerName,
            capabilities: capabilities, leaseNotBefore: date(unsigned(value["lease_not_before"]) ?? 0), leaseExpiresAt: date(unsigned(value["lease_expires_at"]) ?? 0),
            proposalHash: value["proposal_hash"]?.string, result: value["result"]?.string)
    }
    private static func date(_ seconds: UInt64) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    private static func unsigned(_ value: JSONValue?) -> UInt64? {
        switch value { case .unsigned(let v): v; case .number(let v): v >= 0 && v == v.rounded() ? UInt64(exactly: v) : nil; case .string(let v): UInt64(v); default: nil }
    }
    static func mapPairingToken(_ token: String?) -> AppFailure? {
        guard let token else { return nil }
        switch token {
        case "ResumeRequired": return .offline
        case "UntrustedPeer": return .nodeKeyMismatch
        default: return PairingIssue.sdk(token).map(AppFailure.pairing)
        }
    }
    private static func mapPairingFrame(_ frame: JSONValue?) -> AppFailure? {
        guard let frame else { return nil }
        let errorObject = frame["error"] ?? frame["response"]?["error"]
        if let nestedReason = errorObject?["reason_code"] {
            if let mapped = mapPairingToken(nestedReason.string) { return mapped }
        } else if let mapped = mapPairingToken(frame["reason_code"]?.string) ?? mapPairingToken(frame["reason"]?.string) {
            return mapped
        }
        if let mapped = mapPairingToken(errorObject?["code"]?.string)
            ?? mapPairingToken(errorObject?["details"]?["pairing"]?.string) {
            return mapped
        }
        // The bus reports `SdkError::PairingCode` as "pairing <Code>".
        if let message = errorObject?["message"]?.string, message.hasPrefix("pairing "),
           let mapped = mapPairingToken(String(message.dropFirst(8))) {
            return mapped
        }
        return nil
    }
    static func failure(_ error: any Error) -> AppFailure {
        if let failure = error as? AppFailure { return failure }
        if let failure = error as? CoreFailure {
            if let mapped = mapPairingToken(failure.reasonCode) ?? mapPairingToken(failure.reason) { return mapped }
            if let mapped = mapPairingFrame(failure.response) { return mapped }
            if AppFailure.credentialInputRefused(failure) { return .pairing(.credentialInputRefused) }
            // Sealed error fallback: preserve sealedResponse for AccountCodeIssue throttle waits (`retry_after_ms`),
            // and extract only closed allowlisted pairing tokens otherwise.
            if AccountCodeIssue.sdk(failure.reasonCode) == nil, let sealed = failure.sealedResponse,
               let mapped = SealedPairingFrame.refusalFailure(sealed) {
                return mapped
            }
        }
        return AppFailure.map(error)
    }
}

public struct UnavailablePairingRepository: PairingRepository {
    public init() {}
    public func begin(account: String, deviceName: String, operationID: String, rendezvousQR: String? = nil) async -> RepositoryResult<PairingInvitation> { .failure(.sdkUnavailable) }
    public func join(account: String, invitation: PairingJoinInput, submission: SensitiveSubmission, deviceName: String, operationID: String) async -> RepositoryResult<PairingProgress> { invitation.erase(); submission.erase(); return .failure(.sdkUnavailable) }
    public func status(account: String, operation: PairingOperation) async -> RepositoryResult<PairingProgress> { .failure(.sdkUnavailable) }
    public func confirm(account: String, shown: PairingProgress, matches: Bool, operationID: String) async -> RepositoryResult<PairingProgress> { .failure(.sdkUnavailable) }
    public func approve(account: String, reviewed: PairingProgress, approved: Bool, operationID: String) async -> RepositoryResult<PairingProgress> { .failure(.sdkUnavailable) }
    public func cancel(account: String, operation: PairingOperation, operationID: String) async -> RepositoryResult<PairingProgress> { .failure(.sdkUnavailable) }
}

/// Holds a one-shot `SecretBytes` account code for an attended `device.pair.join` callback and erases it on deinit.
private final class OneShotCredential: Sendable {
    private let secret: Mutex<SecretBytes?>
    init(_ secret: SecretBytes) { self.secret = Mutex(secret) }
    func take() -> SecretBytes? {
        secret.withLock { current in
            let taken = current
            current = nil
            return taken
        }
    }
    func erase() {
        secret.withLock { current in
            current?.erase()
            current = nil
        }
    }
    deinit { erase() }
}
