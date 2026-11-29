// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation

/// Where the window stands for the accounts: lead decision 10.17 of UX-FIX-01, the one rule for which account the shell
/// shows, covers and binds a lock page to. Every lock routing question is answered from this value.
///
/// The phone's native account list carries no account kind: it lists the accounts held on this phone, and an agent is never
/// one of them (phones do not host agents), so there is no agent row to skip here.
enum AccountPresentation: Equatable, Sendable {
    /// Row 1: the presented account is held by its app lock. The cover over the whole window, bound to that account only.
    case cover(String)
    /// Rows 3-5: this account is open and shown (it is, or becomes, the presented account).
    case open(String)
    /// Rows 6-7: no account is open; this many are listed (all closed): the picker for two or more, else that account's lock page.
    case closed(Int)
    /// Row 8: no account is listed.
    case none

    /// What one read of `account.app_lock.state` (or the foreground lifecycle) said about an account.
    enum LockRead: Equatable, Sendable {
        /// The app lock is off.
        case off
        /// The app lock is on; `engaged` when its state is anything but unlocked (an unknown state fails closed).
        case on(engaged: Bool)
        /// The read failed, was refused, or the core reports the lock unavailable: fails closed.
        case unreadable

        init(_ record: AppLockRecord) {
            switch (record.state, record.enabled) {
            case (.unavailable, _): self = .unreadable
            case (_, false): self = .off
            case (let state, true): self = .on(engaged: state != .unlocked)
            }
        }
    }

    /// Applies the rule to the account list and the presented account ("P", kept in memory by the caller).
    ///
    /// - `accounts`: the listed accounts; `isLocked` is a closed session.
    /// - `active`: the account the SDK names active. It is always an open one, and it moves only by the user's own act
    ///   (a switch, an unlock of a picked account, an added account), so while it is open it is the one shown.
    /// - `presented`: P before this decision.
    /// - `locks`: the app-lock reads made so far, by account id. The core's `reason` is not read: a closed account with its
    ///   app lock on counts as held only when it is P (the rule's fallback clause), which keeps every other row correct.
    ///
    /// P is held when its app lock is engaged, or when its session is closed and its app lock is on or unreadable. P never
    /// moves because P became held. A closed P that is not held (merely closed) gives way: another open account is shown,
    /// else the picker or the single lock page. A merely closed account never covers an open one.
    static func decide(accounts: [AccountRecord], active: String?, presented: String?, locks: [String: LockRead]) -> AccountPresentation {
        func listed(_ id: String) -> AccountRecord? { accounts.first { $0.id == id } }
        func engaged(_ id: String) -> Bool {
            switch locks[id] {
            case .on(engaged: true)?, .unreadable?: true
            default: false
            }
        }
        func open(_ id: String) -> Bool { listed(id).map { !$0.isLocked && !engaged(id) } ?? false }
        func held(_ record: AccountRecord) -> Bool {
            if record.isLocked {
                switch locks[record.id] {
                case .off?: return false
                // A closed P whose lock was not read is not covered here: the caller reads it before deciding.
                case nil: return false
                default: return true
                }
            }
            return engaged(record.id)
        }
        if let id = presented, let record = listed(id), held(record) { return .cover(id) }
        let stays = presented.flatMap { open($0) ? $0 : nil }
        let shown = active.flatMap { open($0) ? $0 : nil } ?? stays ?? accounts.map(\.id).sorted().first(where: open)
        if let shown { return .open(shown) }
        return accounts.isEmpty ? .none : .closed(accounts.count)
    }
}
