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
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var voiceProcessingEnabled = false

    public init() {}

    public func start(pcm: MediaPCMHandle, fence: CallMediaAtomicFence) -> CallAudioDriverStatus {
        lock.lock()
        defer { lock.unlock() }
        if engine != nil {
            return CallAudioDriverStatus(running: true, voiceProcessingEnabled: voiceProcessingEnabled)
        }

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
        let needsConversion = hwFormat.sampleRate != targetFormat.sampleRate
            || hwFormat.channelCount != targetFormat.channelCount
            || hwFormat.commonFormat != targetFormat.commonFormat
        let converter = needsConversion ? AVAudioConverter(from: hwFormat, to: targetFormat) : nil
        let convertedBuffer = needsConversion
            ? AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 4_096)
            : nil

        // Capture SPSC state: owned exclusively by the input tap callback queue.
        var captureFilled = 0

        if hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 {
            inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(frameSamples), format: hwFormat) { buffer, _ in
                let state = fence.snapshot
                guard state.active, state.mediaToken != 0 else {
                    captureFilled = 0
                    return
                }
                let sourceBuffer: AVAudioPCMBuffer
                if let converter, let convertedBuffer {
                    convertedBuffer.frameLength = 0
                    var consumed = false
                    var error: NSError?
                    converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
                        if consumed {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        consumed = true
                        outStatus.pointee = .haveData
                        return buffer
                    }
                    guard error == nil, convertedBuffer.frameLength > 0 else { return }
                    sourceBuffer = convertedBuffer
                } else {
                    sourceBuffer = buffer
                }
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
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            engine = audioEngine
            voiceProcessingEnabled = vpEnabled
            return CallAudioDriverStatus(running: true, voiceProcessingEnabled: vpEnabled)
        } catch {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            return CallAudioDriverStatus(running: false, voiceProcessingEnabled: false)
        }
    }

    public func stop() {
        lock.lock()
        let activeEngine = engine
        engine = nil
        voiceProcessingEnabled = false
        lock.unlock()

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
        videoDriver: (any CallVideoDriver)? = nil
    ) {
        #if os(iOS)
        let resolvedDriver: any CallAudioDriver = driver ?? IOSCallAudioDriver()
        #else
        let resolvedDriver: any CallAudioDriver = driver ?? UnavailableCallAudioDriver()
        #endif
        let remoteCallback = Mutex<(@Sendable (String, Bool) -> Void)?>(nil)
        let video = CallVideoEngine(
            driver: videoDriver,
            bridgeProvider: { [client] in client.videoBridgeHandle() },
            onRemoteVideoChange: { callID, active in
                remoteCallback.withLock { $0 }?(callID, active)
            }
        )
        let ctrl = Controller(client: client, updates: updates, microphone: microphone, driver: resolvedDriver, videoEngine: video)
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
        }

        private let client: RamfluxClient
        private let gateway: ProxyGateway
        private let updates: NativeUpdateSource
        private let microphone: any MicrophoneRepository
        private let driver: any CallAudioDriver
        private let videoEngine: CallVideoEngine
        nonisolated let fence = CallMediaAtomicFence()

        private var active: ActiveSession?
        private var audioSessionActive = false
        private var listeners: [UUID: AsyncStream<CallMediaEvent>.Continuation] = [:]
        private var mediaWatch: Task<Void, Never>?

        init(client: RamfluxClient, updates: NativeUpdateSource, microphone: any MicrophoneRepository, driver: any CallAudioDriver, videoEngine: CallVideoEngine) {
            self.client = client
            self.gateway = ProxyGateway(proxy: SDKProxy(client: client))
            self.updates = updates
            self.microphone = microphone
            self.driver = driver
            self.videoEngine = videoEngine
        }

        func emitRemoteVideo(callID: String, active isActive: Bool) {
            guard active?.callID == callID else { return }
            emit(.remoteVideo(callID: callID, active: isActive))
        }

        func addListener(_ id: UUID, continuation: AsyncStream<CallMediaEvent>.Continuation) {
            listeners[id] = continuation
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
            if let existing = active, existing.callID == call.id, existing.account == account {
                return .success(())
            }
            if let existing = active {
                await stop(callID: existing.callID)
            }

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

            fence.update(mediaToken: view.mediaToken, ioGeneration: view.ioGeneration)
            active = ActiveSession(account: account, callID: call.id, view: view, voiceProcessingEnabled: true, routeReported: false)
            await videoEngine.bind(account: account, callID: call.id)
            startWatchingMediaEvents()
            emit(.state(callID: call.id, view.mediaState))

            // Report initial OS route + mic permission. Core rotates io_generation on route change.
            _ = await reportRoute(driver.currentRoute())

            if audioSessionActive {
                await activateAudioIO()
            }
            return .success(())
        }

        func stop(callID: String) async {
            guard let session = active, session.callID == callID else { return }
            fence.reset()
            driver.stop()
            await videoEngine.stop()
            mediaWatch?.cancel()
            mediaWatch = nil
            active = nil
            _ = try? await gateway.call(
                .callMediaClose,
                account: session.account,
                body: CallMediaContract.tokenBody(mediaToken: session.view.mediaToken)
            )
            emit(.state(callID: callID, .stopped))
        }

        func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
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
                    }
                    return .success(())
                } catch {
                    return .failure(AppFailure.map(error))
                }
            case .route(let route):
                guard driver.applyRoute(route) else { return .failure(.localFailure) }
                let routeResult = await reportRoute(route)
                if case .failure(let failure) = routeResult { return .failure(failure) }
                if audioSessionActive {
                    await activateAudioIO()
                }
                return .success(())
            case .camera(let enabled):
                let ok = await videoEngine.setLocalCamera(enabled: enabled)
                return ok ? .success(()) : .failure(.localFailure)
            case .switchCamera:
                let ok = await videoEngine.switchCamera()
                return ok ? .success(()) : .failure(.localFailure)
            }
        }

        func audioSession(active isActive: Bool) async {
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

        func audioRouteChanged(_ route: CallAudioRoute) async {
            guard active != nil else { return }
            _ = await reportRoute(route)
            if audioSessionActive {
                await activateAudioIO()
            }
        }

        private func reportRoute(_ route: CallAudioRoute) async -> RepositoryResult<Void> {
            guard let session = active else { return .failure(.invalidInput) }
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

        private func activateAudioIO() async {
            guard let session = active else { return }
            if let pcm = client.mediaPCMHandle() {
                let status = driver.start(pcm: pcm, fence: fence)
                if status.voiceProcessingEnabled != session.voiceProcessingEnabled {
                    active?.voiceProcessingEnabled = status.voiceProcessingEnabled
                    _ = await reportRoute(driver.currentRoute())
                }
            }
            guard let current = active else { return }
            if !current.routeReported {
                _ = await reportRoute(driver.currentRoute())
            }
            guard let ready = active else { return }
            fence.update(mediaToken: ready.view.mediaToken, ioGeneration: ready.view.ioGeneration)
            fence.setActive(true)
            // When Core temporarily holds media (`authorized == false`, e.g. `gateway_hold`),
            // wait for `call.media.changed` to publish `authorized == true` before arming audio_active.
            guard ready.view.authorized else { return }
            let body = CallMediaContract.audioActiveBody(
                mediaToken: ready.view.mediaToken,
                ioGeneration: ready.view.ioGeneration,
                active: true
            )
            if let reply = try? await gateway.call(.callMediaAudioActive, account: ready.account, body: body),
               let updated = try? CallMediaView.parse(reply) {
                applyView(updated)
            }
        }

        private func applyView(_ updated: CallMediaView, routeReported: Bool? = nil) {
            guard var session = active, session.callID == updated.callID else { return }
            session.view = updated
            if let routeReported { session.routeReported = routeReported }
            active = session
            fence.update(mediaToken: updated.mediaToken, ioGeneration: updated.ioGeneration)
            if updated.phase == "closed" || updated.phase == "failed" {
                fence.setActive(false)
                driver.stop()
                Task { [videoEngine] in await videoEngine.stop() }
            }
            emit(.state(callID: updated.callID, updated.mediaState))
        }

        private func startWatchingMediaEvents() {
            mediaWatch?.cancel()
            mediaWatch = Task { [weak self, updates] in
                let stream = await updates.callMediaEvents()
                for await body in stream {
                    guard !Task.isCancelled, let self else { break }
                    if let view = try? CallMediaView.parse(body) {
                        await self.handleMediaEvent(view)
                    }
                }
            }
        }

        private func handleMediaEvent(_ view: CallMediaView) async {
            guard let session = active, session.callID == view.callID else { return }
            let generationAdvanced = view.ioGeneration != session.view.ioGeneration
            let becameAuthorized = !session.view.authorized && view.authorized
            applyView(view)
            // Re-arm audio_active when io_generation advances (e.g., epoch/ICE restart) or when
            // Core clears a transient hold (`authorized` flips false -> true) while audio session is active.
            if (generationAdvanced || becameAuthorized), audioSessionActive, view.phase == "ready", view.authorized, !view.audioActive {
                await activateAudioIO()
            }
        }
    }
}
