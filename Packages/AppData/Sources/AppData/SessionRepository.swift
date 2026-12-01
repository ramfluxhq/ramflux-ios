// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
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
}

public extension SessionRepository {
    func appLockConfigured(enabled: Bool) async {}
    func deviceLocked() async {}
    /// Fails closed: a repository that cannot leave the cover keeps it up.
    func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> { .failure(.locked) }
}
