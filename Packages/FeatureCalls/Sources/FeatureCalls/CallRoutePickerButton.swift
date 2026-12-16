// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
#if os(iOS)
import AVFAudio
import AVKit
import UIKit
#endif

/// Speaker / external audio route control. When Bluetooth, wired headphones, or AirPlay are
/// available on iOS, overlays a native `AVRoutePickerView` over the TG frosted circle so
/// tapping opens the system output sheet; otherwise toggles Speaker <-> Earpiece directly.
struct CallRoutePickerButton: View {
    @Environment(\.locale) private var locale
    let route: CallAudioRoute
    let enabled: Bool
    let compact: Bool
    let compactSize: CGFloat
    let caption: String?
    let onSelectRoute: (CallAudioRoute) -> Void
    let onInteraction: () -> Void

    private var isHighlighted: Bool {
        route == .speaker || route == .bluetooth || route == .wired
    }

    private var circleSize: CGFloat {
        compact ? CallVisualTokens.videoCapsuleButtonSize : compactSize
    }

    private var glyphSize: CGFloat {
        compact ? CallVisualTokens.videoCapsuleGlyphSize : CallVisualTokens.voiceGlyphSize
    }

    private var iconName: String {
        switch route {
        case .speaker: "volume-2"
        case .bluetooth: "waves"
        case .wired: "plug"
        case .receiver: "volume-2"
        }
    }

    private var routeLabel: String {
        switch route {
        case .speaker: FeatureCallsStrings.text("calls.control.speaker", locale: locale)
        case .bluetooth: FeatureCallsStrings.text("calls.route.bluetooth", locale: locale)
        case .wired: FeatureCallsStrings.text("calls.route.headphones", locale: locale)
        case .receiver: FeatureCallsStrings.text("calls.control.speaker", locale: locale)
        }
    }

    private var externalRoutesAvailable: Bool {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let externalInputs = session.availableInputs?.contains { port in
            port.portType == .bluetoothHFP || port.portType == .headsetMic || port.portType == .usbAudio
        } ?? false
        let externalOutputs = session.currentRoute.outputs.contains { port in
            port.portType != .builtInReceiver && port.portType != .builtInSpeaker
        }
        return externalInputs || externalOutputs || route == .bluetooth || route == .wired
        #else
        return route == .bluetooth || route == .wired
        #endif
    }

    var body: some View {
        let toggleAction = {
            onInteraction()
            onSelectRoute(route == .speaker ? .receiver : .speaker)
        }
        VStack(spacing: compact ? 0 : 8) {
            ZStack {
                Button(action: toggleAction) {
                    Circle()
                        .fill(
                            !enabled
                                ? CallVisualTokens.glassDisabledFill
                                : (isHighlighted ? CallVisualTokens.glassActiveFill : CallVisualTokens.glassIdleFill)
                        )
                        .overlay {
                            if enabled && !isHighlighted {
                                Circle().strokeBorder(CallVisualTokens.glassIdleBorder, lineWidth: 1)
                            }
                        }
                        .overlay {
                            KitIcon(
                                name: iconName,
                                size: glyphSize,
                                tint: !enabled
                                    ? CallVisualTokens.glassDisabledInk
                                    : (isHighlighted ? CallVisualTokens.glassActiveInk : CallVisualTokens.inkPrimary)
                            )
                        }
                        .frame(width: circleSize, height: circleSize)
                }
                .buttonStyle(CallPressScaleButtonStyle())
                .disabled(!enabled)
                .accessibilityLabel(routeLabel)
                .accessibilityAddTraits(isHighlighted ? .isSelected : [])
                .accessibilityIdentifier("call-route")

                #if os(iOS)
                if enabled && externalRoutesAvailable {
                    NativeAudioRoutePickerOverlay(onTap: onInteraction)
                        .frame(width: circleSize, height: circleSize)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                }
                #endif
            }
            .frame(minWidth: 44, minHeight: 44)

            if !compact {
                Text(caption ?? routeLabel)
                    .rfFont(.size(12), weight: .medium)
                    .foregroundStyle(enabled ? CallVisualTokens.inkCaption : CallVisualTokens.glassDisabledInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }
}

struct CallPressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

#if os(iOS)
private struct NativeAudioRoutePickerOverlay: UIViewRepresentable {
    let onTap: () -> Void

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        let onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            onTap()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.backgroundColor = .clear
        picker.alpha = 0.02
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = false
        uiView.tintColor = .clear
        uiView.activeTintColor = .clear
    }
}
#endif
