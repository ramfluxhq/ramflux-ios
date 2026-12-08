// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public enum TasksMode: Equatable, Sendable { case conversations, list(String), detail(conversation: String, task: String), permissions, permission(String) }
