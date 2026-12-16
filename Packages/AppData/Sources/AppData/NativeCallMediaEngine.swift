// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import RamfluxCore
#if os(iOS)
import AVFAudio
#endif

/// Lock-free atomic fence shared between the actor-isolated control plane and the real-time
/// audio capture/render callbacks. Read on the audio thread with zero locks and zero allocations.
public final class CallMediaAtomicFence: Sendable {
    private let token = Atomic<UInt64>(0)
    private let generation = Atomic<UInt64>(0)
    private let activeFlag = Atomic<Bool>(false)

    public init() {}

    @inline(__always)
    public func update(mediaToken: UInt64, ioGeneration: UInt64) {
        token.store(mediaToken, ordering: .releasing)
        generation.store(ioGeneration, ordering: .releasing)
    }

    @inline(__always)
    public func updateGeneration(_ ioGeneration: UInt64) {
        generation.store(ioGeneration, ordering: .releasing)
    }

    @inline(__always)
    public func setActive(_ active: Bool) {
        activeFlag.store(active, ordering: .releasing)
    }

    @inline(__always)
    public func reset() {
        activeFlag.store(false, ordering: .releasing)
        token.store(0, ordering: .releasing)
        generation.store(0, ordering: .releasing)
    }

    @inline(__always)
    public var snapshot: (active: Bool, mediaToken: UInt64, ioGeneration: UInt64) {
        let active = activeFlag.load(ordering: .acquiring)
        let mediaToken = token.load(ordering: .acquiring)
        let ioGeneration = generation.load(ordering: .acquiring)
        return (active, mediaToken, ioGeneration)
    }
}

/// Result of starting the local audio I/O driver.
public struct CallAudioDriverStatus: Equatable, Sendable {
    public let running: Bool
    public let voiceProcessingEnabled: Bool
    public init(running: Bool, voiceProcessingEnabled: Bool) {
        self.running = running
        self.voiceProcessingEnabled = voiceProcessingEnabled
    }
}

/// Platform audio I/O abstraction (AVAudioEngine on iOS; injectable fake in tests).
public protocol CallAudioDriver: Sendable {
    func start(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus
    func stop()
    func currentRoute() -> CallAudioRoute
    func applyRoute(_ route: CallAudioRoute) -> Bool
}

#if os(iOS)
/// ARC-managed pre-allocated PCM staging buffer so audio callbacks never risk UAF after `stop()`.
private final class PCMStagingBuffer: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Int16>

    init(capacity: Int) {
        pointer = UnsafeMutablePointer<Int16>.allocate(capacity: capacity)
        pointer.initialize(repeating: 0, count: capacity)
    }

    deinit {
        pointer.deallocate()
    }
}

/// Real-time `AVAudioEngine` driver with VoiceProcessingIO (hardware AEC) and pre-allocated
/// 960-sample (48 kHz mono Int16) capture/render staging buffers.
public final class IOSCallAudioDriver: CallAudioDriver, @unchecked Sendable {
    private static let configQueueName = "org.ramflux.call.audio.config"
    private let lock = NSLock()
    private let configQueue = DispatchQueue(label: IOSCallAudioDriver.configQueueName)
    private var engine: AVAudioEngine?
    private var voiceProcessingEnabled = false
    private var activePCM: MediaPCMHandle?
    private var activeFence: CallMediaAtomicFence?
    private var configObserver: (any NSObjectProtocol)?

    public init() {}

    public func start(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus {
        lock.lock()
        if engine != nil {
            let vp = voiceProcessingEnabled
            lock.unlock()
            return CallAudioDriverStatus(running: true, voiceProcessingEnabled: vp)
        }
        activePCM = pcm
        activeFence = fence
        let status = buildAndStartLocked(pcm: pcm, fence: fence)
        if !status.running {
            activePCM = nil
            activeFence = nil
        }
        lock.unlock()
        return status
    }

    private func buildAndStartLocked(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus {
        let audioEngine = AVAudioEngine()
        var vpEnabled = false
        do {
            try audioEngine.inputNode.setVoiceProcessingEnabled(true)
            vpEnabled = true
        } catch {
            vpEnabled = false
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(MediaPCMHandle.sampleRateHz),
            channels: 1,
            interleaved: false
        ) else {
            return CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
        }

        let frameSamples = MediaPCMHandle.frameSamples
        let renderStaging = PCMStagingBuffer(capacity: frameSamples)
        let captureStaging = PCMStagingBuffer(capacity: frameSamples)

        // Render SPSC state: owned exclusively by the AVAudioSourceNode render callback thread.
        var renderOffset = frameSamples
        var renderAvailable = frameSamples

        let sourceNode = AVAudioSourceNode(format: targetFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = buffers.first, let outPtr = first.mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let count = Int(frameCount)
            let state = fence.snapshot
            guard state.active, state.mediaToken != 0 else {
                for i in 0..<count { outPtr[i] = 0 }
                renderOffset = frameSamples
                renderAvailable = frameSamples
                return noErr
            }
            for i in 0..<count {
                if renderOffset >= renderAvailable {
                    _ = pcm.render(mediaToken: state.mediaToken, ioGeneration: state.ioGeneration, pcm: renderStaging.pointer, samples: frameSamples)
                    renderOffset = 0
                    renderAvailable = frameSamples
                }
                outPtr[i] = Float(renderStaging.pointer[renderOffset]) / 32_768.0
                renderOffset += 1
            }
            return noErr
        }

        audioEngine.attach(sourceNode)
        audioEngine.connect(sourceNode, to: audioEngine.mainMixerNode, format: targetFormat)

        let inputNode = audioEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            audioEngine.stop()
            return CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
        }

        let needsConversion = hwFormat.sampleRate != targetFormat.sampleRate
            || hwFormat.channelCount != targetFormat.channelCount
            || hwFormat.commonFormat != targetFormat.commonFormat
        let converter: AVAudioConverter?
        let convertedBuffer: AVAudioPCMBuffer?
        if needsConversion {
            guard let builtConverter = AVAudioConverter(from: hwFormat, to: targetFormat),
                  let builtBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 4_096) else {
                audioEngine.stop()
                return CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
            }
            converter = builtConverter
            convertedBuffer = builtBuffer
        } else {
            converter = nil
            convertedBuffer = nil
        }

        // Capture SPSC state: owned exclusively by the input tap callback queue.
        var captureFilled = 0

        inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(frameSamples), format: hwFormat) { buffer, _ in
            let state = fence.snapshot
            guard state.active, state.mediaToken != 0 else {
                captureFilled = 0
                converter?.reset()
                return
            }
            func drain(_ sourceBuffer: AVAudioPCMBuffer) {
                guard let channel = sourceBuffer.floatChannelData?[0] else { return }
                let count = Int(sourceBuffer.frameLength)
                for i in 0..<count {
                    let clamped = max(-1.0, min(1.0, channel[i]))
                    let scaled = clamped >= 1.0 ? Float(Int16.max) : clamped * 32_768.0
                    captureStaging.pointer[captureFilled] = Int16(scaled)
                    captureFilled += 1
                    if captureFilled == frameSamples {
                        let current = fence.snapshot
                        if current.active && current.mediaToken != 0 {
                            _ = pcm.capture(mediaToken: current.mediaToken, ioGeneration: current.ioGeneration, pcm: captureStaging.pointer, samples: frameSamples)
                        }
                        captureFilled = 0
                    }
                }
            }
            if let converter, let convertedBuffer {
                var consumed = false
                while true {
                    convertedBuffer.frameLength = 0
                    var error: NSError?
                    let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
                        if consumed {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        consumed = true
                        outStatus.pointee = .haveData
                        return buffer
                    }
                    guard error == nil else { break }
                    if convertedBuffer.frameLength > 0 {
                        drain(convertedBuffer)
                    }
                    if status != .haveData || convertedBuffer.frameLength == 0 {
                        break
                    }
                }
            } else {
                drain(buffer)
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            engine = audioEngine
            voiceProcessingEnabled = vpEnabled
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: audioEngine,
                queue: nil
            ) { [weak self] _ in
                self?.configQueue.async {
                    self?.rebuildAfterConfigurationChange()
                }
            }
            return CallAudioDriverStatus(running: true, voiceProcessingEnabled: vpEnabled)
        } catch {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            return CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
        }
    }

    private func rebuildAfterConfigurationChange() {
        lock.lock()
        let oldEngine = engine
        let oldObserver = configObserver
        let pcm = activePCM
        let fence = activeFence
        engine = nil
        configObserver = nil
        voiceProcessingEnabled = false
        lock.unlock()

        if let oldObserver {
            NotificationCenter.default.removeObserver(oldObserver)
        }
        if let oldEngine {
            oldEngine.inputNode.removeTap(onBus: 0)
            oldEngine.stop()
        }

        guard let pcm, let fence else { return }
        lock.lock()
        guard activePCM != nil, activeFence != nil, engine == nil else {
            lock.unlock()
            return
        }
        _ = buildAndStartLocked(pcm: pcm, fence: fence)
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let activeEngine = engine
        let observer = configObserver
        engine = nil
        configObserver = nil
        activePCM = nil
        activeFence = nil
        voiceProcessingEnabled = false
        lock.unlock()

        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }
    }

    public func currentRoute() -> CallAudioRoute {
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? ""
        switch port {
        case "Speaker": return .speaker
        case "BluetoothHFP", "BluetoothA2DPOutput", "BluetoothLE": return .bluetooth
        case "Headphones", "USBAudio", "HDMI", "LineOut", "CarAudio", "AirPlay": return .wired
        default: return .receiver
        }
    }

    public func applyRoute(_ route: CallAudioRoute) -> Bool {
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(route == .speaker ? .speaker : .none)
            return true
        } catch {
            return false
        }
    }

    deinit { stop() }
}
#else
/// Non-iOS fallback driver for macOS SwiftPM tests (never starts hardware audio).
public struct UnavailableCallAudioDriver: CallAudioDriver {
    public init() {}
    public func start(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus {
        CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
    }
    public func stop() {}
    public func currentRoute() -> CallAudioRoute { .receiver }
    public func applyRoute(_ route: CallAudioRoute) -> Bool { true }
}
#endif

/// In-process 1:1 voice call media engine wired to Core `call.media.*` and C ABI v2 SPSC PCM.
///
/// Control plane is actor-isolated; the audio render/capture threads only read `atomicFence`
/// and call `MediaPCMHandle` directly (zero locks, zero heap allocations, zero logging).
public final class NativeCallMediaEngine: CallMediaEngine {
    private let controller: Controller
    private let videoEngine: CallVideoEngine

    public init(
        client: RamfluxClient,
        updates: NativeUpdateSource,
        microphone: any MicrophoneRepository = NativeMicrophoneRepository(),
        driver: (any CallAudioDriver)? = nil,
        videoDriver: (any CallVideoDriver)? = nil,
        pcmHandleProvider: (@Sendable () -> MediaPCMHandle?)? = nil
    ) {
        #if os(iOS)
        let resolvedDriver: any CallAudioDriver = driver ?? IOSCallAudioDriver()
        #else
        let resolvedDriver: any CallAudioDriver = driver ?? UnavailableCallAudioDriver()
        #endif
        let resolvedPCMProvider: @Sendable () -> MediaPCMHandle? = pcmHandleProvider ?? { [client] in client.mediaPCMHandle() }
        let remoteCallback = Mutex<(@Sendable (String, Bool) -> Void)?>(nil)
        let video = CallVideoEngine(
            driver: videoDriver,
            bridgeProvider: { [client] in client.videoBridgeHandle() },
            onRemoteVideoChange: { callID, active in
                remoteCallback.withLock { $0 }?(callID, active)
            }
        )
        let ctrl = Controller(client: client, updates: updates, microphone: microphone, driver: resolvedDriver, videoEngine: video, pcmHandleProvider: resolvedPCMProvider)
        remoteCallback.withLock {
            $0 = { callID, active in
                Task { await ctrl.emitRemoteVideo(callID: callID, active: active) }
            }
        }
        self.videoEngine = video
        self.controller = ctrl
    }

    public func availability() -> CallMediaAvailability {
        .available(CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true))
    }

    public func hasActiveSession() async -> Bool {
        await controller.hasActiveSession()
    }

    public func open(account: String, call: CallRecord) async -> RepositoryResult<Void> {
        await controller.open(account: account, call: call)
    }

    public func stop(callID: String) async {
        await controller.stop(callID: callID)
    }

    public func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
        await controller.control(control, callID: callID)
    }

    public func audioSession(active: Bool) async {
        await controller.audioSession(active: active)
    }

    public func audioRouteChanged(_ route: CallAudioRoute) async {
        await controller.audioRouteChanged(route)
    }

    public func peerVideoChanged(callID: String, enabled: Bool) async {
        await controller.peerVideoChanged(callID: callID, enabled: enabled)
    }

    public func events() -> AsyncStream<CallMediaEvent> {
        let pair = AsyncStream<CallMediaEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let id = UUID()
        pair.continuation.onTermination = { [controller] _ in
            Task { await controller.removeListener(id) }
        }
        Task { await controller.addListener(id, continuation: pair.continuation) }
        return pair.stream
    }

    @MainActor public func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) {
        videoEngine.attach(surface, slot: slot)
    }

    /// Exposed for unit testing atomic fence updates without touching hardware.
    var atomicFence: CallMediaAtomicFence { controller.fence }
    /// Exposed for unit testing video engine state without touching hardware.
    var video: CallVideoEngine { videoEngine }

    private actor Controller {
        private struct ActiveSession {
            let account: String
            let callID: String
            var view: CallMediaView
            var voiceProcessingEnabled: Bool
            var routeReported: Bool
            var currentRoute: CallAudioRoute
            var lastMediaState: CallMediaState
            var remoteVideoActive: Bool
        }

        private let client: RamfluxClient
        private let gateway: ProxyGateway
        private let updates: NativeUpdateSource
        private let microphone: any MicrophoneRepository
        private let driver: any CallAudioDriver
        private let videoEngine: CallVideoEngine
        private let pcmHandleProvider: @Sendable () -> MediaPCMHandle?
        nonisolated let fence = CallMediaAtomicFence()

        private var active: ActiveSession?
        private var audioSessionActive = false
        private var listeners: [UUID: AsyncStream<CallMediaEvent>.Continuation] = [:]
        private var mediaWatch: Task<Void, Never>?
        private var resyncWatch: Task<Void, Never>?
        private var tail: Task<Void, Never>?

        init(client: RamfluxClient, updates: NativeUpdateSource, microphone: any MicrophoneRepository, driver: any CallAudioDriver, videoEngine: CallVideoEngine, pcmHandleProvider: @escaping @Sendable () -> MediaPCMHandle?) {
            self.client = client
            self.gateway = ProxyGateway(proxy: SDKProxy(client: client))
            self.updates = updates
            self.microphone = microphone
            self.driver = driver
            self.videoEngine = videoEngine
            self.pcmHandleProvider = pcmHandleProvider
        }

        private func serialized<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
            let previous = tail
            let task = Task<T, Never> {
                await previous?.value
                return await work()
            }
            tail = Task { _ = await task.value }
            return await task.value
        }

        func emitRemoteVideo(callID: String, active isActive: Bool) {
            guard var session = active, session.callID == callID else { return }
            session.remoteVideoActive = isActive
            active = session
            emit(.remoteVideo(callID: callID, active: isActive))
        }

        func addListener(_ id: UUID, continuation: AsyncStream<CallMediaEvent>.Continuation) {
            listeners[id] = continuation
            guard let session = active else { return }
            continuation.yield(.state(callID: session.callID, session.lastMediaState))
            continuation.yield(.muted(callID: session.callID, session.view.muted))
            continuation.yield(.route(callID: session.callID, session.currentRoute))
            continuation.yield(.remoteVideo(callID: session.callID, active: session.remoteVideoActive))
        }

        func removeListener(_ id: UUID) {
            listeners[id] = nil
        }

        private func emit(_ event: CallMediaEvent) {
            for continuation in listeners.values {
                continuation.yield(event)
            }
        }

        func open(account: String, call: CallRecord) async -> RepositoryResult<Void> {
            await serialized { [self] in await self.openImpl(account: account, call: call) }
        }

        func stop(callID: String) async {
            await serialized { [self] in await self.stopImpl(callID: callID) }
        }

        func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
            await serialized { [self] in await self.controlImpl(control, callID: callID) }
        }

        func audioSession(active isActive: Bool) async {
            await serialized { [self] in await self.audioSessionImpl(active: isActive) }
        }

        func audioRouteChanged(_ route: CallAudioRoute) async {
            await serialized { [self] in await self.audioRouteChangedImpl(route) }
        }

        func peerVideoChanged(callID: String, enabled: Bool) async {
            await serialized { [self] in await self.peerVideoChangedImpl(callID: callID, enabled: enabled) }
        }

        private func enqueueMediaEvent(_ view: CallMediaView) async {
            await serialized { [self] in await self.handleMediaEvent(view) }
        }

        private func enqueueResync() async {
            await serialized { [self] in await self.handleResync() }
        }

        private func openImpl(account: String, call: CallRecord) async -> RepositoryResult<Void> {
            if let existing = active, existing.callID == call.id, existing.account == account {
                return .success(())
            }
            if let existing = active {
                await stopImpl(callID: existing.callID)
            }

            // Register `call.media.changed` reader BEFORE `call.media.open` so early transitions
            // (for example `gateway_hold` release) are buffered and never missed.
            let mediaStream = await updates.callMediaEvents()

            let openResponse: JSONValue
            do {
                openResponse = try await gateway.call(
                    .callMediaOpen,
                    account: account,
                    body: CallMediaContract.openBody(callID: call.id, expectedSeq: call.sequence)
                )
            } catch {
                return .failure(AppFailure.map(error))
            }

            let view: CallMediaView
            do {
                view = try CallMediaView.parse(openResponse)
            } catch {
                return .failure(AppFailure.map(error))
            }

            let initialRoute = driver.currentRoute()
            fence.update(mediaToken: view.mediaToken, ioGeneration: view.ioGeneration)
            active = ActiveSession(
                account: account,
                callID: call.id,
                view: view,
                voiceProcessingEnabled: true,
                routeReported: false,
                currentRoute: initialRoute,
                lastMediaState: view.mediaState,
                remoteVideoActive: false
            )
            await videoEngine.bind(account: account, callID: call.id)
            startWatchingMediaEvents(stream: mediaStream, account: account)
            emit(.state(callID: call.id, view.mediaState))
            emit(.muted(callID: call.id, view.muted))
            emit(.route(callID: call.id, initialRoute))

            // Report initial OS route + mic permission. Core rotates io_generation on route change.
            _ = await reportRoute(initialRoute)

            if audioSessionActive {
                await activateAudioIO()
            }
            return .success(())
        }

        private func stopImpl(callID: String) async {
            guard let session = active, session.callID == callID else { return }
            fence.reset()
            driver.stop()
            await videoEngine.stop()
            mediaWatch?.cancel()
            mediaWatch = nil
            resyncWatch?.cancel()
            resyncWatch = nil
            active = nil
            _ = try? await gateway.call(
                .callMediaClose,
                account: session.account,
                body: CallMediaContract.tokenBody(mediaToken: session.view.mediaToken)
            )
            emit(.state(callID: callID, .stopped))
        }

        private func controlImpl(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
            guard let session = active, session.callID == callID else {
                return .failure(.invalidInput)
            }
            switch control {
            case .mute(let muted):
                do {
                    let body = CallMediaContract.mutedBody(
                        mediaToken: session.view.mediaToken,
                        ioGeneration: session.view.ioGeneration,
                        muted: muted
                    )
                    let reply = try await gateway.call(.callMediaSetMuted, account: session.account, body: body)
                    if let updated = try? CallMediaView.parse(reply) {
                        applyView(updated)
                    } else {
                        emit(.muted(callID: session.callID, muted))
                    }
                    return .success(())
                } catch {
                    return .failure(AppFailure.map(error))
                }
            case .route(let route):
                guard driver.applyRoute(route) else { return .failure(.localFailure) }
                let actualRoute = driver.currentRoute()
                let routeResult = await reportRoute(actualRoute)
                if case .failure(let failure) = routeResult { return .failure(failure) }
                if audioSessionActive {
                    await activateAudioIO()
                }
                return .success(())
            case .camera(let enabled):
                if enabled {
                    await videoEngine.bind(account: session.account, callID: session.callID)
                }
                let ok = await videoEngine.setLocalCamera(enabled: enabled)
                return ok ? .success(()) : .failure(.localFailure)
            case .switchCamera:
                let ok = await videoEngine.switchCamera()
                return ok ? .success(()) : .failure(.localFailure)
            }
        }

        private func audioSessionImpl(active isActive: Bool) async {
            audioSessionActive = isActive
            guard active != nil else {
                if !isActive {
                    fence.setActive(false)
                    driver.stop()
                }
                return
            }
            if isActive {
                await activateAudioIO()
            } else {
                fence.setActive(false)
                driver.stop()
                if let session = active {
                    let body = CallMediaContract.audioActiveBody(
                        mediaToken: session.view.mediaToken,
                        ioGeneration: session.view.ioGeneration,
                        active: false
                    )
                    if let reply = try? await gateway.call(.callMediaAudioActive, account: session.account, body: body),
                       let updated = try? CallMediaView.parse(reply) {
                        applyView(updated)
                    }
                }
            }
        }

        private func audioRouteChangedImpl(_ route: CallAudioRoute) async {
            guard active != nil else { return }
            _ = await reportRoute(route)
            if audioSessionActive {
                await activateAudioIO()
            }
        }

        private func peerVideoChangedImpl(callID: String, enabled: Bool) async {
            guard var session = active, session.callID == callID else { return }
            if enabled {
                await videoEngine.bind(account: session.account, callID: callID)
            } else {
                let wasActive = session.remoteVideoActive
                session.remoteVideoActive = false
                active = session
                await videoEngine.clearRemoteVideo()
                if wasActive {
                    emit(.remoteVideo(callID: callID, active: false))
                }
            }
        }

        private func reportRoute(_ route: CallAudioRoute) async -> RepositoryResult<Void> {
            guard var session = active else { return .failure(.invalidInput) }
            session.currentRoute = route
            active = session
            emit(.route(callID: session.callID, route))
            let sdkRoute = CallMediaSDKRoute.from(route)
            let aec = CallMediaSDKAEC.forRoute(sdkRoute, voiceProcessingEnabled: session.voiceProcessingEnabled)
            let micStatus = await microphone.status()
            let sdkPerm = CallMediaSDKPermission.from(micStatus)
            let nextRouteGen = session.view.routeGeneration + 1
            let body = CallMediaContract.audioRouteBody(
                mediaToken: session.view.mediaToken,
                ioGeneration: session.view.ioGeneration,
                routeGeneration: nextRouteGen,
                route: sdkRoute,
                aec: aec,
                microphonePermission: sdkPerm
            )
            do {
                let reply = try await gateway.call(.callMediaAudioRoute, account: session.account, body: body)
                let updated = try CallMediaView.parse(reply)
                applyView(updated, routeReported: true)
                return .success(())
            } catch {
                return .failure(AppFailure.map(error))
            }
        }

        private func queryMediaStatus() async -> CallMediaView? {
            guard let session = active else { return nil }
            guard let reply = try? await gateway.call(
                .callMediaStatus,
                account: session.account,
                body: CallMediaContract.tokenBody(mediaToken: session.view.mediaToken)
            ),
            let updated = try? CallMediaView.parse(reply) else {
                return nil
            }
            applyView(updated)
            return updated
        }

        private func activateAudioIO() async {
            guard audioSessionActive, let session = active else { return }
            if !session.routeReported {
                _ = await reportRoute(driver.currentRoute())
            }
            // When Core temporarily holds media (`authorized == false`, e.g. `gateway_hold`),
            // wait for `call.media.changed` or resync to publish `authorized == true` before starting I/O.
            guard audioSessionActive, let ready = active, ready.view.authorized else { return }

            if let pcm = pcmHandleProvider() {
                let status = driver.start(pcm: pcm, fence: fence)
                guard status.running else {
                    fence.setActive(false)
                    active?.lastMediaState = .failed(.deviceUnavailable)
                    emit(.state(callID: ready.callID, .failed(.deviceUnavailable)))
                    return
                }
                if status.voiceProcessingEnabled != ready.voiceProcessingEnabled {
                    active?.voiceProcessingEnabled = status.voiceProcessingEnabled
                    _ = await reportRoute(driver.currentRoute())
                }
            }

            guard audioSessionActive, let current = active, current.view.authorized else {
                fence.setActive(false)
                return
            }
            fence.update(mediaToken: current.view.mediaToken, ioGeneration: current.view.ioGeneration)
            fence.setActive(true)

            let body = CallMediaContract.audioActiveBody(
                mediaToken: current.view.mediaToken,
                ioGeneration: current.view.ioGeneration,
                active: true
            )
            do {
                let reply = try await gateway.call(.callMediaAudioActive, account: current.account, body: body)
                let updated = try CallMediaView.parse(reply)
                applyView(updated)
            } catch {
                // On audio_active(true) error, query call.media.status to refresh io_generation / authorization
                // and retry once if authorized && !audioActive (or stay waiting if gateway_hold).
                guard let latest = await queryMediaStatus(), audioSessionActive else {
                    fence.setActive(false)
                    return
                }
                guard latest.phase == "ready", latest.authorized else {
                    fence.setActive(false)
                    return
                }
                guard !latest.audioActive else { return }
                fence.update(mediaToken: latest.mediaToken, ioGeneration: latest.ioGeneration)
                fence.setActive(true)
                let retryBody = CallMediaContract.audioActiveBody(
                    mediaToken: latest.mediaToken,
                    ioGeneration: latest.ioGeneration,
                    active: true
                )
                if let reply = try? await gateway.call(.callMediaAudioActive, account: current.account, body: retryBody),
                   let updated = try? CallMediaView.parse(reply) {
                    applyView(updated)
                } else {
                    fence.setActive(false)
                }
            }
        }

        private func applyView(_ updated: CallMediaView, routeReported: Bool? = nil) {
            guard var session = active, session.callID == updated.callID else { return }
            let mutedChanged = session.view.muted != updated.muted
            session.view = updated
            session.lastMediaState = updated.mediaState
            if let routeReported { session.routeReported = routeReported }
            active = session
            fence.update(mediaToken: updated.mediaToken, ioGeneration: updated.ioGeneration)
            if updated.phase == "closed" || updated.phase == "failed" {
                fence.setActive(false)
                driver.stop()
                Task { [videoEngine] in await videoEngine.stop() }
            }
            emit(.state(callID: updated.callID, updated.mediaState))
            if mutedChanged {
                emit(.muted(callID: updated.callID, updated.muted))
            }
        }

        func hasActiveSession() -> Bool {
            active != nil
        }

        private func startWatchingMediaEvents(stream: AsyncStream<JSONValue>, account: String) {
            mediaWatch?.cancel()
            mediaWatch = Task { [weak self] in
                for await body in stream {
                    guard !Task.isCancelled, let self else { break }
                    if let view = try? CallMediaView.parse(body) {
                        await self.enqueueMediaEvent(view)
                    }
                }
            }
            resyncWatch?.cancel()
            resyncWatch = Task { [weak self, updates] in
                let observation = await updates.observe(account: account, filter: ObservationFilter(domains: [.calls]))
                var skippedInitial = false
                for await update in observation.stream {
                    guard !Task.isCancelled, let self else { break }
                    if update == .invalidated {
                        if !skippedInitial {
                            skippedInitial = true
                            continue
                        }
                        await self.enqueueResync()
                    }
                }
                await observation.stop()
            }
        }

        private func handleMediaEvent(_ view: CallMediaView) async {
            guard let session = active, session.callID == view.callID else { return }
            let generationAdvanced = view.ioGeneration != session.view.ioGeneration
            let becameAuthorized = !session.view.authorized && view.authorized
            applyView(view)
            // Re-arm audio_active and video polling when io_generation advances (e.g., epoch/ICE
            // restart or mid-call video renegotiation) or when Core clears a transient hold.
            if (generationAdvanced || becameAuthorized), view.phase == "ready", view.authorized {
                await videoEngine.bind(account: session.account, callID: session.callID)
                if audioSessionActive, !view.audioActive {
                    await activateAudioIO()
                }
            }
        }

        private func handleResync() async {
            guard active != nil else { return }
            guard let latest = await queryMediaStatus() else { return }
            if audioSessionActive, latest.phase == "ready", latest.authorized, !latest.audioActive {
                await activateAudioIO()
            }
        }
    }
}
