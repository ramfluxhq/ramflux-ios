// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore

/// Native session and its projection mapper. Never passes SDK frames into feature modules.
public actor NativeSessionRepository: SessionRepository {
    private let client: RamfluxClient
    private let lifecycle: PhoneLifecycle
    private let proxy: SDKProxy
    private var observer: AsyncStream<SessionSnapshot>.Continuation?
    private var current = SessionSnapshot(phase: .stopped)
    private var revision: UInt64 = 0
    private let updates: NativeUpdateSource?
    /// Card sessions are suspended with the SDK at background and app lock, and resumed at foreground.
    private let cards: CardSessionRegistry?
    /// The queued card suspends, newest last. Each is chained behind the previous one, and a foreground resume waits for
    /// the chain, so no suspend can land after the resume that brings the cards back.
    private var cardSuspend: Task<Void, Never>?
    private let appLock: AppLockService
    /// Display names by account id, in memory only. Core strips the row of an app-locked account to `{id, locked}`
    /// unless the request header names that account, so a locked row without a known name is asked for once with its
    /// own header (`lockedName`), and the name read here (or seen while the account was open) titles its lock page.
    /// A name is dropped with the account.
    private let names: AccountNameMemory
    private let defaultActiveCallCheck: (@Sendable () async -> Bool)?
    private var activeCallCheck: (@Sendable () async -> Bool)?
    /// Returns the host's live network state (`ramflux_v2_network_changed` inputs) on startup and
    /// foreground resume so Core never remains stuck in a stale `.lost` state or on a frozen socket.
    public typealias NetworkSnapshotProvider = @Sendable (_ preferChanged: Bool, _ requireObserved: Bool) -> (kind: NetworkChangeKind, label: String?)?
    private let networkSnapshot: NetworkSnapshotProvider?
    /// Tracks whether the app entered `.background` since the last foreground transition completed.
    /// Cold-start double activation and transient `.inactive -> .active` transitions never advance
    /// `recorded`, so they must not send a disruptive `.changed` to a healthy live session.
    private let backgroundTransitionState = Mutex<(recorded: UInt64, handled: UInt64)>((0, 0))
    /// Waits (ms) before retrying foreground `resume()` after transient `Timeout` (10) or `AccountBusy` (18).
    public static let transientResumeRetries = [500, 1_500]
    private let resumePause: @Sendable (Int) async -> Void
    private let transientResumeRetries: [Int]
    public init(client: RamfluxClient, dataRoot: URL, updates: NativeUpdateSource? = nil, cards: CardSessionRegistry? = nil,
                hasActiveCall: (@Sendable () async -> Bool)? = nil,
                networkSnapshot: NetworkSnapshotProvider? = nil,
                lifecyclePause: (@Sendable (Int) async -> Void)? = nil,
                transientResumeRetries: [Int] = NativeSessionRepository.transientResumeRetries) {
        self.client = client; self.updates = updates; self.cards = cards; self.defaultActiveCallCheck = hasActiveCall
        self.networkSnapshot = networkSnapshot
        self.resumePause = lifecyclePause ?? { try? await Task.sleep(for: .milliseconds($0)) }
        self.transientResumeRetries = transientResumeRetries
        proxy = SDKProxy(client: client)
        lifecycle = if let lifecyclePause {
            PhoneLifecycle(client: client, dataRoot: dataRoot, pause: lifecyclePause)
        } else {
            PhoneLifecycle(client: client, dataRoot: dataRoot)
        }
        appLock = AppLockService(gateway: ProxyGateway(proxy: proxy), stream: updates)
        names = AccountNameMemory()
    }
    var lifecycleState: PhoneLifecycle.State { get async { await lifecycle.state } }
    private static func isTransientResumeError(_ error: any Error) -> Bool {
        guard let failure = error as? CoreFailure else { return false }
        return failure.code == .timeout || failure.code == .accountBusy
    }
    private func foregroundWithRetry(previousState: PhoneLifecycle.State, epoch: UInt64) async throws {
        guard previousState == .suspended else {
            try await lifecycle.foreground()
            return
        }
        var lastTransient: (any Error)?
        for wait in [0] + transientResumeRetries {
            if wait > 0 {
                await resumePause(wait)
                guard epoch == revision, !Task.isCancelled else { throw AppFailure.busy }
            }
            do {
                try await lifecycle.foreground()
                return
            } catch where Self.isTransientResumeError(error) {
                lastTransient = error
            }
        }
        throw lastTransient ?? CoreFailure(code: CoreErrorCode.timeout.rawValue, effect: .none)
    }
    public func setActiveCallCheck(_ check: @escaping @Sendable () async -> Bool) async {
        activeCallCheck = check
    }
    public func networkRecovered() async {
        await updates?.networkRecovered()
    }
    public nonisolated func notifyNetworkChanged(kind: NetworkChangeKind, label: String?) {
        client.notifyNetworkChanged(kind: kind, label: label)
    }
    public nonisolated func noteBackgroundTransition() {
        backgroundTransitionState.withLock { $0.recorded &+= 1 }
    }
    private func hasLiveCall() async -> Bool {
        if let activeCallCheck, await activeCallCheck() { return true }
        if let defaultActiveCallCheck, await defaultActiveCallCheck() { return true }
        return false
    }
    /// Queues the suspend of every card session without waiting for it: the card operations in flight finish first, and
    /// the caller (background, lock) is not held up by them.
    private func suspendCards() {
        guard let registry = cards else { return }
        let previous = cardSuspend
        cardSuspend = Task { await previous?.value; await registry.suspendAll() }
    }
    /// The app lock engaged for `account`: the SDK dropped its card sessions, so their handles are forgotten here with no bus
    /// call (the cards keep their last tree and the next tap opens them again). Queued behind earlier suspends.
    private func forgetCards(account: String?) {
        guard let registry = cards else { return }
        guard let account else { suspendCards(); return }
        let previous = cardSuspend
        cardSuspend = Task { await previous?.value; await registry.forgetAccount(account) }
    }
    /// Waits for the queued card suspends, at most `bound`: they must reach the SDK before the client suspends,
    /// which refuses card calls afterwards, but a slow card call never holds up the background for long. When the
    /// bound passes first, the suspends still queued reach the SDK after the client suspend and are refused there;
    /// the core drops the sessions of a suspended client's locked account itself.
    private func awaitCardSuspend(bound: Duration) async {
        guard let task = cardSuspend else { return }
        // Neither waiter is joined: a task group would wait for the card suspend even after the bound passed.
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { await task.value; once.resume(continuation) }
            Task { try? await Task.sleep(for: bound); once.resume(continuation) }
        }
    }
    /// Brings the card sessions back once the queued suspends have run.
    private func resumeCards() async {
        await cardSuspend?.value
        cardSuspend = nil
        await cards?.resumeAll()
    }
    public func snapshots() -> AsyncStream<SessionSnapshot> {
        observer?.finish()
        let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer = pair.continuation; observer?.yield(current)
        return pair.stream
    }
    /// The presented account ("P"): the one account the window shows, in memory only. It is set
    /// from every published ready snapshot (the account a decision covers or shows, none for the picker), so it changes
    /// only when the user switches, unlocks a picked account or adds one, when P is removed, or when P is merely closed;
    /// never because P's app lock engaged. A relaunch starts without one.
    private var presented: String?
    /// The account whose app-lock cover the user left for the account list, in memory only. While its lock stays engaged it
    /// is listed as a locked row and never shown or covered again by an activation of this process; it is forgotten once it
    /// is shown again (unlocked, or covered after a new pick), when its lock reads unlocked, or when it is no longer listed.
    private var leftCover: String?
    private func publish(_ value: SessionSnapshot) {
        current = value
        if value.phase == .ready {
            presented = value.activeAccountID
            if let left = leftCover, value.activeAccountID == left { leftCover = nil }
        }
        observer?.yield(value)
    }
    /// Opens the SDK on the first foreground and resumes it after the background; neither asks for
    /// the account code. A return from the background keeps the published snapshot, so the screens stay
    /// as they were. On a cold start the SDK reopens accounts that were not explicitly locked through
    /// their device-bound key (`account.list` reports them `restore_pending` until that finishes).
    public func activate() async -> RepositoryResult<SessionSnapshot> {
        revision &+= 1; let epoch = revision
        if current.phase != .ready { publish(SessionSnapshot(phase: .opening, appLockEnabled: current.appLockEnabled)) }
        do {
            let observedBackground = backgroundTransitionState.withLock { $0.recorded }
            let previousState = await lifecycle.state
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            // Resync Core's NetworkMonitor BEFORE resuming a suspended client so a stale `.lost`
            // recorded during background sleep cannot block `start_connection()` in `wait_for_network`.
            if previousState == .suspended, let snapshot = networkSnapshot?(false, false) {
                client.notifyNetworkChanged(kind: snapshot.kind, label: snapshot.label)
            }
            try await foregroundWithRetry(previousState: previousState, epoch: epoch)
            if previousState != .running {
                backgroundTransitionState.withLock { state in
                    if observedBackground > state.handled { state.handled = observedBackground }
                }
            }
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            if previousState == .stopped {
                // On cold start, replay any OS network state observed before the native handle opened.
                if let snapshot = networkSnapshot?(false, true) {
                    client.notifyNetworkChanged(kind: snapshot.kind, label: snapshot.label)
                }
            } else if previousState == .running {
                // Returning to foreground after a background transition while Core stayed `.running`
                // (e.g., iOS froze the app before suspend completed, suspend skipped for a call that
                // has since ended, or suspend hit AccountBusy): unless an active call owns the live
                // transport, signal `.changed` so Core retires any frozen socket / backoff and
                // reconnects immediately. Cold-start double activation and transient `.inactive -> .active`
                // transitions never enter `.background` and must not tear down a healthy live session.
                let liveCall = await hasLiveCall()
                guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
                let wasBackgrounded = backgroundTransitionState.withLock { state -> Bool in
                    guard observedBackground > state.handled else { return false }
                    state.handled = observedBackground
                    return true
                }
                if wasBackgrounded, !liveCall, let snapshot = networkSnapshot?(true, false) {
                    client.notifyNetworkChanged(kind: snapshot.kind, label: snapshot.label)
                }
            }
            await updates?.resumeAfterBackground()
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            var snapshot = try await accounts()
            // The silent reopen runs inside the SDK after open; wait for it boundedly before showing a
            // locked account that is about to open by itself.
            for _ in 0..<50 where snapshot.restorePending {
                try await Task.sleep(for: .milliseconds(200))
                snapshot = try await accounts()
            }
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            let value = try await present(snapshot.value)
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            // The suspend armed the deadline of every open account; the presented one was told above, the others now.
            await otherAccounts(.foreground, in: value.accounts, except: value.activeAccountID)
            guard epoch == revision, !Task.isCancelled else { return .failure(.busy) }
            // The shown account is open: a subscription the core closed for good on its lock opens afresh now.
            if !value.appLocked, let open = value.activeAccountID { await updates?.unlocked(account: open) }
            // Card sessions come back only once the app-lock decision is known: an engaged lock keeps them suspended.
            if value.appLocked { forgetCards(account: value.activeAccountID) } else { await resumeCards() }
            publish(value); return .success(value)
        } catch where AppFailure.isAppLocked(error) {
            // The SDK refused a call because the app lock is engaged: the records stay covered and the code is asked.
            return await raiseAppLock(account: current.activeAccountID, epoch: epoch)
        } catch {
            EventDiagnostics.failed("session activate", error)
            let failure = AppFailure.map(error)
            if epoch == revision { publish(SessionSnapshot(phase: .failed(failure), appLockEnabled: current.appLockEnabled)) }
            return .failure(failure)
        }
    }
    /// The one handler of an `app_locked` refusal, wherever it comes from (activation, selection, background): the
    /// lock screen is raised and `account.app_lock.state` is read again for the enabled flag; a failed read keeps
    /// the flag on (fail closed). With no account there is nothing to unlock, so the failure is kept covered with a
    /// retry. Nothing is published once a newer operation has started.
    private func raiseAppLock(account: String?, epoch: UInt64) async -> RepositoryResult<SessionSnapshot> {
        // The lock closes the SDK's unlocked state for the card sessions too: none stays resident behind the lock. The
        // suspend is queued, not awaited, so the lock snapshot below is published without waiting for card operations.
        forgetCards(account: account)
        guard let account else {
            guard epoch == revision else { return .failure(.busy) }
            publish(SessionSnapshot(phase: .failed(.locked), appLockEnabled: true))
            return .failure(.locked)
        }
        let enabled = (try? await appLock.state(account: account))?.enabled ?? true
        guard epoch == revision else { return .failure(.busy) }
        let value = SessionSnapshot(phase: .ready, accounts: current.accounts, activeAccountID: account, appLocked: true, appLockEnabled: enabled)
        publish(value); return .success(value)
    }
    /// Reads the active account's app lock after the SDK resumed. An engaged lock is reported in the snapshot and
    /// nothing is told to the SDK (the shell covers the records until the code is entered). Otherwise the SDK gets
    /// the foreground lifecycle, which cancels the deadline armed when the app went away. Its reply is the lock as
    /// the core holds it now, so a lock that expired at that call is reported as engaged.
    private func withAppLock(_ value: SessionSnapshot) async throws -> SessionSnapshot {
        guard let account = value.activeAccountID else { return value }
        let record = try await foregroundLock(account)
        return SessionSnapshot(phase: value.phase, accounts: value.accounts, activeAccountID: value.activeAccountID, appLocked: record.state == .locked, appLockEnabled: record.enabled)
    }
    /// Best effort: the app-lock lifecycle `phase` for every open account listed in `accounts` other than `except`, inside one
    /// lease of the event hub (core refuses app-lock calls for another account on an attended connection). A refusal is
    /// logged and changes nothing here: the account's own lock decides when it is shown again.
    private func otherAccounts(_ phase: AppLockPhase, in accounts: [AccountRecord], except: String?) async {
        let others = accounts.filter { !$0.isLocked && $0.id != except }.map(\.id)
        guard !others.isEmpty else { return }
        let service = appLock
        _ = try? await leased(for: nil) {
            for account in others {
                do { _ = try await service.lifecycle(account: account, phase) }
                catch { EventDiagnostics.failed("app lock lifecycle \(phase.rawValue) of another account", error) }
            }
        }
    }
    /// The device locked (protected data is about to become unavailable): every open account gets the `device_locked`
    /// lifecycle, which arms an enabled app lock's deadline as the background does. Only while the SDK runs: the suspend
    /// already armed every enabled lock, and a suspended SDK refuses calls. An account behind its cover is left alone.
    public func deviceLocked() async {
        guard current.phase == .ready, await lifecycle.state == .running else { return }
        await otherAccounts(.deviceLocked, in: current.accounts, except: current.appLocked ? current.activeAccountID : nil)
    }
    /// The app lock of an open account, with the foreground lifecycle sent when it is not engaged.
    private func foregroundLock(_ account: String) async throws -> AppLockRecord {
        let service = appLock
        return try await leased(for: account) {
            var record = try await service.state(account: account)
            if record.state != .locked { record = try await service.lifecycle(account: account, .foreground) }
            return record
        }
    }
    /// The rule on the account list (`value`) and the presented account. Only P's own lock is read while P is
    /// closed (a refusal or a failed read fails closed: held), and the lock of the account that is to be shown; no other
    /// closed account is asked about, so a merely closed account never covers an open one.
    private func present(_ listed: SessionSnapshot) async throws -> SessionSnapshot {
        let value = await withoutLeftCover(listed)
        var locks: [String: AccountPresentation.LockRead] = [:]
        let previous = presented
        if let id = previous, value.accounts.contains(where: { $0.id == id && $0.isLocked }) { locks[id] = await closedLock(id) }
        var decision = AccountPresentation.decide(accounts: value.accounts, active: value.activeAccountID, presented: previous, locks: locks)
        var enabled: Bool?
        if case .open(let id) = decision {
            // The shown account becomes P: its own lock decides between its workspace and its cover.
            do {
                let record = try await foregroundLock(id)
                locks[id] = AccountPresentation.LockRead(record); enabled = record.enabled
            } catch where AppFailure.isAppLocked(error) { locks[id] = .on(engaged: true) }
            decision = AccountPresentation.decide(accounts: value.accounts, active: value.activeAccountID, presented: id, locks: locks)
        }
        switch decision {
        case .cover(let id):
            // The covered account is the active one of the shell (its lock page binds to it); its row reads open so the shell
            // does not also offer it as a locked row behind the cover.
            let rows = value.accounts.map { $0.id == id ? $0.updating(isLocked: false) : $0 }
            return SessionSnapshot(phase: value.phase, accounts: rows, activeAccountID: id, appLocked: true, appLockEnabled: true)
        case .open(let id):
            return SessionSnapshot(phase: value.phase, accounts: value.accounts, activeAccountID: id, appLocked: false, appLockEnabled: enabled)
        case .closed, .none:
            // No P: the shell shows the picker, the single account's lock page, or onboarding.
            return SessionSnapshot(phase: value.phase, accounts: value.accounts, activeAccountID: nil)
        }
    }
    /// The account list with the account whose cover was left kept out of view while its lock is engaged: its row reads locked
    /// (closed) and it is not the active account of the decision, so the rule shows another open account or the picker, as
    /// after a relaunch. Only that account's lock is read (a read: no lifecycle, attempt counter or deadline is touched); a
    /// refused or failed read keeps it out of view (fail closed). An unlocked or unlisted account is forgotten.
    private func withoutLeftCover(_ value: SessionSnapshot) async -> SessionSnapshot {
        guard let left = leftCover else { return value }
        guard let row = value.accounts.first(where: { $0.id == left }) else { leftCover = nil; return value }
        // A closed row is already a locked row that never covers unless presented, and P is none after the cover was left.
        if row.isLocked { return value }
        switch await closedLock(left) {
        case .off, .on(engaged: false): leftCover = nil; return value
        case .on(engaged: true), .unreadable: return Self.leaving(value, account: left)
        }
    }
    /// `value` with `account` listed as a locked row and no longer the active account.
    static func leaving(_ value: SessionSnapshot, account: String) -> SessionSnapshot {
        let rows = value.accounts.map { $0.id == account ? $0.updating(isLocked: true) : $0 }
        return SessionSnapshot(phase: value.phase, accounts: rows, activeAccountID: value.activeAccountID == account ? nil : value.activeAccountID)
    }
    /// The user left the cover of `account` for the account list: no account is presented, and the covered account is listed
    /// as a locked row. Nothing is sent to the SDK: the lock, its wait and its attempts stay as the core holds them, and the
    /// account's session is not opened.
    public func leaveAppLock(account: String) async -> RepositoryResult<SessionSnapshot> {
        guard current.phase == .ready, current.appLocked, current.activeAccountID == account else { return .failure(.locked) }
        revision &+= 1
        let value = Self.leaving(current, account: account)
        leftCover = account
        publish(value); return .success(value)
    }
    /// The app lock of the closed presented account. A refusal means it is engaged; any other failure is unreadable.
    private func closedLock(_ account: String) async -> AccountPresentation.LockRead {
        do { return AccountPresentation.LockRead(try await appLock.state(account: account)) }
        catch where AppFailure.isAppLocked(error) { return .on(engaged: true) }
        catch { return .unreadable }
    }
    /// Runs `body` inside one lease of the event hub (none when the repository has no hub).
    private func leased<T: Sendable>(for account: String?, _ body: @Sendable () async throws -> T) async throws -> T {
        guard let updates else { return try await body() }
        return try await updates.unattended(for: account, body)
    }
    private func accounts() async throws -> (value: SessionSnapshot, restorePending: Bool) {
        let list = try Self.decodeAccountList(try await proxy.accountList(context: context()))
        var listed = list.value.accounts
        for index in listed.indices where listed[index].isLocked && listed[index].displayName.isEmpty && !names.knows(listed[index].id) {
            let row = listed[index]
            guard let name = await lockedName(row.id) else { continue }
            listed[index] = row.updating(displayName: name)
        }
        let rows = names.remember(listed)
        let value = SessionSnapshot(phase: list.value.phase, accounts: rows, activeAccountID: list.value.activeAccountID)
        return (value, list.restorePending)
    }
    /// The name of the app-locked account `account`, for its lock page. Core keeps `display_name` on a locked row only
    /// when the request header names that account, so `account.list` is asked once more with `account` in the header.
    /// The call is a read: core takes no app-control guard for it, touches no attempt counter, deadline or session, and
    /// does not refuse it on a connection attended for another account, so it needs no detach of the subscription.
    /// Only the name of that one row is taken from the answer; any failure leaves the row unnamed.
    private func lockedName(_ account: String) async -> String? {
        guard let sealed = try? await proxy.accountList(context: context(account: account)) else { return nil }
        return Self.decodeLockedName(sealed, account: account)
    }
    /// The app went to the background: live updates pause (observers stay registered) and the SDK
    /// suspends. The session snapshot is kept, so nothing is torn down or asked for on return.
    public func suspend() async -> RepositoryResult<Void> {
        guard !Task.isCancelled else { return .failure(.busy) }
        revision &+= 1; let epoch = revision
        noteBackgroundTransition()
        // Best effort while the SDK is still running: the lifecycle arms the deadline of an enabled app lock, and the
        // enabled flag is published so the shell covers the next return until the lock is read. The SDK arms the
        // deadline on suspend as well, so a refusal here (for instance an already suspended core) is not fatal.
        if let account = current.activeAccountID {
            // A failed read leaves the flag unknown, so the next return keeps the records covered (fail closed).
            // A refused read means the lock is already engaged: it is raised, and the suspend below still runs.
            var lockRefused = false
            let enabled: Bool?
            do { enabled = try await appLock.state(account: account).enabled }
            catch where AppFailure.isAppLocked(error) { lockRefused = true; enabled = nil }
            catch { EventDiagnostics.failed("app lock state at background", error); enabled = nil }
            // A newer activation or selection owns the session now: nothing of this background is applied.
            guard epoch == revision else { return .failure(.busy) }
            if lockRefused {
                _ = await raiseAppLock(account: account, epoch: epoch)
            } else {
                publish(SessionSnapshot(phase: current.phase, accounts: current.accounts, activeAccountID: current.activeAccountID, appLocked: current.appLocked, appLockEnabled: enabled))
                do { _ = try await appLock.lifecycle(account: account, .background) }
                catch where AppFailure.isAppLocked(error) { _ = await raiseAppLock(account: account, epoch: epoch) }
                catch { EventDiagnostics.failed("app lock lifecycle at background", error) }
            }
        }
        // Active/ringing call guard: skip `otherAccounts(.background)`, `updates.suspendForBackground()`,
        // and `lifecycle.background()` completely so live call events never suffer a 3.75s blackout.
        if await hasLiveCall() {
            return .success(())
        }
        guard epoch == revision else { return .failure(.busy) }
        // The other open accounts too: the SDK suspend arms them as well, but a suspend refused as busy (a live call) does not.
        if epoch == revision { await otherAccounts(.background, in: current.accounts, except: current.activeAccountID) }
        guard epoch == revision else { return .failure(.busy) }
        // Card sessions are suspended while the SDK still runs; the client suspend below refuses card calls.
        suspendCards()
        await awaitCardSuspend(bound: .milliseconds(1500))
        // A newer activation or selection may have started during the wait: it owns the session now.
        guard epoch == revision else { return .failure(.busy) }
        // Re-check right before suspending updates in case a call arrived during card suspend.
        if await hasLiveCall() {
            return .success(())
        }
        // Re-check revision after actor reentrancy so a concurrent foreground activate() is never
        // suspended after returning.
        guard epoch == revision else { return .failure(.busy) }
        await updates?.suspendForBackground()
        guard epoch == revision else {
            await updates?.resumeAfterBackground()
            return .failure(.busy)
        }
        let outcome: RepositoryResult<Void>
        do {
            try await lifecycle.background()
            outcome = .success(())
        } catch {
            EventDiagnostics.failed("session suspend", error)
            if await lifecycle.state == .suspended {
                // Core timed out or failed release while suspending (`Timeout` (10) / `StorageFailed` (8));
                // `PhoneLifecycle` moved to `.suspended` so the next foreground `activate()` will call
                // `client.resume()`. Keep the parked session snapshot and fail-closed app-lock cover intact.
                outcome = .success(())
            } else {
                let failure = AppFailure.map(error)
                if epoch == revision {
                    publish(SessionSnapshot(
                        phase: .failed(failure),
                        accounts: current.accounts,
                        activeAccountID: current.activeAccountID,
                        appLocked: current.appLocked,
                        appLockEnabled: current.appLockEnabled
                    ))
                }
                outcome = .failure(failure)
            }
        }
        // If suspend was refused because an active call kept the SDK running, resume live updates
        // so `call.changed` and `call.media.changed` continue flowing in background / lock screen.
        if case .success = outcome, await lifecycle.state == .running {
            await updates?.resumeAfterBackground()
        }
        return outcome
    }
    /// Terminal subscription closes from the event hub (none without a hub). Configuring the app lock while unlocked no
    /// longer closes the subscription, so nothing here reopens it after a configure.
    public func subscriptionTerminations() async -> AsyncStream<String> {
        guard let updates else { return AsyncStream { $0.finish() } }
        return await updates.terminations()
    }
    public func sessionChangedEvents() async -> AsyncStream<NativeUpdateSource.AccountSessionChangedEvent> {
        guard let updates else { return AsyncStream { $0.finish() } }
        return await updates.sessionChangedEvents()
    }
    /// The app lock of the active account was configured in Settings: the flag the shell reads follows at once.
    public func appLockConfigured(enabled: Bool) async {
        publish(SessionSnapshot(phase: current.phase, accounts: current.accounts, activeAccountID: current.activeAccountID, appLocked: current.appLocked, appLockEnabled: enabled))
    }
    public func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> {
        guard current.phase == .ready, current.accounts.contains(where: { $0.id == id && !$0.isLocked }) else { return .failure(.locked) }
        let epoch = revision
        do {
            let result = try await proxy.accountSwitch(context: context(account: id, operation: .fresh()))
            do { try Self.validateMutation(result) } catch { return .failure(.outcomeUnknown) }
            guard epoch == revision, !Task.isCancelled else { return .failure(.outcomeUnknown) }
            let snapshot = try await withAppLock(SessionSnapshot(phase: .ready, accounts: current.accounts, activeAccountID: id))
            if !snapshot.appLocked { await updates?.unlocked(account: id) }
            publish(snapshot); return .success(snapshot)
        } catch where AppFailure.isAppLocked(error) {
            return await raiseAppLock(account: id, epoch: epoch)
        } catch { return .failure(AppFailure.map(error)) }
    }
    private func context(account: String? = nil, operation: OperationID? = nil) -> RequestContext {
        RequestContext(accountID: account, operationID: operation, deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 10_000)
    }
    static func decodeAccounts(_ sealed: SecretBytes) throws -> SessionSnapshot { try decodeAccountList(sealed).value }
    static func decodeAccountList(_ sealed: SecretBytes) throws -> (value: SessionSnapshot, restorePending: Bool) {
        try sealed.consume { bytes in
            let completion = try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
            guard completion["code"] == .number(0), completion["response"]?["ok"] == .bool(true),
                  let body = completion["response"]?["body"], case .array(let values) = body["accounts"], values.count <= 4096 else { throw AppFailure.invalidData }
            // Every account held on this phone, open or locked (`account.list` rows `{id, display_name, locked}`; an
            // app-locked row carries no display name unless the header names it); the active account is always an open one.
            // `active_account_id` names an open account. Right after a cold start the SDK's silent reopen can
            // finish between the two halves of one `account.list` answer, so the picker row may still say
            // locked; the active account is open either way.
            var detailByID: [String: JSONValue] = [:]
            var pending = false
            if case .array(let details) = body["account_details"] {
                for row in details {
                    if row["state"]?.string == "restore_pending" { pending = true }
                    if let key = row["local_account_id"]?.string ?? row["id"]?.string, !key.isEmpty {
                        detailByID[key] = row
                    }
                }
            }
            let active = body["active_account_id"]?.string
            let accounts = try values.map { value in
                guard let id = value["id"]?.string, !id.isEmpty, id.utf8.count <= 256, let locked = value["locked"]?.bool else { throw AppFailure.invalidData }
                let name = value["display_name"]?.string.flatMap { $0.isEmpty || $0.utf8.count > 1024 ? nil : $0 } ?? ""
                let detail = detailByID[id]
                let networking = detail?["networking"]?.string.flatMap(AccountNetworking.init(rawValue:))
                let localDeviceIsPrimary = detail?["local_device_is_primary"]?.bool ?? false
                let canDeleteAccount = detail?["can_delete_account"]?.bool ?? false
                let deleteMode = detail?["account_delete_mode"]?.string.flatMap(AccountDeleteMode.init(rawValue:)) ?? .unavailable
                let unavailableReason = detail?["account_delete_unavailable_reason"]?.string
                return AccountRecord(
                    id: id,
                    displayName: name,
                    isLocked: locked && id != active,
                    networking: networking,
                    localDeviceIsPrimary: localDeviceIsPrimary,
                    canDeleteAccount: canDeleteAccount,
                    accountDeleteMode: deleteMode,
                    accountDeleteUnavailableReason: unavailableReason
                )
            }
            guard Set(accounts.map(\.id)).count == accounts.count else { throw AppFailure.invalidData }
            guard active == nil || accounts.contains(where: { $0.id == active && !$0.isLocked }) else { throw AppFailure.invalidData }
            return (SessionSnapshot(phase: .ready, accounts: accounts, activeAccountID: active), pending)
        }
    }
    /// The display name of the row `account` in an `account.list` answer, and nothing else of it or of any other row;
    /// nil when the answer is not a success, the row is missing, or it carries no usable name.
    static func decodeLockedName(_ sealed: SecretBytes, account: String) -> String? {
        try? sealed.consume { bytes -> String? in
            let completion = try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
            guard completion["code"] == .number(0), completion["response"]?["ok"] == .bool(true),
                  case .array(let values) = completion["response"]?["body"]?["accounts"], values.count <= 4096,
                  let row = values.first(where: { $0["id"]?.string == account }),
                  let name = row["display_name"]?.string, !name.isEmpty, name.utf8.count <= 1024 else { return nil }
            return name
        }
    }
    private static func validateMutation(_ sealed: SecretBytes) throws {
        try sealed.consume { bytes in
            let completion = try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
            guard completion["code"] == .number(0), completion["response"]?["ok"] == .bool(true) else { throw AppFailure.outcomeUnknown }
        }
    }
    deinit { observer?.finish() }
}

/// Resumes a continuation exactly once, whichever caller comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func resume(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { continuation.resume() }
    }
}
