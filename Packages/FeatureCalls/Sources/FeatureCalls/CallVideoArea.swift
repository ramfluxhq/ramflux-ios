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

/// The remote video with the local preview in the trailing corner. When peer video is off,
/// displays the peer avatar and voice state seamlessly while audio continues uninterrupted.
struct CallVideoArea: View {
    @Environment(\.rfTheme) private var theme
    let callID: String
    let local: Bool
    let remote: Bool
    let peerLabel: String
    let peerAvatar: Data?
    let stageText: String
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if remote {
                CallVideoView(slot: .remote, callID: callID)
            } else {
                ZStack {
                    theme.surface
                    VStack(spacing: theme.gap) {
                        KitAvatar(String(peerLabel.prefix(1)), size: KitMetrics.conversation + theme.gap * 2, kind: .person, imageData: peerAvatar)
                        Text(stageText).rfFont(.caption).foregroundStyle(theme.secondary)
                    }
                    .padding(theme.gap)
                }
            }
            if local {
                CallVideoView(slot: .local, callID: callID)
                    .frame(width: KitMetrics.conversation * 1.4, height: KitMetrics.conversation * 2)
                    .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
                    .overlay(RoundedRectangle(cornerRadius: theme.radius_card).strokeBorder(theme.line, lineWidth: 1))
                    .padding(theme.gap)
            }
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
        .accessibilityHidden(true)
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
    final class Coordinator { var detach: (@MainActor () -> Void)? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> CallVideoSurfaceView {
        let view = CallVideoSurfaceView(); view.backgroundColor = .black; view.clipsToBounds = true; attacher.attach(view, slot, callID)
        context.coordinator.detach = { [attacher, slot, callID] in attacher.attach(nil, slot, callID) }
        return view
    }
    func updateUIView(_ view: CallVideoSurfaceView, context: Context) {
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: CallVideoSurfaceView, coordinator: Coordinator) { coordinator.detach?() }
}
#else
struct CallVideoView: View {
    let slot: CallVideoSlot
    let callID: String
    var body: some View { Color.black }
}
#endif
