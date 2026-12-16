// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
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
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(reachability.isOnline)
        #expect(reachability.current == .wifi)
        #expect(reachability.currentInterfaceLabel == "wifi")

        // Transition online -> offline emits .offline (.lost, nil).
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            usesWifi: false,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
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
            usesWifi: false,
            usesCellular: true,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .cellular, name: "pdp_ip0")]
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
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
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

    @Test func benignFlagAndSecondaryInterfaceChurnNeverEmitsCoreChanged() {
        let now = Mutex(ContinuousClock.now)
        let reachability = NetworkReachability(
            startMonitor: false,
            sameLabelDebounceInterval: .seconds(1),
            now: { now.withLock { $0 } }
        )
        let emitted = Mutex<[(NetworkChangeKind, String?)]>([])
        _ = reachability.addNetworkChangeHandler { kind, label in
            emitted.withLock { $0.append((kind, label)) }
        }

        // Baseline on Wi-Fi en0.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(reachability.current == .wifi)

        // Advance well past any debounce interval before each benign flip to prove suppression
        // is structural (route-signature stability), not accidental debouncing.
        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        // 1. Low Power Mode / Low Data Mode (constrained) turns ON while staying on Wi-Fi en0.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: true,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(reachability.current == .constrained)

        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        // 2. Hotspot expensive flag turns ON and constrained turns OFF while staying on Wi-Fi en0.
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(reachability.current == .cellular)

        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        // 3. Secondary non-active interfaces appear/disappear (cellular standby, background utun,
        // secondary Wi-Fi/wired interfaces) and Wi-Fi Assist probes cellular while primary remains Wi-Fi en0.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: true,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [
                .init(kind: .other, name: "utun0"),
                .init(kind: .wifi, name: "en0"),
                .init(kind: .wifi, name: "en2"),
                .init(kind: .cellular, name: "pdp_ip0"),
                .init(kind: .cellular, name: "pdp_ip1"),
                .init(kind: .wired, name: "en5"),
            ]
        )
        #expect(reachability.current == .wifi)

        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        // 4. Secondary interfaces drop out and availableInterfaces briefly reports empty then restores en0.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
        )
        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )

        #expect(emitted.withLock { $0.isEmpty })

        // Genuine switch to Cellular DOES emit .changed("cellular"), and subsequent secondary
        // cellular PDP context churn (pdp_ip1/pdp_ip2) or constrained flips stay silent.
        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            usesWifi: false,
            usesCellular: true,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .cellular, name: "pdp_ip0"), .init(kind: .cellular, name: "pdp_ip1")]
        )
        now.withLock { $0 = $0.advanced(by: .seconds(10)) }
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: true,
            usesWifi: false,
            usesCellular: true,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .cellular, name: "pdp_ip0"), .init(kind: .cellular, name: "pdp_ip2")]
        )

        let recorded = emitted.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded[0].0 == .changed && recorded[0].1 == "cellular")
    }

    @Test func rapidConsecutiveIdenticalLabelUpdatesAreCoalescedWhileGenuineTransitionsEmitImmediately() {
        let now = Mutex(ContinuousClock.now)
        let reachability = NetworkReachability(
            startMonitor: false,
            sameLabelDebounceInterval: .seconds(1),
            now: { now.withLock { $0 } }
        )
        let emitted = Mutex<[(NetworkChangeKind, String?)]>([])
        _ = reachability.addNetworkChangeHandler { kind, label in
            emitted.withLock { $0.append((kind, label)) }
        }

        // Baseline on Wi-Fi.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )

        // Immediate VPN enable (different label: wifi -> wifi+other) emits immediately even at +50ms.
        now.withLock { $0 = $0.advanced(by: .milliseconds(50)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: true,
            availableInterfaces: [.init(kind: .other, name: "utun4"), .init(kind: .wifi, name: "en0")]
        )

        // Rapid consecutive identical-label active tunnel oscillation (utun4 -> utun5 -> utun4) within
        // the 1s debounce window is coalesced instead of repeatedly aborting Core's new session.
        now.withLock { $0 = $0.advanced(by: .milliseconds(100)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: true,
            availableInterfaces: [.init(kind: .other, name: "utun5"), .init(kind: .wifi, name: "en0")]
        )
        now.withLock { $0 = $0.advanced(by: .milliseconds(200)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: true,
            availableInterfaces: [.init(kind: .other, name: "utun4"), .init(kind: .wifi, name: "en0")]
        )

        // After the debounce interval elapses, a genuine active VPN tunnel switch (utun4 -> utun6) emits .changed.
        now.withLock { $0 = $0.advanced(by: .seconds(2)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: true,
            availableInterfaces: [.init(kind: .other, name: "utun6"), .init(kind: .wifi, name: "en0")]
        )

        // Immediate VPN disable (wifi+other -> wifi), offline drop, and recovery back to wifi all emit immediately.
        now.withLock { $0 = $0.advanced(by: .milliseconds(50)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        now.withLock { $0 = $0.advanced(by: .milliseconds(50)) }
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            usesWifi: false,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
        )
        now.withLock { $0 = $0.advanced(by: .milliseconds(50)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )

        // Rapid follow-up on the same "wifi" label after offline -> online recovery is also coalesced.
        now.withLock { $0 = $0.advanced(by: .milliseconds(100)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en2")]
        )

        let recorded = emitted.withLock { $0 }
        #expect(recorded.count == 5)
        #expect(recorded[0].0 == .changed && recorded[0].1 == "wifi+other")
        #expect(recorded[1].0 == .changed && recorded[1].1 == "wifi+other")
        #expect(recorded[2].0 == .changed && recorded[2].1 == "wifi")
        #expect(recorded[3].0 == .lost && recorded[3].1 == nil)
        #expect(recorded[4].0 == .available && recorded[4].1 == "wifi")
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
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(transport.networkChanges.withLock { $0.isEmpty })

        // Benign Low Power Mode / secondary interface churn on Wi-Fi: still no Core notification.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: true,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0"), .init(kind: .cellular, name: "pdp_ip0")]
        )
        #expect(transport.networkChanges.withLock { $0.isEmpty })

        // Wi-Fi -> Wi-Fi + VPN (other): emits .changed("wifi+other").
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: true,
            availableInterfaces: [.init(kind: .other, name: "utun4"), .init(kind: .wifi, name: "en0")]
        )

        // Wi-Fi + VPN -> Cellular: emits .changed("cellular").
        reachability.recordPath(
            satisfied: true,
            expensive: true,
            constrained: false,
            usesWifi: false,
            usesCellular: true,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .cellular, name: "pdp_ip0")]
        )

        // Cellular -> Offline: emits .lost(nil).
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            usesWifi: false,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
        )

        // Offline -> Wired: emits .available("wired").
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: false,
            usesCellular: false,
            usesWired: true,
            usesOther: false,
            availableInterfaces: [.init(kind: .wired, name: "en5")]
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
            usesWifi: false,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
        )
        #expect(transport.networkChanges.withLock { $0.count } == 4)
    }

    @Test func coreNetworkSnapshotHandlesColdStartWarmResumeAndOfflineStates() {
        let now = Mutex(ContinuousClock.now)
        let reachability = NetworkReachability(
            startMonitor: false,
            sameLabelDebounceInterval: .seconds(1),
            now: { now.withLock { $0 } }
        )
        // Before any path is observed, cold start (`requireObserved: true`) returns nil,
        // while warm resume (`requireObserved: false`) reports online `.available`/`.changed`.
        #expect(!reachability.hasObservedPath)
        #expect(reachability.coreNetworkSnapshot(preferChanged: false, requireObserved: true) == nil)
        let warmDefault = reachability.coreNetworkSnapshot(preferChanged: false, requireObserved: false)
        #expect(warmDefault?.kind == .available && warmDefault?.label == nil)
        let frozenDefault = reachability.coreNetworkSnapshot(preferChanged: true, requireObserved: false)
        #expect(frozenDefault?.kind == .changed && frozenDefault?.label == nil)

        // Observed Wi-Fi reports `.available("wifi")` for resume and `.changed("wifi")` for already-running reconnect.
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en0")]
        )
        #expect(reachability.hasObservedPath)
        let coldWifi = reachability.coreNetworkSnapshot(preferChanged: false, requireObserved: true)
        #expect(coldWifi?.kind == .available && coldWifi?.label == "wifi")
        let reconnectWifi = reachability.coreNetworkSnapshot(preferChanged: true, requireObserved: false)
        #expect(reconnectWifi?.kind == .changed && reconnectWifi?.label == "wifi")

        // A rapid identical-label follow-up right after foreground snapshot resync is coalesced.
        let emitted = Mutex<[(NetworkChangeKind, String?)]>([])
        _ = reachability.addNetworkChangeHandler { kind, label in
            emitted.withLock { $0.append((kind, label)) }
        }
        now.withLock { $0 = $0.advanced(by: .milliseconds(50)) }
        reachability.recordPath(
            satisfied: true,
            expensive: false,
            constrained: false,
            usesWifi: true,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: [.init(kind: .wifi, name: "en2")]
        )
        #expect(emitted.withLock { $0.isEmpty })

        // Observed offline always reports `.lost(nil)`.
        reachability.recordPath(
            satisfied: false,
            expensive: false,
            constrained: true,
            usesWifi: false,
            usesCellular: false,
            usesWired: false,
            usesOther: false,
            availableInterfaces: []
        )
        let lost = reachability.coreNetworkSnapshot(preferChanged: true, requireObserved: false)
        #expect(lost?.kind == .lost && lost?.label == nil)
    }
}
