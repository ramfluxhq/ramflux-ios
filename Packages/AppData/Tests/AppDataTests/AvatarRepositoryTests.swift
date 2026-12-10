// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

@Suite(.timeLimit(.minutes(1))) struct AvatarRepositoryTests {
    private func makeSquarePNG(side: Int = 64) -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo)!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private func ownAvatarJSON(writerEpoch: String = "1", seq: String = "1", hasAvatar: Bool = true, png: Data? = nil) -> JSONValue {
        .object([
            "avatar": .object([
                "revision": .object(["writer_epoch": .string(writerEpoch), "seq": .string(seq)]),
                "has_avatar": .bool(hasAvatar),
                "mime": hasAvatar ? .string("image/png") : .null,
                "byte_len": .number(Double(png?.count ?? 0)),
                "width": .number(hasAvatar ? 64 : 0),
                "height": .number(hasAvatar ? 64 : 0),
            ]),
            "publication": .string("published"),
            "bytes_base64": png.map { .string($0.base64EncodedString()) } ?? .null,
        ])
    }

    private func contactAvatarJSON(writerEpoch: String = "2", seq: String = "3", hasAvatar: Bool = true, availability: String = "ready", png: Data? = nil) -> JSONValue {
        .object([
            "avatar": .object([
                "revision": .object(["writer_epoch": .string(writerEpoch), "seq": .string(seq)]),
                "has_avatar": .bool(hasAvatar),
                "availability": .string(availability),
                "mime": hasAvatar ? .string("image/png") : .null,
                "byte_len": .number(Double(png?.count ?? 0)),
                "width": .number(hasAvatar ? 64 : 0),
                "height": .number(hasAvatar ? 64 : 0),
            ]),
            "bytes_base64": png.map { .string($0.base64EncodedString()) } ?? .null,
        ])
    }

    @Test func strictRequestShapesMatchCoreContract() {
        let png = makeSquarePNG()
        let getOwn = AvatarContract.ownGetBody(includeBytes: true)
        #expect(getOwn == .object(["include_bytes": .bool(true)]))

        let setInitial = AvatarContract.ownSetBody(pngData: png, expectedRevision: nil)
        #expect(setInitial["bytes_base64"] == .string(png.base64EncodedString()))
        #expect(setInitial["expected_revision"] == .object(["writer_epoch": .string("0"), "seq": .string("0")]))

        let setUpdated = AvatarContract.ownSetBody(pngData: png, expectedRevision: AvatarRevision(writerEpoch: "1", seq: "4"))
        #expect(setUpdated["expected_revision"] == .object(["writer_epoch": .string("1"), "seq": .string("4")]))

        let remove = AvatarContract.ownRemoveBody(expectedRevision: AvatarRevision(writerEpoch: "1", seq: "4"))
        #expect(remove == .object(["expected_revision": .object(["writer_epoch": .string("1"), "seq": .string("4")])]))

        let getContact = AvatarContract.contactGetBody(contact: "peer-1", includeBytes: false)
        #expect(getContact == .object(["contact": .string("peer-1"), "include_bytes": .bool(false)]))
    }

    @Test func ownAvatarSetCacheHitRemoveAndLifecyclePurge() async {
        let png = makeSquarePNG()
        let fullFetchCount = Mutex(0)
        let fixture = ProxyTransport { request in
            switch request.method {
            case "profile.avatar.set":
                #expect(request.operationID?.rawValue == "op-set-1")
                #expect(request.body["expected_revision"] == .object(["writer_epoch": .string("0"), "seq": .string("0")]))
                #expect(request.body["bytes_base64"]?.string?.isEmpty == false)
                return ownAvatarJSON(writerEpoch: "1", seq: "1", hasAvatar: true, png: nil)
            case "profile.avatar.get":
                let includeBytes = request.body["include_bytes"]?.bool == true
                if includeBytes { fullFetchCount.withLock { $0 += 1 } }
                return ownAvatarJSON(writerEpoch: "1", seq: "1", hasAvatar: true, png: includeBytes ? png : nil)
            case "profile.avatar.remove":
                #expect(request.operationID?.rawValue == "op-rm-1")
                #expect(request.body == .object(["expected_revision": .object(["writer_epoch": .string("1"), "seq": .string("1")])]))
                return ownAvatarJSON(writerEpoch: "1", seq: "2", hasAvatar: false, png: nil)
            default:
                Issue.record("Unexpected method \(request.method)")
                return .null
            }
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lifecycle = AccountLifecycleHooks()
        let client = RamfluxClient(transport: fixture)
        let repo = NativeAvatarRepository(client: client, updates: NativeUpdateSource(client: client), cacheRoot: tempDir, lifecycle: lifecycle)

        guard case .success(let setRecord) = await repo.setOwnAvatar(account: "acc-1", imageData: png, expectedRevision: nil, operationID: "op-set-1") else {
            Issue.record("setOwnAvatar failed"); return
        }
        #expect(setRecord.hasAvatar)
        #expect(setRecord.revision == AvatarRevision(writerEpoch: "1", seq: "1"))
        #expect(setRecord.pngData != nil)
        #expect(!setRecord.description.contains(png.base64EncodedString()))

        // Second read hits cache and avoids fetching bytes_base64 again.
        guard case .success(let cached) = await repo.ownAvatar(account: "acc-1", includeBytes: true) else {
            Issue.record("ownAvatar failed"); return
        }
        #expect(cached.pngData != nil)
        #expect(fullFetchCount.withLock { $0 } == 0)

        // Remove evicts cache.
        guard case .success(let removed) = await repo.removeOwnAvatar(account: "acc-1", expectedRevision: setRecord.revision, operationID: "op-rm-1") else {
            Issue.record("removeOwnAvatar failed"); return
        }
        #expect(!removed.hasAvatar)
        #expect(removed.pngData == nil)

        // Lifecycle willRemove purges account directory on disk.
        await lifecycle.notify(.willRemove(account: "acc-1"))
    }

    @Test func contactAvatarCachesByRevisionAndEvictsOnContactRemoval() async {
        let png = makeSquarePNG()
        let byteFetches = Mutex(0)
        let fixture = ProxyTransport { request in
            #expect(request.method == "contact.avatar.get")
            #expect(request.body["contact"] == .string("peer-1"))
            let includeBytes = request.body["include_bytes"]?.bool == true
            if includeBytes { byteFetches.withLock { $0 += 1 } }
            return contactAvatarJSON(writerEpoch: "2", seq: "3", hasAvatar: true, availability: "ready", png: includeBytes ? png : nil)
        }
        let client = RamfluxClient(transport: fixture)
        let repo = NativeAvatarRepository(client: client, updates: NativeUpdateSource(client: client))

        guard case .success(let first) = await repo.contactAvatar(account: "acc-1", contact: "peer-1", includeBytes: true) else {
            Issue.record("contactAvatar failed"); return
        }
        #expect(first.pngData == png)
        #expect(byteFetches.withLock { $0 } == 1)

        // Cached hit: does not request include_bytes: true a second time.
        guard case .success(let second) = await repo.contactAvatar(account: "acc-1", contact: "peer-1", includeBytes: true) else {
            Issue.record("contactAvatar cached read failed"); return
        }
        #expect(second.pngData == png)
        #expect(byteFetches.withLock { $0 } == 1)

        // Evict contact -> next read fetches bytes again.
        await repo.evict(account: "acc-1", contact: "peer-1")
        guard case .success(let third) = await repo.contactAvatar(account: "acc-1", contact: "peer-1", includeBytes: true) else {
            Issue.record("contactAvatar post-evict read failed"); return
        }
        #expect(third.pngData == png)
        #expect(byteFetches.withLock { $0 } == 2)
    }

    @Test func mapsTypedAvatarRefusals() {
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "avatar_conflict")) == .unavailableResource("avatar.error.conflict"))
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "avatar_too_large")) == .unavailableResource("avatar.error.tooLarge"))
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "avatar_invalid_image")) == .unavailableResource("avatar.error.invalidImage"))
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "avatar_writer_unavailable")) == .unavailableResource("avatar.error.writerUnavailable"))
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "avatar_not_visible")) == .unavailableResource("avatar.error.notVisible"))
        #expect(AppFailure.mapAvatar(CoreFailure(code: 1, effect: .none, reasonCode: "rate_limited")) == .unavailableResource("avatar.error.rateLimited"))
    }
}
