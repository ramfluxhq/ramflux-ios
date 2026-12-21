// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

public struct DeviceRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let isLocal: Bool
    public let isPrimary: Bool
    public let capabilities: [String]
    public let webOrigin: String?
    public let label: String?
    public let platform: String?

    /// Trimmed non-empty private device label reported by `device.list`, or `nil` when unset/blank.
    public var cleanLabel: String? {
        guard let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    public init(id: String, isLocal: Bool, capabilities: [String], webOrigin: String? = nil, isPrimary: Bool = false, label: String? = nil, platform: String? = nil) {
        self.id = id
        self.isLocal = isLocal
        self.isPrimary = isPrimary
        self.capabilities = capabilities
        self.webOrigin = webOrigin
        self.label = label
        self.platform = platform
    }
}
