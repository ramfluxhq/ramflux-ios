// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Synchronization
public struct SessionSnapshot: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case stopped, opening, ready, suspended, unavailable(UnavailableReason), failed(AppFailure) }
    public let phase: Phase
    public let accounts: [AccountRecord]
    public let activeAccountID: String?
    /// The active account's app lock is engaged (its timeout passed while the app was away). The shell
    /// covers the account records until the account code is entered.
    public let appLocked: Bool
    /// The active account has the app lock on (as read when the app last went away or came back). While it is on,
    /// the shell covers the records from the return until the activation has read the lock.
    /// nil while unknown (never read, or the read failed): the shell fails closed and keeps the cover up.
    public let appLockEnabled: Bool?
    public init(phase: Phase, accounts: [AccountRecord] = [], activeAccountID: String? = nil, appLocked: Bool = false, appLockEnabled: Bool? = nil) {
        self.phase = phase; self.accounts = accounts; self.activeAccountID = activeAccountID; self.appLocked = appLocked; self.appLockEnabled = appLockEnabled
    }
}

/// How the chat follows the app lock.
public enum ChatLockFollow {
    /// A session snapshot that says the app lock is engaged (its timeout passed in the background,
    /// or it was already on at a cold start after an earlier unlock) seals every account open in the
    /// chat, not only the one last seen unlocked. Nothing happens otherwise.
    public static func follow(_ session: SessionSnapshot, chat: any ChatRepository) async {
        guard session.appLocked else { return }
        await appLockEngaged(chat: chat)
    }
    /// The app lock engages ("Lock now", the timeout): every account open in the chat is sealed.
    /// Each opens again only through its own unlock pass.
    public static func appLockEngaged(chat: any ChatRepository) async {
        await chat.sealAllForLock()
    }
}

/// Runs the chat's lock and unlock steps one after another in the order they were asked for, so a
/// seal is never overtaken by an earlier unlock (or the other way round). Each step is short: an
/// unlock step only opens the account; the rest of its pass runs outside the queue and stops when
/// the account closes again.
public final class ChatLifecycleQueue: Sendable {
    private let tail = Mutex<Task<Void, Never>?>(nil)
    public init() {}
    /// Queues a step; the returned task ends when the step has run.
    @discardableResult public func enqueue(_ step: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        tail.withLock { tail in
            let previous = tail
            let next = Task { await previous?.value; await step() }
            tail = next
            return next
        }
    }
    /// Queues the app-lock seal of every open account.
    @discardableResult public func seal(chat: any ChatRepository) -> Task<Void, Never> {
        enqueue { await ChatLockFollow.appLockEngaged(chat: chat) }
    }
    /// Queues the seal of one account (sign-out, removal).
    @discardableResult public func seal(account: String, chat: any ChatRepository) -> Task<Void, Never> {
        enqueue { await chat.sealForLock(account: account) }
    }
    /// Queues the opening of an account after its unlock; its unlock pass then runs outside the queue.
    @discardableResult public func unlock(account: String, chat: any ChatRepository) -> Task<Void, Never> {
        enqueue {
            guard let epoch = await chat.openForUnlock(account: account) else {
                Task { _ = await chat.resumeAfterUnlock(account: account) }
                return
            }
            Task { _ = await chat.continueUnlock(account: account, epoch: epoch) }
        }
    }
}
