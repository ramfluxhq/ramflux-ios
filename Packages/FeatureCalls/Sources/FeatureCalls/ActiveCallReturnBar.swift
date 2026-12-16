// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization

/// Persistent emerald (`#16794F`) return-to-call bar shown at the top of the app while an
/// active call is minimized. Renders strictly for `{.outgoing, .connecting, .inCall, .connectionLost}`.
public struct ActiveCallReturnBar: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dotPulse = false

    public let state: CallsState
    public let onAction: (CallsAction) -> Void
    public let onExpand: () -> Void

    public init(state: CallsState, onAction: @escaping (CallsAction) -> Void, onExpand: @escaping () -> Void) {
        self.state = state
        self.onAction = onAction
        self.onExpand = onExpand
    }

    public static func isEligible(stage: CallStage?) -> Bool {
        guard let stage else { return false }
        return [.outgoing, .connecting, .inCall, .connectionLost].contains(stage)
    }

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    private enum PeerDisplay {
        case untrusted(String)
        case identifier(String)
    }

    private var peerDisplay: PeerDisplay? {
        if let row = state.selected {
            if let name = state.names[row.peerID] {
                let cleaned = RFUntrustedText.clean(name, kind: .identity)
                if !cleaned.isEmpty { return .untrusted(cleaned) }
            }
            return .identifier(row.peerID)
        }
        if let name = state.dialPeerName {
            let cleaned = RFUntrustedText.clean(name, kind: .identity)
            if !cleaned.isEmpty { return .untrusted(cleaned) }
        }
        return nil
    }

    public var body: some View {
        if Self.isEligible(stage: state.stage), let row = state.selected, let stage = state.stage {
            let liveAudio = row.phase == .active && state.media.capabilities?.audio == true
            HStack(spacing: 10) {
                Button(action: onExpand) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.white.opacity(reduceMotion ? 0.9 : (dotPulse ? 0.45 : 0.95)))
                            .frame(width: 8, height: 8)

                        KitIcon(name: "phone", size: 14, tint: CallVisualTokens.inkPrimary)

                        stripLabel(row: row, stage: stage)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: CallVisualTokens.returnBarHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("return-to-call-expand")

                HStack(spacing: 6) {
                    Button {
                        onAction(.control(.mute(!state.muted)))
                    } label: {
                        Circle()
                            .fill(state.muted ? CallVisualTokens.glassActiveFill : Color.white.opacity(0.20))
                            .overlay {
                                KitIcon(
                                    name: state.muted ? "mic-off" : "mic",
                                    size: 15,
                                    tint: state.muted ? CallVisualTokens.glassActiveInk : CallVisualTokens.inkPrimary
                                )
                            }
                            .frame(width: CallVisualTokens.returnBarActionSize, height: CallVisualTokens.returnBarActionSize)
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .frame(minWidth: 40, minHeight: 40)
                    .disabled(!liveAudio)
                    .opacity(liveAudio ? 1.0 : 0.45)
                    .accessibilityLabel(copy(state.muted ? "control.unmute" : "control.mute"))
                    .accessibilityAddTraits(state.muted ? .isSelected : [])
                    .accessibilityIdentifier("return-to-call-mute")

                    Button {
                        onAction(.signal(.hangup, callID: row.id, sequence: row.sequence))
                    } label: {
                        Circle()
                            .fill(CallVisualTokens.destructiveRed)
                            .overlay {
                                KitIcon(name: "phone-off", size: 14, tint: CallVisualTokens.inkPrimary)
                            }
                            .frame(width: CallVisualTokens.returnBarActionSize, height: CallVisualTokens.returnBarActionSize)
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .frame(minWidth: 40, minHeight: 40)
                    .disabled(!state.canHangup)
                    .opacity(state.canHangup ? 1.0 : 0.45)
                    .accessibilityLabel(copy("control.end"))
                    .accessibilityIdentifier("return-to-call-end")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(minHeight: CallVisualTokens.returnBarHeight)
            .background {
                LinearGradient(
                    colors: [CallVisualTokens.returnBarTop, CallVisualTokens.returnBarBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            }
            .foregroundStyle(CallVisualTokens.inkPrimary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("return-to-call-bar")
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    dotPulse = true
                }
            }
        }
    }

    @ViewBuilder
    private func stripLabel(row: CallRecord, stage: CallStage) -> some View {
        if stage == .inCall, let answered = row.answeredAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = max(0, Int64(context.date.timeIntervalSince1970) - answered)
                let elapsed = CallDurationFormatter.elapsed(seconds: seconds, locale: locale)
                stripTextContent(statusOrTime: elapsed)
            }
        } else {
            let statusKey = switch stage {
            case .outgoing: "stage.outgoing"
            case .connecting: "stage.connecting"
            case .connectionLost: "stage.connectionLost"
            default: "stage.inCall"
            }
            stripTextContent(statusOrTime: copy(statusKey))
        }
    }

    @ViewBuilder
    private func stripTextContent(statusOrTime: String) -> some View {
        let returnLabel = FeatureCallsStrings.format("calls.returnBar.time", statusOrTime, locale: locale)
        if let peerDisplay {
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    switch peerDisplay {
                    case .untrusted(let name):
                        Text(untrusted: name)
                    case .identifier(let id):
                        Text(RFIdentifier.display(id))
                    }
                }
                .rfFont(.size(13), weight: .semibold)
                .foregroundStyle(CallVisualTokens.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

                Text(returnLabel)
                    .rfFont(.size(11.5), weight: .medium)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(returnLabel)
                .rfFont(.size(14), weight: .semibold)
                .foregroundStyle(CallVisualTokens.inkPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
