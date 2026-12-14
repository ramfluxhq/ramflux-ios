// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Serializes transitions even across actor reentrancy. Failed shutdown never permits reopen.
/// Background suspends the SDK (files released, unlocked accounts kept in memory) and foreground
/// resumes it without the account code; only the first foreground opens the client.
public actor PhoneLifecycle {
    public enum State: Sendable { case stopped, running, suspended, failed }
    private enum Event: Sendable { case foreground, background, close }
    public private(set) var state: State = .stopped
    private let client: RamfluxClient
    private let dataRoot: URL
    private var transition: Task<Void, any Error>?
    private let pause: @Sendable (Int) async -> Void
    /// Waits (ms) before each new suspend after the SDK answered `AccountBusy` (18).
    public static let busySuspendRetries = [250, 500, 1_000, 2_000]
    /// Waits (ms) before each retry of foreground `start()` / `resume()` when the data root is
    /// momentarily busy (e.g., the Notification Service Extension holds the SQLite lease).
    public static let busyForegroundRetries = [100, 200, 400, 800, 1_500]
    public init(client: RamfluxClient, dataRoot: URL, pause: @escaping @Sendable (Int) async -> Void = { try? await Task.sleep(for: .milliseconds($0)) }) {
        self.client = client; self.dataRoot = dataRoot; self.pause = pause
    }
    public func foreground() async throws { try await enqueue(.foreground) }
    public func background() async throws { try await enqueue(.background) }
    public func close() async throws { try await enqueue(.close) }
    private func enqueue(_ event: Event) async throws {
        let previous = transition
        let task = Task {
            if let previous { _ = try? await previous.value }
            try await self.apply(event)
        }
        transition = task
        try await task.value
    }
    private static func isForegroundBusy(_ error: any Error) -> Bool {
        guard let failure = error as? CoreFailure else { return false }
        return failure.code == .accountBusy || failure.code == .storageFailed
    }
    private func apply(_ event: Event) async throws {
        do {
            switch event {
            case .foreground:
                guard state != .failed else { throw BridgeError.lockStillHeld }
                guard state != .running else { return }
                let opening = state == .stopped
                var lastBusy: (any Error)?
                var started = false
                for wait in [0] + Self.busyForegroundRetries {
                    if wait > 0 { await pause(wait) }
                    do {
                        if opening { try await client.start() } else { try await client.resume() }
                        started = true
                        break
                    } catch where Self.isForegroundBusy(error) {
                        lastBusy = error
                    }
                }
                guard started else { throw lastBusy ?? CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none) }
                do { try AppStorage.protectDatabaseFiles(in: dataRoot) }
                catch BridgeError.unsafeStoragePath { try await client.close(); throw BridgeError.unsafeStoragePath }
                catch { /* Non-security file protection noise must not tear down the opened client. */ }
                state = .running
            case .background:
                guard state != .failed else { throw BridgeError.lockStillHeld }
                guard state == .running else { return }
                // `AccountBusy` means a call is unfinished (or the suspend raced a resume): the account is
                // not suspended. The suspend is tried again a few times; it is never shown as an error, and
                // after the last try the client simply stays running.
                for wait in [0] + Self.busySuspendRetries {
                    if wait > 0 { await pause(wait) }
                    do { try await client.suspend(); state = .suspended; return }
                    catch let failure as CoreFailure where failure.code == .accountBusy { continue }
                }
            case .close:
                try await client.close(); state = .stopped
            }
        } catch {
            if (error as? CoreFailure)?.writerReleaseConfirmed == true { state = .stopped }
            if (error as? BridgeError) == .lockStillHeld { state = .failed }
            throw error
        }
    }
}
