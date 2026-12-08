// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
public enum AppShellEvent: Equatable, Sendable {
    case navigate(AppRoute), showAccounts, accountSelected, showChatList
    /// The app-lock cover was left for the account list: no screen of the locked account stays on the path; `then` opens
    /// on the clean path (onboarding for "Add another account").
    case leftAppLock(then: AppRoute?)
}
