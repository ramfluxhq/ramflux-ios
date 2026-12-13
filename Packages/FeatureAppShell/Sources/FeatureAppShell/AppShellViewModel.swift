// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData

@Observable @MainActor public final class AppShellViewModel {
    public private(set) var state: AppShellState
    private let repository: any SessionRepository
    private let emit: @MainActor (AppShellEvent) -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var terminations: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var pendingRoute: (route: AppRoute?, account: String)?
    public init(repository: any SessionRepository, state: AppShellState = AppShellState(), emit: @escaping @MainActor (AppShellEvent) -> Void) {
        self.repository = repository; self.state = state; self.emit = emit
    }
    public func send(_ action: AppShellAction) {
        switch action {
        case .appeared:
            observe(); activate()
        case .sceneActive:
            observe()
            // With an existing account and app lock on (or unknown), keep records covered until activation reads the lock.
            // Fresh installs with zero accounts never raise the privacy cover over onboarding (e.g. when returning from Face ID).
            if !state.session.accounts.isEmpty && state.session.appLockEnabled != false { state.privacyShield = true }
            activate()
        case .retry: observe(); activate()
        case .sceneInactive: break
        case .sceneBackground: suspend()
        case .disappeared:
            updates?.cancel(); updates = nil; terminations?.cancel(); terminations = nil; suspend()
        case .selectTab(let tab): state.tab = tab
        case .open(let route):
            guard !state.privacyShield else { return }
            emit(.navigate(route))
        case .openAccounts:
            guard !state.privacyShield else { return }; emit(.showAccounts)
        case .selectAccount(let id): select(id)
        case .unlockAccount(let id):
            guard !state.privacyShield, state.session.accounts.contains(where: { $0.id == id && $0.isLocked }) else { return }
            emit(.navigate(.unlockAccount(id)))
        case .deepLink(let url):
            guard !state.privacyShield, state.session.phase == .ready, state.session.activeAccountID != nil,
                  let route = AppRoute.parse(url) else { return }
            emit(.navigate(route))
        case .openWhenReady(let route, let account): pendingRoute = (route, account); openPending()
        case .leaveAppLock(let next): leaveAppLock(then: next)
        }
    }
    private func openPending() {
        guard let pending = pendingRoute, !state.privacyShield, state.session.phase == .ready, let active = state.session.activeAccountID else { return }
        pendingRoute = nil
        guard active == pending.account else { return }
        if let route = pending.route { emit(.navigate(route)) } else { state.tab = .messages; emit(.showChatList) }
    }
    private func observe() {
        observeTerminations()
        guard updates == nil else { return }
        updates = Task { [weak self, repository] in
            let stream = await repository.snapshots()
            for await value in stream {
                guard !Task.isCancelled, let self else { return }
                if !self.state.privacyShield { self.state.session = value; self.openPending() }
            }
        }
    }
    /// The core closed the live updates of an account for good (its app lock engaged, or a permission check failed).
    /// Only the account the window shows is read again, which raises its lock screen when the lock holds; another
    /// account's close changes nothing here. The subscription reopens in the repository once the account is unlocked.
    private func observeTerminations() {
        guard terminations == nil else { return }
        terminations = Task { [weak self, repository] in
            let stream = await repository.subscriptionTerminations()
            for await account in stream {
                guard !Task.isCancelled, let self else { return }
                self.terminated(account)
            }
        }
    }
    private func terminated(_ account: String) {
        guard state.session.phase == .ready, state.session.activeAccountID == account, !state.appLocked, !state.busy else { return }
        activate()
    }
    private func activate() {
        generation &+= 1; let epoch = generation
        work?.cancel(); state.busy = true; state.failure = nil
        work = Task { [weak self, repository] in
            let result = await repository.activate()
            guard !Task.isCancelled, let self, self.generation == epoch else { return }
            self.state.busy = false
            switch result {
            case .success(let snapshot):
                // An engaged app lock keeps the account records covered until the account code is entered.
                self.state.appLocked = snapshot.appLocked; self.state.privacyShield = snapshot.appLocked
                self.state.session = snapshot; if !snapshot.appLocked { self.openPending() }
            case .failure(let failure):
                // Fail closed: while the app lock is on or unknown (or the SDK reported it locked), the cover stays up
                // with the failure and a retry on top. A known-off lock keeps the ordinary failure screen.
                let previous = self.state.session.appLockEnabled
                let keepCover = previous != false || failure == .locked
                self.state.appLocked = false; self.state.privacyShield = keepCover
                self.state.failure = failure; self.state.session = SessionSnapshot(phase: .failed(failure), appLockEnabled: previous)
            }
        }
    }
    private func suspend() {
        generation &+= 1; let epoch = generation
        work?.cancel()
        work = Task { [weak self, repository] in
            let result = await repository.suspend()
            guard !Task.isCancelled, let self, self.generation == epoch else { return }
            if case .failure(let failure) = result { self.state.failure = failure }
        }
    }
    private func select(_ id: String) {
        guard !state.busy, !state.privacyShield, state.session.phase == .ready,
              state.session.accounts.contains(where: { $0.id == id }) else { return }
        generation &+= 1; let epoch = generation
        state.busy = true; state.failure = nil
        work?.cancel()
        work = Task { [weak self, repository] in
            let result = await repository.selectAccount(id)
            guard !Task.isCancelled, let self, self.generation == epoch else { return }
            self.state.busy = false
            switch result {
            case .success(let snapshot):
                // The selected account may have its app lock engaged: the records stay covered until the code is entered.
                self.state.appLocked = snapshot.appLocked; self.state.privacyShield = snapshot.appLocked
                self.state.session = snapshot; self.emit(.accountSelected)
            case .failure(let failure): self.state.failure = failure
            }
        }
    }
    /// The cover comes down only once the repository has listed the account as locked and presents none: until then the
    /// cover stays, and a refusal keeps it up.
    private func leaveAppLock(then next: AppRoute?) {
        guard state.appLocked, !state.busy, state.session.phase == .ready, let account = state.session.activeAccountID else { return }
        generation &+= 1; let epoch = generation
        state.busy = true; state.failure = nil
        work?.cancel()
        work = Task { [weak self, repository] in
            let result = await repository.leaveAppLock(account: account)
            guard !Task.isCancelled, let self, self.generation == epoch else { return }
            self.state.busy = false
            guard case .success(let snapshot) = result, !snapshot.appLocked, snapshot.activeAccountID == nil else { return }
            self.state.appLocked = false; self.state.privacyShield = false
            self.state.session = snapshot; self.emit(.leftAppLock(then: next))
        }
    }
    /// Coordinator/test lifecycle barrier. The UI only emits Actions.
    public func settle() async { await work?.value }
    deinit { work?.cancel(); updates?.cancel(); terminations?.cancel() }
}
