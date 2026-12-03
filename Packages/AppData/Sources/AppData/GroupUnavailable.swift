// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
public enum GroupUnavailable: Sendable, Equatable { case managementPermission, threads, ownershipTransfer, historyPolicy, archive
    /// The SDK removed the call and its MLS replacement arrives with batch GROUP-MLS-UI.
    case notInThisBuild
}
