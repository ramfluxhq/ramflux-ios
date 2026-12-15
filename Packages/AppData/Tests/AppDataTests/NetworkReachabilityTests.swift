// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct NetworkReachabilityTests {
    @Test func offlineToOnlineAndInterfaceChangesEmitEvents() async {
        let reachability = NetworkReachability(startMonitor: false)
        var events = reachability.events().makeAsyncIterator()

        // Initial online Wi-Fi sample sets baseline without emitting a spurious recovery.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )
        #expect(reachability.isOnline)
        #expect(reachability.current == .wifi)
        #expect(reachability.currentInterfaceLabel == "wifi")

        // Transition online -> offline emits .offline (.lost, nil).
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            interfaceSignature: "|label=|exp=false|con=true",
            interfaceLabel: nil
        )
        #expect(reachability.isOffline)
        #expect(reachability.current == .constrained)
        #expect(reachability.currentInterfaceLabel == nil)
        let lostEvent = await events.next()
        #expect(lostEvent == .offline)
        #expect(lostEvent?.coreNetworkChange.kind == .lost)
        #expect(lostEvent?.coreNetworkChange.label == nil)

        // Transition offline -> online emits .online(changedInterface: false, interfaceLabel: "cellular") -> (.available, "cellular").
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            interfaceSignature: "cellular:pdp_ip0|label=cellular|exp=true|con=false",
            interfaceLabel: "cellular"
        )
        #expect(reachability.isOnline)
        #expect(reachability.current == .cellular)
        let availableEvent = await events.next()
        #expect(availableEvent == .online(changedInterface: false, interfaceLabel: "cellular"))
        #expect(availableEvent?.coreNetworkChange.kind == .available)
        #expect(availableEvent?.coreNetworkChange.label == "cellular")

        // Interface switch Cellular -> Wi-Fi emits .online(changedInterface: true, interfaceLabel: "wifi") -> (.changed, "wifi").
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )
        #expect(reachability.current == .wifi)
        let changedEvent = await events.next()
        #expect(changedEvent == .online(changedInterface: true, interfaceLabel: "wifi"))
        #expect(changedEvent?.coreNetworkChange.kind == .changed)
        #expect(changedEvent?.coreNetworkChange.label == "wifi")
    }

    @Test func interfaceLabelClassifiesAllPathTypesAndVPN() {
        #expect(NetworkReachability.interfaceLabel(usesWifi: true, usesCellular: false, usesWired: false, usesOther: false) == "wifi")
        #expect(NetworkReachability.interfaceLabel(usesWifi: false, usesCellular: true, usesWired: false, usesOther: false) == "cellular")
        #expect(NetworkReachability.interfaceLabel(usesWifi: false, usesCellular: false, usesWired: true, usesOther: false) == "wired")
        #expect(NetworkReachability.interfaceLabel(usesWifi: false, usesCellular: false, usesWired: false, usesOther: true) == "other")
        #expect(NetworkReachability.interfaceLabel(usesWifi: false, usesCellular: false, usesWired: false, usesOther: false) == "other")
        #expect(NetworkReachability.interfaceLabel(usesWifi: true, usesCellular: false, usesWired: false, usesOther: true) == "wifi+other")
        #expect(NetworkReachability.interfaceLabel(usesWifi: false, usesCellular: true, usesWired: false, usesOther: true) == "cellular+other")
    }

    @Test func reachabilityBindingForwardsTransitionsToNativeSessionRepositoryAndCoreTransport() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let transport = ProxyTransport { _ in .object([:]) }
        let client = RamfluxClient(transport: transport)
        let session = NativeSessionRepository(client: client, dataRoot: root)
        let reachability = NetworkReachability(startMonitor: false)
        let binding = reachability.bind(to: session)

        // Baseline online on Wi-Fi: no spurious notification.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wifi:en0|label=wifi|exp=false|con=false",
            interfaceLabel: "wifi"
        )
        #expect(transport.networkChanges.withLock { $0.isEmpty })

        // Wi-Fi -> Wi-Fi + VPN (other): emits .changed("wifi+other").
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "other:utun4,wifi:en0|label=wifi+other|exp=false|con=false",
            interfaceLabel: "wifi+other"
        )

        // Wi-Fi + VPN -> Cellular: emits .changed("cellular").
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            interfaceSignature: "cellular:pdp_ip0|label=cellular|exp=true|con=false",
            interfaceLabel: "cellular"
        )

        // Cellular -> Offline: emits .lost(nil).
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            interfaceSignature: "|label=|exp=false|con=true",
            interfaceLabel: nil
        )

        // Offline -> Wired: emits .available("wired").
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            interfaceSignature: "wiredEthernet:en5|label=wired|exp=false|con=false",
            interfaceLabel: "wired"
        )

        let recorded = transport.networkChanges.withLock { $0 }
        #expect(recorded.count == 4)
        #expect(recorded[0].0 == .changed && recorded[0].1 == "wifi+other")
        #expect(recorded[1].0 == .changed && recorded[1].1 == "cellular")
        #expect(recorded[2].0 == .lost && recorded[2].1 == nil)
        #expect(recorded[3].0 == .available && recorded[3].1 == "wired")

        // Cancelling the binding stops further Core notifications.
        binding.cancel()
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            interfaceSignature: "|label=|exp=false|con=true",
            interfaceLabel: nil
        )
        #expect(transport.networkChanges.withLock { $0.count } == 4)
    }
}
