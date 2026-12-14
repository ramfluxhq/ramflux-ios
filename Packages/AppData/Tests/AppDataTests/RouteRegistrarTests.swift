// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import RamfluxCore
import Push
@testable import AppData

private actor RecordingPushRouteRepo: PushRouteRepository {
    struct Call: Equatable, Sendable {
        let kind: String
        let account: String
        let token: String
        let routeTag: String
        let sandbox: Bool
    }
    var calls: [Call] = []
    var answer: PushRouteAnswer = .registered
    var voipAnswer: PushRouteAnswer = .registered
    func register(account: String, token: String, routeTag: String, sandbox: Bool) async -> PushRouteAnswer {
        calls.append(Call(kind: "apns", account: account, token: token, routeTag: routeTag, sandbox: sandbox))
        return answer
    }
    func registerVoip(account: String, token: String, routeTag: String, sandbox: Bool) async -> PushRouteAnswer {
        calls.append(Call(kind: "apns_voip", account: account, token: token, routeTag: routeTag, sandbox: sandbox))
        return voipAnswer
    }
    func deregister(account: String) async -> PushRouteAnswer {
        calls.append(Call(kind: "deregister", account: account, token: "", routeTag: "", sandbox: false))
        return .deregistered
    }
}

@Suite(.timeLimit(.minutes(1))) struct RouteRegistrarTests {
    @Test(arguments: [true, false])
    func registersBothApnsAndApnsVoipInDebugAndRelease(sandbox: Bool) async throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }

        let repo = RecordingPushRouteRepo()
        let registry = RouteRegistry(container: container)
        let suiteName = "test.route.registrar." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = DeliveryLocalStore(defaults: defaults)
        let apns = ApnsTokenSource()
        let voip = ApnsVoipTokenSource()
        apns.received(Data([0xaa, 0xbb, 0xcc, 0xdd]))
        voip.received(Data([0x11, 0x22, 0x33, 0x44]))

        let registrar = RouteRegistrar(
            repository: repo,
            registry: registry,
            store: store,
            tokens: apns,
            voipTokens: voip,
            sandbox: sandbox
        )
        let status = await registrar.register(account: "acc-1")
        #expect(status == .ready)

        let calls = await repo.calls
        #expect(calls.count == 2)
        #expect(calls[0].kind == "apns")
        #expect(calls[0].account == "acc-1")
        #expect(calls[0].token == "aabbccdd")
        #expect(calls[0].sandbox == sandbox)
        #expect(calls[1].kind == "apns_voip")
        #expect(calls[1].account == "acc-1")
        #expect(calls[1].token == "11223344")
        #expect(calls[1].routeTag == calls[0].routeTag)
        #expect(calls[1].sandbox == sandbox)

        // Late VoIP token update re-registers apns_voip for attempted accounts.
        voip.received(Data([0x55, 0x66]))
        await registrar.voipTokenChanged()
        let afterVoipChange = await repo.calls
        #expect(afterVoipChange.count == 3)
        #expect(afterVoipChange[2].kind == "apns_voip")
        #expect(afterVoipChange[2].token == "5566")
        #expect(afterVoipChange[2].sandbox == sandbox)
    }

    @Test func nativePushRouteRepositoryEncodesApnsAndApnsVoipPayloads() async throws {
        let requests = Mutex<[CoreRequest]>([])
        let transport = ProxyTransport { request in
            requests.withLock { $0.append(request) }
            return .object(["registered": .bool(true), "deregistered": .bool(false)])
        }
        let repo = NativePushRouteRepository(client: RamfluxClient(transport: transport), appID: "org.ramflux.ios")

        let alertAnswer = await repo.register(account: "a", token: "aabb", routeTag: "AAAAAAAAAAAAAAAAAAAAAA", sandbox: false)
        #expect(alertAnswer == .registered)
        let voipAnswer = await repo.registerVoip(account: "a", token: "ccdd", routeTag: "AAAAAAAAAAAAAAAAAAAAAA", sandbox: true)
        #expect(voipAnswer == .registered)

        let sent = requests.withLock { $0 }
        #expect(sent.count == 2)
        #expect(sent[0].method == "device.push_route.set")
        #expect(sent[0].body["registration"]?["provider"] == .string("apns"))
        #expect(sent[0].body["registration"]?["capability"] == .string("alert"))
        #expect(sent[0].body["registration"]?["environment"] == .string("production"))
        #expect(sent[0].body["registration"]?["app"] == .string("org.ramflux.ios"))

        #expect(sent[1].method == "device.push_route.set")
        #expect(sent[1].body["registration"]?["provider"] == .string("apns_voip"))
        #expect(sent[1].body["registration"]?["capability"] == .string("voip"))
        #expect(sent[1].body["registration"]?["environment"] == .string("sandbox"))
        #expect(sent[1].body["registration"]?["app"] == .string("org.ramflux.ios"))
    }
}
