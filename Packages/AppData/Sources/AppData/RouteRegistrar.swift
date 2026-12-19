// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Push

/// Keeps the APNs (`apns`) and PushKit VoIP (`apns_voip`) push routes of the unlocked account
/// registered in both Debug (sandbox) and Release (production) builds. Core seals tokens when the
/// push centre is configured, or sends them directly in direct-node setups. Log lines are codes only.
public actor RouteRegistrar {
    /// Determines whether APNs tokens come from the sandbox environment by inspecting the app's
    /// embedded provisioning profile (`aps-environment`), falling back to `#if DEBUG` when no
    /// provisioning profile is bundled (App Store / TestFlight / Simulator / unit tests).
    public static var defaultSandbox: Bool {
        detectSandbox(profileURL: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"))
    }

    static func detectSandbox(profileURL: URL?, fallbackDebug: Bool = compiledDebugDefault) -> Bool {
        guard let profileURL, let data = try? Data(contentsOf: profileURL) else {
            return fallbackDebug
        }
        return detectSandbox(provisioningData: data, fallbackDebug: fallbackDebug)
    }

    static func detectSandbox(provisioningData data: Data, fallbackDebug: Bool = compiledDebugDefault) -> Bool {
        let startMarker = Data("<plist".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = data.range(of: startMarker),
              let endRange = data.range(of: endMarker, in: startRange.lowerBound..<data.endIndex) else {
            return fallbackDebug
        }
        let plistData = data[startRange.lowerBound..<endRange.upperBound]
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = root["Entitlements"] as? [String: Any],
              let apsEnv = entitlements["aps-environment"] as? String else {
            return fallbackDebug
        }
        switch apsEnv.lowercased() {
        case "development": return true
        case "production": return false
        default: return fallbackDebug
        }
    }

    private static var compiledDebugDefault: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
    private let repository: any PushRouteRepository
    private let registry: RouteRegistry?
    private let store: DeliveryLocalStore?
    private let tokens: ApnsTokenSource
    private let voipTokens: ApnsVoipTokenSource
    private let sandbox: Bool
    private var attempted: Set<String> = []
    public init(repository: any PushRouteRepository, registry: RouteRegistry?, store: DeliveryLocalStore?,
                tokens: ApnsTokenSource = .shared, voipTokens: ApnsVoipTokenSource = .shared,
                sandbox: Bool = RouteRegistrar.defaultSandbox) {
        self.repository = repository
        self.registry = registry
        self.store = store
        self.tokens = tokens
        self.voipTokens = voipTokens
        self.sandbox = sandbox
    }
    public func status(account: String) -> DeliveryStatus { store?.status(account: account) ?? .pending }
    /// Registers APNs and APNs-VoIP routes for `account` (unlocked and connected) whenever their
    /// tokens are available; otherwise records why APNs is not ready yet.
    @discardableResult public func register(account: String) async -> DeliveryStatus {
        attempted.insert(account)
        guard let tag = registry?.ensureTag(for: account) else {
            store?.setStatus(.retrying, account: account)
            return .retrying
        }
        let status: DeliveryStatus
        if let token = tokens.token {
            _ = store?.tokenChanged(token, account: account)
            let answer = await repository.register(account: account, token: token, routeTag: tag, sandbox: sandbox)
            switch answer {
            case .registered: status = .ready; PushLog.route.notice("push.route.sent")
            case .refused(let code):
                status = code.contains("provider_unavailable") || code == "invalid_argument" ? .serverNoPush : .retrying
                PushLog.route.notice("push.route.refused.\(code.prefix(40), privacy: .public)")
            default: status = .retrying; PushLog.route.notice("push.route.failed")
            }
            store?.setStatus(status, account: account)
        } else {
            status = tokens.failureCode.map { $0 == 3000 ? .notConfigured : .appleFailed } ?? .pending
            store?.setStatus(status, account: account)
        }
        await registerVoipRoute(account: account, tag: tag)
        return status
    }
    /// A different APNs alert token arrived: re-registers accounts seen since launch.
    public func tokenChanged() async {
        for account in attempted { await register(account: account) }
    }
    /// A PushKit VoIP token arrived or changed: registers `apns_voip` for accounts seen since launch.
    public func voipTokenChanged() async {
        guard voipTokens.token != nil else { return }
        for account in attempted {
            guard let tag = registry?.ensureTag(for: account) else { continue }
            await registerVoipRoute(account: account, tag: tag)
        }
    }
    private func registerVoipRoute(account: String, tag: String) async {
        guard let voipToken = voipTokens.token else { return }
        let answer = await repository.registerVoip(account: account, token: voipToken, routeTag: tag, sandbox: sandbox)
        switch answer {
        case .registered:
            PushLog.route.notice("push.voip_route.sent")
        case .refused(let code):
            PushLog.route.notice("push.voip_route.refused.\(code.prefix(40), privacy: .public)")
        default:
            PushLog.route.notice("push.voip_route.failed")
        }
    }
    /// Clears the node's route and forgets the tag before the account's stores are erased. Best effort: gives up
    /// after five seconds, because the tag is dropped either way and the node then sees an unknown tag.
    public func deregister(account: String) async {
        attempted.remove(account)
        let repository = self.repository
        await withTaskGroup(of: Void.self) { group in
            group.addTask { if await repository.deregister(account: account) != .deregistered { PushLog.route.notice("push.route.deregister.failed") } }
            group.addTask { try? await Task.sleep(for: .seconds(5)) }
            await group.next(); group.cancelAll()
        }
        registry?.remove(account: account); store?.forget(account: account)
    }
    /// Purges local App Group route & delivery state after the SDK has already deleted or unlinked the account.
    /// Does NOT issue `device.push_route.set(null)` to the node.
    public func forgetLocal(account: String) {
        attempted.remove(account)
        registry?.remove(account: account)
        store?.forget(account: account)
    }
}
