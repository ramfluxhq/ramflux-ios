// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest
import SwiftUI
import UIKit
import AppData
import FeatureAppShell
import FeatureCalls
import RFDesign
@testable import Ramflux

private actor CompositionStaticSession: SessionRepository {
    private let pair = AsyncStream<SessionSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let snapshot: SessionSnapshot
    init(_ snapshot: SessionSnapshot) { self.snapshot = snapshot }
    func snapshots() -> AsyncStream<SessionSnapshot> { pair.stream }
    func activate() async -> RepositoryResult<SessionSnapshot> {
        pair.continuation.yield(snapshot)
        return .success(snapshot)
    }
    func suspend() async -> RepositoryResult<Void> { .success(()) }
    func selectAccount(_ id: String) async -> RepositoryResult<SessionSnapshot> { .success(snapshot) }
    deinit { pair.continuation.finish() }
}

private actor CompositionFakeCallsRepo: CallsRepository {
    nonisolated let media: CallMediaAvailability = .available(
        CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true)
    )
    nonisolated let events = AsyncStream<CallMediaEvent>.makeStream()
    var rows: [CallRecord] = []
    private(set) var setVideoCalls: [(String, Bool)] = []
    private(set) var controls: [CallMediaControl] = []

    nonisolated func mediaAvailability() -> CallMediaAvailability { media }
    func history(account: String, cursor: String?) async -> RepositoryResult<CallHistoryPage> {
        .success(CallHistoryPage(rows: rows, nextCursor: nil))
    }
    func pending(account: String) async -> CallSignalAttempt? { nil }
    func signal(account: String, attempt: CallSignalAttempt) async -> RepositoryResult<CallRecord> {
        let updated = CallRecord(
            id: attempt.expected.id,
            conversationID: attempt.expected.conversationID,
            peerID: attempt.expected.peerID,
            direction: attempt.expected.direction,
            phase: attempt.signal == .answer ? .active : .ended,
            endReason: attempt.signal == .answer ? nil : "completed",
            sequence: attempt.expected.sequence + 1,
            createdAt: attempt.expected.createdAt,
            answeredAt: attempt.signal == .answer ? 1_800_000_005 : nil,
            endedAt: attempt.signal == .answer ? nil : 1_800_000_060,
            videoOffered: attempt.expected.videoOffered,
            videoNegotiated: attempt.expected.videoNegotiated
        )
        rows = [updated]
        return .success(updated)
    }
    func start(account: String, conversation: String) async -> RepositoryResult<CallRecord> {
        await start(account: account, conversation: conversation, video: false)
    }
    func start(account: String, conversation: String, video: Bool) async -> RepositoryResult<CallRecord> {
        let row = CallRecord(
            id: "call-\(conversation)",
            conversationID: conversation,
            peerID: "peer-alice",
            direction: .outgoing,
            phase: .active,
            sequence: 1,
            createdAt: 1_800_000_000,
            answeredAt: 1_800_000_002,
            videoOffered: video,
            videoNegotiated: video
        )
        rows = [row]
        return .success(row)
    }
    func setVideo(account: String, callID: String, enabled: Bool) async -> RepositoryResult<Void> {
        setVideoCalls.append((callID, enabled))
        return .success(())
    }
    func connectMedia(account: String, call: CallRecord) async -> RepositoryResult<Void> { .success(()) }
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> {
        controls.append(control)
        return .success(())
    }
    nonisolated func mediaEvents() -> AsyncStream<CallMediaEvent> { events.stream }
    func observe(account: String) async -> RepositoryObservation {
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return RepositoryObservation(stream: pair.stream, onStop: { pair.continuation.finish() })
    }
}

private struct CompositionFakeMic: MicrophoneRepository {
    func status() async -> MicrophoneStatus { .granted }
}

@MainActor
private final class CompositionFakeDevicePermissions: DevicePermissionsRepository {
    func snapshot() async -> DevicePermissionsSnapshot {
        DevicePermissionsSnapshot(values: [
            .microphone: .allowed,
            .camera: .allowed,
            .notifications: .allowed,
            .photoAdd: .allowed,
            .incomingCalls: .allowed,
        ])
    }
    func request(_ permission: DevicePermission) async -> RepositoryResult<DevicePermissionStatus> { .success(.allowed) }
    func openSettings(destination: DeviceSettingsDestination) async -> DeviceSettingsOpenResult { .opened }
    func registerForNotificationsIfAuthorized() async {}
    func notificationOfferConsumed(accountID: String) -> Bool { true }
    func consumeNotificationOffer(accountID: String) {}
}

@MainActor
final class CallOverlayCompositionTests: XCTestCase {
    private static let alice = AccountRecord(id: "acc-1", displayName: "Alice", isLocked: false)
    private static let ready = SessionSnapshot(phase: .ready, accounts: [alice], activeAccountID: "acc-1")

    func testDirectCallRoutesBypassNavigationStackAndMinimizePreservesSession() async throws {
        let callsRepo = CompositionFakeCallsRepo()
        let composition = AppComposition(
            repositories: AppRepositories(
                session: CompositionStaticSession(Self.ready),
                nodes: UnavailableNodeRepository(),
                onboarding: UnavailableOnboardingRepository(),
                calls: callsRepo,
                microphone: CompositionFakeMic(),
                delivery: UnavailableDeliveryRepository()
            ),
            permissionsRepository: CompositionFakeDevicePermissions(),
            installsSystemHooks: false
        )
        composition.shell.send(.appeared)
        await composition.shell.viewModel.settle()
        composition.sessionChanged(composition.shell.viewModel.state.session)

        // 1. Direct voice call from DM intercepts `.calls(conv)` without pushing onto `shell.path`.
        composition.shell.send(.open(.calls("dm-1")))
        XCTAssertTrue(composition.shell.path.isEmpty)
        let firstSession = try XCTUnwrap(composition.activeCallSession)
        XCTAssertFalse(firstSession.minimized)
        XCTAssertTrue(firstSession.coordinator.viewModel.state.autoDial)
        XCTAssertFalse(firstSession.coordinator.viewModel.state.preferVideo)

        // 2. More -> Call History (`.calls(nil)`) still pushes onto NavigationStack.
        composition.shell.send(.open(.calls(nil)))
        XCTAssertEqual(composition.shell.path, [.calls(nil)])

        // 3. Direct video call starts in overlay with camera enabled on active video call, then minimize turns camera off without resetting state.
        composition.endAndClearActiveCall()
        composition.shell.send(.open(.videoCall("dm-video")))
        let videoSession = try XCTUnwrap(composition.activeCallSession)
        XCTAssertTrue(videoSession.coordinator.viewModel.state.preferVideo)
        videoSession.coordinator.send(.appeared)
        await videoSession.coordinator.viewModel.settle()
        for _ in 0..<40 where !videoSession.coordinator.viewModel.state.camera {
            await Task.yield()
        }
        XCTAssertEqual(videoSession.coordinator.viewModel.state.stage, .inCall)
        XCTAssertTrue(videoSession.coordinator.viewModel.state.camera)

        composition.minimizeActiveCall()
        XCTAssertTrue(composition.activeCallSession?.minimized == true)
        XCTAssertTrue(composition.activeCallSession?.coordinator === videoSession.coordinator)
        for _ in 0..<40 where videoSession.coordinator.viewModel.state.camera {
            await Task.yield()
        }
        XCTAssertFalse(videoSession.coordinator.viewModel.state.camera, "Minimizing must turn local camera off for privacy")
        XCTAssertEqual(videoSession.coordinator.viewModel.state.stage, .inCall, "Minimizing must keep call alive")

        composition.restoreActiveCall()
        XCTAssertTrue(composition.activeCallSession?.minimized == false)
        XCTAssertTrue(composition.activeCallSession?.coordinator === videoSession.coordinator)

        composition.endAndClearActiveCall()
        XCTAssertNil(composition.activeCallSession)
        composition.shell.send(.disappeared)
        await composition.shell.viewModel.settle()
    }

    func testAllTelegramCallScreensAndReturnBarRenderCleanly() throws {
        let caps = CallMediaAvailability.available(
            CallMediaCapabilities(audio: true, video: true, cameraSwitch: true, speakerRoute: true)
        )
        let now: Int64 = Int64(Date().timeIntervalSince1970)

        func makeState(
            phase: CallPhase,
            direction: CallDirection = .outgoing,
            endReason: String? = nil,
            failureReason: CallFailureReason? = nil,
            videoOffered: Bool = false,
            videoNegotiated: Bool = false,
            camera: Bool = false,
            remoteVideo: Bool = false,
            muted: Bool = false,
            route: CallAudioRoute = .receiver,
            mediaState: CallMediaState? = nil
        ) -> CallsState {
            let row = CallRecord(
                id: "shot-call",
                conversationID: "conv-shot",
                peerID: "peer-shot",
                direction: direction,
                phase: phase,
                endReason: endReason,
                failureReason: failureReason,
                sequence: 1,
                createdAt: now - 150,
                answeredAt: (phase == .active || (phase == .ended && endReason == "completed")) ? (now - 84) : nil,
                endedAt: phase == .ended ? now : nil,
                videoOffered: videoOffered,
                videoNegotiated: videoNegotiated,
                localVideoEnabled: camera,
                peerVideoEnabled: remoteVideo
            )
            var state = CallsState(mode: .detail(row.id), preferVideo: videoOffered)
            state.media = caps
            state.calls = [row]
            state.selected = row
            state.fresh = true
            state.names = ["peer-shot": "Elena Rostova"]
            state.camera = camera
            state.remoteVideo = remoteVideo
            state.muted = muted
            state.route = route
            state.mediaState = mediaState
            return state
        }

        let cases: [(String, AnyView)] = [
            ("01-outgoing-voice", AnyView(CallsScreen(state: makeState(phase: .outgoingRinging), onAction: { _ in }, onMinimize: {}))),
            ("02-incoming-video", AnyView(CallsScreen(state: makeState(phase: .incomingRinging, direction: .incoming, videoOffered: true, videoNegotiated: true), onAction: { _ in }))),
            ("03-active-voice", AnyView(CallsScreen(state: makeState(phase: .active, muted: true, route: .speaker, mediaState: .connected), onAction: { _ in }, onMinimize: {}))),
            ("04-video-remote-cam-off", AnyView(CallsScreen(state: makeState(phase: .active, videoOffered: true, videoNegotiated: true, camera: true, remoteVideo: false, mediaState: .connected), onAction: { _ in }, onMinimize: {}))),
            ("05-reconnecting", AnyView(CallsScreen(state: makeState(phase: .active, mediaState: .reconnecting), onAction: { _ in }, onMinimize: {}))),
            ("06-ended-duration", AnyView(CallsScreen(state: makeState(phase: .ended, endReason: "completed"), onAction: { _ in }))),
            ("07-failed", AnyView(CallsScreen(state: makeState(phase: .ended, endReason: "failed", failureReason: .relayUnavailable), onAction: { _ in }, onClose: {}))),
            ("08-return-bar-shell", AnyView(
                VStack(spacing: 0) {
                    ActiveCallReturnBar(
                        state: makeState(phase: .active, muted: false, mediaState: .connected),
                        onAction: { _ in },
                        onExpand: {}
                    )
                    RFPage {
                        VStack(spacing: 0) {
                            KitPageHeader(FeatureCallsStrings.text("calls.title", locale: Locale(identifier: "en")), large: true)
                            Spacer()
                        }
                    }
                }
            )),
        ]

        let outputDir = ProcessInfo.processInfo.environment["CALL_SHOTS_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let outputDir {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        }

        let canvas = CGSize(width: 393, height: 852)
        for (name, view) in cases {
            for (localeID, dir) in [("en", LayoutDirection.leftToRight), ("zh-CN", .leftToRight), ("ar", .rightToLeft)] {
                let controller = UIHostingController(
                    rootView: RFThemeScope { view }
                        .environment(\.locale, Locale(identifier: localeID))
                        .environment(\.layoutDirection, dir)
                        .environment(\.colorScheme, .light)
                )
                let window = UIWindow(frame: CGRect(origin: .zero, size: canvas))
                window.rootViewController = controller
                window.makeKeyAndVisible()
                controller.view.frame = window.bounds
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image {
                    controller.view.layer.render(in: $0.cgContext)
                }
                XCTAssertNotNil(image.cgImage, name)
                if let outputDir, localeID == "en" || (localeID == "zh-CN" && (name == "03-active-voice" || name == "08-return-bar-shell")),
                   let data = image.pngData() {
                    try data.write(to: outputDir.appendingPathComponent("\(name)-\(localeID).png"))
                }
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }

    func testTerminalDismissTimingRespectsAnsweredElsewhereAndStandardHold() async throws {
        let now = Int64(Date().timeIntervalSince1970)
        func endedState(endReason: String) -> CallsState {
            let row = CallRecord(
                id: "term-\(endReason)",
                conversationID: "conv-1",
                peerID: "peer-1",
                direction: .incoming,
                phase: .ended,
                endReason: endReason,
                failureReason: endReason == "failed" ? .relayUnavailable : nil,
                sequence: 2,
                createdAt: now - 30,
                answeredAt: endReason == "completed" ? (now - 18) : nil,
                endedAt: now
            )
            var state = CallsState(mode: .detail(row.id))
            state.media = CallMediaAvailability.available(
                CallMediaCapabilities(audio: true, video: false, cameraSwitch: false, speakerRoute: true)
            )
            state.calls = [row]
            state.selected = row
            state.fresh = true
            state.names = ["peer-1": "Elena Rostova"]
            return state
        }

        @MainActor
        func mount(_ state: CallsState, onDismiss: @escaping () -> Void) -> (UIWindow, UIHostingController<AnyView>) {
            let view = AnyView(
                RFThemeScope {
                    CallsScreen(state: state, onAction: { _ in }, onDismissTerminal: onDismiss)
                }
            )
            let controller = UIHostingController(rootView: view)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            return (window, controller)
        }

        // 1. answered_elsewhere dismisses immediately (without 1.2s hold).
        var elsewhereDismissed = false
        let (w1, _) = mount(endedState(endReason: "answered_elsewhere")) {
            elsewhereDismissed = true
        }
        for _ in 0..<25 where !elsewhereDismissed {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(elsewhereDismissed)
        w1.isHidden = true
        w1.rootViewController = nil

        // 2. completed holds for ~1.2s before calling onDismissTerminal.
        var completedDismissed = false
        let (w2, _) = mount(endedState(endReason: "completed")) {
            completedDismissed = true
        }
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertFalse(completedDismissed, "Completed call must stay visible for graceful 1.2s hold")
        for _ in 0..<60 where !completedDismissed {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(completedDismissed, "Completed call must auto-dismiss after 1.2s hold")
        w2.isHidden = true
        w2.rootViewController = nil

        // 3. failed does NOT auto-dismiss so Retry / Close remain actionable.
        var failedDismissed = false
        let (w3, _) = mount(endedState(endReason: "failed")) {
            failedDismissed = true
        }
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertFalse(failedDismissed, "Failed call must stay open for actionable Retry/Close")
        w3.isHidden = true
        w3.rootViewController = nil
    }
}
