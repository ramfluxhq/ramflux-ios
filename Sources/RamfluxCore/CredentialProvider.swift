// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import CRamflux

/// The attended request core makes during one call: `unlock` (existing account code), `setup` (new account code
/// during `device.pair.join`, copied into both output and confirmation buffers), or `phrase` (24-word recovery
/// phrase during `account.delete` or `account.delete_with_recovery`).
public enum CredentialAction: String, Sendable { case unlock, setup, phrase }

/// Asks the host for the account code or recovery phrase of one attended call. Nil means the host refused (dismissed,
/// backgrounded, or no answer). The SDK copies the answer once and the bridge erases its copy on every path.
public typealias CredentialAsk = @Sendable (CredentialAction) async -> SecretBytes?

/// One attended call's exchange. The SDK callback thread waits here (at most 60 s) while the host answers.
/// An answer that arrives after the wait has ended is erased, never delivered.
final class CredentialExchange: Sendable {
    private struct State: Sendable { var answer: SecretBytes?; var started = false; var delivered = false; var abandoned = false }
    /// Synthetic `local_account_id` emitted by Core for pre-auth `account.delete_with_recovery` (`account_id == nil`).
    static let recoveryDeleteAccount = "recovery-account-delete"
    static let waitSeconds: Double = 60
    static let codeCapacity = 1024
    private let state = Mutex(State())
    private let signal = DispatchSemaphore(value: 0)
    /// The account the attended call was issued for. A prompt for any other account is refused.
    private let accountID: String?
    /// True only for `account.delete_with_recovery`, which carries `account_id == nil` and expects
    /// `action == .phrase` with `local_account_id == recoveryDeleteAccount`.
    private let allowRecoveryDeleteSentinel: Bool
    private let ask: CredentialAsk
    init(accountID: String?, allowRecoveryDeleteSentinel: Bool = false, ask: @escaping CredentialAsk) {
        self.accountID = accountID
        self.allowRecoveryDeleteSentinel = allowRecoveryDeleteSentinel
        self.ask = ask
    }
    /// Asks the host for the credential of `account` (the prompt's `local_account_id`). Nil when that is not the
    /// configured account or this single-use exchange has already run.
    /// Must be invoked from a non-cooperative OS thread (as Core's `spawn_blocking` callback does), never on the
    /// Swift Concurrency cooperative thread pool.
    func request(account: String, action: CredentialAction = .unlock) -> SecretBytes? {
        let matched: Bool = if allowRecoveryDeleteSentinel {
            accountID == nil && action == .phrase && account == Self.recoveryDeleteAccount
        } else if let accountID {
            accountID == account
        } else {
            false
        }
        guard matched else { return nil }
        let claimed = state.withLock { state -> Bool in
            guard !state.started, !state.abandoned else { return false }
            state.started = true
            return true
        }
        guard claimed else { return nil }
        Task.detached { [self] in deliver(await ask(action)) }
        _ = signal.wait(timeout: .now() + Self.waitSeconds)
        return state.withLock { state in
            state.abandoned = true
            let answer = state.answer
            state.answer = nil
            return answer
        }
    }
    private func deliver(_ answer: SecretBytes?) {
        let late: SecretBytes? = state.withLock { state in
            guard !state.abandoned, !state.delivered else { return answer }
            state.delivered = true; state.answer = answer
            return nil
        }
        late?.erase()
        signal.signal()
    }
    /// The `(action, local_account_id)` of an `unlock` or `setup` prompt. Any other action, or metadata that does not parse, yields nil.
    static func prompt(_ metadata: UnsafePointer<UInt8>, _ count: Int) -> (action: CredentialAction, account: String)? {
        guard count > 0, count <= 4096, let json = try? JSONValue.decode(Data(bytes: metadata, count: count)) else { return nil }
        guard let rawAction = json["action"]?.string, let action = CredentialAction(rawValue: rawAction),
              let account = json["local_account_id"]?.string else { return nil }
        return (action, account)
    }
    /// The `local_account_id` of an `unlock` prompt. Any other action, or metadata that does not parse, yields nil.
    static func unlockAccount(_ metadata: UnsafePointer<UInt8>, _ count: Int) -> String? {
        guard let parsed = prompt(metadata, count), parsed.action == .unlock else { return nil }
        return parsed.account
    }
}

/// The `CredentialProviderCallback` of `ramflux_v2_set_credential_provider`. `context` is the retained exchange.
let credentialProviderCallback: CredentialProviderCallback = { metadata, metadataLength, output, capacity, length, confirmOutput, confirmCapacity, confirmLength, context in
    confirmLength?.pointee = 0
    length?.pointee = 0
    guard let context, let metadata, let output, let length, let parsed = CredentialExchange.prompt(metadata, metadataLength) else { return 1 }
    let exchange = Unmanaged<CredentialExchange>.fromOpaque(context).takeUnretainedValue()
    guard let secret = exchange.request(account: parsed.account, action: parsed.action) else { return 1 }
    let copied = (try? secret.consume { bytes -> Bool in
        guard bytes.count > 0, bytes.count <= min(capacity, CredentialExchange.codeCapacity), let source = bytes.baseAddress else { return false }
        let raw = source.assumingMemoryBound(to: UInt8.self)
        if parsed.action == .setup {
            guard let confirmOutput, let confirmLength, bytes.count <= min(confirmCapacity, CredentialExchange.codeCapacity) else { return false }
            output.update(from: raw, count: bytes.count)
            length.pointee = bytes.count
            confirmOutput.update(from: raw, count: bytes.count)
            confirmLength.pointee = bytes.count
            return true
        }
        output.update(from: raw, count: bytes.count)
        length.pointee = bytes.count
        return true
    }) ?? false
    return copied ? 0 : 1
}
