// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if os(iOS)
import UIKit
import SwiftUI
import CoreText
import AppData
import RFDesign

/// Draws the 24 recovery words directly from `RecoveryDisplay` byte buffers via CoreText
/// into an imToken-style 2-column × 12-row numbered (`01`..`24`) card grid.
/// Zero immutable Swift `String` values are persisted or logged.
@MainActor public final class RecoveryGlyphView: UIView {
    var ink = UIColor(RFTheme.light.text)
    var secondaryInk = UIColor(RFTheme.light.secondary)
    var cellFill = UIColor(RFTheme.light.surface)
    var cellBorder = UIColor(RFTheme.light.line)
    var display: RecoveryDisplay?
    var snapshotSlot: SecureRecoverySlot?
    private(set) var pointSize: CGFloat = 17
    private(set) var fontName = ""

    static let columnGap: CGFloat = 8
    static let rowGap: CGFloat = 8
    static let cellCornerRadius: CGFloat = 10

    func present(display: RecoveryDisplay?, slot: SecureRecoverySlot? = nil, label: String, ink: UIColor, secondaryInk: UIColor, cellFill: UIColor, cellBorder: UIColor, fontName: String, pointSize: CGFloat) {
        self.display = display
        self.snapshotSlot = slot
        accessibilityLabel = label
        self.ink = ink
        self.secondaryInk = secondaryInk
        self.cellFill = cellFill
        self.cellBorder = cellBorder
        self.fontName = fontName
        self.pointSize = pointSize
        invalidateIntrinsicContentSize()
        setNeedsDisplay()
        #if DEBUG
        if let display {
            exposeForRealRun(display)
        } else if let slot {
            exposeForRealRun(slot)
        } else {
            accessibilityValue = nil
        }
        #endif
    }

    static func layoutMetrics(width: CGFloat, fontName: String, pointSize: CGFloat) -> (columns: Int, rows: Int, cellHeight: CGFloat, totalHeight: CGFloat) {
        let columns = width >= pointSize * 16 ? 2 : 1
        let rows = 24 / columns
        let font = CTFontCreateWithName(fontName as CFString, pointSize, nil)
        let textHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let cellHeight = max(44, ceil(textHeight + 18))
        let totalHeight = CGFloat(rows) * cellHeight + CGFloat(max(rows - 1, 0)) * rowGap
        return (columns, rows, cellHeight, totalHeight)
    }

    #if DEBUG
    /// Debug builds launched by the real-run suite (launch argument `-RFRealRunPhraseAccess YES`) expose
    /// the words as this element's accessibility value, so the suite reads them deterministically instead
    /// of by text recognition. Release builds never compile this, and without the argument nothing is exposed.
    private func exposeForRealRun(_ display: RecoveryDisplay) {
        guard UserDefaults.standard.bool(forKey: "RFRealRunPhraseAccess") else { accessibilityValue = nil; return }
        var bytes = [UInt8]()
        display.withDrawingBytes { bytes = Array($0) }
        accessibilityValue = String(decoding: bytes, as: UTF8.self)
        bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    }
    private func exposeForRealRun(_ slot: SecureRecoverySlot) {
        guard UserDefaults.standard.bool(forKey: "RFRealRunPhraseAccess") else { accessibilityValue = nil; return }
        var bytes = [UInt8]()
        slot.withVolatilePhraseBytes { bytes = Array($0) }
        accessibilityValue = bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
        bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    }
    #endif

    init(display: RecoveryDisplay? = nil, slot: SecureRecoverySlot? = nil) {
        self.display = display
        self.snapshotSlot = slot
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = true
    }

    public required init?(coder: NSCoder) { return nil }

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let metrics = Self.layoutMetrics(width: bounds.width, fontName: fontName, pointSize: pointSize)
        let cellWidth = (bounds.width - CGFloat(metrics.columns - 1) * Self.columnGap) / CGFloat(metrics.columns)
        let wordFont = CTFontCreateWithName(fontName as CFString, pointSize, nil)
        let indexSize = max(11, pointSize * 0.78)
        let indexFont = CTFontCreateWithName(fontName as CFString, indexSize, nil)
        let wordAscent = CTFontGetAscent(wordFont)
        let wordDescent = CTFontGetDescent(wordFont)
        let indexAscent = CTFontGetAscent(indexFont)
        let indexDescent = CTFontGetDescent(indexFont)

        // Draw the 24 crisp rounded cell backgrounds and hairline borders in UIKit coordinates first.
        for wordIndex in 0..<24 {
            let col = wordIndex % metrics.columns
            let row = wordIndex / metrics.columns
            let cellRect = CGRect(
                x: CGFloat(col) * (cellWidth + Self.columnGap),
                y: CGFloat(row) * (metrics.cellHeight + Self.rowGap),
                width: cellWidth,
                height: metrics.cellHeight
            )
            let path = UIBezierPath(roundedRect: cellRect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Self.cellCornerRadius)
            context.saveGState()
            context.setFillColor(cellFill.cgColor)
            context.addPath(path.cgPath)
            context.fillPath()
            context.setStrokeColor(cellBorder.cgColor)
            context.setLineWidth(1.0)
            context.addPath(path.cgPath)
            context.strokePath()
            context.restoreGState()
        }

        // Flip to CoreText coordinate space to draw tabular index digits (`01`..`24`) and raw word bytes.
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)

        // Draw 01..24 tabular index badges.
        var zeroChar = UniChar(0x30), zeroGlyph = CGGlyph(0), zeroAdvance = CGSize.zero
        _ = CTFontGetGlyphsForCharacters(indexFont, &zeroChar, &zeroGlyph, 1)
        _ = CTFontGetAdvancesForGlyphs(indexFont, .horizontal, &zeroGlyph, &zeroAdvance, 1)
        let indexSlotWidth = ceil(zeroAdvance.width * 2 + 10)
        let innerPadX: CGFloat = 10

        context.setFillColor(secondaryInk.cgColor)
        for wordIndex in 0..<24 {
            let col = wordIndex % metrics.columns
            let row = wordIndex / metrics.columns
            let cellX = CGFloat(col) * (cellWidth + Self.columnGap)
            let cellTopFromBottom = bounds.height - CGFloat(row) * (metrics.cellHeight + Self.rowGap)
            let baselineY = cellTopFromBottom - (metrics.cellHeight + indexAscent - indexDescent) / 2
            let number = wordIndex + 1
            var digits: [UniChar] = [UniChar(0x30 + number / 10), UniChar(0x30 + number % 10)]
            var glyphs: [CGGlyph] = [0, 0]
            _ = CTFontGetGlyphsForCharacters(indexFont, &digits, &glyphs, 2)
            var advanceX: CGFloat = 0
            for idx in 0..<2 {
                var pt = CGPoint(x: cellX + innerPadX + advanceX, y: baselineY)
                var g = glyphs[idx]
                CTFontDrawGlyphs(indexFont, &g, &pt, 1, context)
                var adv = CGSize.zero
                _ = CTFontGetAdvancesForGlyphs(indexFont, .horizontal, &g, &adv, 1)
                advanceX += adv.width
            }
        }

        // Draw the 24 recovery words strictly from the borrowed byte buffer.
        context.setFillColor(ink.cgColor)
        let viewHeight = bounds.height
        let drawWords: (UnsafeRawBufferPointer) -> Void = { raw in
            var advanceX: CGFloat = 0
            var wordIndex = 0
            for byte in raw {
                if byte == 32 {
                    wordIndex += 1
                    advanceX = 0
                    continue
                }
                guard wordIndex < 24 else { break }
                let col = wordIndex % metrics.columns
                let row = wordIndex / metrics.columns
                let cellX = CGFloat(col) * (cellWidth + Self.columnGap)
                let cellTopFromBottom = viewHeight - CGFloat(row) * (metrics.cellHeight + Self.rowGap)
                let baselineY = cellTopFromBottom - (metrics.cellHeight + wordAscent - wordDescent) / 2
                var character = UniChar(byte), glyph = CGGlyph(0)
                _ = CTFontGetGlyphsForCharacters(wordFont, &character, &glyph, 1)
                var point = CGPoint(x: cellX + innerPadX + indexSlotWidth + advanceX, y: baselineY)
                CTFontDrawGlyphs(wordFont, &glyph, &point, 1, context)
                var advance = CGSize.zero
                _ = CTFontGetAdvancesForGlyphs(wordFont, .horizontal, &glyph, &advance, 1)
                advanceX += advance.width
            }
        }
        if let display {
            display.withDrawingBytes(drawWords)
        } else {
            snapshotSlot?.withVolatilePhraseBytes(drawWords)
        }
    }
}

/// Renders a single candidate word chip directly from `SecureRecoverySlot`'s volatile byte buffer
/// via CoreText so word strings never enter `OnboardingState`.
@MainActor public final class WordChipGlyphUIView: UIView {
    var slot: SecureRecoverySlot?
    var chipIndex: Int = 0
    var ink = UIColor(RFTheme.light.text)
    var fontName = ""
    var pointSize: CGFloat = 15

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    public required init?(coder: NSCoder) { return nil }

    func configure(slot: SecureRecoverySlot?, chipIndex: Int, ink: UIColor, fontName: String, pointSize: CGFloat) {
        self.slot = slot
        self.chipIndex = chipIndex
        self.ink = ink
        self.fontName = fontName
        self.pointSize = pointSize
        invalidateIntrinsicContentSize()
        setNeedsDisplay()
    }

    public override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let slot else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        let font = CTFontCreateWithName(fontName as CFString, pointSize, nil)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let baselineY = (bounds.height - ascent + descent) / 2
        context.setFillColor(ink.cgColor)
        slot.withChipWordBytes(at: chipIndex) { raw in
            var totalWidth: CGFloat = 0
            for byte in raw {
                var ch = UniChar(byte), g = CGGlyph(0), adv = CGSize.zero
                _ = CTFontGetGlyphsForCharacters(font, &ch, &g, 1)
                _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &adv, 1)
                totalWidth += adv.width
            }
            var advanceX = max(4, (bounds.width - totalWidth) / 2)
            for byte in raw {
                var ch = UniChar(byte), g = CGGlyph(0), adv = CGSize.zero
                _ = CTFontGetGlyphsForCharacters(font, &ch, &g, 1)
                var pt = CGPoint(x: advanceX, y: baselineY)
                CTFontDrawGlyphs(font, &g, &pt, 1, context)
                _ = CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &adv, 1)
                advanceX += adv.width
            }
        }
    }
}
#endif
