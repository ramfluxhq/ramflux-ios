// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign

/// Hands a video view to the engine for a slot; set by `CallsHost` from the repository.
struct CallVideoAttacher: Sendable {
    let attach: @MainActor @Sendable ((any CallVideoSurface)?, CallVideoSlot, String) -> Void
    static let none = CallVideoAttacher { _, _, _ in }
}
extension EnvironmentValues { @Entry var callVideoAttacher = CallVideoAttacher.none }

/// Corners the draggable local camera PiP snaps to.
enum CallPiPCorner: CaseIterable, Equatable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
}

/// Draggable, 4-corner-snapping local camera preview that automatically avoids the top bar and
/// bottom floating video HUD capsule.
struct LocalPiPView: View {
    @Environment(\.locale) private var locale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let callID: String
    let hudVisible: Bool
    let canSwitchCamera: Bool
    let onSwitchCamera: () -> Void
    let onInteraction: () -> Void

    @State private var corner: CallPiPCorner = .topTrailing
    @State private var dragOffset: CGSize = .zero

    private var pipSize: CGSize {
        horizontalSizeClass == .regular ? CallVisualTokens.pipTabletSize : CallVisualTokens.pipPhoneSize
    }

    var body: some View {
        GeometryReader { proxy in
            let size = pipSize
            let topY: CGFloat = hudVisible ? (CallVisualTokens.topBarHeight + 56) : 16
            let bottomClearance: CGFloat = hudVisible ? (CallVisualTokens.videoCapsuleHeight + 28) : 16
            let bottomY = max(topY, proxy.size.height - bottomClearance - size.height)
            let leadingX = CallVisualTokens.pipEdgeInset
            let trailingX = max(leadingX, proxy.size.width - CallVisualTokens.pipEdgeInset - size.width)

            let origin = cornerOrigin(
                corner: corner,
                leadingX: leadingX,
                trailingX: trailingX,
                topY: topY,
                bottomY: bottomY
            )
            let center = CGPoint(
                x: origin.x + size.width / 2 + dragOffset.width,
                y: origin.y + size.height / 2 + dragOffset.height
            )

            CallVideoView(slot: .local, callID: callID)
                .frame(width: size.width, height: size.height)
                .background(CallVisualTokens.remoteOffCanvas)
                .clipShape(RoundedRectangle(cornerRadius: CallVisualTokens.pipCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: CallVisualTokens.pipCornerRadius, style: .continuous)
                        .strokeBorder(CallVisualTokens.pipBorder, lineWidth: 1)
                }
                .shadow(color: CallVisualTokens.pipShadow, radius: 10, x: 0, y: 8)
                .position(center)
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            dragOffset = value.translation
                            onInteraction()
                        }
                        .onEnded { value in
                            let predicted = CGPoint(
                                x: origin.x + value.predictedEndTranslation.width,
                                y: origin.y + value.predictedEndTranslation.height
                            )
                            let target = nearestCorner(
                                to: predicted,
                                leadingX: leadingX,
                                trailingX: trailingX,
                                topY: topY,
                                bottomY: bottomY
                            )
                            onInteraction()
                            withAnimation(reduceMotion ? .none : .spring(response: 0.34, dampingFraction: 0.82)) {
                                corner = target
                                dragOffset = .zero
                            }
                        }
                )
                .animation(reduceMotion ? .none : .spring(response: 0.34, dampingFraction: 0.82), value: hudVisible)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(FeatureCallsStrings.text("calls.pip.label", locale: locale))
                .accessibilityAction(named: FeatureCallsStrings.text("calls.control.switchCamera", locale: locale)) {
                    if canSwitchCamera {
                        onInteraction()
                        onSwitchCamera()
                    }
                }
                .accessibilityIdentifier("call-local-pip")
        }
    }

    private func cornerOrigin(
        corner: CallPiPCorner,
        leadingX: CGFloat,
        trailingX: CGFloat,
        topY: CGFloat,
        bottomY: CGFloat
    ) -> CGPoint {
        switch corner {
        case .topLeading: CGPoint(x: leadingX, y: topY)
        case .topTrailing: CGPoint(x: trailingX, y: topY)
        case .bottomLeading: CGPoint(x: leadingX, y: bottomY)
        case .bottomTrailing: CGPoint(x: trailingX, y: bottomY)
        }
    }

    private func nearestCorner(
        to point: CGPoint,
        leadingX: CGFloat,
        trailingX: CGFloat,
        topY: CGFloat,
        bottomY: CGFloat
    ) -> CallPiPCorner {
        var best = CallPiPCorner.topTrailing
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for candidate in CallPiPCorner.allCases {
            let anchor = cornerOrigin(
                corner: candidate,
                leadingX: leadingX,
                trailingX: trailingX,
                topY: topY,
                bottomY: bottomY
            )
            let dx = point.x - anchor.x
            let dy = point.y - anchor.y
            let dist = dx * dx + dy * dy
            if dist < bestDistance {
                bestDistance = dist
                best = candidate
            }
        }
        return best
    }
}

#if os(iOS)
import UIKit
import QuartzCore

final class CallVideoSurfaceView: UIView, CallVideoSurface {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let sublayers = layer.sublayers, !sublayers.isEmpty else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in sublayers {
            let transform = sublayer.affineTransform()
            // Swap width and height when rotated by 90 or 270 degrees (|b| > |a|).
            let isQuarterTurn = abs(transform.b) > abs(transform.a)
            let size = isQuarterTurn
                ? CGSize(width: bounds.height, height: bounds.width)
                : bounds.size
            sublayer.bounds = CGRect(origin: .zero, size: size)
            sublayer.position = center
        }
        CATransaction.commit()
    }
}

struct CallVideoView: UIViewRepresentable {
    @Environment(\.callVideoAttacher) private var attacher
    let slot: CallVideoSlot
    let callID: String

    final class Coordinator {
        var attachedCallID: String?
        var detach: (@MainActor () -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CallVideoSurfaceView {
        let view = CallVideoSurfaceView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        attacher.attach(view, slot, callID)
        context.coordinator.attachedCallID = callID
        context.coordinator.detach = { [attacher, slot, callID] in attacher.attach(nil, slot, callID) }
        return view
    }

    func updateUIView(_ view: CallVideoSurfaceView, context: Context) {
        if context.coordinator.attachedCallID != callID {
            context.coordinator.detach?()
            attacher.attach(view, slot, callID)
            context.coordinator.attachedCallID = callID
            context.coordinator.detach = { [attacher, slot, callID] in attacher.attach(nil, slot, callID) }
        }
        view.setNeedsLayout()
    }

    static func dismantleUIView(_ view: CallVideoSurfaceView, coordinator: Coordinator) {
        coordinator.detach?()
        coordinator.attachedCallID = nil
    }
}
#else
struct CallVideoView: View {
    let slot: CallVideoSlot
    let callID: String
    var body: some View { Color.black }
}
#endif
