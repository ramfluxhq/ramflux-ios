// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import CRamflux
import Darwin

/// A C ABI v2 supervisor. Construct/start through RamfluxClient to keep filesystem work off UI.
public final class NativeCore: CoreTransport {
    private struct State { var handle: UInt64 = 0; var closing = false; var opening = false; var lifecycleBusy = false; var streamOpened = false; var generation: UInt64 = 0 }
    private let state = Mutex(State())
    /// One attended call at a time: a second `executeAttended` while one is armed is refused as busy.
    private let attendedInFlight = Mutex(false)
    private let configuration: Data
    private let dataRoot: URL
    private let custody: HostCustodyProvider?
    public let methods: Set<String>
    public let descriptorFingerprint: String
    public init(dataRoot: URL, builtinNodes: [JSONValue] = [], expectedDescriptorFingerprint: String? = nil, custody: HostCustodyProvider? = nil,
                usernameDirectory: UsernameDirectoryPin? = nil, diagnostics: DiagnosticSettings? = nil) throws {
        guard dataRoot.isFileURL, builtinNodes.count <= 64 else { throw BridgeError.invalidInput }
        #if os(iOS)
        guard let group = SharedGroups.appGroup(), let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              dataRoot.standardizedFileURL == shared.appendingPathComponent("ramflux", isDirectory: true).standardizedFileURL else {
            throw BridgeError.unsafeStoragePath
        }
        #endif
        self.dataRoot = dataRoot; self.custody = custody
        // Show-once is a key-export method. The C ABI admits it only when the host opts in.
        // Raw message submit stays disabled.
        var open: [String: JSONValue] = [
            "data_root": .string(dataRoot.path),
            "builtin_nodes": .array(builtinNodes),
            "allow_secret_exports": .bool(true),
        ]
        // Both are optional open-config fields: an omitted directory pin makes username calls refuse with a typed
        // `directory_unavailable`, and an omitted `diag` object keeps the SDK's defaults.
        if let usernameDirectory { open["username_directory"] = usernameDirectory.json }
        if let diagnostics { open["diag"] = diagnostics.json }
        configuration = try JSONValue.object(open).encoded()
        var pointer: UnsafeMutablePointer<RamfluxBuffer>?
        let code = ramflux_v2_negotiate(2, 0, &pointer)
        guard code == 0 else { if let pointer { rf_buffer_wipe_free(pointer) }; throw CoreFailure(code: code, effect: .none) }
        let metadata = try JSONValue.decode(NativeBuffers.take(pointer))
        guard metadata["abi_major"] == .number(2), case .array(let names) = metadata["methods"] else {
            throw BridgeError.incompatibleABI
        }
        guard let fingerprint = metadata["message_descriptor_blake3"]?.string,
              fingerprint.utf8.count == 64, fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              metadata["bus_protocol"] == .string("ramflux.local_bus.v1"),
              expectedDescriptorFingerprint == nil || expectedDescriptorFingerprint == fingerprint else {
            throw BridgeError.incompatibleABI
        }
        descriptorFingerprint = fingerprint
        let advertised = names.compactMap(\.string)
        let expected = Set(SDKOperation.allCases.map(\.rawValue))
        guard advertised.count == names.count, Set(advertised).count == names.count,
              Set(advertised) == expected,
              let policy = metadata["method_policy"], policy["abi_major"] == .number(2),
              policy["policy_version"] == .number(2), case .array(let rows) = policy["methods"] else { throw BridgeError.incompatibleABI }
        var seen = Set<String>()
        var allowed = Set<String>()
        for row in rows {
            guard let name = row["name"]?.string, seen.insert(name).inserted,
                  let bridgeAllowed = row["bridge_allowed"]?.bool,
                  let keyExport = row["key_export"]?.bool else { throw BridgeError.incompatibleABI }
            if !bridgeAllowed {
                guard SDKOperation(rawValue: name) == nil else { throw BridgeError.incompatibleABI }
                continue
            }
            guard let operation = SDKOperation(rawValue: name),
                  row["capability"] == .string(operation.capability),
                  row["secret_input"] == .bool(operation.requiresSecureInput),
                  row["secret_output"] == .bool(operation.requiresSecureOutput),
                  row["show_once"] == .bool(operation.showOnce),
                  keyExport == operation.requiresKeyExport else { throw BridgeError.incompatibleABI }
            allowed.insert(name)
        }
        guard allowed == expected else { throw BridgeError.incompatibleABI }
        methods = expected
    }
    func currentHandle() throws -> UInt64 {
        try state.withLock {
            guard !$0.closing, $0.handle != 0 else { throw BridgeError.closed }
            return $0.handle
        }
    }
    public func mediaPCMHandle() -> MediaPCMHandle? {
        guard let handle = try? currentHandle() else { return nil }
        return MediaPCMHandle(nativeClient: handle)
    }
    public func videoBridgeHandle() -> VideoBridgeHandle? {
        guard let handle = try? currentHandle() else { return nil }
        return VideoBridgeHandle(nativeClient: handle)
    }
    /// Non-blocking host default-network notification (`ramflux_v2_network_changed`).
    /// Safe to invoke from any OS network callback thread, before open, or while suspended.
    public func notifyNetworkChanged(kind: NetworkChangeKind, label: String? = nil) {
        guard let handle = try? currentHandle() else { return }
        if kind == .lost {
            _ = ramflux_v2_network_changed(handle, kind.rawValue, nil, 0)
            return
        }
        guard let label, !label.isEmpty else {
            _ = ramflux_v2_network_changed(handle, kind.rawValue, nil, 0)
            return
        }
        let bytes = Array(label.utf8.prefix(NetworkChangeKind.maxLabelBytes))
        bytes.withUnsafeBufferPointer { buffer in
            _ = ramflux_v2_network_changed(handle, kind.rawValue, buffer.baseAddress, buffer.count)
        }
    }
    public func newCancellation() throws -> any CancellationHandle { NativeCancellation() }
    public func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        guard let policy = SDKOperation(rawValue: request.method), !policy.requiresSecureInput, !policy.requiresSecureOutput else { throw BridgeError.invalidInput }
        var data = try request.envelope().encodedRequest()
        defer { data.resetBytes(in: 0..<data.count) }
        return try data.withUnsafeBytes {
            try requestResult($0, request: request, cancellation: cancellation) { try self.jsonCompletion($0, request: request) }.response
        }
    }
    public func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue {
        guard let policy = SDKOperation(rawValue: request.request.method), !policy.requiresSecureOutput else { throw BridgeError.invalidInput }
        return try request.json.consume {
            try requestResult($0, request: request.request, cancellation: cancellation) { try self.jsonCompletion($0, request: request.request) }.response
        }
    }
    public func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        guard let policy = SDKOperation(rawValue: request.method), !policy.requiresSecureInput else { throw BridgeError.invalidInput }
        var data = try request.envelope().encodedRequest()
        defer { data.resetBytes(in: 0..<data.count) }
        return try data.withUnsafeBytes {
            try requestResult($0, request: request, cancellation: cancellation) { try self.sealedCompletion($0, request: request) }.response
        }
    }
    public func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        try request.json.consume {
            try requestResult($0, request: request.request, cancellation: cancellation) { try self.sealedCompletion($0, request: request.request) }.response
        }
    }
    /// `account.app_lock.configure` only. The provider is registered for this one call and cleared once it is terminal,
    /// so `account.unlock` and the other calls never prompt through it. Core asks for the code only when it needs one.
    public func executeAttended(_ request: CoreRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> JSONValue {
        guard request.method == SDKOperation.accountAppLockConfigure.rawValue else { throw BridgeError.invalidInput }
        let claimed = attendedInFlight.withLock { inFlight -> Bool in
            guard !inFlight else { return false }
            inFlight = true; return true
        }
        guard claimed else { throw CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none, operationID: request.operationID?.rawValue, reasonCode: "attended_busy") }
        defer { attendedInFlight.withLock { $0 = false } }
        var data = try request.envelope().encodedRequest()
        defer { data.resetBytes(in: 0..<data.count) }
        let client = try currentHandle()
        // The prompt must name the account this configure was issued for; any other account is refused by the callback.
        let exchange = Unmanaged.passRetained(CredentialExchange(accountID: request.accountID, ask: credentials))
        defer { exchange.release() }
        guard ramflux_v2_set_credential_provider(client, credentialProviderCallback, exchange.toOpaque()) == 0 else {
            throw CoreFailure(code: 16, effect: .none, operationID: request.operationID?.rawValue)
        }
        // Registered only for the call above: clearing waits for an active callback, which is bounded by its own wait.
        defer { _ = ramflux_v2_set_credential_provider(client, nil, nil) }
        return try data.withUnsafeBytes {
            try requestResult($0, request: request, cancellation: cancellation) { try self.jsonCompletion($0, request: request) }.response
        }
    }
    /// Attended secret request/response (`device.pair.join`, `account.delete`, `account.delete_with_recovery`).
    /// Registers the attended credential provider for this single call and clears it once terminal.
    public func executeAttendedSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle, credentials: @escaping CredentialAsk) throws -> SecretBytes {
        let method = request.request.method
        let isRecoveryDelete = method == SDKOperation.accountDeleteWithRecovery.rawValue
        let allowed = method == SDKOperation.devicePairJoin.rawValue
            || method == SDKOperation.accountDelete.rawValue
            || isRecoveryDelete
        guard allowed else { throw BridgeError.invalidInput }
        if isRecoveryDelete {
            guard request.request.accountID == nil else { throw BridgeError.invalidInput }
        } else {
            guard request.request.accountID != nil else { throw BridgeError.invalidInput }
        }
        let claimed = attendedInFlight.withLock { inFlight -> Bool in
            guard !inFlight else { return false }
            inFlight = true; return true
        }
        guard claimed else { throw CoreFailure(code: CoreErrorCode.accountBusy.rawValue, effect: .none, operationID: request.request.operationID?.rawValue, reasonCode: "attended_busy") }
        defer { attendedInFlight.withLock { $0 = false } }
        let client = try currentHandle()
        let exchange = Unmanaged.passRetained(CredentialExchange(accountID: request.request.accountID, allowRecoveryDeleteSentinel: isRecoveryDelete, ask: credentials))
        defer { exchange.release() }
        guard ramflux_v2_set_credential_provider(client, credentialProviderCallback, exchange.toOpaque()) == 0 else {
            throw CoreFailure(code: 16, effect: .none, operationID: request.request.operationID?.rawValue)
        }
        defer { _ = ramflux_v2_set_credential_provider(client, nil, nil) }
        return try request.json.consume {
            try requestResult($0, request: request.request, cancellation: cancellation) { try self.sealedCompletion($0, request: request.request) }.response
        }
    }
    private func sealedCompletion(_ buffer: UnsafeMutablePointer<RamfluxBuffer>, request: CoreRequest) throws -> SecretBytes {
        var code: Int32 = 0
        guard rf_completion_code(buffer, &code) == 1 else {
            throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "invalid_completion")
        }
        let value = buffer.pointee
        let secret = try SecretBytes(copying: UnsafeRawBufferPointer(start: value.ptr, count: value.len), maximumBytes: CoreLimits.frameBytes)
        guard code == 0 else {
            let reason = rf_completion_refusal_reason(buffer).map { String(cString: $0) }
            let effect = rf_completion_effects(buffer).flatMap { CoreFailure.Effect(rawValue: String(cString: $0)) } ?? .unknown
            throw CoreFailure(code: code, effect: effect, operationID: request.operationID?.rawValue, reasonCode: reason, typedName: typedName(buffer), reason: rf_completion_directory_reason(buffer).map { String(cString: $0) }, sealedResponse: secret)
        }
        return secret
    }
    private func typedName(_ buffer: UnsafeMutablePointer<RamfluxBuffer>) -> String? {
        rf_completion_typed_name(buffer).map { String(cString: $0) }
    }
    private func jsonCompletion(_ buffer: UnsafeMutablePointer<RamfluxBuffer>, request: CoreRequest) throws -> JSONValue {
        let terminal: JSONValue
        do { terminal = try JSONValue.decode(NativeBuffers.copy(buffer)) }
        catch { throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "invalid_completion") }
        guard case .number(let value) = terminal["code"], let status = Int32(exactly: value) else {
            throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "invalid_completion")
        }
        if status != 0 {
            let effect = terminal["effects"]?.string.flatMap(CoreFailure.Effect.init(rawValue:)) ?? .unknown
            throw CoreFailure(code: status, effect: effect, operationID: request.operationID?.rawValue,
                reasonCode: terminal["reason_code"]?.string ?? terminal["response"]?["error"]?["reason_code"]?.string, typedName: typedName(buffer),
                statusName: CoreFailure.token(terminal["name"]), reason: CoreFailure.token(terminal["reason"]), response: terminal["response"])
        }
        guard let frame = terminal["response"] else { throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue, reasonCode: "missing_response") }
        return frame
    }
    /// Admits one request: the checks before submission, `ramflux_v2_execute`, and the cancellation hook.
    private func submit(_ bytes: UnsafeRawBufferPointer, request: CoreRequest, cancellation: any CancellationHandle) throws -> (cancellation: NativeCancellation, owner: NativeOperation) {
        guard let cancellation = cancellation as? NativeCancellation else { throw BridgeError.invalidInput }
        guard methods.contains(request.method) else { throw CoreFailure(code: 3, effect: .none, operationID: request.operationID?.rawValue) }
        if cancellation.isCancelled { throw CoreFailure(code: 25, effect: .none, operationID: request.operationID?.rawValue) }
        guard Date().timeIntervalSince1970 * 1_000 < Double(request.deadlineUnixMilliseconds) else {
            throw CoreFailure(code: 10, effect: .none, operationID: request.operationID?.rawValue)
        }
        let client = try currentHandle()
        var operation: UInt64 = 0
        let status = ramflux_v2_execute(client, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &operation)
        guard status == 0, operation != 0 else { throw CoreFailure(code: status == 0 ? 16 : status, effect: .none, operationID: request.operationID?.rawValue) }
        cancellation.attach(client: client, operation: operation)
        return (cancellation, NativeOperation(client: client, id: operation))
    }
    /// One non-blocking poll of an admitted request: the parsed completion, or nil while it is pending.
    /// A cancelled waiter or a passed deadline ends the wait with an unknown effect.
    static func poll<T>(_ owner: NativeOperation, request: CoreRequest, cancellation: NativeCancellation,
                        parse: (UnsafeMutablePointer<RamfluxBuffer>) throws -> T) throws -> T? {
        var response: UnsafeMutablePointer<RamfluxBuffer>?
        let code = ramflux_v2_operation_poll(owner.client, owner.id, &response)
        if code == 0 {
            guard let response else { throw CoreFailure(code: 16, effect: .unknown, operationID: request.operationID?.rawValue) }
            defer { rf_buffer_wipe_free(response) }
            return try parse(response)
        }
        if let response { rf_buffer_wipe_free(response) }
        guard code == 24 else { throw CoreFailure(code: code, effect: .unknown, operationID: request.operationID?.rawValue) }
        if cancellation.isCancelled { throw CoreFailure(code: 25, effect: .unknown, operationID: request.operationID?.rawValue) }
        if Date().timeIntervalSince1970 * 1_000 >= Double(request.deadlineUnixMilliseconds) {
            cancellation.cancel()
            throw CoreFailure(code: 10, effect: .unknown, operationID: request.operationID?.rawValue)
        }
        return nil
    }
    private func requestResult<T: Sendable>(_ bytes: UnsafeRawBufferPointer, request: CoreRequest,
        cancellation: any CancellationHandle, keepOperation: Bool = false,
        parse: (UnsafeMutablePointer<RamfluxBuffer>) throws -> T) throws -> (response: T, operation: NativeOperation?) {
        let (cancellation, owner) = try submit(bytes, request: request, cancellation: cancellation)
        var transferred = false
        defer { cancellation.detach(); if !transferred { owner.finish() } }
        while true {
            if let value = try Self.poll(owner, request: request, cancellation: cancellation, parse: parse) {
                transferred = keepOperation
                return (value, keepOperation ? owner : nil)
            }
            usleep(10_000)
        }
    }
    /// Submits a secret request and hands back its completion to be polled; the caller's worker is free at once.
    public func submitSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> any PendingCall {
        guard let policy = SDKOperation(rawValue: request.request.method), policy.requiresSecureInput, policy.requiresSecureOutput else { throw BridgeError.invalidInput }
        let (cancellation, owner) = try request.json.consume { try submit($0, request: request.request, cancellation: cancellation) }
        return NativePendingCall(core: self, request: request.request, cancellation: cancellation, owner: owner)
    }
    fileprivate func sealed(_ buffer: UnsafeMutablePointer<RamfluxBuffer>, request: CoreRequest) throws -> SecretBytes { try sealedCompletion(buffer, request: request) }
    public func start() throws {
        let shouldOpen = try state.withLock { state in
            guard !state.closing, !state.opening, !state.lifecycleBusy else { throw BridgeError.closed }
            guard state.handle == 0 else { return false }
            state.opening = true; state.lifecycleBusy = true
            return true
        }
        guard shouldOpen else { return }
        var handle: UInt64 = 0
        var code: Int32 = 0
        do {
            #if os(iOS)
            _ = try AppStorage.prepare(groupContainer: dataRoot.deletingLastPathComponent())
            #endif
            PushCentreDefaults.installIfUnset()
            code = configuration.withUnsafeBytes { bytes in
                if let custody { var table = custody.table(); return ramflux_v2_client_open_with_custody(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &table, &handle) }
                return ramflux_v2_client_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &handle)
            }
        } catch {
            state.withLock { $0.opening = false; $0.lifecycleBusy = false; $0.closing = false }
            throw error
        }
        let interrupted = state.withLock { state in
            state.opening = false; state.lifecycleBusy = false
            state.handle = handle; state.streamOpened = false; state.generation = 0
            if code != 0, handle != 0 { state.closing = true }
            return state.closing
        }
        if interrupted {
            if handle != 0 { try close() }
            else { state.withLock { $0.closing = false } }
            throw BridgeError.closed
        }
        guard code == 0, handle != 0 else { throw CoreFailure(code: code == 0 ? 16 : code, effect: .none) }
    }
    /// Reopens files and reconnects a suspended client without asking for the account code
    /// (`ramflux_v2_client_resume`). A client that was never opened starts instead.
    public func resume() throws {
        guard let handle = try lifecycleHandle() else { try start(); return }
        let code = ramflux_v2_client_resume(handle)
        state.withLock { $0.lifecycleBusy = false }
        guard code == 0 else { throw CoreFailure(code: code, effect: .none) }
    }
    /// Stops networking, flushes databases and closes file descriptors while the unlocked accounts stay
    /// in memory (`ramflux_v2_client_suspend`). Pending operations complete as suspended (30).
    public func suspend() throws -> JSONValue {
        guard let handle = try lifecycleHandle() else { return .object(["data_root_lock_released": .bool(true)]) }
        let code = ramflux_v2_client_suspend(handle)
        state.withLock { $0.lifecycleBusy = false; if code == 0 { $0.streamOpened = false } }
        guard code == 0 else { throw CoreFailure(code: code, effect: .unknown) }
        return .object(["data_root_lock_released": .bool(true)])
    }
    /// The open handle, marked busy for one suspend or resume; nil when no client is open.
    private func lifecycleHandle() throws -> UInt64? {
        try state.withLock { state in
            guard !state.closing, !state.opening, !state.lifecycleBusy else { throw BridgeError.lockStillHeld }
            guard state.handle != 0 else { return nil }
            state.lifecycleBusy = true
            return state.handle
        }
    }
    public func close() throws {
        let handle = try state.withLock { state in
            if state.opening { state.closing = true; throw BridgeError.lockStillHeld }
            guard !state.lifecycleBusy else { throw BridgeError.lockStillHeld }
            guard state.handle != 0 else { return UInt64(0) }
            state.closing = true; state.lifecycleBusy = true
            return state.handle
        }
        guard handle != 0 else { return }
        let code = ramflux_v2_client_close(handle)
        // release is itself a nonblocking terminal-state probe: Pending preserves the fence.
        let released = code != 0 && code != 26 && ramflux_v2_client_release(handle) == 0
        state.withLock { state in
            state.lifecycleBusy = false
            if code == 0 || code == 26 || released {
                state.handle = 0; state.closing = false; state.streamOpened = false
            }
        }
        if released { throw CoreFailure(code: code, effect: .unknown, writerReleaseConfirmed: true) }
        guard code == 0 || code == 26 else { throw BridgeError.lockStillHeld }
    }
    func finishSubscription(client: UInt64) throws {
        defer { subscriptionEnded(client: client) }
        guard try currentHandle() == client else { throw BridgeError.closed }
        let deadline = UInt64(Date().timeIntervalSince1970 * 1000) + 5_000
        for attempt in 0..<3 {
            let request = try CoreRequest(method: "subscription.close", sdkAPI: "subscription", body: .object([:]), deadlineUnixMilliseconds: deadline)
            do {
                _ = try execute(request, cancellation: NativeCancellation())
                return
            } catch let error as CoreFailure where error.rawCode == 15 && error.effect == .none && attempt < 2 {
                usleep(20_000)
            }
        }
    }
    public func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue {
        // The C ABI exposes one event queue per client, so it has one app-session consumer.
        let handle = try state.withLock { state in
            guard !state.closing, state.handle != 0, !state.streamOpened else { throw BridgeError.invalidInput }
            state.streamOpened = true
            return state.handle
        }
        var transferred = false
        defer { if !transferred { try? finishSubscription(client: handle) } }
        // An account's read-model changes (message.received, conversation.changed, ...) come from its journal,
        // which only `bus.subscribe` tails (bus/subscription.rs); `subscription.open` registers topics for
        // daemon pushes and never delivers journal events. Both honour attended_frontend. Without an account
        // the SDK opens the daemon-scoped backup job stream, which keeps `subscription.open`.
        let journal = filter.accountID != nil
        let request = try CoreRequest(method: journal ? "bus.subscribe" : "subscription.open", sdkAPI: journal ? "bus" : "subscription", accountID: filter.accountID,
            body: filter.body, deadlineUnixMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000) + 5_000)
        let body = try request.envelope().encodedRequest()
        let result = try body.withUnsafeBytes {
            try requestResult($0, request: request, cancellation: NativeCancellation(), keepOperation: true) { try self.jsonCompletion($0, request: request) }
        }
        guard let operation = result.operation else { throw BridgeError.invalidResponse }
        let identity: EventIdentity
        do { identity = try EventIdentity(snapshot: result.response, accountID: filter.accountID) }
        catch { operation.finish(); throw error }
        state.withLock { $0.generation = identity.generation }
        transferred = true
        return NativeEventQueue(core: self, operation: operation, snapshot: result.response, identity: identity)
    }
    func subscriptionEnded(client: UInt64) {
        state.withLock { if $0.handle == client { $0.streamOpened = false } }
    }
    public func prepareUsername(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> (response: JSONValue, operation: UsernameDraftOperation) {
        guard request.method == SDKOperation.usernameMutate.rawValue else { throw BridgeError.invalidInput }
        let secret = try SecretRequest(request: request, fields: [:])
        return try secret.json.consume {
            let result = try requestResult($0, request: request, cancellation: cancellation, keepOperation: true) { try self.jsonCompletion($0, request: request) }
            guard let operation = result.operation else { throw BridgeError.invalidResponse }
            return (result.response, UsernameDraftOperation(native: operation))
        }
    }
    /// `ramflux_v2_username_authorize` for a prepared draft. The phrase is borrowed for the call and erased by the caller;
    /// the signed change is returned as JSON, and a refusal carries the core's `reason_code` (for example `authentication_required`).
    public func authorizeUsername(_ draft: UsernameDraftOperation, publicRequest: JSONValue, phrase: SecretBytes) throws -> JSONValue {
        let client = try currentHandle()
        guard client == draft.native.client else { throw BridgeError.closed }
        var signed: UnsafeMutablePointer<RamfluxBuffer>?
        var refusal: UnsafeMutablePointer<RamfluxBuffer>?
        defer { if let refusal { rf_buffer_wipe_free(refusal) } }
        var publicBytes = try publicRequest.encoded()
        defer { publicBytes.resetBytes(in: 0..<publicBytes.count) }
        let code = try publicBytes.withUnsafeBytes { request in
            try phrase.consume { bytes in
                ramflux_v2_username_authorize(client, request.bindMemory(to: UInt8.self).baseAddress, request.count,
                                              bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &signed, &refusal)
            }
        }
        guard code == 0, signed != nil else {
            let failure = refusal.flatMap { try? JSONValue.decode(NativeBuffers.copy($0)) }
            let reason = failure?["reason_code"]?.string ?? failure?["reason"]?.string
            throw CoreFailure(code: code == 0 ? 16 : code, effect: .none, operationID: nil, reasonCode: reason, reason: reason)
        }
        return try JSONValue.decode(NativeBuffers.take(signed))
    }
    public func resetEvents() throws {
        try state.withLock { state in
            guard !state.closing, state.handle != 0, !state.streamOpened else { throw BridgeError.invalidInput }
            let code = ramflux_v2_event_reset(state.handle, state.generation)
            guard code == 0 else { throw CoreFailure(code: code, effect: .none) }
        }
    }

    deinit {
        let handle = state.withLock { $0.handle }
        if handle != 0 { DispatchQueue.global(qos: .utility).async {
            let code = ramflux_v2_client_close(handle)
            if code != 0 && code != 26 { _ = ramflux_v2_client_release(handle) }
        } }
    }
}

/// A request admitted by `NativeCore.submitSecretRequestResponse`, read with non-blocking polls.
/// Release (explicit, or when the last reference goes) detaches the cancellation hook and gives
/// the native operation back, which cancels it when it is still pending.
final class NativePendingCall: PendingCall {
    private let core: NativeCore
    private let request: CoreRequest
    private let cancellation: NativeCancellation
    private let owner: NativeOperation
    init(core: NativeCore, request: CoreRequest, cancellation: NativeCancellation, owner: NativeOperation) {
        self.core = core; self.request = request; self.cancellation = cancellation; self.owner = owner
    }
    func poll() throws -> SecretBytes? {
        try NativeCore.poll(owner, request: request, cancellation: cancellation) { try core.sealed($0, request: request) }
    }
    func release() { cancellation.detach(); owner.finish() }
    deinit { release() }
}
