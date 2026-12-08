// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import Testing
@testable import RFDesign

@Suite struct KitMarkdownTests {
    @Test(arguments: [
        "Hello there",
        "收到，我会把问题逐项回复。",
        "see https://example.org/a and mail",
        "report_final_v2.pdf",
        "Issue #123 is ready",
        "2 * 3 = 6",
        "10:23"
    ])
    func plainMessagesBypassMarkdown(_ text: String) {
        #expect(!KitMarkdownParser.containsMarkdown(text))
        #expect(!KitMarkdownParser.hasBlockMarkdown(text))
    }

    @Test func parsesHeadingsListsQuotesAndRules() {
        let sample = """
        # Overview
        ## Metrics
        ### Details
        > Important note
        - First item
        * Second item
        1. Step one
        2. Step two
        ---
        Plain tail
        """
        #expect(KitMarkdownParser.containsMarkdown(sample))
        #expect(KitMarkdownParser.hasBlockMarkdown(sample))
        let blocks = KitMarkdownParser.parse(sample)
        #expect(blocks == [
            .heading(level: 1, text: "Overview"),
            .heading(level: 2, text: "Metrics"),
            .heading(level: 3, text: "Details"),
            .quote(text: "Important note"),
            .listItem(marker: nil, text: "First item"),
            .listItem(marker: nil, text: "Second item"),
            .listItem(marker: "1.", text: "Step one"),
            .listItem(marker: "2.", text: "Step two"),
            .horizontalRule,
            .paragraph(text: "Plain tail"),
        ])
    }

    @Test func parsesFencedCodeBlocks() {
        let sample = """
        ```swift
        let x = 42
        print(x)
        ```
        """
        #expect(KitMarkdownParser.hasBlockMarkdown(sample))
        let blocks = KitMarkdownParser.parse(sample)
        #expect(blocks == [
            .code(language: "swift", text: "let x = 42\nprint(x)")
        ])
    }

    @Test func parsesGfmTablesWithAlignmentsAndEscapedPipes() {
        let sample = """
        | Metric | Status | Value |
        | :--- | :---: | ---: |
        | Latency | OK | 42 |
        | A \\| B | Warn | 99 |
        """
        #expect(KitMarkdownParser.hasBlockMarkdown(sample))
        let blocks = KitMarkdownParser.parse(sample)
        #expect(blocks == [
            .table(
                headers: ["Metric", "Status", "Value"],
                aligns: [.leading, .center, .trailing],
                rows: [
                    ["Latency", "OK", "42"],
                    ["A | B", "Warn", "99"],
                ]
            )
        ])
    }

    @Test func detectsInlineMarkdownWithoutBlockMarkdown() {
        let sample = "Run `swift test` for **fast** *checks* and [docs](https://example.org/docs)."
        #expect(KitMarkdownParser.containsMarkdown(sample))
        #expect(!KitMarkdownParser.hasBlockMarkdown(sample))
        let attributed = KitMarkdownParser.inlineAttributed(
            sample,
            bodyPoints: 16,
            baseWeight: .regular,
            face: .system,
            monoFace: .systemMono,
            ink: .primary,
            codeBackground: .gray
        )
        let links = attributed.runs.compactMap(\.link)
        #expect(links == [URL(string: "https://example.org/docs")])
    }

    @Test func rejectsUnsafeMarkdownLinks() {
        #expect(KitMarkdownParser.safeURL("javascript:alert(1)") == nil)
        #expect(KitMarkdownParser.safeURL("https://user:pass@example.org") == nil)
        #expect(KitMarkdownParser.safeURL("https://example.org/ok") != nil)
    }
}
