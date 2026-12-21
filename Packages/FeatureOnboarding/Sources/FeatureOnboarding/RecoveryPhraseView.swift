// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if os(iOS)
import UIKit
import SwiftUI
import CoreText
import AppData
import RFDesign

public struct RecoveryPhraseView: UIViewRepresentable {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public let display: RecoveryDisplay?
    public let slot: SecureRecoverySlot?
    public init(display: RecoveryDisplay) { self.display = display; self.slot = nil }
    public init(slot: SecureRecoverySlot) { self.display = nil; self.slot = slot }
    public func makeUIView(context: Context) -> RecoveryGlyphView { RecoveryGlyphView(display: display, slot: slot) }
    public func updateUIView(_ view: RecoveryGlyphView, context: Context) {
        let fontName = DesignFonts.face(for: theme.font_mono)
        let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: theme.size_body)
        view.present(
            display: display,
            slot: slot,
            label: FeatureOnboardingStrings.text("onboarding.phrase.accessibility", locale: locale),
            ink: UIColor(theme.text),
            secondaryInk: UIColor(theme.secondary),
            cellFill: UIColor(theme.surface),
            cellBorder: UIColor(theme.line),
            fontName: fontName,
            pointSize: size
        )
    }
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: RecoveryGlyphView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fontName = DesignFonts.face(for: theme.font_mono)
        let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: theme.size_body)
        let metrics = RecoveryGlyphView.layoutMetrics(width: width, fontName: fontName, pointSize: size)
        return CGSize(width: width, height: metrics.totalHeight)
    }
    public static func dismantleUIView(_ view: RecoveryGlyphView, coordinator: ()) {
        view.display = nil
        view.snapshotSlot = nil
        view.accessibilityValue = nil
        view.setNeedsDisplay()
    }
}

/// SwiftUI wrapper for drawing a single shuffled word chip directly from `SecureRecoverySlot`.
public struct WordChipGlyphView: UIViewRepresentable {
    @Environment(\.rfTheme) private var theme
    public let slot: SecureRecoverySlot
    public let chipIndex: Int
    public let dimmed: Bool
    public init(slot: SecureRecoverySlot, chipIndex: Int, dimmed: Bool = false) {
        self.slot = slot
        self.chipIndex = chipIndex
        self.dimmed = dimmed
    }
    public func makeUIView(context: Context) -> WordChipGlyphUIView { WordChipGlyphUIView() }
    public func updateUIView(_ view: WordChipGlyphUIView, context: Context) {
        let fontName = DesignFonts.face(for: theme.font_mono)
        let size = UIFontMetrics(forTextStyle: .callout).scaledValue(for: theme.size_body)
        view.configure(
            slot: slot,
            chipIndex: chipIndex,
            ink: UIColor(dimmed ? theme.secondary : theme.text),
            fontName: fontName,
            pointSize: size
        )
    }
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: WordChipGlyphUIView, context: Context) -> CGSize? {
        let width = proposal.width ?? 96
        let size = UIFontMetrics(forTextStyle: .callout).scaledValue(for: theme.size_body)
        return CGSize(width: width, height: max(24, ceil(size * 1.45)))
    }
    public static func dismantleUIView(_ view: WordChipGlyphUIView, coordinator: ()) {
        view.slot = nil
        view.setNeedsDisplay()
    }
}
#endif
