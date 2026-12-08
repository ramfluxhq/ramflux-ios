// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct AccountNameMemoryTests {
    @Test func redactedRowGetsTheNameSeenWhileOpen() {
        let memory = AccountNameMemory()
        _ = memory.remember([AccountRecord(id: "a", displayName: "Ana", isLocked: false)])
        let rows = memory.remember([AccountRecord(id: "a", displayName: "", isLocked: true)])
        #expect(rows.first?.displayName == "Ana")
    }

    @Test func nameDiesWithTheAccountAndIsNotKeptByANewMemory() {
        let memory = AccountNameMemory()
        _ = memory.remember([AccountRecord(id: "a", displayName: "Ana", isLocked: false), AccountRecord(id: "b", displayName: "Bo", isLocked: false)])
        _ = memory.remember([AccountRecord(id: "b", displayName: "", isLocked: true)])
        #expect(memory.remember([AccountRecord(id: "a", displayName: "", isLocked: true)]).first?.displayName == "")
        #expect(AccountNameMemory().remember([AccountRecord(id: "b", displayName: "", isLocked: true)]).first?.displayName == "")
    }

    @Test func unnamedAccountUsesTheGlossaryWordNotTheKey() {
        let record = AccountRecord(id: "a", displayName: "", isLocked: true)
        #expect(record.title(locale: Locale(identifier: "en")) == "Account")
        #expect(record.title(locale: Locale(identifier: "zh-Hans")) == "账户")
        // No initial of the fallback word: the avatar draws a generic person glyph.
        #expect(record.initial(locale: Locale(identifier: "en")).isEmpty)
        #expect(record.initial(locale: Locale(identifier: "zh-Hans")).isEmpty)
        #expect(AccountRecord(id: "b", displayName: "ada", isLocked: true).initial(locale: Locale(identifier: "en")) == "A")
    }
}
