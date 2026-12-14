// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
@testable import Push

@Suite struct ApnsVoipTokenSourceTests {
    @Test func receivedEncodesHexDeduplicatesAndInvalidatedClears() {
        let source = ApnsVoipTokenSource()
        let notifications = Mutex(0)
        source.onChange { notifications.withLock { $0 += 1 } }

        #expect(source.token == nil)
        source.received(Data([0xde, 0xad, 0xbe, 0xef]))
        #expect(source.token == "deadbeef")
        #expect(notifications.withLock { $0 } == 1)

        // Identical token does not re-notify.
        source.received(Data([0xde, 0xad, 0xbe, 0xef]))
        #expect(notifications.withLock { $0 } == 1)

        // Different token notifies.
        source.received(Data([0x01, 0x02]))
        #expect(source.token == "0102")
        #expect(notifications.withLock { $0 } == 2)

        // Invalidation clears and notifies once.
        source.invalidated()
        #expect(source.token == nil)
        #expect(notifications.withLock { $0 } == 3)
        source.invalidated()
        #expect(notifications.withLock { $0 } == 3)
    }
}
