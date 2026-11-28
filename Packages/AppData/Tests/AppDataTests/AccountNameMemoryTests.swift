// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import Testing
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct AccountNameMemoryTests {
    private func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json") }

    @Test func redactedRowGetsTheNameSeenWhileOpen() {
        let url = file(); defer { try? FileManager.default.removeItem(at: url) }
        let memory = AccountNameMemory(file: url)
        _ = memory.remember([AccountRecord(id: "a", displayName: "Ana", isLocked: false)])
        let rows = memory.remember([AccountRecord(id: "a", displayName: "", isLocked: true)])
        #expect(rows.first?.displayName == "Ana")
    }

    @Test func nameSurvivesARelaunchAndDiesWithTheAccount() {
        let url = file(); defer { try? FileManager.default.removeItem(at: url) }
        _ = AccountNameMemory(file: url).remember([AccountRecord(id: "a", displayName: "Ana", isLocked: false), AccountRecord(id: "b", displayName: "Bo", isLocked: false)])
        let relaunched = AccountNameMemory(file: url)
        #expect(relaunched.remember([AccountRecord(id: "a", displayName: "", isLocked: true), AccountRecord(id: "b", displayName: "", isLocked: true)]).map(\.displayName) == ["Ana", "Bo"])
        _ = relaunched.remember([AccountRecord(id: "b", displayName: "", isLocked: true)])
        #expect(relaunched.remember([AccountRecord(id: "a", displayName: "", isLocked: true)]).first?.displayName == "")
    }

    @Test func unnamedAccountUsesTheGlossaryWordNotTheKey() {
        let record = AccountRecord(id: "a", displayName: "", isLocked: true)
        #expect(record.title(locale: Locale(identifier: "en")) == "Account")
        #expect(record.title(locale: Locale(identifier: "zh-Hans")) == "账户")
        #expect(record.initial(locale: Locale(identifier: "en")) == "A")
    }
}
