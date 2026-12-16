// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization

/// Telegram-grade 1:1 Voice & Video Call stage (`RF-Call-Dark`).
/// Always renders in dark ambient atmosphere, keeps `CallVideoView` mounted across voice<->video
/// transitions, supports 3.5s auto-hiding HUD + draggable 4-corner-snapping local PiP,
/// and gracefully holds terminal `.ended` for 1.2s before auto-dismissing.
struct CallSessionScreen<Facts: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlFeedbackTrigger = 0
    @State private var hudVisible = true
    @State private var hudInteractionNonce = 0

    let state: CallsState
    let row: CallRecord
    let onAction: (CallsAction) -> Void
    let isMinimized: Bool
    let onMinimize: (() -> Void)?
    let onClose: (() -> Void)?
    let onDismissTerminal: (() -> Void)?
    @ViewBuilder let facts: () -> Facts

    init(
        state: CallsState,
        row: CallRecord,
        onAction: @escaping (CallsAction) -> Void,
        isMinimized: Bool = false,
        onMinimize: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onDismissTerminal: (() -> Void)? = nil,
        @ViewBuilder facts: @escaping () -> Facts = { EmptyView() }
    ) {
        self.state = state
        self.row = row
        self.onAction = onAction
        self.isMinimized = isMinimized
        self.onMinimize = onMinimize
        self.onClose = onClose
        self.onDismissTerminal = onDismissTerminal
        self.facts = facts
    }

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    private var stage: CallStage { state.stage ?? .ended }

    private var isVideoCall: Bool {
        row.videoNegotiated || row.videoOffered || (stage == .outgoing && state.preferVideo)
    }

    var headerTitleKey: String {
        if stage == .incoming {
            return (row.videoNegotiated || row.videoOffered) ? "stage.incoming.video" : "stage.incoming"
        }
        return isVideoCall ? "start.video" : "dial"
    }

    private var videoCapable: Bool {
        state.media.capabilities?.video == true
    }

    var hasActiveVideo: Bool {
        stage == .inCall && videoCapable && (state.remoteVideo || state.camera)
    }

    var keepRemoteMounted: Bool {
        CallVideoPolicy.shouldMountRemoteSurface(
            stage: stage,
            row: row,
            capabilities: state.media.capabilities,
            remoteVideo: state.remoteVideo,
            camera: state.camera
        )
    }

    var isVideoToggleEnabled: Bool {
        CallVideoPolicy.isToggleEnabled(
            stage: stage,
            row: row,
            capabilities: state.media.capabilities,
            camera: state.camera,
            terminalDisabled: stage == .ended
        )
    }

    private var hasBlockingNotice: Bool {
        state.permissionNeeded != nil || state.pending != nil || !state.canCall
            || (state.failure != nil && state.failure != state.audioFailure)
    }

    private var peerName: String? {
        guard let raw = state.names[row.peerID] else { return nil }
        let cleaned = RFUntrustedText.clean(raw, kind: .identity)
        return cleaned.isEmpty ? nil : cleaned
    }

    private var avatarInitial: String {
        String((peerName ?? row.peerID).prefix(1))
    }

    private struct HudTimerKey: Equatable {
        let activeVideo: Bool
        let visible: Bool
        let nonce: Int
        let blocked: Bool
        let minimized: Bool
    }

    private var hudTaskKey: HudTimerKey {
        HudTimerKey(
            activeVideo: hasActiveVideo,
            visible: hudVisible,
            nonce: hudInteractionNonce,
            blocked: hasBlockingNotice,
            minimized: isMinimized
        )
    }

    private struct TerminalDismissKey: Equatable {
        let stage: CallStage
        let callID: String
        let endReason: String?
        let minimized: Bool
        let hasDismissHandler: Bool
    }

    private var terminalDismissKey: TerminalDismissKey {
        TerminalDismissKey(
            stage: stage,
            callID: row.id,
            endReason: row.endReason,
            minimized: isMinimized,
            hasDismissHandler: onDismissTerminal != nil
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let compactHeight = proxy.size.height < CallVisualTokens.compactHeightThreshold
            let narrowWidth = proxy.size.width < 360
            let avatarSize = compactHeight ? CallVisualTokens.compactAvatarSize : CallVisualTokens.avatarSize
            let voiceCircleSize = narrowWidth ? CallVisualTokens.compactVoiceButtonSize : CallVisualTokens.voiceButtonSize

            ZStack {
                CallAmbientBackdrop(stage: stage, paused: isMinimized || hasActiveVideo)

                if keepRemoteMounted {
                    CallVideoView(slot: .remote, callID: row.id)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .ignoresSafeArea()
                        .opacity(hasActiveVideo && state.remoteVideo ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("call-remote-video")
                }

                if hasActiveVideo && !state.remoteVideo && state.camera {
                    remoteCameraOffLayer
                        .transition(.opacity)
                }

                if !hasActiveVideo {
                    voiceHeroStage(avatarSize: avatarSize, totalHeight: proxy.size.height)
                        .padding(.horizontal, 24)
                        .transition(.opacity)
                }

                if hasActiveVideo {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(reduceMotion ? .none : .easeOut(duration: 0.26)) {
                                hudVisible.toggle()
                            }
                            hudInteractionNonce &+= 1
                        }
                        .accessibilityHidden(true)
                }

                if hasActiveVideo {
                    videoReadabilityScrims
                        .opacity(hudVisible ? 1 : 0)
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? .none : .easeOut(duration: 0.26), value: hudVisible)
                }

                if stage == .inCall && videoCapable && state.camera && !isMinimized {
                    LocalPiPView(
                        callID: row.id,
                        hudVisible: hudVisible,
                        canSwitchCamera: row.phase == .active && state.media.capabilities?.cameraSwitch == true,
                        onSwitchCamera: { onAction(.control(.switchCamera)) },
                        onInteraction: { bumpHudTimer() }
                    )
                }

                VStack(spacing: 0) {
                    topOverlayChrome
                        .opacity(!hasActiveVideo || hudVisible ? 1 : 0)
                        .offset(y: hasActiveVideo && !hudVisible ? -24 : 0)
                        .allowsHitTesting(!hasActiveVideo || hudVisible)
                        .animation(reduceMotion ? .none : .easeOut(duration: 0.26), value: hudVisible)

                    Spacer(minLength: 12)

                    noticesStack
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)

                    bottomControls
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 16)
                        .padding(.bottom, max(24, proxy.safeAreaInsets.bottom + 16))
                        .opacity(!hasActiveVideo || hudVisible ? 1 : 0)
                        .offset(y: hasActiveVideo && !hudVisible ? 32 : 0)
                        .allowsHitTesting(!hasActiveVideo || hudVisible)
                        .animation(reduceMotion ? .none : .easeOut(duration: 0.26), value: hudVisible)
                        .environment(\.voiceButtonSize, voiceCircleSize)
                }
            }
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.28), value: hasActiveVideo)
        }
        .environment(\.rfTheme, .dark)
        .environment(\.colorScheme, .dark)
        .privacySensitive()
        .sensoryFeedback(.impact(weight: .light), trigger: controlFeedbackTrigger)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("call-session")
        .onChange(of: hasActiveVideo) { _, nowVideo in
            if nowVideo {
                hudVisible = true
                hudInteractionNonce &+= 1
            } else {
                hudVisible = true
            }
        }
        .onChange(of: stage) { _, next in
            guard !isMinimized else { return }
            announceStageTransition(next)
        }
        .task(id: hudTaskKey) {
            guard hudTaskKey.activeVideo, hudTaskKey.visible, !hudTaskKey.blocked, !hudTaskKey.minimized else { return }
            try? await Task.sleep(for: .milliseconds(3500))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? .none : .easeOut(duration: 0.26)) {
                hudVisible = false
            }
        }
        .task(id: terminalDismissKey) {
            guard terminalDismissKey.stage == .ended,
                  terminalDismissKey.hasDismissHandler,
                  !terminalDismissKey.minimized else { return }
            if terminalDismissKey.endReason == "answered_elsewhere" {
                onDismissTerminal?()
                return
            }
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            onDismissTerminal?()
        }
    }

    // MARK: - Top Chrome

    @ViewBuilder
    private var topOverlayChrome: some View {
        VStack(spacing: 8) {
            CallTopChrome(
                stage: stage,
                mediaState: state.mediaState,
                onMinimize: onMinimize.map { minimize in
                    {
                        bumpHudTimer()
                        minimize()
                    }
                },
                onClose: onClose
            )

            if hasActiveVideo {
                VStack(spacing: 2) {
                    peerNameView(size: 18)
                    if let answered = row.answeredAt {
                        liveTimerView(answeredAt: answered, size: 13)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Video Scrims & Remote Camera Off

    private var videoReadabilityScrims: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [CallVisualTokens.scrimTop, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: CallVisualTokens.topScrimHeight)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [.clear, CallVisualTokens.scrimBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: CallVisualTokens.bottomScrimHeight)
        }
        .ignoresSafeArea()
    }

    private var remoteCameraOffLayer: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(0.68)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                KitAvatar(
                    avatarInitial,
                    size: CallVisualTokens.remoteOffAvatarSize,
                    kind: .person,
                    imageData: state.avatars[row.peerID]
                )
                .overlay {
                    Circle().strokeBorder(CallVisualTokens.avatarRing, lineWidth: 2)
                }
                .accessibilityHidden(true)

                peerNameView(size: 24)

                HStack(spacing: 6) {
                    KitIcon(name: "camera-off", size: 14, tint: CallVisualTokens.inkSecondary)
                    Text(copy("video.peerCameraOff"))
                        .rfFont(.size(14), weight: .medium)
                        .foregroundStyle(CallVisualTokens.inkSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(CallVisualTokens.glassBadgeFill, in: Capsule())
            }
            .padding(.horizontal, 24)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("call-remote-camera-off")
    }

    // MARK: - Voice / Ringing / Terminal Hero

    private func voiceHeroStage(avatarSize: CGFloat, totalHeight: CGFloat) -> some View {
        let topBias = max(60, totalHeight * 0.14)
        return VStack(spacing: 0) {
            Spacer()
                .frame(minHeight: topBias, maxHeight: max(topBias, totalHeight * 0.22))

            VStack(spacing: 16) {
                ZStack {
                    CallPulseRings(stage: stage, avatarSize: avatarSize, paused: isMinimized)
                    KitAvatar(
                        avatarInitial,
                        size: avatarSize,
                        kind: .person,
                        imageData: state.avatars[row.peerID]
                    )
                    .overlay {
                        Circle().strokeBorder(CallVisualTokens.avatarRing, lineWidth: 2)
                    }
                    .accessibilityHidden(true)
                }
                .frame(width: avatarSize * 1.48, height: avatarSize * 1.48)

                if stage == .incoming || (stage == .outgoing && isVideoCall) {
                    callTypeBadge
                }

                VStack(spacing: 6) {
                    peerNameView(size: avatarSize < CallVisualTokens.avatarSize ? 24 : 28)
                    if stage != .incoming && stage != .failed {
                        stageLine
                    }
                }
            }

            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var callTypeBadge: some View {
        let isVideo = row.videoNegotiated || row.videoOffered || (stage == .outgoing && state.preferVideo)
        let key: String = if stage == .incoming {
            isVideo ? "stage.incoming.video" : "stage.incoming"
        } else {
            "start.video"
        }
        return HStack(spacing: 6) {
            KitIcon(name: isVideo ? "video" : "phone-incoming", size: 13, tint: CallVisualTokens.inkSecondary)
            Text(copy(key))
                .rfFont(.size(13), weight: .semibold)
                .foregroundStyle(CallVisualTokens.inkSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(CallVisualTokens.glassBadgeFill, in: Capsule())
    }

    @ViewBuilder
    private func peerNameView(size: CGFloat) -> some View {
        Group {
            if let peerName {
                Text(untrusted: peerName)
            } else {
                Text(RFIdentifier.display(row.peerID))
            }
        }
        .rfFont(.size(size), weight: .semibold)
        .foregroundStyle(CallVisualTokens.inkPrimary)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.75)
        .accessibilityIdentifier("call-peer-name")
    }

    @ViewBuilder
    private var stageLine: some View {
        Group {
            if stage == .inCall, let answered = row.answeredAt {
                liveTimerView(answeredAt: answered, size: 15)
            } else if stage == .connectionLost {
                VStack(spacing: 6) {
                    if let answered = row.answeredAt {
                        liveTimerView(answeredAt: answered, size: 15)
                    }
                    HStack(spacing: 6) {
                        KitIcon(name: "wifi-off", size: 13, tint: CallVisualTokens.signalAmber)
                        Text(copy("stage.connectionLost"))
                            .rfFont(.size(14), weight: .medium)
                            .foregroundStyle(CallVisualTokens.signalAmber)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(CallVisualTokens.noticeAmberFill, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(CallVisualTokens.noticeAmberBorder, lineWidth: 1)
                    }
                }
            } else if stage == .ended {
                Text(terminalStatusText)
                    .rfFont(.size(15), weight: .medium)
                    .foregroundStyle(CallVisualTokens.inkMuted)
                    .multilineTextAlignment(.center)
            } else {
                Text(copy(stageKey))
                    .rfFont(.size(15), weight: .regular)
                    .foregroundStyle(CallVisualTokens.inkMuted)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(minHeight: 22)
        .accessibilityIdentifier("call-stage")
    }

    private func liveTimerView(answeredAt: Int64, size: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: isMinimized ? 60 : 1)) { context in
            let seconds = max(0, Int64(context.date.timeIntervalSince1970) - answeredAt)
            let formatted = CallDurationFormatter.elapsed(seconds: seconds, locale: locale)
            Text(formatted)
                .rfFont(.size(size), weight: .medium)
                .foregroundStyle(CallVisualTokens.inkSecondary)
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(copy("stage.inCall"))
                .accessibilityValue(formatted)
                .accessibilityIdentifier("call-timer")
        }
    }

    private var terminalStatusText: String {
        if row.answeredAt != nil {
            let seconds = row.duration ?? row.endedAt.flatMap { ended in
                row.answeredAt.map { max(0, ended - $0) }
            }
            if let seconds {
                return FeatureCallsStrings.format(
                    "calls.ended.duration",
                    CallDurationFormatter.elapsed(seconds: seconds, locale: locale),
                    locale: locale
                )
            }
        }
        return copy(stageKey)
    }

    private var stageKey: String {
        switch stage {
        case .outgoing: return "stage.outgoing"
        case .incoming: return (row.videoNegotiated || row.videoOffered) ? "stage.incoming.video" : "stage.incoming"
        case .connecting: return "stage.connecting"
        case .inCall: return "stage.inCall"
        case .connectionLost: return "stage.connectionLost"
        case .ended:
            if let reason = row.endReason {
                return CallHistoryRow.knownReasons.contains(reason) ? reason : "reasonUnknown"
            }
            return "stage.ended"
        case .failed: return "stage.failed"
        }
    }

    // MARK: - Notices

    @ViewBuilder
    private var noticesStack: some View {
        VStack(spacing: 10) {
            if let permission = state.permissionNeeded {
                CallPermissionNotice(permission: permission, onAction: onAction)
            }
            if let pending = state.pending {
                HStack(spacing: 12) {
                    Text(copy("pending"))
                        .rfFont(.size(13), weight: .medium)
                        .foregroundStyle(CallVisualTokens.inkPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        onAction(.reconcile(pending.operationID))
                    } label: {
                        Text(copy("reconcile"))
                            .rfFont(.size(13), weight: .semibold)
                            .foregroundStyle(CallVisualTokens.glassActiveInk)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(CallVisualTokens.glassActiveFill, in: Capsule())
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .disabled(state.busy)
                }
                .padding(12)
                .frame(maxWidth: 420)
                .background(CallVisualTokens.noticeAmberFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(CallVisualTokens.noticeAmberBorder, lineWidth: 1)
                }
            }
            switch stage {
            case .incoming where !state.canCall:
                CallNotice(icon: "phone-off", title: copy("unavailable.title"), message: copy("incoming.cannotAnswer"), tone: .warning, tag: "call-incoming-unavailable")
            case .failed:
                let message = row.failureReason.map { copy($0 == .unknown ? "reasonUnknown" : $0.rawValue) }
                    ?? (state.failure.flatMap { $0 != state.audioFailure ? $0.message(locale: locale) : nil })
                    ?? copy("failed.message")
                CallNotice(icon: "circle-alert", title: copy("failed.title"), message: message, tone: .danger, tag: "call-failed")
            case .outgoing, .connecting, .inCall, .connectionLost:
                if !state.canCall {
                    CallNotice(icon: "phone-off", title: copy("unavailable.title"), message: copy("unavailable.message"), tone: .warning, tag: "call-media-unavailable")
                } else if let failure = state.failure, failure != state.audioFailure {
                    CallNotice(icon: "circle-alert", title: failure.title(locale: locale), message: failure.message(locale: locale), tone: .warning, tag: "call-error-notice")
                }
            case .incoming, .ended:
                if let failure = state.failure, failure != state.audioFailure {
                    CallNotice(icon: "circle-alert", title: failure.title(locale: locale), message: failure.message(locale: locale), tone: .warning, tag: "call-error-notice")
                }
            }
        }
    }

    // MARK: - Bottom Controls

    @ViewBuilder
    private var bottomControls: some View {
        if row.canDecline {
            incomingDock
        } else if stage == .failed {
            failedActions
        } else if hasActiveVideo {
            videoFloatingCapsule
        } else if row.canHangup || stage == .ended {
            voiceControlDock(terminalDisabled: stage == .ended)
        }
    }

    private var incomingDock: some View {
        VStack(spacing: 22) {
            if row.videoNegotiated || row.videoOffered {
                Button {
                    controlFeedbackTrigger &+= 1
                    onAction(.answer)
                } label: {
                    HStack(spacing: 8) {
                        KitIcon(name: "phone", size: 16, tint: CallVisualTokens.inkPrimary)
                        Text(copy("answer.audioOnly"))
                            .rfFont(.size(14), weight: .semibold)
                            .foregroundStyle(CallVisualTokens.inkPrimary)
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(CallVisualTokens.glassIdleFill, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(CallVisualTokens.glassIdleBorder, lineWidth: 1)
                    }
                }
                .buttonStyle(CallPressScaleButtonStyle())
                .disabled(!state.canAnswer)
                .opacity(state.canAnswer ? 1.0 : CallVisualTokens.terminalDisabledOpacity)
                .accessibilityIdentifier("call-answer-audio-only")
            }

            HStack(spacing: CallVisualTokens.incomingButtonSpacing) {
                CallIncomingCircleButton(
                    icon: "phone-off",
                    caption: copy("action.decline"),
                    destructive: true,
                    enabled: state.canDecline,
                    tag: "call-decline"
                ) {
                    controlFeedbackTrigger &+= 1
                    onAction(.signal(.decline, callID: row.id, sequence: row.sequence))
                }

                if row.videoNegotiated || row.videoOffered {
                    CallIncomingCircleButton(
                        icon: "video",
                        caption: copy("action.acceptVideo"),
                        destructive: false,
                        enabled: state.canAnswer && state.canVideoCall,
                        tag: "call-answer-video"
                    ) {
                        controlFeedbackTrigger &+= 1
                        onAction(.answerVideo)
                    }
                } else {
                    CallIncomingCircleButton(
                        icon: "phone",
                        caption: copy("action.accept"),
                        destructive: false,
                        enabled: state.canAnswer,
                        tag: "call-answer"
                    ) {
                        controlFeedbackTrigger &+= 1
                        onAction(.answer)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func voiceControlDock(terminalDisabled: Bool) -> some View {
        VoiceControlDockRow(
            state: state,
            row: row,
            terminalDisabled: terminalDisabled,
            stage: stage,
            onAction: { action in
                controlFeedbackTrigger &+= 1
                bumpHudTimer()
                onAction(action)
            },
            onInteraction: { bumpHudTimer() }
        )
    }

    private var videoFloatingCapsule: some View {
        let capabilities = state.media.capabilities
        let live = row.phase == .active
        let size = CallVisualTokens.videoCapsuleButtonSize

        return HStack(spacing: 12) {
            if state.camera {
                CallGlassControlButton(
                    icon: "refresh-cw",
                    caption: copy("control.switchCamera"),
                    active: false,
                    enabled: live && capabilities?.cameraSwitch == true,
                    destructive: false,
                    compact: true,
                    buttonSize: size,
                    disabledOpacity: CallVisualTokens.voiceOnlyDisabledOpacity,
                    hint: "",
                    tag: "call-switch-camera"
                ) {
                    controlFeedbackTrigger &+= 1
                    bumpHudTimer()
                    onAction(.control(.switchCamera))
                }
            }

            CallGlassControlButton(
                icon: state.camera ? "video" : "camera-off",
                caption: copy(state.camera ? "control.camera" : "control.cameraOff"),
                active: state.camera,
                enabled: CallVideoPolicy.isToggleEnabled(
                    stage: stage,
                    row: row,
                    capabilities: capabilities,
                    camera: state.camera
                ),
                destructive: false,
                compact: true,
                buttonSize: size,
                disabledOpacity: CallVisualTokens.voiceOnlyDisabledOpacity,
                hint: CallVideoPolicy.toggleHint(row: row, capabilities: capabilities, copy: copy),
                tag: "call-camera"
            ) {
                controlFeedbackTrigger &+= 1
                bumpHudTimer()
                onAction(.control(.camera(!state.camera)))
            }

            CallGlassControlButton(
                icon: state.muted ? "mic-off" : "mic",
                caption: copy(state.muted ? "control.unmute" : "control.mute"),
                active: state.muted,
                enabled: live && capabilities?.audio == true,
                destructive: false,
                compact: true,
                buttonSize: size,
                disabledOpacity: CallVisualTokens.voiceOnlyDisabledOpacity,
                hint: "",
                tag: "call-mute"
            ) {
                controlFeedbackTrigger &+= 1
                bumpHudTimer()
                onAction(.control(.mute(!state.muted)))
            }

            CallRoutePickerButton(
                route: state.route,
                enabled: live && capabilities?.speakerRoute == true,
                compact: true,
                compactSize: size,
                caption: nil,
                onSelectRoute: { nextRoute in
                    controlFeedbackTrigger &+= 1
                    onAction(.control(.route(nextRoute)))
                },
                onInteraction: { bumpHudTimer() }
            )

            CallGlassControlButton(
                icon: "phone-off",
                caption: copy("control.end"),
                active: false,
                enabled: state.canHangup,
                destructive: true,
                compact: true,
                buttonSize: size,
                disabledOpacity: CallVisualTokens.terminalDisabledOpacity,
                hint: "",
                tag: "call-hang-up"
            ) {
                controlFeedbackTrigger &+= 1
                bumpHudTimer()
                onAction(.signal(.hangup, callID: row.id, sequence: row.sequence))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: CallVisualTokens.videoCapsuleHeight)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule().fill(CallVisualTokens.capsuleDarkSurface)
                }
        }
        .overlay {
            Capsule().strokeBorder(CallVisualTokens.capsuleBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.32), radius: 16, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("call-video-capsule")
    }

    private var failedActions: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                if !row.conversationID.isEmpty {
                    Button {
                        controlFeedbackTrigger &+= 1
                        onAction(.retryCall)
                    } label: {
                        Text(copy("retry"))
                            .rfFont(.size(15), weight: .semibold)
                            .foregroundStyle(CallVisualTokens.glassActiveInk)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(CallVisualTokens.glassActiveFill, in: Capsule())
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .disabled(state.busy)
                    .accessibilityIdentifier("call-retry")
                }

                Button {
                    controlFeedbackTrigger &+= 1
                    if let onClose {
                        onClose()
                    } else {
                        onAction(.mode(.history))
                    }
                } label: {
                    Text(copy("close"))
                        .rfFont(.size(15), weight: .semibold)
                        .foregroundStyle(CallVisualTokens.inkPrimary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(CallVisualTokens.glassIdleFill, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(CallVisualTokens.glassIdleBorder, lineWidth: 1)
                        }
                }
                .buttonStyle(CallPressScaleButtonStyle())
                .disabled(state.busy)
                .accessibilityIdentifier("call-session-done")
            }
            .frame(maxWidth: 360)

            if row.canHangup {
                CallGlassControlButton(
                    icon: "phone-off",
                    caption: copy("control.end"),
                    active: false,
                    enabled: state.canHangup,
                    destructive: true,
                    compact: false,
                    buttonSize: CallVisualTokens.voiceButtonSize,
                    disabledOpacity: CallVisualTokens.terminalDisabledOpacity,
                    hint: "",
                    tag: "call-hang-up"
                ) {
                    controlFeedbackTrigger &+= 1
                    onAction(.signal(.hangup, callID: row.id, sequence: row.sequence))
                }
            }
        }
    }

    private func bumpHudTimer() {
        hudVisible = true
        hudInteractionNonce &+= 1
    }

    private func announceStageTransition(_ next: CallStage) {
        #if os(iOS)
        let text: String? = switch next {
        case .inCall: copy("stage.inCall")
        case .connectionLost: copy("stage.connectionLost")
        case .ended: terminalStatusText
        case .failed: copy("stage.failed")
        case .outgoing, .incoming, .connecting: nil
        }
        if let text {
            AccessibilityNotification.Announcement(text).post()
        }
        #endif
    }
}

private struct VoiceButtonSizeKey: EnvironmentKey {
    static let defaultValue: CGFloat = CallVisualTokens.voiceButtonSize
}

private extension EnvironmentValues {
    var voiceButtonSize: CGFloat {
        get { self[VoiceButtonSizeKey.self] }
        set { self[VoiceButtonSizeKey.self] = newValue }
    }
}

private struct VoiceControlDockRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.voiceButtonSize) private var buttonSize
    let state: CallsState
    let row: CallRecord
    let terminalDisabled: Bool
    let stage: CallStage
    let onAction: (CallsAction) -> Void
    let onInteraction: () -> Void

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    var body: some View {
        let capabilities = state.media.capabilities
        let live = row.phase == .active && !terminalDisabled
        let videoSupported = CallVideoPolicy.isToggleEnabled(
            stage: stage,
            row: row,
            capabilities: capabilities,
            camera: state.camera,
            terminalDisabled: terminalDisabled
        )
        let videoHint = CallVideoPolicy.toggleHint(row: row, capabilities: capabilities, copy: copy)
        let endCaption = stage == .outgoing ? copy("cancel") : copy("control.end")

        HStack(spacing: 12) {
            CallRoutePickerButton(
                route: state.route,
                enabled: live && capabilities?.speakerRoute == true,
                compact: false,
                compactSize: buttonSize,
                caption: nil,
                onSelectRoute: { nextRoute in onAction(.control(.route(nextRoute))) },
                onInteraction: onInteraction
            )
            .frame(maxWidth: .infinity)
            .opacity(terminalDisabled ? CallVisualTokens.terminalDisabledOpacity : 1.0)

            CallGlassControlButton(
                icon: state.camera ? "video" : "camera-off",
                caption: copy("control.video"),
                active: state.camera,
                enabled: videoSupported,
                destructive: false,
                compact: false,
                buttonSize: buttonSize,
                disabledOpacity: terminalDisabled
                    ? CallVisualTokens.terminalDisabledOpacity
                    : CallVisualTokens.voiceOnlyDisabledOpacity,
                hint: videoHint,
                tag: "call-camera"
            ) {
                onAction(.control(.camera(!state.camera)))
            }
            .frame(maxWidth: .infinity)

            CallGlassControlButton(
                icon: state.muted ? "mic-off" : "mic",
                caption: copy(state.muted ? "control.unmute" : "control.mute"),
                active: state.muted,
                enabled: live && capabilities?.audio == true,
                destructive: false,
                compact: false,
                buttonSize: buttonSize,
                disabledOpacity: terminalDisabled
                    ? CallVisualTokens.terminalDisabledOpacity
                    : CallVisualTokens.voiceOnlyDisabledOpacity,
                hint: "",
                tag: "call-mute"
            ) {
                onAction(.control(.mute(!state.muted)))
            }
            .frame(maxWidth: .infinity)

            CallGlassControlButton(
                icon: "phone-off",
                caption: endCaption,
                active: false,
                enabled: !terminalDisabled && state.canHangup,
                destructive: true,
                compact: false,
                buttonSize: buttonSize,
                disabledOpacity: CallVisualTokens.terminalDisabledOpacity,
                hint: "",
                tag: "call-hang-up"
            ) {
                onAction(.signal(.hangup, callID: row.id, sequence: row.sequence))
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 420)
    }
}
