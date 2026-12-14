// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Network
import Synchronization

/// App-wide network reachability monitor (`NWPathMonitor`).
/// Tracks the current media-download network class and broadcasts offline -> online and
/// interface-change (Wi-Fi <-> Cellular) transitions so outbox sends flush immediately and
/// event subscriptions reset reconnect backoff.
public final class NetworkReachability: Sendable {
    public enum Event: Equatable, Sendable {
        case online(changedInterface: Bool)
        case offline
    }

    public static let shared = NetworkReachability()

    private struct State {
        var started = false
        var hasObservedPath = false
        var online = true
        var network: MediaPolicy.Network = .constrained
        var interfaceSignature = ""
        var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]
    }

    private let monitor: NWPathMonitor?
    private let state = Mutex(State())

    public init(startMonitor: Bool = true) {
        self.monitor = startMonitor ? NWPathMonitor() : nil
        if startMonitor {
            start()
        }
    }

    /// Starts the underlying `NWPathMonitor` once. Safe to call multiple times at app launch.
    public func start() {
        let shouldStart = state.withLock { state -> Bool in
            guard !state.started else { return false }
            state.started = true
            return true
        }
        guard shouldStart, let monitor else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let signature = path.availableInterfaces
                .map { String(describing: $0.type) }
                .sorted()
                .joined(separator: ",") + "|exp=\(path.isExpensive)|con=\(path.isConstrained)"
            self?.recordPath(
                satisfied: satisfied,
                expensive: path.isExpensive,
                constrained: path.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled,
                interfaceSignature: signature
            )
        }
        monitor.start(queue: .global(qos: .utility))
    }

    public var current: MediaPolicy.Network { state.withLock { $0.network } }
    public var isOffline: Bool { state.withLock { !$0.online } }
    public var isOnline: Bool { state.withLock { $0.online } }

    /// Multicast stream of connectivity transitions (offline -> online, online interface changes, online -> offline).
    public func events() -> AsyncStream<Event> {
        let id = UUID()
        let pair = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(16))
        pair.continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.listeners[id] = nil }
        }
        state.withLock { $0.listeners[id] = pair.continuation }
        return pair.stream
    }

    /// Applies one path sample and notifies listeners on connectivity recovery, interface switch, or loss.
    public func recordPath(satisfied: Bool, expensive: Bool, constrained: Bool, interfaceSignature: String) {
        let network: MediaPolicy.Network = !satisfied || constrained ? .constrained : (expensive ? .cellular : .wifi)
        let emission = state.withLock { state -> (Event?, [AsyncStream<Event>.Continuation]) in
            let wasObserved = state.hasObservedPath
            let wasOnline = state.online
            let previousSignature = state.interfaceSignature
            state.hasObservedPath = true
            state.online = satisfied
            state.network = network
            state.interfaceSignature = interfaceSignature

            let event: Event?
            if !wasObserved {
                event = satisfied ? nil : .offline
            } else if !wasOnline && satisfied {
                event = .online(changedInterface: false)
            } else if wasOnline && !satisfied {
                event = .offline
            } else if satisfied && !previousSignature.isEmpty && previousSignature != interfaceSignature {
                event = .online(changedInterface: true)
            } else {
                event = nil
            }
            return (event, Array(state.listeners.values))
        }
        if let event = emission.0 {
            for listener in emission.1 {
                listener.yield(event)
            }
        }
    }

    deinit {
        monitor?.cancel()
        let listeners = state.withLock { state -> [AsyncStream<Event>.Continuation] in
            let values = Array(state.listeners.values)
            state.listeners.removeAll()
            return values
        }
        listeners.forEach { $0.finish() }
    }
}
