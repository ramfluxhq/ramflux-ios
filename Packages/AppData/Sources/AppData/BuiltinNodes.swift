// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

/// A node this build offers without typing its address: its address, the operator key it must present (pinned as
/// `operator` through the ordinary discovery and confirmation), and its name. The list is the checked-in
/// `builtin-nodes.json`, which has the same shape on every client.
public struct BuiltinNode: Equatable, Sendable, Identifiable {
    public let address: String
    public let operatorPin: String
    public let label: String
    public var id: String { address }
    public init(address: String, operatorPin: String, label: String) { self.address = address; self.operatorPin = operatorPin; self.label = label }
}

public enum BuiltinNodes {
    /// The bundled list; empty when the file is missing or malformed (the user can still type an address).
    public static let bundled: [BuiltinNode] = {
        guard let url = Bundle.module.url(forResource: "builtin-nodes", withExtension: "json"), let data = try? Data(contentsOf: url) else { return [] }
        return parse(data)
    }()
    /// `{version: 1, nodes: [{address, operator_pin, label}]}`. An entry that is not an https origin with a 32-byte
    /// base64url key and a short label is dropped; at most 16 entries are read.
    public static func parse(_ data: Data) -> [BuiltinNode] {
        struct File: Decodable { let version: Int; let nodes: [Entry] }
        struct Entry: Decodable { let address: String; let operator_pin: String; let label: String }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { return [] }
        let nodes = file.nodes.prefix(16).compactMap { entry -> BuiltinNode? in
            guard let address = try? NodeAddress(entry.address), NodeAddress.isHTTPS(address.origin),
                  entry.operator_pin.utf8.count == 43, entry.operator_pin.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                  !entry.label.isEmpty, entry.label.utf8.count <= 64 else { return nil }
            return BuiltinNode(address: address.origin, operatorPin: entry.operator_pin, label: entry.label)
        }
        var seen = Set<String>()
        return nodes.filter { seen.insert($0.address).inserted }
    }
}
