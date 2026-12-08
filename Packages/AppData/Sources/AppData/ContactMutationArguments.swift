// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public enum ContactMutationArguments: Equatable, Sendable {
    case add(String), decide(String, ContactDecision)
}
