// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI

/// Local RF-Call-Dark palette and layout geometry for 1:1 Voice & Video calls.
/// Kept inside FeatureCalls so generated SHA256-pinned RFTokens stay untouched.
enum CallVisualTokens {
    struct Palette: Sendable {
        let top: Color
        let mid: Color
        let bottom: Color
        let orbPrimary: Color
        let orbSecondary: Color
    }

    static func palette(for stage: CallStage) -> Palette {
        switch stage {
        case .outgoing, .incoming:
            return Palette(
                top: rgb(14, 22, 41),
                mid: rgb(28, 37, 71),
                bottom: rgb(11, 19, 32),
                orbPrimary: rgb(42, 59, 122, alpha: 0.28),
                orbSecondary: rgb(62, 86, 176, alpha: 0.16)
            )
        case .connecting:
            return Palette(
                top: rgb(11, 26, 34),
                mid: rgb(19, 58, 70),
                bottom: rgb(8, 18, 24),
                orbPrimary: rgb(30, 107, 123, alpha: 0.28),
                orbSecondary: rgb(46, 148, 166, alpha: 0.15)
            )
        case .inCall:
            return Palette(
                top: rgb(10, 24, 22),
                mid: rgb(18, 53, 43),
                bottom: rgb(7, 17, 15),
                orbPrimary: rgb(27, 107, 79, alpha: 0.30),
                orbSecondary: rgb(34, 140, 104, alpha: 0.16)
            )
        case .connectionLost:
            return Palette(
                top: rgb(28, 21, 16),
                mid: rgb(58, 36, 22),
                bottom: rgb(17, 13, 11),
                orbPrimary: rgb(178, 94, 9, alpha: 0.24),
                orbSecondary: rgb(214, 128, 24, alpha: 0.14)
            )
        case .ended, .failed:
            return Palette(
                top: rgb(18, 20, 26),
                mid: rgb(28, 32, 41),
                bottom: rgb(9, 11, 14),
                orbPrimary: rgb(38, 43, 54, alpha: 0.22),
                orbSecondary: rgb(52, 58, 72, alpha: 0.12)
            )
        }
    }

    static let glassIdleFill = Color.white.opacity(0.16)
    static let glassIdleBorder = Color.white.opacity(0.14)
    static let glassPressedFill = Color.white.opacity(0.26)
    static let glassTopFill = Color.white.opacity(0.14)
    static let glassPillFill = Color.white.opacity(0.10)
    static let glassBadgeFill = Color.white.opacity(0.12)
    static let glassActiveFill = Color.white
    static let glassActiveInk = rgb(15, 17, 21)
    static let glassDisabledFill = Color.white.opacity(0.08)
    static let glassDisabledInk = Color.white.opacity(0.36)
    static let voiceOnlyDisabledOpacity: Double = 0.38
    static let terminalDisabledOpacity: Double = 0.35

    static let capsuleDarkSurface = rgb(15, 17, 22, alpha: 0.72)
    static let capsuleBorder = Color.white.opacity(0.15)
    static let scrimTop = Color.black.opacity(0.58)
    static let scrimBottom = Color.black.opacity(0.68)

    static let destructiveRed = rgb(229, 57, 53)
    static let destructiveRedPressed = rgb(198, 40, 40)
    static let acceptEmerald = rgb(34, 181, 96)
    static let acceptEmeraldPressed = rgb(27, 152, 79)

    static let returnBarTop = rgb(24, 133, 87)
    static let returnBarBottom = rgb(20, 110, 71)
    static let signalAmber = rgb(245, 176, 65)

    static let noticeAmberFill = rgb(178, 94, 9, alpha: 0.24)
    static let noticeAmberBorder = rgb(255, 190, 92, alpha: 0.40)
    static let noticeDangerFill = rgb(229, 57, 53, alpha: 0.22)
    static let noticeDangerBorder = rgb(255, 118, 114, alpha: 0.42)

    static let inkPrimary = Color.white
    static let inkSecondary = Color.white.opacity(0.88)
    static let inkMuted = Color.white.opacity(0.78)
    static let inkCaption = Color.white.opacity(0.84)
    static let avatarRing = Color.white.opacity(0.20)
    static let pipBorder = Color.white.opacity(0.22)
    static let pipShadow = Color.black.opacity(0.45)
    static let remoteOffCanvas = rgb(8, 10, 14)

    static let topBarHeight: CGFloat = 52
    static let topButtonSize: CGFloat = 40
    static let topScrimHeight: CGFloat = 140
    static let bottomScrimHeight: CGFloat = 180

    static let avatarSize: CGFloat = 132
    static let compactAvatarSize: CGFloat = 104
    static let remoteOffAvatarSize: CGFloat = 120
    static let compactHeightThreshold: CGFloat = 680

    static let voiceButtonSize: CGFloat = 60
    static let compactVoiceButtonSize: CGFloat = 54
    static let incomingButtonSize: CGFloat = 68
    static let incomingButtonSpacing: CGFloat = 64
    static let voiceGlyphSize: CGFloat = 24
    static let incomingGlyphSize: CGFloat = 26

    static let videoCapsuleHeight: CGFloat = 68
    static let videoCapsuleRadius: CGFloat = 34
    static let videoCapsuleButtonSize: CGFloat = 48
    static let videoCapsuleGlyphSize: CGFloat = 21

    static let pipPhoneSize = CGSize(width: 104, height: 148)
    static let pipTabletSize = CGSize(width: 132, height: 184)
    static let pipCornerRadius: CGFloat = 18
    static let pipEdgeInset: CGFloat = 16

    static let returnBarHeight: CGFloat = 40
    static let returnBarActionSize: CGFloat = 30

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, alpha: Double = 1.0) -> Color {
        Color(.sRGB, red: r / 255.0, green: g / 255.0, blue: b / 255.0, opacity: alpha)
    }
}
