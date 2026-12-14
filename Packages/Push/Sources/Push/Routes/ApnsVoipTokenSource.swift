// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization

/// The PushKit VoIP device token of this process, in memory only.
/// `VoipPushController` reports token updates and invalidations; `RouteRegistrar` reads them.
public final class ApnsVoipTokenSource: Sendable {
    public static let shared = ApnsVoipTokenSource()
    private struct State {
        var token: String?
        var handlers: [(UUID, @Sendable () -> Void)] = []
    }
    private let state = Mutex(State())
    public init() {}
    public var token: String? { state.withLock { $0.token } }
    public func received(_ data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        let handlers = state.withLock { state -> [(UUID, @Sendable () -> Void)] in
            guard state.token != hex else { return [] }
            state.token = hex
            return state.handlers
        }
        handlers.forEach { $0.1() }
    }
    public func invalidated() {
        let handlers = state.withLock { state -> [(UUID, @Sendable () -> Void)] in
            guard state.token != nil else { return [] }
            state.token = nil
            return state.handlers
        }
        handlers.forEach { $0.1() }
    }
    /// Calls `handler` whenever the VoIP token changes or is invalidated.
    @discardableResult public func onChange(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.handlers.append((id, handler)) }
        return id
    }
}
