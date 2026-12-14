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
    public init(state: CallsState, onAction: @escaping (CallsAction) -> Void) { self.state = state; self.onAction = onAction }
    private func copy(_ key: String) -> String { FeatureCallsStrings.text("calls." + key, locale: locale) }
    public var body: some View {
        if case .detail = state.mode, let row = state.selected {
            CallSessionScreen(state: state, row: row, onAction: onAction) { detail(row) }
        } else { regularBody }
    }
    private var regularBody: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(copy("title"), onBack: { dismiss() }, actionLabel: state.mode == .history ? nil : copy("history"), onAction: state.mode == .history ? nil : { onAction(.mode(.history)) }, actions: [KitHeaderAction(icon: "refresh-cw", label: copy("refresh"), action: { onAction(.refresh) })], tag: "calls-header")
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
                if state.loading && state.calls.isEmpty && state.selected == nil {
                    RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                }
                if state.busy, case .dial = state.mode {
                    EmptyView()
                } else if state.busy {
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
        case .dial(let conversation): dial(conversation)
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
    /// MOB-K01 entry: start a call from a direct conversation, or say honestly why not.
    @ViewBuilder private func dial(_ conversation: String) -> some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            KitSectionCard(copy("conversation")) {
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    if let peerName = dialPeerName(for: conversation) {
                        Text(untrusted: peerName).rfFont(.body, weight: .semibold).accessibilityIdentifier("calls-dial-conversation")
                    } else {
                        KitIdentifierText(conversation, tag: "calls-dial-conversation")
                    }
                }
                .padding(theme.gap)
            }
            if state.failure == .offline {
                CallNotice(icon: "wifi-off", title: copy("offline.title"), message: copy("offline.message"), tone: .warning, tag: "calls-offline")
            } else if !state.canCall {
                CallNotice(icon: "phone-off", title: copy("unavailable.title"), message: copy("unavailable.message"), tone: .warning, tag: "calls-unavailable")
            }
            if let permission = state.permissionNeeded { CallPermissionNotice(permission: permission, onAction: onAction) }
            if state.preferVideo {
                KitButton(copy("start.video"), action: { onAction(.startVideo) }, kind: .primary, enabled: state.canVideoCall && !state.busy && state.pending == nil, loading: state.busy, tag: "calls-start-video")
                KitButton(copy("start.voice"), action: { onAction(.start) }, kind: .secondary, enabled: state.canCall && !state.busy && state.pending == nil, loading: state.busy, tag: "calls-start-voice")
            } else {
                KitButton(copy("start.voice"), action: { onAction(.start) }, kind: .primary, enabled: state.canCall && !state.busy && state.pending == nil, loading: state.busy, tag: "calls-start-voice")
                KitButton(copy("start.video"), action: { onAction(.startVideo) }, kind: .secondary, enabled: state.canVideoCall && !state.busy && state.pending == nil, loading: state.busy, tag: "calls-start-video")
            }
            if !state.canVideoCall {
                Text(copy("video.unavailable")).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap)
            }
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
                KitKeyValueRow(copy("id"), value: row.id, mono: true)
                time("created", row.createdAt, hairline: row.answeredAt != nil || row.endedAt != nil || row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil)
                if let answered = row.answeredAt { time("answered", answered, hairline: row.endedAt != nil || row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let ended = row.endedAt { time("endedAt", ended, hairline: row.duration != nil || row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let duration = row.duration { KitKeyValueRow(copy("duration"), value: FeatureCallsStrings.duration(duration, locale: locale), hairline: row.endReason != nil || row.failureReason != nil || row.peerReason != nil) }
                if let reason = row.endReason { KitKeyValueRow(copy("endReason"), value: copy(CallHistoryRow.knownReasons.contains(reason) ? reason : "reasonUnknown"), hairline: row.failureReason != nil || row.peerReason != nil) }
                if let reason = row.failureReason { KitKeyValueRow(copy("localFailure"), value: copy(reason == .unknown ? "reasonUnknown" : reason.rawValue), hairline: row.peerReason != nil) }
                if let reason = row.peerReason { KitKeyValueRow(copy("peerFailure"), value: copy(reason == .unknown ? "reasonUnknown" : reason.rawValue), hairline: false) }
            }
        }
    }
    private func time(_ key: String, _ timestamp: Int64, hairline: Bool = true) -> some View {
        KitKeyValueRow(copy(key), value: Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(.dateTime.year().month().day().hour().minute().locale(locale)), hairline: hairline)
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
        let when = row.duration.map { FeatureCallsStrings.duration($0, locale: locale) }
            ?? Date(timeIntervalSince1970: TimeInterval(row.createdAt)).formatted(.dateTime.month().day().hour().minute().locale(locale))
        let label = name.map { RFUntrustedText.clean($0, kind: .identity) } ?? RFIdentifier.display(row.peerID)
        KitRow(label, action: open, icon: icon,
               value: FeatureCallsStrings.sentence("calls.row.detail", [.localized(copy(row.direction.rawValue)), .localized(outcome), .localized(when)], locale: locale), tag: row.id)
    }
}
