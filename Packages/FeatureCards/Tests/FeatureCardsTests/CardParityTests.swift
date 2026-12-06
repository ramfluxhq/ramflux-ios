// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import RamfluxCore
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
}
