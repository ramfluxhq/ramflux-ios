// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign

/// Top chrome bar for call screens (`52pt` height): Minimize/Close, E2EE capsule, and 4-bar signal strength.
struct CallTopChrome: View {
    @Environment(\.locale) private var locale
    let stage: CallStage
    let mediaState: CallMediaState?
    let onMinimize: (() -> Void)?
    let onClose: (() -> Void)?

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    private var showMinimize: Bool {
        onMinimize != nil && [.outgoing, .connecting, .inCall, .connectionLost].contains(stage)
    }

    private var showClose: Bool {
        onClose != nil && !showMinimize && stage == .failed
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if showMinimize, let onMinimize {
                    Button(action: onMinimize) {
                        Circle()
                            .fill(CallVisualTokens.glassTopFill)
                            .overlay {
                                KitIcon(name: "chevron-down", size: 20, tint: CallVisualTokens.inkPrimary)
                            }
                            .frame(width: CallVisualTokens.topButtonSize, height: CallVisualTokens.topButtonSize)
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(copy("minimize"))
                    .accessibilityIdentifier("call-minimize")
                } else if showClose, let onClose {
                    Button(action: onClose) {
                        Circle()
                            .fill(CallVisualTokens.glassTopFill)
                            .overlay {
                                KitIcon(name: "x", size: 20, tint: CallVisualTokens.inkPrimary)
                            }
                            .frame(width: CallVisualTokens.topButtonSize, height: CallVisualTokens.topButtonSize)
                    }
                    .buttonStyle(CallPressScaleButtonStyle())
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(copy("close"))
                    .accessibilityIdentifier("call-close")
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                KitIcon(name: "lock", size: 12, tint: CallVisualTokens.inkSecondary)
                ViewThatFits(in: .horizontal) {
                    Text(copy("e2ee.pill"))
                        .rfFont(.size(12), weight: .medium)
                        .lineLimit(1)
                    Text(copy("e2ee.compact"))
                        .rfFont(.size(12), weight: .medium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(CallVisualTokens.inkSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(CallVisualTokens.glassPillFill, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("call-e2ee-pill")

            Spacer(minLength: 4)

            CallSignalBarsView(stage: stage, mediaState: mediaState)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: CallVisualTokens.topBarHeight)
    }
}

/// Compact 4-bar signal quality indicator (no verbose connection text on the call stage).
struct CallSignalBarsView: View {
    @Environment(\.locale) private var locale
    let stage: CallStage
    let mediaState: CallMediaState?

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    private var activeBars: Int {
        switch stage {
        case .inCall:
            return mediaState == .reconnecting ? 2 : 4
        case .connecting:
            return 2
        case .connectionLost:
            return 1
        case .outgoing, .incoming, .ended, .failed:
            return 0
        }
    }

    private var barColor: Color {
        switch stage {
        case .connectionLost:
            return CallVisualTokens.destructiveRed
        case .inCall where mediaState == .reconnecting:
            return CallVisualTokens.signalAmber
        case .inCall:
            return CallVisualTokens.inkSecondary
        default:
            return Color.white.opacity(0.65)
        }
    }

    private var accessibilityText: String {
        switch stage {
        case .connectionLost: return copy("signal.reconnecting")
        case .connecting: return copy("signal.connecting")
        default: return copy("signal.good")
        }
    }

    var body: some View {
        if activeBars == 0 {
            Color.clear.frame(width: 24, height: 16)
                .accessibilityHidden(true)
        } else {
            HStack(alignment: .bottom, spacing: 2.5) {
                if stage == .connectionLost {
                    KitIcon(name: "wifi-off", size: 13, tint: CallVisualTokens.destructiveRed)
                        .padding(.trailing, 2)
                }
                ForEach(0..<4, id: \.self) { index in
                    let height = CGFloat(5 + index * 3)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(index < activeBars ? barColor : Color.white.opacity(0.24))
                        .frame(width: 3, height: height)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .accessibilityIdentifier("call-signal-bars")
        }
    }
}

/// Circular translucent frosted-glass button for the TG bottom control dock or compact video capsule.
struct CallGlassControlButton: View {
    let icon: String
    let caption: String
    let active: Bool
    let enabled: Bool
    let destructive: Bool
    let compact: Bool
    let buttonSize: CGFloat
    let disabledOpacity: Double
    let hint: String
    let tag: String
    let action: () -> Void

    private var glyphSize: CGFloat {
        compact ? CallVisualTokens.videoCapsuleGlyphSize : CallVisualTokens.voiceGlyphSize
    }

    private var fillColor: Color {
        if destructive {
            return CallVisualTokens.destructiveRed
        }
        if !enabled {
            return CallVisualTokens.glassDisabledFill
        }
        return active ? CallVisualTokens.glassActiveFill : CallVisualTokens.glassIdleFill
    }

    private var tintColor: Color {
        if destructive {
            return CallVisualTokens.inkPrimary
        }
        if !enabled {
            return CallVisualTokens.glassDisabledInk
        }
        return active ? CallVisualTokens.glassActiveInk : CallVisualTokens.inkPrimary
    }

    var body: some View {
        VStack(spacing: compact ? 0 : 8) {
            Button(action: action) {
                Circle()
                    .fill(fillColor)
                    .overlay {
                        if !destructive && enabled && !active {
                            Circle().strokeBorder(CallVisualTokens.glassIdleBorder, lineWidth: 1)
                        }
                    }
                    .overlay {
                        KitIcon(name: icon, size: glyphSize, tint: tintColor)
                    }
                    .frame(width: buttonSize, height: buttonSize)
            }
            .buttonStyle(CallPressScaleButtonStyle())
            .frame(minWidth: 44, minHeight: 44)
            .disabled(!enabled)
            .opacity(enabled ? 1.0 : disabledOpacity)
            .accessibilityLabel(caption)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityHint(hint)
            .accessibilityIdentifier(tag)

            if !compact {
                Text(caption)
                    .rfFont(.size(12), weight: .medium)
                    .foregroundStyle(enabled ? CallVisualTokens.inkCaption : CallVisualTokens.glassDisabledInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }
}

/// Large circular TG incoming call action button (`68pt` circle).
struct CallIncomingCircleButton: View {
    let icon: String
    let caption: String
    let destructive: Bool
    let enabled: Bool
    let tag: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: action) {
                Circle()
                    .fill(destructive ? CallVisualTokens.destructiveRed : CallVisualTokens.acceptEmerald)
                    .overlay {
                        KitIcon(name: icon, size: CallVisualTokens.incomingGlyphSize, tint: CallVisualTokens.inkPrimary)
                    }
                    .frame(width: CallVisualTokens.incomingButtonSize, height: CallVisualTokens.incomingButtonSize)
                    .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 6)
            }
            .buttonStyle(CallPressScaleButtonStyle())
            .disabled(!enabled)
            .opacity(enabled ? 1.0 : CallVisualTokens.terminalDisabledOpacity)
            .accessibilityLabel(caption)
            .accessibilityIdentifier(tag)

            Text(caption)
                .rfFont(.size(13), weight: .medium)
                .foregroundStyle(enabled ? CallVisualTokens.inkSecondary : CallVisualTokens.glassDisabledInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

/// Sleek dark translucent glass banner for actionable call notices (never unstyled white/light boxes).
struct CallNotice: View {
    let icon: String
    let title: String
    let message: String
    let tone: KitWarningTone
    let tag: String

    var body: some View {
        let danger = tone == .danger
        HStack(alignment: .top, spacing: 12) {
            KitIcon(
                name: icon,
                size: 20,
                tint: danger ? CallVisualTokens.destructiveRed : CallVisualTokens.signalAmber
            )
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .rfFont(.size(15), weight: .semibold)
                    .foregroundStyle(CallVisualTokens.inkPrimary)
                Text(message)
                    .rfFont(.size(13), weight: .regular)
                    .foregroundStyle(CallVisualTokens.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: 420, alignment: .leading)
        .background(
            danger ? CallVisualTokens.noticeDangerFill : CallVisualTokens.noticeAmberFill,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(danger ? CallVisualTokens.noticeDangerBorder : CallVisualTokens.noticeAmberBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(tag)
    }
}

/// MOB-K04: dark-styled permission recovery banner inside the call overlay.
struct CallPermissionNotice: View {
    @Environment(\.locale) private var locale
    let permission: DevicePermission
    let onAction: (CallsAction) -> Void

    private func copy(_ key: String) -> String {
        FeatureCallsStrings.text("calls." + key, locale: locale)
    }

    var body: some View {
        let camera = permission == .camera
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Circle()
                    .fill(CallVisualTokens.glassIdleFill)
                    .overlay {
                        KitIcon(name: camera ? "camera-off" : "mic-off", size: 20, tint: CallVisualTokens.inkPrimary)
                    }
                    .frame(width: 40, height: 40)
                    .accessibilityIdentifier("call-permission-hero")
                VStack(alignment: .leading, spacing: 3) {
                    Text(copy(camera ? "permission.camera.title" : "permission.microphone.title"))
                        .rfFont(.size(15), weight: .semibold)
                        .foregroundStyle(CallVisualTokens.inkPrimary)
                    Text(copy(camera ? "permission.camera.message" : "permission.microphone.message"))
                        .rfFont(.size(13), weight: .regular)
                        .foregroundStyle(CallVisualTokens.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button {
                    onAction(.openSettings)
                } label: {
                    Text(copy("settings"))
                        .rfFont(.size(14), weight: .semibold)
                        .foregroundStyle(CallVisualTokens.glassActiveInk)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 38)
                        .background(CallVisualTokens.glassActiveFill, in: Capsule())
                }
                .buttonStyle(CallPressScaleButtonStyle())
                .accessibilityIdentifier("call-permission-settings")

                Button {
                    onAction(.dismissPermission)
                } label: {
                    Text(copy("permission.notNow"))
                        .rfFont(.size(14), weight: .medium)
                        .foregroundStyle(CallVisualTokens.inkSecondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 38)
                }
                .buttonStyle(CallPressScaleButtonStyle())
                .accessibilityIdentifier("call-permission-dismiss")
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(14)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }
}
