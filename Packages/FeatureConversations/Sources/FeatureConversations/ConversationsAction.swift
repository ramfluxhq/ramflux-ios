// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
public enum ConversationsAction: Equatable, Sendable { case appeared, tabHidden, disappeared, refresh, loadMore, loadBefore, localeChanged(Locale), queryChanged(String), search, open(String), contacts, strangers, newConversation, addContact }
