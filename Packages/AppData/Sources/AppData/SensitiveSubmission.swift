// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore

/// One-shot user input. UIKit owns its unavoidable editor strings; application buffers erase on use.
public final class SensitiveSubmission: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    private let fields: [String: SecretField]
    private let buffers: [SecretBytes]
    private let used = Mutex(false)
    public var description: String { "SensitiveSubmission" }
    public var debugDescription: String { description }
    public static func == (lhs: SensitiveSubmission, rhs: SensitiveSubmission) -> Bool { lhs === rhs }
    /// How the `passphrase` field is checked when it carries the six-digit account code.
    public enum AccountCodeRule: Sendable { case existing, new }
    /// Set when the account code fails the local rule; the submission must then be erased, not sent.
    public let accountCodeIssue: AccountCodeIssue?
    /// How the `passphrase` field is checked when it carries a backup archive passphrase.
    public enum ArchivePassphraseRule: Sendable { case existing, new }
    /// Set when an archive passphrase fails the local pre-check; the submission must then be erased, not sent.
    public let archivePassphraseIssue: BackupIssue?
    /// `accountCode` checks `passphrase` (and, for `.new`, its repeat under `passphraseRepeat`, which is
    /// compared and erased here and never sent). The check reads transient bytes that are zeroed after use.
    /// `archivePassphrase` pre-checks `passphrase` against the SDK's archive rule (at least 15 Unicode scalars,
    /// counted before NFC; the SDK remains authoritative and also refuses common passphrases) and, for `.new`,
    /// compares it with `passphraseRepeat`, which is never sent.
    public init(values: [String: String], accountCode: AccountCodeRule? = nil, archivePassphrase: ArchivePassphraseRule? = nil) {
        var fields: [String: SecretField] = [:], buffers: [SecretBytes] = []
        accountCodeIssue = accountCode.flatMap { rule in
            if let current = values["oldPassphrase"], let issue = Self.check(current, repeated: nil, rule: .existing) { return issue }
            return Self.check(values["passphrase"], repeated: values["passphraseRepeat"], rule: rule)
        }
        archivePassphraseIssue = archivePassphrase.flatMap { Self.checkArchive(values["passphrase"], repeated: values["passphraseRepeat"], rule: $0) }
        // `oldPassphrase` is the current account code when changing it; it is sent as `old_passphrase`.
        for (key, field) in [("passphrase", "passphrase"), ("phrase", "phrase"), ("oldPassphrase", "old_passphrase")] {
            if let value = values[key], !value.isEmpty, value.utf8.count <= 4096,
               let buffer = try? Array(value.utf8).withUnsafeBytes({ try SecretBytes(copying: $0) }) {
                fields[field] = .text(buffer); buffers.append(buffer)
            }
        }
        let words = ["word1", "word2", "word3"].compactMap { key -> SecretBytes? in
            guard let word = values[key], !word.isEmpty, word.utf8.count <= 128 else { return nil }
            return try? Array(word.utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        if words.count == 3 { fields["words"] = .words(words); buffers += words }
        self.fields = fields; self.buffers = buffers
    }
    /// Submission carrying a manual six-digit account code from `values` combined with three
    /// already-verified recovery words in erasable byte buffers (never converted back to String).
    public init(values: [String: String], preverifiedWords: [SecretBytes], accountCode: AccountCodeRule? = .new) {
        var fields: [String: SecretField] = [:], buffers: [SecretBytes] = []
        accountCodeIssue = accountCode.flatMap { rule in
            Self.check(values["passphrase"], repeated: values["passphraseRepeat"], rule: rule)
        }
        archivePassphraseIssue = nil
        if let value = values["passphrase"], !value.isEmpty, value.utf8.count <= 4096,
           let buffer = try? Array(value.utf8).withUnsafeBytes({ try SecretBytes(copying: $0) }) {
            fields["passphrase"] = .text(buffer); buffers.append(buffer)
        }
        if preverifiedWords.count == 3 {
            fields["words"] = .words(preverifiedWords)
            buffers += preverifiedWords
        } else {
            preverifiedWords.forEach { $0.erase() }
        }
        self.fields = fields; self.buffers = buffers
    }
    /// Submission built purely from erasable byte buffers (e.g. hardware biometric unlock or
    /// biometric-generated creation code with pre-verified challenge words). Never creates a String.
    public init(accountCode: SecretBytes, preverifiedWords: [SecretBytes]? = nil, rule: AccountCodeRule = .existing) {
        var fields: [String: SecretField] = [:], buffers: [SecretBytes] = []
        var checkedIssue: AccountCodeIssue? = .notSixDigits
        let copiedCode: SecretBytes? = try? accountCode.consume { raw in
            switch rule {
            case .existing: checkedIssue = AccountCode.isWellFormed(raw) ? nil : .notSixDigits
            case .new: checkedIssue = AccountCode.issue(forNew: raw)
            }
            return try SecretBytes(copying: raw)
        }
        accountCodeIssue = checkedIssue
        archivePassphraseIssue = nil
        if let copiedCode {
            fields["passphrase"] = .text(copiedCode)
            buffers.append(copiedCode)
        }
        if let preverifiedWords {
            if preverifiedWords.count == 3 {
                fields["words"] = .words(preverifiedWords)
                buffers += preverifiedWords
            } else {
                preverifiedWords.forEach { $0.erase() }
            }
        }
        self.fields = fields; self.buffers = buffers
    }
    /// Submission combining a Keychain-loaded recovery phrase (`SecretBytes`, never a String) with
    /// an entered account code from `values`.
    public init(phrase: SecretBytes, values: [String: String], accountCode: AccountCodeRule? = .existing) {
        var fields: [String: SecretField] = [:], buffers: [SecretBytes] = []
        accountCodeIssue = accountCode.flatMap { rule in
            Self.check(values["passphrase"], repeated: values["passphraseRepeat"], rule: rule)
        }
        archivePassphraseIssue = nil
        if let value = values["passphrase"], !value.isEmpty, value.utf8.count <= 4096,
           let buffer = try? Array(value.utf8).withUnsafeBytes({ try SecretBytes(copying: $0) }) {
            fields["passphrase"] = .text(buffer); buffers.append(buffer)
        }
        fields["phrase"] = .text(phrase)
        buffers.append(phrase)
        self.fields = fields; self.buffers = buffers
    }
    /// Submission combining a Keychain-loaded recovery phrase (`SecretBytes`) with a `SecretBytes` account code.
    public init(phrase: SecretBytes, accountCode: SecretBytes) {
        var fields: [String: SecretField] = [:], buffers: [SecretBytes] = []
        var checkedIssue: AccountCodeIssue? = .notSixDigits
        let copiedCode: SecretBytes? = try? accountCode.consume { raw in
            checkedIssue = AccountCode.isWellFormed(raw) ? nil : .notSixDigits
            return try SecretBytes(copying: raw)
        }
        accountCodeIssue = checkedIssue
        archivePassphraseIssue = nil
        if let copiedCode {
            fields["passphrase"] = .text(copiedCode)
            buffers.append(copiedCode)
        }
        fields["phrase"] = .text(phrase)
        buffers.append(phrase)
        self.fields = fields; self.buffers = buffers
    }
    /// Returns true if this submission already carries all three recovery verification words.
    public var hasWords: Bool {
        fields["words"] != nil
    }
    /// Returns true if this submission already carries a recovery phrase.
    public var hasPhrase: Bool {
        fields["phrase"] != nil
    }
    /// Returns a fresh `SecretBytes` copy of the `passphrase` field without erasing it, or nil if absent/taken.
    /// Used only to attach pre-verified challenge words or a Keychain-loaded phrase before dispatching.
    public func extractPassphraseCopy() -> SecretBytes? {
        takeAccountCode()
    }
    private static func check(_ code: String?, repeated: String?, rule: AccountCodeRule) -> AccountCodeIssue? {
        var entered = Array((code ?? "").utf8), again = Array((repeated ?? "").utf8)
        defer { zero(&entered); zero(&again) }
        return entered.withUnsafeBytes { bytes -> AccountCodeIssue? in
            switch rule {
            case .existing: return AccountCode.isWellFormed(bytes) ? nil : .notSixDigits
            case .new:
                if let issue = AccountCode.issue(forNew: bytes) { return issue }
                return again.withUnsafeBytes { AccountCode.equal(bytes, $0) } ? nil : .mismatch
            }
        }
    }
    private static func checkArchive(_ passphrase: String?, repeated: String?, rule: ArchivePassphraseRule) -> BackupIssue? {
        guard let passphrase, !passphrase.isEmpty else { return .passphraseEmpty }
        guard rule == .new else { return nil }
        guard passphrase.unicodeScalars.count >= BackupIssue.minimumScalars else { return .passphraseTooShort }
        var entered = Array(passphrase.utf8), again = Array((repeated ?? "").utf8)
        defer { zero(&entered); zero(&again) }
        return entered.withUnsafeBytes { bytes in again.withUnsafeBytes { AccountCode.equal(bytes, $0) } } ? nil : .passphraseMismatch
    }
    private static func zero(_ bytes: inout [UInt8]) { bytes.withUnsafeMutableBytes { if let base = $0.baseAddress { _ = memset_s(base, $0.count, 0, $0.count) } } }
    func take() -> [String: SecretField]? { used.withLock { taken in guard !taken else { return nil }; taken = true; return fields } }
    /// The six-digit account code this submission carries, handed over once as its own copy: the submission erases its
    /// buffers on deinit, so the caller must not share them. Other fields are erased. Nil when absent or taken.
    public func takeAccountCode() -> SecretBytes? {
        guard var fields = take() else { return nil }
        let code = fields.removeValue(forKey: "passphrase")
        for field in fields.values {
            switch field { case .text(let secret), .rawJSON(let secret): secret.erase(); case .words(let words): words.forEach { $0.erase() } }
        }
        guard case .text(let secret)? = code, let copy = try? secret.consume({ try SecretBytes(copying: $0) }) else { return nil }
        return copy
    }
    /// The 24-word recovery phrase this submission carries, handed over once as its own copy.
    /// Other fields are erased immediately. Nil when absent or already taken.
    public func takeRecoveryPhrase() -> SecretBytes? {
        guard var fields = take() else { return nil }
        let phrase = fields.removeValue(forKey: "phrase")
        for field in fields.values {
            switch field { case .text(let secret), .rawJSON(let secret): secret.erase(); case .words(let words): words.forEach { $0.erase() } }
        }
        guard case .text(let secret)? = phrase, let copy = try? secret.consume({ try SecretBytes(copying: $0) }) else { return nil }
        return copy
    }
    public func erase() { buffers.forEach { $0.erase() }; used.withLock { $0 = true } }
    deinit { buffers.forEach { $0.erase() } }
}
public final class RecoveryDisplay: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    private let storage: SecureDisplayBytes
    init(_ frame: SecretBytes) throws { storage = try SecureDisplayBytes(phraseFrame: frame) }
    public var description: String { "RecoveryDisplay" }
    public var debugDescription: String { description }
    public static func == (lhs: RecoveryDisplay, rhs: RecoveryDisplay) -> Bool { lhs === rhs }
    public func withDrawingBytes(_ draw: (UnsafeRawBufferPointer) -> Void) { storage.withBytes(draw) }
    /// Copies the raw space-separated UTF-8 recovery phrase bytes into an erasable `SecretBytes` buffer.
    public func copyPhraseBytes() -> SecretBytes? {
        var copy: SecretBytes?
        storage.withBytes { raw in
            copy = try? SecretBytes(copying: raw)
        }
        return copy
    }
    public func erase() { storage.erase() }
}
