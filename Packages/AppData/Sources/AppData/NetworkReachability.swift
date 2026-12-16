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

    /// Minimal representation of an `NWInterface` for active-route identity extraction
    /// and deterministic unit testing without constructing an `NWPath`.
    public struct PathInterface: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case wifi
            case cellular
            case wired
            case loopback
            case other
        }

        public let kind: Kind
        public let name: String

        public init(kind: Kind, name: String) {
            self.kind = kind
            self.name = name
        }

        init(_ interface: NWInterface) {
            switch interface.type {
            case .wifi: self.kind = .wifi
            case .cellular: self.kind = .cellular
            case .wiredEthernet: self.kind = .wired
            case .loopback: self.kind = .loopback
            case .other: self.kind = .other
            @unknown default: self.kind = .other
            }
            self.name = interface.name
        }
    }

    public static let shared = NetworkReachability()
    public static let defaultSameLabelDebounceInterval: Duration = .seconds(1)

    private struct State {
        var started = false
        var hasObservedPath = false
        var online = true
        var network: MediaPolicy.Network = .constrained
        var interfaceSignature = ""
        var interfaceLabel: String?
        var lastOnlineLabel: String?
        var lastOnlineEventAt: ContinuousClock.Instant?
        var listeners: [UUID: AsyncStream<Event>.Continuation] = [:]
        var changeHandlers: [UUID: @Sendable (NetworkChangeKind, String?) -> Void] = [:]
    }

    private let monitor: NWPathMonitor?
    private let sameLabelDebounceInterval: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let state = Mutex(State())

    public init(
        startMonitor: Bool = true,
        sameLabelDebounceInterval: Duration = NetworkReachability.defaultSameLabelDebounceInterval,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.monitor = startMonitor ? NWPathMonitor() : nil
        self.sameLabelDebounceInterval = sameLabelDebounceInterval
        self.now = now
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

    /// Derives a stable active-route signature from an `NWPath` containing ONLY the active
    /// primary transport / VPN route (`interfaceLabel(for:)`) and active primary/overlay interface
    /// identity. Excludes non-route churn (`isExpensive`, `isConstrained`, Low Power Mode, and
    /// secondary non-active interfaces in `availableInterfaces`) so benign OS path updates never
    /// fire spurious `ramflux_v2_network_changed(CHANGED)` aborts into Core.
    public static func routeSignature(for path: NWPath) -> String {
        routeSignature(
            satisfied: path.status == .satisfied,
            usesWifi: path.usesInterfaceType(.wifi),
            usesCellular: path.usesInterfaceType(.cellular),
            usesWired: path.usesInterfaceType(.wiredEthernet),
            usesOther: path.usesInterfaceType(.other),
            availableInterfaces: path.availableInterfaces.map(PathInterface.init)
        )
    }

    static func routeSignature(
        satisfied: Bool,
        usesWifi: Bool,
        usesCellular: Bool,
        usesWired: Bool,
        usesOther: Bool,
        availableInterfaces: [PathInterface]
    ) -> String {
        guard satisfied else { return "" }
        let label = interfaceLabel(
            usesWifi: usesWifi,
            usesCellular: usesCellular,
            usesWired: usesWired,
            usesOther: usesOther
        )
        let primaryKind: PathInterface.Kind?
        if usesWifi {
            primaryKind = .wifi
        } else if usesCellular {
            primaryKind = .cellular
        } else if usesWired {
            primaryKind = .wired
        } else {
            primaryKind = nil
        }

        var parts = [label]
        if let primaryKind,
           let activePrimary = availableInterfaces.first(where: { $0.kind == primaryKind && !$0.name.isEmpty }) {
            parts.append("\(activePrimary.kind.rawValue):\(activePrimary.name)")
        }
        if usesOther,
           let activeOverlay = availableInterfaces.first(where: { $0.kind == .other && !$0.name.isEmpty }) {
            parts.append("\(activeOverlay.kind.rawValue):\(activeOverlay.name)")
        }
        return parts.joined(separator: "|")
    }

    private static func activeInterfaceDetail(signature: String, label: String?) -> String? {
        guard !signature.isEmpty else { return nil }
        guard let label, !label.isEmpty else { return signature }
        if signature == label { return nil }
        let prefix = "\(label)|"
        if signature.hasPrefix(prefix) {
            let detail = String(signature.dropFirst(prefix.count))
            return detail.isEmpty ? nil : detail
        }
        return signature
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
            self?.recordPath(
                satisfied: path.status == .satisfied,
                expensive: path.isExpensive,
                constrained: path.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled,
                usesWifi: path.usesInterfaceType(.wifi),
                usesCellular: path.usesInterfaceType(.cellular),
                usesWired: path.usesInterfaceType(.wiredEthernet),
                usesOther: path.usesInterfaceType(.other),
                availableInterfaces: path.availableInterfaces.map(PathInterface.init)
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
        let timestamp = now()
        if let monitor {
            let path = monitor.currentPath
            let satisfied = path.status == .satisfied
            let label = Self.interfaceLabel(for: path)
            let expensive = path.isExpensive
            let constrained = path.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled
            let signature = Self.routeSignature(for: path)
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
            guard state.online else {
                state.lastOnlineLabel = nil
                state.lastOnlineEventAt = nil
                return (.lost, nil)
            }
            if let label = state.interfaceLabel {
                state.lastOnlineLabel = label
                state.lastOnlineEventAt = timestamp
            }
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

    /// Applies one structured path sample (the exact inputs extracted from `NWPath`), updating
    /// `current` (`MediaPolicy.Network`) while only notifying Core when connectivity or the active
    /// primary transport / VPN route genuinely changes.
    public func recordPath(
        satisfied: Bool,
        expensive: Bool,
        constrained: Bool,
        usesWifi: Bool,
        usesCellular: Bool,
        usesWired: Bool,
        usesOther: Bool,
        availableInterfaces: [PathInterface]
    ) {
        let label = satisfied
            ? Self.interfaceLabel(
                usesWifi: usesWifi,
                usesCellular: usesCellular,
                usesWired: usesWired,
                usesOther: usesOther
            )
            : nil
        let signature = Self.routeSignature(
            satisfied: satisfied,
            usesWifi: usesWifi,
            usesCellular: usesCellular,
            usesWired: usesWired,
            usesOther: usesOther,
            availableInterfaces: availableInterfaces
        )
        recordPath(
            satisfied: satisfied,
            expensive: expensive,
            constrained: constrained,
            interfaceSignature: signature,
            interfaceLabel: label
        )
    }

    /// Applies one path sample and notifies Core handlers and stream listeners on connectivity
    /// recovery, active route switch, or loss.
    public func recordPath(
        satisfied: Bool,
        expensive: Bool,
        constrained: Bool,
        interfaceSignature: String,
        interfaceLabel: String? = nil
    ) {
        let timestamp = now()
        let network: MediaPolicy.Network = !satisfied || constrained ? .constrained : (expensive ? .cellular : .wifi)
        let resolvedLabel: String? = satisfied ? (interfaceLabel?.isEmpty == false ? interfaceLabel : nil) : nil
        let resolvedSignature = satisfied ? interfaceSignature : ""
        let emission = state.withLock { state -> (Event?, [AsyncStream<Event>.Continuation], [@Sendable (NetworkChangeKind, String?) -> Void]) in
            let wasObserved = state.hasObservedPath
            let wasOnline = state.online
            let previousSignature = state.interfaceSignature
            let previousLabel = state.interfaceLabel
            state.hasObservedPath = true
            state.online = satisfied
            state.network = network
            state.interfaceLabel = resolvedLabel

            let previousDetail = Self.activeInterfaceDetail(signature: previousSignature, label: previousLabel)
            let nextDetail = Self.activeInterfaceDetail(signature: resolvedSignature, label: resolvedLabel)
            if satisfied && previousLabel == resolvedLabel && nextDetail == nil && previousDetail != nil {
                state.interfaceSignature = previousSignature
            } else {
                state.interfaceSignature = resolvedSignature
            }

            let event: Event?
            if !wasObserved {
                if satisfied {
                    event = nil
                    state.lastOnlineLabel = resolvedLabel
                    state.lastOnlineEventAt = resolvedLabel != nil ? timestamp : nil
                } else {
                    event = .offline
                    state.lastOnlineLabel = nil
                    state.lastOnlineEventAt = nil
                }
            } else if !wasOnline && satisfied {
                event = .online(changedInterface: false, interfaceLabel: resolvedLabel)
                state.lastOnlineLabel = resolvedLabel
                state.lastOnlineEventAt = resolvedLabel != nil ? timestamp : nil
            } else if wasOnline && !satisfied {
                event = .offline
                state.lastOnlineLabel = nil
                state.lastOnlineEventAt = nil
            } else if satisfied {
                let labelChanged = previousLabel != nil && previousLabel != resolvedLabel
                let activeInterfaceChanged: Bool
                if let previousDetail, let nextDetail {
                    activeInterfaceChanged = previousDetail != nextDetail
                } else if resolvedLabel == nil {
                    activeInterfaceChanged = !previousSignature.isEmpty && !resolvedSignature.isEmpty && previousSignature != resolvedSignature
                } else {
                    activeInterfaceChanged = false
                }

                if labelChanged {
                    event = .online(changedInterface: true, interfaceLabel: resolvedLabel)
                    state.lastOnlineLabel = resolvedLabel
                    state.lastOnlineEventAt = resolvedLabel != nil ? timestamp : nil
                } else if activeInterfaceChanged {
                    let isWithinSameLabelCooldown: Bool
                    if let label = resolvedLabel,
                       state.lastOnlineLabel == label,
                       let lastAt = state.lastOnlineEventAt {
                        let elapsed = lastAt.duration(to: timestamp)
                        isWithinSameLabelCooldown = elapsed >= .zero && elapsed < sameLabelDebounceInterval
                    } else {
                        isWithinSameLabelCooldown = false
                    }
                    if isWithinSameLabelCooldown {
                        event = nil
                    } else {
                        event = .online(changedInterface: true, interfaceLabel: resolvedLabel)
                        state.lastOnlineLabel = resolvedLabel
                        state.lastOnlineEventAt = resolvedLabel != nil ? timestamp : nil
                    }
                } else {
                    event = nil
                }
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
