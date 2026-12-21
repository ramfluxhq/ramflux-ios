// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import RamfluxCore
import AppData

/// The host owns this presentation capability and short-lived volatile ceremony buffers.
/// Replayable `OnboardingState` contains only opaque IDs and chip indices — never raw words or secrets.
/// Every buffer is zeroized via `memset_s` on submit, verify, cancel, conceal, disappear, expiry, and deinit.
@Observable @MainActor public final class SecureRecoverySlot {
    private var id: UUID?
    @ObservationIgnored private var display: RecoveryDisplay?
    /// Volatile 24-word ceremony snapshot (ASCII lowercase UTF-8 bytes per word).
    @ObservationIgnored private var volatileWords: [[UInt8]] = []
    /// Shuffled 12-entry candidate pool of 0-based indices into `volatileWords` (3 targets + 9 decoys).
    @ObservationIgnored private var chipPoolIndices: [Int] = []
    /// Three verified word slices held only between `.confirmPhrase` (or iCloud Keychain backup) and Core `confirm`.
    @ObservationIgnored private var verifiedWords: [[UInt8]] = []
    /// Keychain-loaded recovery phrase held only while completing `.recover`.
    @ObservationIgnored private var recoveryPhrase: SecretBytes?

    public init() {}

    public func install(id: UUID, display: RecoveryDisplay) {
        if self.display !== display {
            revoke()
        }
        self.id = id
        self.display = display
    }

    /// Erases only the one-time `RecoveryDisplay` while preserving the volatile challenge buffers
    /// that were just snapshotted for `.confirmPhrase` or Route B completion.
    public func revokeDisplayOnly() {
        display?.erase()
        display = nil
        id = nil
    }

    /// Zeroizes every secret held by this slot (display, 24-word snapshot, chip pool, verified words, and recovery phrase).
    public func revoke() {
        display?.erase()
        display = nil
        id = nil
        eraseVolatileSnapshot()
        eraseVerifiedWords()
        clearRecoveryPhrase()
    }

    public func presentation(for id: UUID) -> RecoveryDisplay? {
        self.id == id ? display : nil
    }

    /// Snapshots the 24 space-separated words from the active `RecoveryDisplay` into volatile byte slices.
    @discardableResult
    public func snapshotFromDisplay() -> Bool {
        guard let display else { return volatileWords.count == 24 }
        return snapshot(from: display)
    }

    /// Snapshots the 24 space-separated words from `display` into volatile byte slices.
    @discardableResult
    public func snapshot(from display: RecoveryDisplay) -> Bool {
        eraseVolatileSnapshot()
        var extracted: [[UInt8]] = []
        display.withDrawingBytes { raw in
            var current: [UInt8] = []
            for byte in raw {
                if byte == 32 {
                    if !current.isEmpty {
                        extracted.append(current)
                        current = []
                    }
                } else {
                    current.append(byte)
                }
            }
            if !current.isEmpty {
                extracted.append(current)
            }
        }
        guard extracted.count == 24 else {
            for index in extracted.indices { Self.zero(&extracted[index]) }
            return false
        }
        volatileWords = extracted
        return true
    }

    /// Copies the raw space-separated UTF-8 recovery phrase bytes from the active display (or volatile snapshot)
    /// into a single-use `SecretBytes` buffer for saving to iCloud Keychain.
    public func copyDisplayPhraseBytes() -> SecretBytes? {
        if let copy = display?.copyPhraseBytes() {
            return copy
        }
        guard volatileWords.count == 24 else { return nil }
        var joined: [UInt8] = []
        defer { Self.zero(&joined) }
        for (index, word) in volatileWords.enumerated() {
            if index > 0 { joined.append(32) }
            joined.append(contentsOf: word)
        }
        return try? joined.withUnsafeBytes { try SecretBytes(copying: $0) }
    }

    /// Builds a 12-word shuffled candidate chip pool (the 3 target positions + 9 distinct random decoys from the
    /// remaining 21 words) using `SystemRandomNumberGenerator`. Returns the pool size (12 on success, 0 otherwise).
    @discardableResult
    public func buildChipPool(targetPositions: [Int]) -> Int {
        chipPoolIndices = []
        guard volatileWords.count == 24, targetPositions.count == 3 else { return 0 }
        let targetIndices = targetPositions.map { $0 - 1 }
        guard targetIndices.allSatisfy({ (0..<24).contains($0) }), Set(targetIndices).count == 3 else { return 0 }
        let targetSet = Set(targetIndices)
        var rng = SystemRandomNumberGenerator()
        var decoys = (0..<24).filter { !targetSet.contains($0) }
        decoys.shuffle(using: &rng)
        var pool = targetIndices + decoys.prefix(9)
        pool.shuffle(using: &rng)
        chipPoolIndices = pool
        return pool.count
    }

    /// Borrows the 24-word volatile snapshot as space-separated UTF-8 bytes for direct CoreText drawing
    /// after returning from `.confirmPhrase` to `.savePhrase`. The temporary contiguous buffer is zeroized immediately.
    public func withVolatilePhraseBytes(_ draw: (UnsafeRawBufferPointer) -> Void) {
        guard volatileWords.count == 24 else { return }
        var joined: [UInt8] = []
        joined.reserveCapacity(256)
        defer { Self.zero(&joined) }
        for (index, word) in volatileWords.enumerated() {
            if index > 0 { joined.append(32) }
            joined.append(contentsOf: word)
        }
        joined.withUnsafeBytes { raw in
            if !raw.isEmpty { draw(raw) }
        }
    }

    /// Borrows the raw UTF-8 bytes of candidate chip `chipIndex` (`0..<12`) for direct CoreText drawing.
    public func withChipWordBytes(at chipIndex: Int, _ draw: (UnsafeRawBufferPointer) -> Void) {
        guard chipPoolIndices.indices.contains(chipIndex) else { return }
        let wordIndex = chipPoolIndices[chipIndex]
        guard volatileWords.indices.contains(wordIndex) else { return }
        volatileWords[wordIndex].withUnsafeBytes { raw in
            if !raw.isEmpty { draw(raw) }
        }
    }

    /// Pre-validates the 3 user-selected chip indices against the true target words before calling Core's 1-try confirm.
    /// Returns the set of mismatched slot indices (`0`, `1`, `2`). When empty (all 3 match), promotes the 3 verified
    /// words into `verifiedWords` and immediately zeroizes the 24-word snapshot and 12-chip pool.
    public func verifySelectedChips(_ selectedChipIndices: [Int], targetPositions: [Int]) -> Set<Int> {
        guard selectedChipIndices.count == 3, targetPositions.count == 3, volatileWords.count == 24 else {
            return [0, 1, 2]
        }
        var mismatched: Set<Int> = []
        for slot in 0..<3 {
            let chipIndex = selectedChipIndices[slot]
            let targetWordIndex = targetPositions[slot] - 1
            guard chipPoolIndices.indices.contains(chipIndex), volatileWords.indices.contains(targetWordIndex) else {
                mismatched.insert(slot)
                continue
            }
            let chosenWordIndex = chipPoolIndices[chipIndex]
            guard volatileWords.indices.contains(chosenWordIndex),
                  Self.constantTimeEqual(volatileWords[chosenWordIndex], volatileWords[targetWordIndex]) else {
                mismatched.insert(slot)
                continue
            }
        }
        guard mismatched.isEmpty else { return mismatched }
        eraseVerifiedWords()
        verifiedWords = targetPositions.map { volatileWords[$0 - 1] }
        eraseVolatileSnapshot()
        return []
    }

    /// Route B (iCloud Keychain backup confirmed by OS): extracts the 3 words required by Core's `hidden_challenge`
    /// from the volatile 24-word snapshot and immediately zeroizes the 24-word snapshot.
    @discardableResult
    public func extractVerifiedWordsFromSnapshot(targetPositions: [Int]) -> Bool {
        defer { eraseVolatileSnapshot() }
        guard volatileWords.count == 24, targetPositions.count == 3 else { return false }
        let indices = targetPositions.map { $0 - 1 }
        guard indices.allSatisfy({ (0..<24).contains($0) }) else { return false }
        eraseVerifiedWords()
        verifiedWords = indices.map { volatileWords[$0] }
        return true
    }

    /// Route B (iCloud Keychain backup confirmed by OS when phrase was fetched inline):
    /// extracts the 3 words at `targetPositions` directly from `phrase` (`SecretBytes`),
    /// consuming and zeroizing `phrase` immediately.
    @discardableResult
    public func installVerifiedWords(from phrase: SecretBytes, targetPositions: [Int]) -> Bool {
        defer { phrase.erase() }
        guard targetPositions.count == 3 else { return false }
        let indices = targetPositions.map { $0 - 1 }
        guard indices.allSatisfy({ (0..<24).contains($0) }) else { return false }
        var extracted: [[UInt8]] = []
        defer {
            for index in extracted.indices { Self.zero(&extracted[index]) }
        }
        let ok: Bool = (try? phrase.consume { raw in
            var current: [UInt8] = []
            for byte in raw {
                if byte == 32 {
                    if !current.isEmpty { extracted.append(current); current = [] }
                } else {
                    current.append(byte)
                }
            }
            if !current.isEmpty { extracted.append(current) }
            return extracted.count == 24
        }) ?? false
        guard ok else { return false }
        eraseVerifiedWords()
        verifiedWords = indices.map { extracted[$0] }
        return true
    }

    /// Consumes the 3 verified words into single-use `SecretBytes` buffers and immediately zeroizes local copies.
    public func takeVerifiedWords() -> [SecretBytes]? {
        defer { eraseVerifiedWords() }
        guard verifiedWords.count == 3 else { return nil }
        var result: [SecretBytes] = []
        for word in verifiedWords {
            guard let secret = try? word.withUnsafeBytes({ try SecretBytes(copying: $0) }) else {
                result.forEach { $0.erase() }
                return nil
            }
            result.append(secret)
        }
        return result
    }

    public func installRecoveryPhrase(_ phrase: SecretBytes) {
        clearRecoveryPhrase()
        recoveryPhrase = phrase
    }

    public func takeRecoveryPhrase() -> SecretBytes? {
        let secret = recoveryPhrase
        recoveryPhrase = nil
        return secret
    }

    public func clearRecoveryPhrase() {
        recoveryPhrase?.erase()
        recoveryPhrase = nil
    }

    public var hasVolatileSnapshot: Bool { !volatileWords.isEmpty }
    public var hasVerifiedWords: Bool { verifiedWords.count == 3 }
    public var hasRecoveryPhrase: Bool { recoveryPhrase != nil }

    private func eraseVolatileSnapshot() {
        for index in volatileWords.indices { Self.zero(&volatileWords[index]) }
        volatileWords.removeAll(keepingCapacity: false)
        chipPoolIndices.removeAll(keepingCapacity: false)
    }

    private func eraseVerifiedWords() {
        for index in verifiedWords.indices { Self.zero(&verifiedWords[index]) }
        verifiedWords.removeAll(keepingCapacity: false)
    }

    private static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<lhs.count { diff |= lhs[index] ^ rhs[index] }
        return diff == 0
    }

    private static func zero(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
        }
        bytes.removeAll(keepingCapacity: false)
    }

    deinit {
        display?.erase()
        recoveryPhrase?.erase()
        for index in volatileWords.indices {
            volatileWords[index].withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }
        for index in verifiedWords.indices {
            verifiedWords[index].withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }
    }
}
