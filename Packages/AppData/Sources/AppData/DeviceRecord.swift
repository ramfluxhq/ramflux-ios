// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct DeviceRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let isLocal: Bool
    public let isPrimary: Bool
    public let capabilities: [String]
    public let webOrigin: String?
    public init(id: String, isLocal: Bool, capabilities: [String], webOrigin: String? = nil, isPrimary: Bool = false) {
        self.id = id; self.isLocal = isLocal; self.isPrimary = isPrimary; self.capabilities = capabilities; self.webOrigin = webOrigin
    }
}
