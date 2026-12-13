// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1)))
struct SystemCredentialStoreTests {
    @Test func generatedRandomCodePairProducesMatchingNonTrivialSixDigitCodes() throws {
        for _ in 0..<20 {
            let pair = try #require(AccountCode.generateRandomCodePair())
            let firstBytes = try pair.0.consume { Array($0) }
            let secondBytes = try pair.1.consume { Array($0) }
            #expect(firstBytes == secondBytes)
            #expect(firstBytes.count == AccountCode.digits)
            let issue = firstBytes.withUnsafeBytes { AccountCode.issue(forNew: $0) }
            #expect(issue == nil)
        }
    }

    @Test func sensitiveSubmissionAcceptsPreverifiedWordsAndBiometricCodeWithoutStrings() throws {
        let code = try #require(AccountCode.generateRandomCode())
        let words = try ["alpha", "bravo", "charlie"].map { word in
            try Array(word.utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        }
        let submission = SensitiveSubmission(accountCode: code, preverifiedWords: words, rule: .new)
        #expect(submission.accountCodeIssue == nil)
        #expect(submission.hasWords)
        let taken = try #require(submission.take())
        #expect(taken["passphrase"] != nil)
        #expect(taken["words"] != nil)
        submission.erase()
    }

    @Test func sensitiveSubmissionCombinesKeychainPhraseAndAccountCode() throws {
        let phrase = try Array("one two three four".utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        let code = try Array("482915".utf8).withUnsafeBytes { try SecretBytes(copying: $0) }
        let submission = SensitiveSubmission(phrase: phrase, accountCode: code)
        #expect(submission.accountCodeIssue == nil)
        #expect(submission.hasPhrase)
        let taken = try #require(submission.take())
        #expect(taken["phrase"] != nil)
        #expect(taken["passphrase"] != nil)
        submission.erase()
    }

    @Test func systemCredentialErrorKeysResolveInAllSixBetaLocales() {
        let locales = ["en", "zh-CN", "zh-Hant", "ja", "ko", "es"]
        let allErrors: [SystemCredentialError] = [.cancelled, .notAvailable, .notFound, .saveFailed, .loadFailed, .authenticationFailed]
        for error in allErrors {
            for id in locales {
                let text = AppDataStrings.text(error.failureKey, locale: Locale(identifier: id))
                #expect(text != error.failureKey)
                #expect(!text.isEmpty)
            }
        }
    }
}
