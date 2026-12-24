// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization

public struct CallsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let state: CallsState
    public let onAction: (CallsAction) -> Void
    private let showsHistoryDetailForEnded: Bool
    private let isMinimized: Bool
    private let onMinimize: (() -> Void)?
    private let onClose: (() -> Void)?
    private let onDismissTerminal: (() -> Void)?
    private let onStartCall: ((String, Bool) -> Void)?

    public init(
        state: CallsState,
        onAction: @escaping (CallsAction) -> Void,
        showsHistoryDetailForEnded: Bool = false,
        isMinimized: Bool = false,
        onMinimize: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onDismissTerminal: (() -> Void)? = nil,
        onStartCall: ((String, Bool) -> Void)? = nil
    ) {
        self.state = state
        self.onAction = onAction
        self.showsHistoryDetailForEnded = showsHistoryDetailForEnded
        self.isMinimized = isMinimized
        self.onMinimize = onMinimize
        self.onClose = onClose
        self.onDismissTerminal = onDismissTerminal
        self.onStartCall = onStartCall
    }

    private func copy(_ key: String) -> String { FeatureCallsStrings.text("calls." + key, locale: locale) }

    public var body: some View {
        if case .detail = state.mode, let row = state.selected,
           !(showsHistoryDetailForEnded && row.phase == .ended) {
            CallSessionScreen(
                state: state,
                row: row,
                onAction: onAction,
                isMinimized: isMinimized,
                onMinimize: onMinimize,
                onClose: onClose,
                onDismissTerminal: onDismissTerminal
            ) {
                detail(row)
            }
        } else if case .dial(let conversation) = state.mode {
            CallDialStageView(
                state: state,
                conversation: conversation,
                peerName: dialPeerName(for: conversation),
                peerAvatar: dialPeerAvatar(for: conversation),
                onAction: onAction,
                onClose: onClose ?? { onAction(.mode(.history)) }
            )
        } else {
            regularBody
        }
    }

    private var regularBody: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(
                copy("title"),
                onBack: {
                    if case .detail = state.mode {
                        onAction(.mode(.history))
                    } else {
                        dismiss()
                    }
                },
                actionLabel: state.mode == .history ? nil : copy("history"),
                onAction: state.mode == .history ? nil : { onAction(.mode(.history)) },
                actions: [KitHeaderAction(icon: "refresh-cw", label: copy("refresh"), action: { onAction(.refresh) })],
                tag: "calls-header"
            )
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
                if state.loading && state.calls.isEmpty && state.selected == nil {
                    RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                }
                if state.busy {
                    KitTipBar(copy("applying"), icon: "loader-circle", loading: true, tag: "calls-applying")
                }
                if let pending = state.pending {
                    KitSectionCard(copy("pending")) {
                        VStack(alignment: .leading, spacing: theme.gap) {
                            KitIdentifierText(pending.expected.peerID, color: theme.secondary)
                            KitButton(copy("reconcile"), action: { onAction(.reconcile(pending.operationID)) }, kind: .secondary, size: .compact, enabled: !state.busy, tag: "calls-reconcile")
                        }
                        .padding(theme.gap)
                    }
                }
                if !state.fresh && !state.calls.isEmpty { KitTipBar(copy("stale"), icon: "info", tag: "calls-stale") }
                content
                if let failure = state.failure, !CallsScreen.ownsFailure(state) { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
                if state.mode == .history {
                    KitSectionCard {
                        KitRow(copy("permissions"), action: { onAction(.mode(.permissions)) }, icon: "mic", tag: "calls-permissions-entry")
                    }
                }
            }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
            .scrollDismissesKeyboard(.interactively)
        } }
        .privacySensitive().rfHidesNavigationBar()
    }

    /// The dial page draws its own offline and unavailable states (MOB-K08).
    static func ownsFailure(_ state: CallsState) -> Bool {
        guard case .dial = state.mode else { return false }
        return state.failure == .offline || state.failure == state.audioFailure
    }

    @ViewBuilder private var content: some View {
        switch state.mode {
        case .history:
            KitSearchField(value: Binding(get: { state.query }, set: { onAction(.filter($0)) }), placeholder: copy("filter"), tag: "calls-filter")
            if state.visibleCalls.isEmpty && !state.loading && state.failure == nil {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "phone")
                    Text(copy("empty")).rfFont(.body, weight: .semibold)
                    Text(copy("empty.message")).rfFont(.caption).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, theme.gap)
            } else if !state.visibleCalls.isEmpty {
                KitSectionCard {
                    ForEach(state.visibleCalls) { row in
                        CallHistoryRow(row: row, name: state.names[row.peerID]) { onAction(.mode(.detail(row.id))) }
                            .onAppear { if row.id == state.visibleCalls.last?.id, state.nextCursor != nil { onAction(.loadMore) } }
                    }
                }
            }
        case .dial:
            EmptyView()
        case .detail:
            if let row = state.selected { detail(row) }
        case .permissions:
            KitSectionCard(copy("permissions"), footer: copy("permission.message")) {
                KitKeyValueRow(
                    copy("microphone"),
                    value: copy(state.microphone == .unavailable ? "permissionUnavailable" : state.microphone.rawValue),
                    icon: "mic",
                    hairline: false,
                    tag: "calls-microphone-status"
                )
            }
            KitButton(copy("settings"), action: { onAction(.openSettings) }, kind: .secondary, tag: "calls-permissions-settings")
        }
    }

    private func dialPeerName(for conversation: String) -> String? {
        if let name = state.dialPeerName, !name.isEmpty { return name }
        if let row = state.calls.first(where: { $0.conversationID == conversation }),
           let name = state.names[row.peerID], !name.isEmpty {
            return name
        }
        return nil
    }

    private func dialPeerAvatar(for conversation: String) -> Data? {
        guard let row = state.calls.first(where: { $0.conversationID == conversation }) else { return nil }
        return state.avatars[row.peerID]
    }

    private func detail(_ row: CallRecord) -> some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    if let name = state.names[row.peerID] { Text(untrusted: name).rfFont(.body, weight: .semibold) }
                    KitIdentifierText(row.peerID, color: theme.secondary)
                    Text(copy(row.phase.rawValue)).rfFont(.caption, weight: .semibold).foregroundStyle(theme.secondary)
                }
                .padding(theme.gap)
            }
            KitSectionCard {
                KitKeyValueRow(copy("id"), value: row.id, mono: true, hairline: row.createdAt > 0 || (row.answeredAt ?? 0) > 0 || (row.endedAt ?? 0) > 0 || row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil)
                if row.createdAt > 0 {
                    time("created", row.createdAt, hairline: (row.answeredAt ?? 0) > 0 || (row.endedAt ?? 0) > 0 || row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil)
                }
                if let answered = row.answeredAt, answered > 0 { time("answered", answered, hairline: (row.endedAt ?? 0) > 0 || row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let ended = row.endedAt, ended > 0 { time("endedAt", ended, hairline: row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let duration = row.duration { KitKeyValueRow(copy("duration"), value: FeatureCallsStrings.duration(duration, locale: locale), hairline: row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let reason = row.endReason { KitKeyValueRow(copy("endReason"), value: copy(CallHistoryRow.knownReasons.contains(reason) ? reason : "reasonUnknown"), hairline: row.failureReason != nil || row.peerReason != nil) }
                if let reason = row.failureReason { KitKeyValueRow(copy("localFailure"), value: copy(reason == .unknown ? "reasonUnknown" : reason.rawValue), hairline: row.peerReason != nil) }
                if let reason = row.peerReason { KitKeyValueRow(copy("peerFailure"), value: copy(reason == .unknown ? "reasonUnknown" : reason.rawValue), hairline: false) }
            }
            if !row.conversationID.isEmpty {
                let videoCall = row.videoOffered || row.videoNegotiated
                KitButton(copy("callAgain"), action: {
                    if let onStartCall {
                        onStartCall(row.conversationID, videoCall)
                    } else {
                        onAction(.mode(.dial(row.conversationID)))
                    }
                }, kind: .primary, enabled: !state.busy, tag: "call-history-call-again")
            }
        }
    }

    private func time(_ key: String, _ timestamp: Int64, hairline: Bool = true) -> some View {
        KitKeyValueRow(copy(key), value: Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(.dateTime.year().month().day().hour().minute().locale(locale)), hairline: hairline)
    }
}

/// Dark `RF-Call-Dark` stage used during direct 1-tap dial and dial safety/offline/permission fallbacks.
private struct CallDialStageView: View {
    @Environment(\.locale) private var locale
    let state: CallsState
    let conversation: String
    let peerName: String?
    let peerAvatar: Data?
    let onAction: (CallsAction) -> Void
    let onClose: () -> Void

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    private var isDialing: Bool {
        (state.autoDial || state.busy)
            && state.permissionNeeded == nil
            && state.failure == nil
            && state.pending == nil
            && state.canCall
    }

    private var hasBlockingState: Bool {
        state.permissionNeeded != nil
            || state.failure != nil
            || !state.canCall
            || state.pending != nil
    }

    var body: some View {
        GeometryReader { proxy in
            let compactHeight = proxy.size.height < CallVisualTokens.compactHeightThreshold
            let avatarSize = compactHeight ? CallVisualTokens.compactAvatarSize : CallVisualTokens.avatarSize

            ZStack {
                CallAmbientBackdrop(stage: hasBlockingState ? .failed : .outgoing)

                VStack(spacing: 0) {
                    CallTopChrome(
                        stage: .failed,
                        mediaState: nil,
                        onMinimize: nil,
                        onClose: onClose
                    )

                    Spacer(minLength: 16)

                    VStack(spacing: 16) {
                        ZStack {
                            CallPulseRings(stage: isDialing ? .outgoing : .ended, avatarSize: avatarSize)
                            KitAvatar(
                                String((peerName ?? conversation).prefix(1)),
                                size: avatarSize,
                                kind: .person,
                                imageData: peerAvatar
                            )
                            .overlay {
                                Circle().strokeBorder(CallVisualTokens.avatarRing, lineWidth: 2)
                            }
                            .accessibilityHidden(true)
                        }
                        .frame(width: avatarSize * 1.48, height: avatarSize * 1.48)

                        if state.preferVideo {
                            HStack(spacing: 6) {
                                KitIcon(name: "video", size: 13, tint: CallVisualTokens.inkSecondary)
                                Text(copy("start.video"))
                                    .rfFont(.size(13), weight: .semibold)
                                    .foregroundStyle(CallVisualTokens.inkSecondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(CallVisualTokens.glassBadgeFill, in: Capsule())
                        }

                        VStack(spacing: 6) {
                            Group {
                                if let peerName {
                                    Text(untrusted: peerName)
                                } else {
                                    Text(RFIdentifier.display(conversation))
                                }
                            }
                            .rfFont(.size(compactHeight ? 24 : 28), weight: .semibold)
                            .foregroundStyle(CallVisualTokens.inkPrimary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .accessibilityIdentifier("calls-dial-conversation")

                            if isDialing {
                                Text(copy("stage.outgoing"))
                                    .rfFont(.size(15), weight: .regular)
                                    .foregroundStyle(CallVisualTokens.inkMuted)
                            }
                        }
                    }
                    .padding(.horizontal, 24)

                    Spacer(minLength: 16)

                    VStack(spacing: 12) {
                        if let permission = state.permissionNeeded {
                            CallPermissionNotice(permission: permission, onAction: onAction)
                        }
                        if state.failure == .offline {
                            CallNotice(icon: "wifi-off", title: copy("offline.title"), message: copy("offline.message"), tone: .warning, tag: "calls-offline")
                        } else if !state.canCall {
                            CallNotice(icon: "phone-off", title: copy("unavailable.title"), message: copy("unavailable.message"), tone: .warning, tag: "calls-unavailable")
                        } else if let failure = state.failure {
                            CallNotice(icon: "circle-alert", title: failure.title(locale: locale), message: failure.message(locale: locale), tone: .warning, tag: "calls-dial-failure")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)

                    dialActions
                        .padding(.horizontal, 16)
                        .padding(.bottom, max(24, proxy.safeAreaInsets.bottom + 16))
                }
            }
        }
        .environment(\.rfTheme, .dark)
        .environment(\.colorScheme, .dark)
        .privacySensitive()
        .rfHidesNavigationBar()
    }

    @ViewBuilder
    private var dialActions: some View {
        if isDialing {
            CallGlassControlButton(
                icon: "phone-off",
                caption: copy("cancel"),
                active: false,
                enabled: true,
                destructive: true,
                compact: false,
                buttonSize: CallVisualTokens.voiceButtonSize,
                disabledOpacity: 1.0,
                hint: "",
                tag: "call-cancel-dial",
                action: onClose
            )
        } else if hasBlockingState {
            HStack(spacing: 12) {
                if state.canCall && state.pending == nil {
                    Button {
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
                    .accessibilityIdentifier("calls-dial-retry")
                }

                Button(action: onClose) {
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
                .accessibilityIdentifier("calls-dial-close")
            }
            .frame(maxWidth: 360)
        } else {
            VStack(spacing: 10) {
                if state.preferVideo {
                    dialStartButton(key: "start.video", icon: "video", primary: true, enabled: state.canVideoCall && !state.busy && state.pending == nil, tag: "calls-start-video") {
                        onAction(.startVideo)
                    }
                    dialStartButton(key: "start.voice", icon: "phone", primary: false, enabled: state.canCall && !state.busy && state.pending == nil, tag: "calls-start-voice") {
                        onAction(.start)
                    }
                } else {
                    dialStartButton(key: "start.voice", icon: "phone", primary: true, enabled: state.canCall && !state.busy && state.pending == nil, tag: "calls-start-voice") {
                        onAction(.start)
                    }
                    dialStartButton(key: "start.video", icon: "video", primary: false, enabled: state.canVideoCall && !state.busy && state.pending == nil, tag: "calls-start-video") {
                        onAction(.startVideo)
                    }
                }
                if !state.canVideoCall {
                    Text(copy("video.unavailable"))
                        .rfFont(.caption)
                        .foregroundStyle(CallVisualTokens.inkMuted)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: 340)
        }
    }

    private func dialStartButton(key: String, icon: String, primary: Bool, enabled: Bool, tag: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                KitIcon(name: icon, size: 18, tint: CallVisualTokens.inkPrimary)
                Text(copy(key))
                    .rfFont(.size(15), weight: .semibold)
                    .foregroundStyle(CallVisualTokens.inkPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(primary ? CallVisualTokens.acceptEmerald : CallVisualTokens.glassIdleFill, in: Capsule())
            .overlay {
                if !primary {
                    Capsule().strokeBorder(CallVisualTokens.glassIdleBorder, lineWidth: 1)
                }
            }
        }
        .buttonStyle(CallPressScaleButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : CallVisualTokens.voiceOnlyDisabledOpacity)
        .accessibilityIdentifier(tag)
    }
}

/// One history row: who (name if known, else the identifier), direction, outcome and
/// duration (or the start time for calls that never connected), from the SDK row alone.
struct CallHistoryRow: View {
    static let knownReasons: Set<String> = ["declined", "completed", "cancelled", "missed", "busy", "timeout", "failed", "answered_elsewhere", "identity_change_pending"]
    @Environment(\.locale) private var locale
    let row: CallRecord
    let name: String?
    let open: () -> Void
    private func copy(_ key: String) -> String { FeatureCallsStrings.text("calls." + key, locale: locale) }
    var outcome: String {
        guard row.phase == .ended else { return copy(row.phase.rawValue) }
        guard let reason = row.endReason else { return copy("ended") }
        return copy(Self.knownReasons.contains(reason) ? reason : "reasonUnknown")
    }
    var icon: String {
        if row.phase == .ended, ["missed", "declined", "timeout", "failed", "busy"].contains(row.endReason ?? "") { return "phone-off" }
        if row.videoNegotiated || row.videoOffered { return "video" }
        return row.direction == .incoming ? "phone-incoming" : "phone"
    }
    var body: some View {
        let when: String? = row.duration.map { FeatureCallsStrings.duration($0, locale: locale) }
            ?? (row.createdAt > 0 ? Date(timeIntervalSince1970: TimeInterval(row.createdAt)).formatted(.dateTime.month().day().hour().minute().locale(locale)) : nil)
        let label = name.map { RFUntrustedText.clean($0, kind: .identity) } ?? RFIdentifier.display(row.peerID)
        let detailText: String = if let when {
            FeatureCallsStrings.sentence("calls.row.detail", [.localized(copy(row.direction.rawValue)), .localized(outcome), .localized(when)], locale: locale)
        } else {
            outcome
        }
        KitRow(label, action: open, icon: icon,
               value: detailText, tag: row.id)
    }
}
