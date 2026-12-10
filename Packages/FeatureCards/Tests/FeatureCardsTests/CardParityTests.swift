// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import SwiftUI
import RamfluxCore
import RFDesign
import Testing
@testable import FeatureCards

@Suite struct CardParityTests {
    @Test func niceAxisUpperMatchesPrxReference() {
        #expect(CardChartMath.niceAxisUpper(0) == 1)
        #expect(CardChartMath.niceAxisUpper(10) == 10)
        #expect(CardChartMath.niceAxisUpper(11) == 20)
        #expect(CardChartMath.niceAxisUpper(85) == 100)
        #expect(CardChartMath.niceAxisUpper(1200) == 2000)
    }

    @Test func formatAxisNumberFormatsCompactUnits() {
        #expect(CardChartMath.formatAxisNumber(0) == "0")
        #expect(CardChartMath.formatAxisNumber(42) == "42")
        #expect(CardChartMath.formatAxisNumber(1_500) == "1.5K")
        #expect(CardChartMath.formatAxisNumber(2_000) == "2K")
        #expect(CardChartMath.formatAxisNumber(2_500_000) == "2.5M")
        #expect(CardChartMath.formatAxisNumber(3.25) == "3.2" || CardChartMath.formatAxisNumber(3.25) == "3.3")
    }

    @Test func nearestIndexClampsToBounds() {
        #expect(CardChartMath.nearestIndex(x: -10, width: 200, count: 4) == 0)
        #expect(CardChartMath.nearestIndex(x: 75, width: 200, count: 4) == 1)
        #expect(CardChartMath.nearestIndex(x: 250, width: 200, count: 4) == 3)
        #expect(CardChartMath.nearestIndex(x: 50, width: 200, count: 0) == nil)
    }

    @Test func tableFilterSortAndCsvExport() {
        let locale = Locale(identifier: "en_US")
        let rows: [[JSONValue]] = [
            [.string("Beta"), .number(20), .bool(false)],
            [.string("Alpha"), .number(5), .bool(true)],
            [.string("Gamma, Inc."), .number(100), .bool(true)],
        ]
        #expect(CardTableHelper.isNumericColumn(0, rows: rows) == false)
        #expect(CardTableHelper.isNumericColumn(1, rows: rows) == true)

        let sortedAsc = CardTableHelper.filterAndSort(
            rows: rows,
            query: "",
            sortColumn: 1,
            sortDirection: .ascending,
            locale: locale
        )
        #expect(sortedAsc.map { $0[0].string } == ["Alpha", "Beta", "Gamma, Inc."])

        let sortedDesc = CardTableHelper.filterAndSort(
            rows: rows,
            query: "",
            sortColumn: 1,
            sortDirection: .descending,
            locale: locale
        )
        #expect(sortedDesc.map { $0[0].string } == ["Gamma, Inc.", "Beta", "Alpha"])

        let filtered = CardTableHelper.filterAndSort(
            rows: rows,
            query: "gamma",
            sortColumn: nil,
            sortDirection: .ascending,
            locale: locale
        )
        #expect(filtered.count == 1)
        #expect(filtered[0][0].string == "Gamma, Inc.")

        let csv = CardTableHelper.csv(columns: ["Name", "Count", "Active"], rows: sortedAsc, locale: locale)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "Name,Count,Active")
        #expect(lines[1] == "Alpha,5,Yes")
        #expect(lines[3] == "\"Gamma, Inc.\",100,Yes")
    }

    @Test func dateTimeClampRespectsBounds() {
        let d1 = Date(timeIntervalSince1970: 1_700_000_000)
        let d2 = Date(timeIntervalSince1970: 1_700_100_000)
        let d3 = Date(timeIntervalSince1970: 1_700_200_000)
        #expect(CardDateTimeView.clamp(d1, min: d2, max: d3) == d2)
        #expect(CardDateTimeView.clamp(d3, min: d1, max: d2) == d2)
        #expect(CardDateTimeView.clamp(d2, min: d1, max: d3) == d2)
    }

    @Test func chartSixTonePaletteAndFallback() {
        for tone in 1...6 {
            #expect(CardChartMath.resolveTone(tone, fallbackIndex: 0) == tone)
        }
        #expect(CardChartMath.resolveTone(nil, fallbackIndex: 0) == 1)
        #expect(CardChartMath.resolveTone(nil, fallbackIndex: 5) == 6)
        #expect(CardChartMath.resolveTone(nil, fallbackIndex: 6) == 1)
        #expect(CardChartMath.resolveTone(99, fallbackIndex: 2) == 3)

        let light = RFDesign.light
        #expect(CardChartMath.color(forTone: 1, theme: light) == light.chart_1)
        #expect(CardChartMath.color(forTone: 2, theme: light) == light.chart_2)
        #expect(CardChartMath.color(forTone: 3, theme: light) == light.chart_3)
        #expect(CardChartMath.color(forTone: 4, theme: light) == light.chart_4)
        #expect(CardChartMath.color(forTone: 5, theme: light) == light.chart_5)
        #expect(CardChartMath.color(forTone: 6, theme: light) == light.chart_6)

        let dark = RFDesign.dark
        #expect(CardChartMath.color(forTone: 3, theme: dark) == dark.chart_3)
        #expect(CardChartMath.color(forTone: 6, theme: dark) == dark.chart_6)
    }

    @Test func pieAndDonutSlicesAndHitTesting() {
        let points: [(label: String, value: Double)] = [
            (label: "Chat", value: 60),
            (label: "Calls", value: 30),
            (label: "Files", value: 10),
            (label: "Zero", value: 0),
        ]
        let computed = CardChartMath.pieSlices(points: points, scale: 1)
        #expect(computed.total == 100)
        #expect(computed.slices.count == 3)
        #expect(computed.slices[0].label == "Chat")
        #expect(abs(computed.slices[0].share - 0.6) < 1e-9)
        #expect(computed.slices[0].tone == 1)
        #expect(computed.slices[1].tone == 2)
        #expect(computed.slices[2].tone == 3)

        let center = CGPoint(x: 100, y: 100)
        // Top-right (1:30) hits first slice (Chat, 0..216 deg from 12 o'clock)
        let hitFirst = CardChartMath.pieSliceIndex(
            at: CGPoint(x: 140, y: 70),
            center: center,
            outerRadius: 70,
            innerRadius: 35,
            slices: computed.slices
        )
        #expect(hitFirst == 0)

        // Inside donut hole returns nil
        let hitHole = CardChartMath.pieSliceIndex(
            at: CGPoint(x: 105, y: 105),
            center: center,
            outerRadius: 70,
            innerRadius: 35,
            slices: computed.slices
        )
        #expect(hitHole == nil)

        // Outside outer radius returns nil
        let hitOutside = CardChartMath.pieSliceIndex(
            at: CGPoint(x: 190, y: 100),
            center: center,
            outerRadius: 70,
            innerRadius: 0,
            slices: computed.slices
        )
        #expect(hitOutside == nil)

        // All-zero values yield empty slices
        let empty = CardChartMath.pieSlices(points: [(label: "None", value: 0)], scale: 1)
        #expect(empty.slices.isEmpty)
        #expect(empty.total == 0)
    }

    @Test func buttonDangerVariantStyling() {
        let theme = RFDesign.light
        let enabledDanger = CardButtonStyleHelper.palette(variant: "danger", enabled: true, theme: theme)
        #expect(enabledDanger.fill == theme.danger)
        #expect(enabledDanger.foreground == theme.on_danger)
        #expect(enabledDanger.border == nil)

        let disabledDanger = CardButtonStyleHelper.palette(variant: "danger", enabled: false, theme: theme)
        #expect(disabledDanger.fill == theme.surface)
        #expect(disabledDanger.foreground == theme.control)
    }

    @Test func checkBoxToggleVariantParsing() {
        #expect(CardCheckBoxHelper.variant(from: "toggle") == .toggle)
        #expect(CardCheckBoxHelper.variant(from: "checkbox") == .checkbox)
        #expect(CardCheckBoxHelper.variant(from: nil) == .checkbox)
    }

    @Test func choicePickerDescriptionAndVariant() {
        let raw: [JSONValue] = [
            .object([
                "label": .string("Blue"),
                "value": .string("blue"),
                "description": .string("Calm and readable"),
                "variant": .string("primary"),
            ]),
            .object([
                "label": .string("Red"),
                "value": .string("red"),
                "description": .string("Use for alerts"),
                "variant": .string("danger"),
            ]),
            .object([
                "label": .string("Neutral"),
                "value": .string("neutral"),
            ]),
        ]
        let parsed = CardChoiceOption.parse(raw)
        #expect(parsed.count == 3)
        #expect(parsed[0].description == "Calm and readable")
        #expect(parsed[0].variant == "primary")
        #expect(parsed[1].description == "Use for alerts")
        #expect(parsed[1].variant == "danger")
        #expect(parsed[2].description == nil)
        #expect(parsed[2].variant == "default")

        let theme = RFDesign.light
        let dangerRow = CardChoiceStyleHelper.rowPalette(variant: "danger", editable: true, theme: theme)
        #expect(dangerRow.labelColor == theme.danger)
        #expect(dangerRow.accentColor == theme.danger)

        let dangerChipOff = CardChoiceStyleHelper.chipPalette(variant: "danger", selected: false, editable: true, theme: theme)
        #expect(dangerChipOff.fill == theme.danger_bg)
        #expect(dangerChipOff.foreground == theme.danger)

        let dangerChipOn = CardChoiceStyleHelper.chipPalette(variant: "danger", selected: true, editable: true, theme: theme)
        #expect(dangerChipOn.fill == theme.danger)
        #expect(dangerChipOn.foreground == theme.on_danger)
    }

    @Test func tableColumnAlignmentAndSixColumns() {
        let rawColumns: [JSONValue] = (0..<6).map { idx in
            let align = ["start", "center", "end"][idx % 3]
            return .object(["key": .string("c\(idx)"), "label": .string("Col \(idx)"), "align": .string(align)])
        }
        let parsed = CardTableHelper.parseColumns(rawColumns)
        #expect(parsed.count == 6)
        #expect(CardTableHelper.columnAlignment(parsed[0].align, numericColumn: true) == .leading)
        #expect(CardTableHelper.columnAlignment(parsed[1].align, numericColumn: false) == .center)
        #expect(CardTableHelper.columnAlignment(parsed[2].align, numericColumn: false) == .trailing)
        #expect(CardTableHelper.columnAlignment(nil, numericColumn: true) == .trailing)
        #expect(CardTableHelper.columnAlignment(nil, numericColumn: false) == .leading)
    }

    @Test func taskStepDetailParsing() {
        let rawSteps: [JSONValue] = [
            .object(["id": .string("compile"), "status": .string("completed"), "text": .string("Compile")]),
            .object(["id": .string("test"), "status": .string("running"), "text": .string("Test"), "detail": .string("3 of 5 suites")]),
        ]
        let steps = CardTaskStep.parse(rawSteps)
        #expect(steps.count == 2)
        #expect(steps[0].detail == nil)
        #expect(steps[1].detail == "3 of 5 suites")
    }
}
