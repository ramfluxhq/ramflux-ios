// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// Host operating-system default-network transition reported to `ramflux_v2_network_changed`.
public enum NetworkChangeKind: UInt32, Equatable, Sendable {
    /// A usable default network appeared after start or after `.lost`.
    case available = 0
    /// The default interface, address, or prefix changed while a network stayed available.
    case changed = 1
    /// There is no default network.
    case lost = 2

    /// Maximum opaque UTF-8 byte length accepted by `ramflux_v2_network_changed`.
    public static let maxLabelBytes = 256
}
