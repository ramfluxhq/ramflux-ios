// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct NetworkReachabilityTests {
    @Test func offlineToOnlineAndInterfaceChangesEmitEvents() async {
        let reachability = NetworkReachability(startMonitor: false)
        var events = reachability.events().makeAsyncIterator()

        // Initial online Wi-Fi sample sets baseline without emitting a spurious recovery.
        reachability.recordPath(satisfied: true, expensive: false, constrained: false, interfaceSignature: "wifi|exp=false|con=false")
        #expect(reachability.isOnline)
        #expect(reachability.current == .wifi)

        // Transition online -> offline emits .offline.
        reachability.recordPath(satisfied: false, expensive: false, constrained: true, interfaceSignature: "|exp=false|con=true")
        #expect(reachability.isOffline)
        #expect(reachability.current == .constrained)
        #expect(await events.next() == .offline)

        // Transition offline -> online emits .online(changedInterface: false).
        reachability.recordPath(satisfied: true, expensive: true, constrained: false, interfaceSignature: "cellular|exp=true|con=false")
        #expect(reachability.isOnline)
        #expect(reachability.current == .cellular)
        #expect(await events.next() == .online(changedInterface: false))

        // Interface switch Cellular -> Wi-Fi emits .online(changedInterface: true).
        reachability.recordPath(satisfied: true, expensive: false, constrained: false, interfaceSignature: "wifi|exp=false|con=false")
        #expect(reachability.current == .wifi)
        #expect(await events.next() == .online(changedInterface: true))
    }
}
