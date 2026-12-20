// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import RamfluxCore

/// Sole owner of the application session. Transport and secret types stay inside AppData.
/// One subscriber per app scene; closing the scene ends observation and suspends storage.
public protocol SessionRepository: Sendable {
    func snapshots() async -> AsyncStream<SessionSnapshot>
    func activate() async -> RepositoryResult<SessionSnapshot>
    func suspend() async -> RepositoryResult<Void>
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot>
    /// The active account's app lock was configured to `enabled` in Settings; the shell's flag follows at once.
    func appLockConfigured(enabled: Bool) async
    /// The user left the app-lock cover of `account` for the account list. The account stays locked and its session is not
    /// opened; the snapshot names no open account and lists `account` as a locked row. Refused unless the cover binds to it.
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot>
    /// The device locked while the app runs: the open accounts' app-lock deadlines are armed (`device_locked`).
    func deviceLocked() async
    /// The ids of accounts whose live-update subscription the core closed for good (the account locked, or a permission
    /// check failed). The shell reads the session again for such an account so its lock screen shows; the subscription
    /// itself opens afresh only after that account is unlocked.
    func subscriptionTerminations() async -> AsyncStream<String>
    /// Typed `account.session.changed` stream (used to converge on `deleted`, `remote_deleted`, and `unlinked`).
    func sessionChangedEvents() async -> AsyncStream<NativeUpdateSource.AccountSessionChangedEvent>
    /// Installs an active-call predicate checked before backgrounding so an active/ringing call
    /// skips `suspendForBackground` and `lifecycle.background()` with zero event blackout.
    func setActiveCallCheck(_ check: @escaping @Sendable () async -> Bool) async
    /// Notifies the session's update hub that network connectivity recovered or changed interface.
    func networkRecovered() async
    /// Non-blocking host default-network notification forwarded to Core (`ramflux_v2_network_changed`).
    /// Safe to invoke from any OS network callback thread, before start, or while suspended.
    nonisolated func notifyNetworkChanged(kind: NetworkChangeKind, label: String?)
    /// Records synchronously that the app entered `.background`, so even if the OS freezes the
    /// process before `suspend()` reaches `lifecycle.background()`, the next foreground `activate()`
    /// knows a background transition occurred (unlike cold-start double activation or `.inactive -> .active`).
    nonisolated func noteBackgroundTransition()
}

public extension SessionRepository {
    func appLockConfigured(enabled: Bool) async {}
    func deviceLocked() async {}
    /// Fails closed: a repository that cannot leave the cover keeps it up.
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
    func subscriptionTerminations() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func sessionChangedEvents() async -> AsyncStream<NativeUpdateSource.AccountSessionChangedEvent> { AsyncStream { $0.finish() } }
    func setActiveCallCheck(_ check: @escaping @Sendable () async -> Bool) async {}
    func networkRecovered() async {}
    nonisolated func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) {}
    nonisolated func noteBackgroundTransition() {}
}
