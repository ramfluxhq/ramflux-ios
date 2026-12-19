// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore

/// Canonical decimal-string revision pair returned and expected by `profile.avatar.*` and `contact.avatar.get`.
public struct AvatarRevision: Equatable, Hashable, Sendable {
    public let writerEpoch: String
    public let seq: String

    public static let initial = AvatarRevision(writerEpoch: "0", seq: "0")

    public init(writerEpoch: String, seq: String) {
        self.writerEpoch = writerEpoch
        self.seq = seq
    }

    public var json: JSONValue {
        .object([
            "writer_epoch": .string(writerEpoch),
            "seq": .string(seq),
        ])
    }

    public static func parse(_ value: JSONValue?) throws -> AvatarRevision {
        guard let epoch = decimalString(value?["writer_epoch"]),
              let seq = decimalString(value?["seq"]) else {
            throw AppFailure.invalidData
        }
        return AvatarRevision(writerEpoch: epoch, seq: seq)
    }

    private static func decimalString(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let text) where !text.isEmpty && text.utf8.allSatisfy({ (48...57).contains($0) }):
            return text
        case .unsigned(let n):
            return String(n)
        case .number(let n):
            return UInt64(exactly: n).map(String.init)
        default:
            return nil
        }
    }
}

public enum AvatarAvailability: String, Equatable, Sendable {
    case ready, pending, none
}

/// Own profile avatar view (`profile.avatar.get`, `profile.avatar.set`, `profile.avatar.remove`).
/// Never prints raw image bytes in descriptions.
public struct OwnAvatarRecord: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let revision: AvatarRevision
    public let hasAvatar: Bool
    public let publication: String
    public let mime: String?
    public let byteLen: Int
    public let width: Int
    public let height: Int
    public let pngData: Data?

    public var description: String {
        "OwnAvatarRecord(hasAvatar: \(hasAvatar), seq: \(revision.seq), publication: \(publication), byteLen: \(byteLen))"
    }
    public var debugDescription: String { description }

    public init(
        revision: AvatarRevision,
        hasAvatar: Bool,
        publication: String = "published",
        mime: String? = nil,
        byteLen: Int = 0,
        width: Int = 0,
        height: Int = 0,
        pngData: Data? = nil
    ) {
        self.revision = revision
        self.hasAvatar = hasAvatar
        self.publication = publication
        self.mime = mime
        self.byteLen = byteLen
        self.width = width
        self.height = height
        self.pngData = pngData
    }
}

/// Accepted contact avatar view (`contact.avatar.get`).
/// Never prints raw image bytes in descriptions.
public struct ContactAvatarRecord: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let contact: String
    public let revision: AvatarRevision
    public let hasAvatar: Bool
    public let availability: AvatarAvailability
    public let mime: String?
    public let byteLen: Int
    public let width: Int
    public let height: Int
    public let pngData: Data?

    public var description: String {
        "ContactAvatarRecord(hasAvatar: \(hasAvatar), availability: \(availability.rawValue), seq: \(revision.seq))"
    }
    public var debugDescription: String { description }

    public init(
        contact: String,
        revision: AvatarRevision,
        hasAvatar: Bool,
        availability: AvatarAvailability,
        mime: String? = nil,
        byteLen: Int = 0,
        width: Int = 0,
        height: Int = 0,
        pngData: Data? = nil
    ) {
        self.contact = contact
        self.revision = revision
        self.hasAvatar = hasAvatar
        self.availability = availability
        self.mime = mime
        self.byteLen = byteLen
        self.width = width
        self.height = height
        self.pngData = pngData
    }
}

/// Strict request builders for `profile.avatar.*` and `contact.avatar.get` (`reject_unknown`).
public enum AvatarContract {
    public static func ownGetBody(includeBytes: Bool) -> JSONValue {
        .object(["include_bytes": .bool(includeBytes)])
    }

    public static func ownSetBody(pngData: Data, expectedRevision: AvatarRevision?) -> JSONValue {
        .object([
            "bytes_base64": .string(pngData.base64EncodedString()),
            "expected_revision": (expectedRevision ?? .initial).json,
        ])
    }

    public static func ownRemoveBody(expectedRevision: AvatarRevision) -> JSONValue {
        .object([
            "expected_revision": expectedRevision.json,
        ])
    }

    public static func contactGetBody(contact: String, includeBytes: Bool) -> JSONValue {
        .object([
            "contact": .string(contact),
            "include_bytes": .bool(includeBytes),
        ])
    }
}

public protocol AvatarRepository: Sendable {
    func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord>
    func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord>
    func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord>
    func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord>
    func evict(account: String, contact: String) async
    func dropMemory(account: String?) async
    func purgeAccount(_ account: String) async
    func observe(account: String) async -> RepositoryObservation
}

public extension AvatarRepository {
    func evict(account: String, contact: String) async {}
    func dropMemory(account: String?) async {}
    func purgeAccount(_ account: String) async {}
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
}

public struct UnavailableAvatarRepository: AvatarRepository {
    public init() {}
    public func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord> { .failure(.sdkUnavailable) }
    public func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.sdkUnavailable) }
    public func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord> { .failure(.sdkUnavailable) }
    public func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord> { .failure(.sdkUnavailable) }
}

/// Account-scoped memory + private disk cache keyed by `(account, subject, writerEpoch, seq)`.
actor AvatarStoreCache {
    private struct Key: Hashable {
        let account: String
        let subject: String
        let writerEpoch: String
        let seq: String
    }

    private struct SubjectKey: Hashable {
        let account: String
        let subject: String
    }

    private let diskRoot: URL?
    private let maxEntries = 256
    private var memory: [Key: Data] = [:]
    private var order: [Key] = []
    private var latestRevision: [SubjectKey: AvatarRevision] = [:]

    init(diskRoot: URL?) {
        self.diskRoot = diskRoot
    }

    func load(account: String, subject: String, revision: AvatarRevision) -> Data? {
        let key = Key(account: account, subject: subject, writerEpoch: revision.writerEpoch, seq: revision.seq)
        if let hit = memory[key] {
            return hit
        }
        guard let url = fileURL(account: account, subject: subject, revision: revision),
              let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        insertMemory(key: key, data: data)
        latestRevision[SubjectKey(account: account, subject: subject)] = revision
        return data
    }

    func store(account: String, subject: String, revision: AvatarRevision, data: Data) {
        let subjectKey = SubjectKey(account: account, subject: subject)
        if let previous = latestRevision[subjectKey], previous != revision {
            removeEntry(account: account, subject: subject, revision: previous)
        }
        latestRevision[subjectKey] = revision
        let key = Key(account: account, subject: subject, writerEpoch: revision.writerEpoch, seq: revision.seq)
        insertMemory(key: key, data: data)
        writeDisk(account: account, subject: subject, revision: revision, data: data)
    }

    func evict(account: String, subject: String) {
        let subjectKey = SubjectKey(account: account, subject: subject)
        if let previous = latestRevision.removeValue(forKey: subjectKey) {
            removeEntry(account: account, subject: subject, revision: previous)
        }
        let matching = memory.keys.filter { $0.account == account && $0.subject == subject }
        for key in matching {
            memory[key] = nil
            order.removeAll { $0 == key }
        }
        removeSubjectFiles(account: account, subject: subject)
    }

    func dropMemory(account: String?) {
        if let account {
            memory = memory.filter { $0.key.account != account }
            order.removeAll { $0.account == account }
        } else {
            memory.removeAll()
            order.removeAll()
        }
    }

    func evictSubjectAllAccounts(_ subject: String) {
        let accounts = Set(memory.keys.filter { $0.subject == subject }.map(\.account))
            .union(latestRevision.keys.filter { $0.subject == subject }.map(\.account))
        for account in accounts {
            evict(account: account, subject: subject)
        }
    }

    func purgeAccount(_ account: String) {
        dropMemory(account: account)
        latestRevision = latestRevision.filter { $0.key.account != account }
        guard let dir = accountDirectory(account) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    private func insertMemory(key: Key, data: Data) {
        if memory[key] == nil {
            order.append(key)
        }
        memory[key] = data
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            memory[evicted] = nil
        }
    }

    private func removeEntry(account: String, subject: String, revision: AvatarRevision) {
        let key = Key(account: account, subject: subject, writerEpoch: revision.writerEpoch, seq: revision.seq)
        memory[key] = nil
        order.removeAll { $0 == key }
        if let url = fileURL(account: account, subject: subject, revision: revision) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func accountDirectory(_ account: String) -> URL? {
        diskRoot?.appendingPathComponent(Self.digestHex(account), isDirectory: true)
    }

    private func fileURL(account: String, subject: String, revision: AvatarRevision) -> URL? {
        guard let dir = accountDirectory(account) else { return nil }
        let fileName = "\(Self.digestHex(subject))_\(revision.writerEpoch)_\(revision.seq).png"
        return dir.appendingPathComponent(fileName, isDirectory: false)
    }

    private func writeDisk(account: String, subject: String, revision: AvatarRevision, data: Data) {
        guard let dir = accountDirectory(account),
              let url = fileURL(account: account, subject: subject, revision: revision) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: [.atomic])
        #endif
    }

    private func removeSubjectFiles(account: String, subject: String) {
        guard let dir = accountDirectory(account),
              let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let prefix = Self.digestHex(subject) + "_"
        for url in entries where url.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func digestHex(_ value: String) -> String {
        BLAKE3.hash(Array(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Native avatar repository over `SDKProxy` (`profile.avatar.*` + `contact.avatar.get`).
/// Never logs `bytes_base64`.
public final class NativeAvatarRepository: AvatarRepository {
    private static let ownSubject = "__own__"
    private let gateway: ProxyGateway
    private let updates: NativeUpdateSource
    private let cache: AvatarStoreCache
    private let avatarEventTask: Task<Void, Never>

    public init(
        client: RamfluxClient,
        updates: NativeUpdateSource,
        cacheRoot: URL? = nil,
        lifecycle: AccountLifecycleHooks? = nil
    ) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client))
        self.updates = updates
        let cache = AvatarStoreCache(diskRoot: cacheRoot)
        self.cache = cache
        avatarEventTask = Task {
            let stream = await updates.avatarEvents()
            for await body in stream {
                if Task.isCancelled { break }
                if let account = body["account_id"]?.string, !account.isEmpty {
                    await cache.evict(account: account, subject: Self.ownSubject)
                } else {
                    await cache.evictSubjectAllAccounts(Self.ownSubject)
                }
            }
        }
        lifecycle?.register { event in
            switch event {
            case .willLock(let account):
                await cache.dropMemory(account: account)
            case .willAppLock:
                await cache.dropMemory(account: nil)
            case .willLeave(let account), .willPurgeMedia(let account), .willRemove(let account), .didDeleteOrUnlink(let account):
                await cache.purgeAccount(account)
            }
        }
    }

    deinit {
        avatarEventTask.cancel()
    }

    public func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord> {
        do {
            // Read metadata first when bytes are requested so a warm cache hit avoids re-transferring bytes.
            let metaResponse = try await gateway.call(
                .profileAvatarGet,
                account: account,
                body: AvatarContract.ownGetBody(includeBytes: false)
            )
            let meta = try Self.parseOwn(metaResponse)
            if !meta.hasAvatar {
                await cache.evict(account: account, subject: Self.ownSubject)
                return .success(meta)
            }
            if !includeBytes {
                let cached = await cache.load(account: account, subject: Self.ownSubject, revision: meta.revision)
                return .success(OwnAvatarRecord(
                    revision: meta.revision,
                    hasAvatar: meta.hasAvatar,
                    publication: meta.publication,
                    mime: meta.mime,
                    byteLen: meta.byteLen,
                    width: meta.width,
                    height: meta.height,
                    pngData: cached
                ))
            }
            if let cached = await cache.load(account: account, subject: Self.ownSubject, revision: meta.revision) {
                return .success(OwnAvatarRecord(
                    revision: meta.revision,
                    hasAvatar: meta.hasAvatar,
                    publication: meta.publication,
                    mime: meta.mime,
                    byteLen: meta.byteLen,
                    width: meta.width,
                    height: meta.height,
                    pngData: cached
                ))
            }
            let fullResponse = try await gateway.call(
                .profileAvatarGet,
                account: account,
                body: AvatarContract.ownGetBody(includeBytes: true)
            )
            let full = try Self.parseOwn(fullResponse)
            if full.hasAvatar, let png = full.pngData {
                await cache.store(account: account, subject: Self.ownSubject, revision: full.revision, data: png)
            } else if !full.hasAvatar {
                await cache.evict(account: account, subject: Self.ownSubject)
            }
            return .success(full)
        } catch {
            return .failure(AppFailure.mapAvatar(error))
        }
    }

    public func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord> {
        guard let png = AvatarImageEncoder.encodeSquarePNG(from: imageData) else {
            return .failure(.unavailableResource("avatar.error.tooLarge"))
        }
        do {
            let response = try await gateway.call(
                .profileAvatarSet,
                account: account,
                body: AvatarContract.ownSetBody(pngData: png, expectedRevision: expectedRevision),
                operationID: operationID
            )
            let parsed = try Self.parseOwn(response)
            let finalData = parsed.pngData ?? png
            if parsed.hasAvatar {
                await cache.store(account: account, subject: Self.ownSubject, revision: parsed.revision, data: finalData)
            } else {
                await cache.evict(account: account, subject: Self.ownSubject)
            }
            return .success(OwnAvatarRecord(
                revision: parsed.revision,
                hasAvatar: parsed.hasAvatar,
                publication: parsed.publication,
                mime: parsed.mime,
                byteLen: parsed.byteLen,
                width: parsed.width,
                height: parsed.height,
                pngData: parsed.hasAvatar ? finalData : nil
            ))
        } catch {
            return .failure(AppFailure.mapAvatar(error))
        }
    }

    public func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord> {
        do {
            let response = try await gateway.call(
                .profileAvatarRemove,
                account: account,
                body: AvatarContract.ownRemoveBody(expectedRevision: expectedRevision),
                operationID: operationID
            )
            let parsed = try Self.parseOwn(response)
            await cache.evict(account: account, subject: Self.ownSubject)
            return .success(parsed)
        } catch {
            return .failure(AppFailure.mapAvatar(error))
        }
    }

    public func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord> {
        guard !contact.isEmpty else { return .failure(.invalidInput) }
        do {
            let metaResponse = try await gateway.call(
                .contactAvatarGet,
                account: account,
                body: AvatarContract.contactGetBody(contact: contact, includeBytes: false)
            )
            let meta = try Self.parseContact(metaResponse, contact: contact)
            if !meta.hasAvatar || meta.availability != .ready {
                if !meta.hasAvatar {
                    await cache.evict(account: account, subject: contact)
                }
                return .success(meta)
            }
            if !includeBytes {
                let cached = await cache.load(account: account, subject: contact, revision: meta.revision)
                return .success(ContactAvatarRecord(
                    contact: contact,
                    revision: meta.revision,
                    hasAvatar: meta.hasAvatar,
                    availability: meta.availability,
                    mime: meta.mime,
                    byteLen: meta.byteLen,
                    width: meta.width,
                    height: meta.height,
                    pngData: cached
                ))
            }
            if let cached = await cache.load(account: account, subject: contact, revision: meta.revision) {
                return .success(ContactAvatarRecord(
                    contact: contact,
                    revision: meta.revision,
                    hasAvatar: meta.hasAvatar,
                    availability: meta.availability,
                    mime: meta.mime,
                    byteLen: meta.byteLen,
                    width: meta.width,
                    height: meta.height,
                    pngData: cached
                ))
            }
            let fullResponse = try await gateway.call(
                .contactAvatarGet,
                account: account,
                body: AvatarContract.contactGetBody(contact: contact, includeBytes: true)
            )
            let full = try Self.parseContact(fullResponse, contact: contact)
            if full.hasAvatar, full.availability == .ready, let png = full.pngData {
                await cache.store(account: account, subject: contact, revision: full.revision, data: png)
            }
            return .success(full)
        } catch {
            return .failure(AppFailure.mapAvatar(error))
        }
    }

    public func evict(account: String, contact: String) async {
        await cache.evict(account: account, subject: contact)
    }

    public func dropMemory(account: String?) async {
        await cache.dropMemory(account: account)
    }

    public func purgeAccount(_ account: String) async {
        await cache.purgeAccount(account)
    }

    public func observe(account: String) async -> RepositoryObservation {
        await updates.observe(account: account, filter: ObservationFilter(domains: [.avatars, .contacts, .account]))
    }

    static func parseOwn(_ body: JSONValue) throws -> OwnAvatarRecord {
        guard let avatar = body["avatar"],
              let hasAvatar = avatar["has_avatar"]?.bool else {
            throw AppFailure.invalidData
        }
        let revision = try AvatarRevision.parse(avatar["revision"])
        let publication = body["publication"]?.string ?? "published"
        let mime = avatar["mime"]?.string
        let byteLen = Int(ProxyGateway.integer(avatar["byte_len"]) ?? 0)
        let width = Int(ProxyGateway.integer(avatar["width"]) ?? 0)
        let height = Int(ProxyGateway.integer(avatar["height"]) ?? 0)
        let pngData: Data? = if let encoded = body["bytes_base64"]?.string, !encoded.isEmpty {
            Data(base64Encoded: encoded)
        } else {
            nil
        }
        return OwnAvatarRecord(
            revision: revision,
            hasAvatar: hasAvatar,
            publication: publication,
            mime: mime,
            byteLen: byteLen,
            width: width,
            height: height,
            pngData: pngData
        )
    }

    static func parseContact(_ body: JSONValue, contact: String) throws -> ContactAvatarRecord {
        guard let avatar = body["avatar"],
              let hasAvatar = avatar["has_avatar"]?.bool else {
            throw AppFailure.invalidData
        }
        let revision = try AvatarRevision.parse(avatar["revision"])
        let availability = avatar["availability"]?.string.flatMap(AvatarAvailability.init(rawValue:)) ?? (hasAvatar ? .ready : .none)
        let mime = avatar["mime"]?.string
        let byteLen = Int(ProxyGateway.integer(avatar["byte_len"]) ?? 0)
        let width = Int(ProxyGateway.integer(avatar["width"]) ?? 0)
        let height = Int(ProxyGateway.integer(avatar["height"]) ?? 0)
        let pngData: Data? = if let encoded = body["bytes_base64"]?.string, !encoded.isEmpty {
            Data(base64Encoded: encoded)
        } else {
            nil
        }
        return ContactAvatarRecord(
            contact: contact,
            revision: revision,
            hasAvatar: hasAvatar,
            availability: availability,
            mime: mime,
            byteLen: byteLen,
            width: width,
            height: height,
            pngData: pngData
        )
    }
}
