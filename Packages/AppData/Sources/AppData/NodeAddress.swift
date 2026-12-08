// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
public struct NodeAddress: Sendable, Equatable {
    public let entered: String
    public let origin: String
    public let changed: Bool
    public init(_ input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048 else { throw AppFailure.invalidInput }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var parts = URLComponents(string: candidate), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil else { throw AppFailure.invalidInput }
        parts.scheme = parts.scheme?.lowercased(); parts.host = parts.host?.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        parts.path = ""; parts.query = nil; parts.fragment = nil
        guard let url = parts.url, let host = url.host, !host.isEmpty else { throw AppFailure.invalidInput }
        // URL performs IDNA encoding; always display the ASCII host the network uses.
        guard let asciiHost = url.host(percentEncoded: false), asciiHost.unicodeScalars.allSatisfy({ $0.isASCII }) else { throw AppFailure.invalidInput }
        parts.host = asciiHost
        guard let asciiURL = parts.url else { throw AppFailure.invalidInput }
        entered = trimmed; origin = asciiURL.absoluteString; changed = trimmed != origin
    }
}
public extension NodeAddress {
    /// Whether the origin is an https one (a first-connection pin is offered for those only).
    static func isHTTPS(_ origin: String) -> Bool { URLComponents(string: origin)?.scheme?.lowercased() == "https" }
}
