// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Network
import Synchronization
import RamfluxCore

public typealias NetworkChangeKind = RamfluxCore.NetworkChangeKind

/// Cancellable registration returned by `NetworkReachability.bind(to:)`.
public final class NetworkChangeBinding: Sendable {
    private let onCancel: Mutex<(@Sendable () -> Void)?>

    init(onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = Mutex(onCancel)
    }

    public func cancel() {
        let cancelAction = onCancel.withLock { action -> (@Sendable () -> Void)? in
            let current = action
            action = nil
            return current
        }
        cancelAction?()
    }

    deinit {
        cancel()
    }
}

/// App-wide network reachability monitor (`NWPathMonitor`).
/// Tracks the current media-download network class, forwards OS default-network transitions
/// directly to Core (`ramflux_v2_network_changed`), and broadcasts offline -> online and
/// interface-change (Wi-Fi <-> Cellular / VPN) transitions so outbox sends flush immediately
/// and event subscriptions reset reconnect backoff.
public final class NetworkReachability: Sendable {
    public enum Event: Equatable, Sendable {
        case online(changedInterface: Bool, interfaceLabel: String?)
        case offline

        /// Maps this reachability transition to the Core C ABI v2 `ramflux_v2_network_changed` inputs.
        public var coreNetworkChange: (kind: NetworkChangeKind, label: String?) {
            switch self {
            case .online(changedInterface: false, let label):
                (.available, label)
            case .online(changedInterface: true, let label):
                (.changed, label)
            case .offline:
                (.lost, nil)
            }
        }
    }

    public static let shared = NetworkReachability()

    private struct State {
        var started = false
        var hasObservedPath = false
        var online = true
        var network: MediaPolicy.Network = .constrained
        var interfaceSignature = ""
        var interfaceLabel: String?
        var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]
        var changeHandlers: [UUID: @Sendable (NetworkChangeKind, String?) -> Void] = [:]
    }

    private let monitor: NWPathMonitor?
    private let state = Mutex(State())

    public init(startMonitor: Bool = true) {
        self.monitor = startMonitor ? NWPathMonitor() : nil
        if startMonitor {
            start()
        }
    }

    /// Derives an opaque interface-class label (`"wifi"`, `"cellular"`, `"wired"`, `"other"`, or
    /// `"<primary>+other"` when an overlay/VPN tunnel is active) from an `NWPath`. Returns `nil` when offline.
    public static func interfaceLabel(for path: NWPath) -> String? {
        guard path.status == .satisfied else { return nil }
        return interfaceLabel(
            usesWifi: path.usesInterfaceType(.wifi),
            usesCellular: path.usesInterfaceType(.cellular),
            usesWired: path.usesInterfaceType(.wiredEthernet),
            usesOther: path.usesInterfaceType(.other)
        )
    }

    static func interfaceLabel(usesWifi: Bool, usesCellular: Bool, usesWired: Bool, usesOther: Bool) -> String {
        let primary: String
        if usesWifi {
            primary = "wifi"
        } else if usesCellular {
            primary = "cellular"
        } else if usesWired {
            primary = "wired"
        } else {
            return "other"
        }
        return usesOther ? "\(primary)+other" : primary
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
            let label = Self.interfaceLabel(for: path)
            let signature = path.availableInterfaces
                .map { "\($0.type):\($0.name)" }
                .sorted()
                .joined(separator: ",") + "|label=\(label ?? "")|exp=\(path.isExpensive)|con=\(path.isConstrained)"
            self?.recordPath(
                satisfied: satisfied,
                expensive: path.isExpensive,
                constrained: path.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled,
                interfaceSignature: signature,
                interfaceLabel: label
            )
        }
        monitor.start(queue: .global(qos: .utility))
    }

    public var current: MediaPolicy.Network { state.withLock { $0.network } }
    public var isOffline: Bool { state.withLock { !$0.online } }
    public var isOnline: Bool { state.withLock { $0.online } }
    public var currentInterfaceLabel: String? { state.withLock { $0.interfaceLabel } }
    public var hasObservedPath: Bool { state.withLock { $0.hasObservedPath } }

    /// Reads the live `NWPathMonitor.currentPath` when available and returns the corresponding Core
    /// `ramflux_v2_network_changed` input for foreground/startup resynchronization.
    /// When `requireObserved` is true (cold start), returns `nil` if no OS path has been observed yet.
    /// When `preferChanged` is true (foreground resume without an intervening Core suspend), an
    /// online path reports `.changed` so Core retires any OS-frozen socket and reconnects immediately.
    public func coreNetworkSnapshot(preferChanged: Bool, requireObserved: Bool = false) -> (kind: NetworkChangeKind, label: String?)? {
        if let monitor {
            let path = monitor.currentPath
            let satisfied = path.status == .satisfied
            let label = Self.interfaceLabel(for: path)
            let expensive = path.isExpensive
            let constrained = path.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled
            let signature = path.availableInterfaces
                .map { "\($0.type):\($0.name)" }
                .sorted()
                .joined(separator: ",") + "|label=\(label ?? "")|exp=\(expensive)|con=\(constrained)"
            let network: MediaPolicy.Network = !satisfied || constrained ? .constrained : (expensive ? .cellular : .wifi)
            let resolvedLabel: String? = satisfied ? (label?.isEmpty == false ? label : nil) : nil
            state.withLock { state in
                guard satisfied || state.hasObservedPath else { return }
                state.hasObservedPath = true
                state.online = satisfied
                state.network = network
                state.interfaceSignature = signature
                state.interfaceLabel = resolvedLabel
            }
        }
        return state.withLock { state -> (kind: NetworkChangeKind, label: String?)? in
            if requireObserved, !state.hasObservedPath { return nil }
            guard state.online else { return (.lost, nil) }
            return (preferChanged ? .changed : .available, state.interfaceLabel)
        }
    }

    /// Registers a non-blocking handler invoked synchronously on the path callback thread whenever
    /// connectivity transitions (`.available`, `.changed`, or `.lost`).
    @discardableResult
    public func addNetworkChangeHandler(_ handler: @escaping @Sendable (NetworkChangeKind, String?) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.changeHandlers[id] = handler }
        return id
    }

    /// Unregisters a previously registered network-change handler.
    public func removeNetworkChangeHandler(_ id: UUID) {
        state.withLock { $0.changeHandlers[id] = nil }
    }

    /// Forwards every reachability transition directly to `session.notifyNetworkChanged(kind:label:)`
    /// without hopping through the main actor.
    public func bind(to session: any SessionRepository) -> NetworkChangeBinding {
        let id = addNetworkChangeHandler { kind, label in
            session.notifyNetworkChanged(kind: kind, label: label)
        }
        return NetworkChangeBinding { [weak self] in
            self?.removeNetworkChangeHandler(id)
        }
    }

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

    /// Applies one path sample and notifies Core handlers and stream listeners on connectivity
    /// recovery, interface switch, or loss.
    public func recordPath(
        satisfied: Bool,
        expensive: Bool,
        constrained: Bool,
        interfaceSignature: String,
        interfaceLabel: String? = nil
    ) {
        let network: MediaPolicy.Network = !satisfied || constrained ? .constrained : (expensive ? .cellular : .wifi)
        let resolvedLabel: String? = satisfied ? (interfaceLabel?.isEmpty == false ? interfaceLabel : nil) : nil
        let emission = state.withLock { state -> (Event?, [AsyncStream<Event>.Continuation], [@Sendable (NetworkChangeKind, String?) -> Void]) in
            let wasObserved = state.hasObservedPath
            let wasOnline = state.online
            let previousSignature = state.interfaceSignature
            let previousLabel = state.interfaceLabel
            state.hasObservedPath = true
            state.online = satisfied
            state.network = network
            state.interfaceSignature = interfaceSignature
            state.interfaceLabel = resolvedLabel

            let event: Event?
            if !wasObserved {
                event = satisfied ? nil : .offline
            } else if !wasOnline && satisfied {
                event = .online(changedInterface: false, interfaceLabel: resolvedLabel)
            } else if wasOnline && !satisfied {
                event = .offline
            } else if satisfied && ((!previousSignature.isEmpty && previousSignature != interfaceSignature) || (previousLabel != nil && previousLabel != resolvedLabel)) {
                event = .online(changedInterface: true, interfaceLabel: resolvedLabel)
            } else {
                event = nil
            }
            return (event, Array(state.listeners.values), Array(state.changeHandlers.values))
        }
        if let event = emission.0 {
            let change = event.coreNetworkChange
            for handler in emission.2 {
                handler(change.kind, change.label)
            }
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
            state.changeHandlers.removeAll()
            return values
        }
        listeners.forEach { $0.finish() }
    }
}
