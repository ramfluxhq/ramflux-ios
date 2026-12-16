// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI

/// Full-bleed state-aware dark ambient gradient canvas with subtle breathing radial orbs.
struct CallAmbientBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stage: CallStage
    var paused: Bool = false
    @State private var drift = false

    var body: some View {
        let palette = CallVisualTokens.palette(for: stage)
        let animate = !reduceMotion && !paused && stage != .ended && stage != .failed
        GeometryReader { proxy in
            let maxEdge = max(proxy.size.width, proxy.size.height)
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: palette.top, location: 0.0),
                        .init(color: palette.mid, location: 0.45),
                        .init(color: palette.bottom, location: 1.0),
                    ],
                    startPoint: UnitPoint(x: 0.15, y: 0.0),
                    endPoint: UnitPoint(x: 0.85, y: 1.0)
                )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.orbPrimary, palette.orbPrimary.opacity(0)],
                            center: .center,
                            startRadius: 10,
                            endRadius: maxEdge * 0.46
                        )
                    )
                    .frame(width: maxEdge * 0.92, height: maxEdge * 0.92)
                    .offset(
                        x: animate && drift ? proxy.size.width * 0.12 : -proxy.size.width * 0.14,
                        y: animate && drift ? -proxy.size.height * 0.14 : -proxy.size.height * 0.22
                    )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.orbSecondary, palette.orbSecondary.opacity(0)],
                            center: .center,
                            startRadius: 8,
                            endRadius: maxEdge * 0.42
                        )
                    )
                    .frame(width: maxEdge * 0.84, height: maxEdge * 0.84)
                    .offset(
                        x: animate && drift ? -proxy.size.width * 0.14 : proxy.size.width * 0.16,
                        y: animate && drift ? proxy.size.height * 0.20 : proxy.size.height * 0.28
                    )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: stage)
        .onAppear {
            guard !reduceMotion && !paused else { return }
            withAnimation(.easeInOut(duration: 9.0).repeatForever(autoreverses: true)) {
                drift = true
            }
        }
        .onChange(of: paused) { _, isPaused in
            if isPaused || reduceMotion {
                drift = false
            } else {
                withAnimation(.easeInOut(duration: 9.0).repeatForever(autoreverses: true)) {
                    drift = true
                }
            }
        }
    }
}

/// Concentric pulse rings around the hero avatar during ringing or gentle breathing while live.
struct CallPulseRings: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stage: CallStage
    let avatarSize: CGFloat
    var paused: Bool = false

    @State private var pulseA = false
    @State private var pulseB = false
    @State private var liveBreath = false

    private var isRinging: Bool { stage == .outgoing || stage == .incoming || stage == .connecting }
    private var isLiveBreath: Bool { stage == .inCall || stage == .connectionLost }

    var body: some View {
        ZStack {
            if reduceMotion || paused {
                if isRinging || isLiveBreath {
                    Circle()
                        .stroke(Color.white.opacity(0.18), lineWidth: 2)
                        .frame(width: avatarSize + 18, height: avatarSize + 18)
                }
            } else if isRinging {
                Circle()
                    .stroke(Color.white.opacity(pulseA ? 0 : 0.34), lineWidth: 2)
                    .frame(width: avatarSize, height: avatarSize)
                    .scaleEffect(pulseA ? 1.48 : 1.0)

                Circle()
                    .stroke(Color.white.opacity(pulseB ? 0 : 0.30), lineWidth: 2)
                    .frame(width: avatarSize, height: avatarSize)
                    .scaleEffect(pulseB ? 1.48 : 1.0)
            } else if isLiveBreath {
                Circle()
                    .stroke(Color.white.opacity(liveBreath ? 0.08 : 0.22), lineWidth: 1.5)
                    .frame(width: avatarSize + 6, height: avatarSize + 6)
                    .scaleEffect(liveBreath ? 1.15 : 1.0)
            }
        }
        .allowsHitTesting(false)
        .onAppear { syncAnimations() }
        .onChange(of: stage) { _, _ in syncAnimations() }
        .onChange(of: paused) { _, _ in syncAnimations() }
    }

    private func syncAnimations() {
        pulseA = false
        pulseB = false
        liveBreath = false
        guard !reduceMotion && !paused else { return }
        if isRinging {
            withAnimation(.easeOut(duration: 2.2).repeatForever(autoreverses: false)) {
                pulseA = true
            }
            withAnimation(.easeOut(duration: 2.2).repeatForever(autoreverses: false).delay(0.9)) {
                pulseB = true
            }
        } else if isLiveBreath {
            withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                liveBreath = true
            }
        }
    }
}
