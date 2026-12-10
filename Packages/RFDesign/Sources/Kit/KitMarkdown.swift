// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import RFLocalization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Horizontal alignment for a GFM table column.
enum KitMarkdownTableAlign: Equatable, Sendable {
    case leading
    case center
    case trailing

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// A parsed block-level element in a Markdown chat message.
enum KitMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(text: String)
    case quote(text: String)
    case listItem(marker: String?, text: String)
    case horizontalRule
    case table(headers: [String], aligns: [KitMarkdownTableAlign], rows: [[String]])
    case code(language: String, text: String)
}

/// Lightweight, pure-Swift Markdown parser for chat messages matching PRX Console's `MarkdownAst`.
///
/// Plain messages without Markdown syntax bypass this renderer entirely so standard chat bubbles
/// remain pixel-identical to the system `Text(linked)` path.
enum KitMarkdownParser {
    /// Returns `true` when the text contains any supported block or inline Markdown syntax.
    nonisolated static func containsMarkdown(_ text: String) -> Bool {
        if hasBlockMarkdown(text) { return true }
        return hasInlineMarkdown(text)
    }

    /// Returns `true` when the text contains block-level Markdown (headings, lists, quotes, rules,
    /// fenced code blocks, or GFM tables).
    nonisolated static func hasBlockMarkdown(_ text: String) -> Bool {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for idx in lines.indices {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { return true }
            if isHorizontalRule(trimmed) { return true }
            if headingMatch(line) != nil { return true }
            if quoteText(line) != nil { return true }
            if unorderedListText(trimmed) != nil { return true }
            if orderedListMatch(trimmed) != nil { return true }
            if trimmed.contains("|"), idx + 1 < lines.count, parseTableSeparator(lines[idx + 1]) != nil {
                return true
            }
        }
        return false
    }

    /// Parses text into ordered Markdown blocks.
    nonisolated static func parse(_ text: String) -> [KitMarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [KitMarkdownBlock] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var codeLines: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.code(language: language, text: codeLines.joined(separator: "\n")))
                i += 1
                continue
            }
            if isHorizontalRule(trimmed) {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }
            if trimmed.contains("|"), i + 1 < lines.count, let aligns = parseTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if !rowLine.contains("|") { break }
                    rows.append(splitTableRow(rowLine))
                    i += 1
                }
                blocks.append(.table(headers: headers, aligns: aligns, rows: rows))
                continue
            }
            if let heading = headingMatch(line) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }
            if let quote = quoteText(line) {
                blocks.append(.quote(text: quote))
                i += 1
                continue
            }
            if let item = unorderedListText(trimmed) {
                blocks.append(.listItem(marker: nil, text: item))
                i += 1
                continue
            }
            if let ordered = orderedListMatch(trimmed) {
                blocks.append(.listItem(marker: ordered.marker, text: ordered.text))
                i += 1
                continue
            }
            if !trimmed.isEmpty {
                blocks.append(.paragraph(text: line))
            }
            i += 1
        }
        return blocks
    }

    /// Parses inline Markdown (`code`, **bold**, *italic*, [label](https://...)) and bare http/https links.
    nonisolated static func inlineAttributed(
        _ text: String,
        bodyPoints: CGFloat,
        baseWeight: Font.Weight,
        face: KitFace,
        monoFace: KitFace,
        ink: Color,
        codeBackground: Color
    ) -> AttributedString {
        var result = AttributedString()
        let pattern = #"(`[^`\n]+`|\*\*[^*\n]+\*\*|(?<!\*)\*(?!\s)[^*\n]+(?<!\s)\*(?!\*)|\[[^\]\n]+\]\([^\s)]+\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return KitMessageText.linked(text)
        }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: whole)
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if cursor < range.lowerBound {
                result += KitMessageText.linked(String(text[cursor..<range.lowerBound]))
            }
            let token = String(text[range])
            if token.hasPrefix("`"), token.hasSuffix("`"), token.count >= 2 {
                let inner = String(token.dropFirst().dropLast())
                var span = AttributedString(inner)
                span.font = kitFont(size: max(11, bodyPoints * 0.88), weight: kitWeight(.regular), face: monoFace)
                span.backgroundColor = codeBackground
                result += span
            } else if token.hasPrefix("**"), token.hasSuffix("**"), token.count >= 4 {
                let inner = String(token.dropFirst(2).dropLast(2))
                var span = KitMessageText.linked(inner)
                span.font = kitFont(size: bodyPoints, weight: kitWeight(.semibold), face: face)
                result += span
            } else if token.hasPrefix("*"), token.hasSuffix("*"), token.count >= 2 {
                let inner = String(token.dropFirst().dropLast())
                var span = KitMessageText.linked(inner)
                span.font = kitFont(size: bodyPoints, weight: kitWeight(baseWeight), face: face).italic()
                result += span
            } else if let link = parseMarkdownLink(token) {
                var span = AttributedString(link.label)
                span.link = link.url
                span.underlineStyle = .single
                span.foregroundColor = ink
                result += span
            } else {
                result += KitMessageText.linked(token)
            }
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            result += KitMessageText.linked(String(text[cursor...]))
        }
        return result
    }

    // MARK: - Private helpers

    nonisolated private static func hasInlineMarkdown(_ text: String) -> Bool {
        let pattern = #"(`[^`\n]+`|\*\*[^*\n]+\*\*|(?<!\*)\*(?!\s)[^*\n]+(?<!\s)\*(?!\*)|\[[^\]\n]+\]\(https?://[^\s)]+\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: whole) != nil
    }

    nonisolated static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        var cells: [String] = []
        var current = ""
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let ch = trimmed[index]
            let next = trimmed.index(after: index)
            if ch == "\\", next < trimmed.endIndex, trimmed[next] == "|" {
                current.append("|")
                index = trimmed.index(after: next)
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = next
            } else {
                current.append(ch)
                index = next
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    nonisolated static func parseTableSeparator(_ line: String) -> [KitMarkdownTableAlign]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") || trimmed.contains("-") else { return nil }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return nil }
        var aligns: [KitMarkdownTableAlign] = []
        for cell in cells {
            guard isSeparatorCell(cell) else { return nil }
            let starts = cell.hasPrefix(":")
            let ends = cell.hasSuffix(":")
            if starts && ends {
                aligns.append(.center)
            } else if ends {
                aligns.append(.trailing)
            } else {
                aligns.append(.leading)
            }
        }
        return aligns
    }

    nonisolated private static func isSeparatorCell(_ cell: String) -> Bool {
        var s = cell
        if s.hasPrefix(":") { s.removeFirst() }
        if s.hasSuffix(":") { s.removeLast() }
        return s.count >= 3 && s.allSatisfy { $0 == "-" }
    }

    nonisolated private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3, let first = trimmed.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return trimmed.allSatisfy { $0 == first }
    }

    nonisolated private static func headingMatch(_ line: String) -> (level: Int, text: String)? {
        var hashes = 0
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == "#", hashes < 6 {
            hashes += 1
            idx = line.index(after: idx)
        }
        guard hashes >= 1, idx < line.endIndex, line[idx] == " " else { return nil }
        let rest = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (hashes, rest)
    }

    nonisolated private static func quoteText(_ line: String) -> String? {
        guard line.hasPrefix(">") else { return nil }
        var rest = line.dropFirst()
        if rest.first == " " { rest = rest.dropFirst() }
        let text = String(rest)
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text
    }

    nonisolated private static func unorderedListText(_ trimmed: String) -> String? {
        guard trimmed.count >= 3 else { return nil }
        let first = trimmed[trimmed.startIndex]
        let second = trimmed[trimmed.index(after: trimmed.startIndex)]
        guard (first == "-" || first == "*" || first == "+"), second == " " else { return nil }
        let rest = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    nonisolated private static func orderedListMatch(_ trimmed: String) -> (marker: String, text: String)? {
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
            idx = trimmed.index(after: idx)
        }
        guard idx > trimmed.startIndex, idx < trimmed.endIndex, trimmed[idx] == "." else { return nil }
        let afterDot = trimmed.index(after: idx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        let marker = String(trimmed[..<afterDot])
        let rest = String(trimmed[trimmed.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (marker, rest)
    }

    nonisolated private static func parseMarkdownLink(_ token: String) -> (label: String, url: URL)? {
        guard token.hasPrefix("["), token.hasSuffix(")"),
              let mid = token.range(of: "](") else { return nil }
        let label = String(token[token.index(after: token.startIndex)..<mid.lowerBound])
        let rawURL = String(token[mid.upperBound..<token.index(before: token.endIndex)])
        guard !label.isEmpty, let url = safeURL(rawURL) else { return nil }
        return (label, url)
    }

    nonisolated static func safeURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }
}

/// Renders parsed Markdown blocks inside `KitMessageText`.
struct KitMarkdownView: View {
    let text: String
    let points: CGFloat
    let ink: Color
    let fillsWidth: Bool
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let blocks = KitMarkdownParser.parse(text)
        let bodyFace = KitTypeface.face(for: .ui, text: text, locale: locale)
        let monoFace = KitTypeface.face(for: .mono, text: text, locale: locale)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block, bodyFace: bodyFace, monoFace: monoFace)
            }
        }
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: KitMarkdownBlock, bodyFace: KitFace, monoFace: KitFace) -> some View {
        switch block {
        case .heading(let level, let content):
            let scale: CGFloat = level <= 1 ? 1.2 : (level == 2 ? 1.1 : 1.03)
            let headingPoints = points * scale
            inlineText(content, points: headingPoints, weight: .semibold, face: bodyFace, monoFace: monoFace)
                .padding(.top, level <= 2 ? 2 : 1)

        case .paragraph(let content):
            inlineText(content, points: points, weight: .regular, face: bodyFace, monoFace: monoFace)

        case .quote(let content):
            HStack(alignment: .top, spacing: 8) {
                Capsule()
                    .fill(ink.opacity(0.45))
                    .frame(width: 2.5)
                inlineText(content, points: points, weight: .regular, face: bodyFace, monoFace: monoFace)
                    .foregroundStyle(ink.opacity(0.85))
            }
            .fixedSize(horizontal: false, vertical: true)

        case .listItem(let marker, let content):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let marker {
                    Text(verbatim: marker)
                        .font(kitFont(size: max(11, points * 0.9), weight: kitWeight(.medium), face: monoFace))
                        .monospacedDigit()
                        .foregroundStyle(ink.opacity(0.75))
                } else {
                    Text(verbatim: "•")
                        .font(kitFont(size: points, weight: kitWeight(.semibold), face: bodyFace))
                        .foregroundStyle(ink.opacity(0.75))
                }
                inlineText(content, points: points, weight: .regular, face: bodyFace, monoFace: monoFace)
            }
            .padding(.leading, 4)

        case .horizontalRule:
            Rectangle()
                .fill(ink.opacity(0.2))
                .frame(height: 1)
                .padding(.vertical, 2)

        case .table(let headers, let aligns, let rows):
            KitMarkdownTableView(
                headers: headers,
                aligns: aligns,
                rows: rows,
                points: max(12, points * 0.88),
                ink: ink,
                bodyFace: bodyFace,
                monoFace: monoFace
            )

        case .code(let language, let code):
            KitMarkdownCodeBlockView(
                language: language,
                code: code,
                points: points,
                ink: ink
            )
        }
    }

    private func inlineText(
        _ content: String,
        points: CGFloat,
        weight: Font.Weight,
        face: KitFace,
        monoFace: KitFace
    ) -> some View {
        let attributed = KitMarkdownParser.inlineAttributed(
            content,
            bodyPoints: points,
            baseWeight: weight,
            face: face,
            monoFace: monoFace,
            ink: ink,
            codeBackground: ink.opacity(0.1)
        )
        return Text(attributed)
            .font(kitFont(size: points, weight: kitWeight(weight), face: face))
            .foregroundStyle(ink)
            .tint(ink)
            .modifier(KitLineHeight(size: points, weight: weight, line: KitMetrics.lineBubble, face: face))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
    }
}

/// Horizontally scrollable bordered GFM table.
private struct KitMarkdownTableView: View {
    let headers: [String]
    let aligns: [KitMarkdownTableAlign]
    let rows: [[String]]
    let points: CGFloat
    let ink: Color
    let bodyFace: KitFace
    let monoFace: KitFace
    @Environment(\.rfTheme) private var theme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, header in
                        let align = colIdx < aligns.count ? aligns[colIdx] : .leading
                        cellText(header, weight: .semibold, align: align)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: align.frameAlignment)
                    }
                }
                .background(ink.opacity(0.07))

                Rectangle()
                    .fill(ink.opacity(0.2))
                    .frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    GridRow {
                        ForEach(Array(headers.indices), id: \.self) { colIdx in
                            let align = colIdx < aligns.count ? aligns[colIdx] : .leading
                            let cell = colIdx < row.count ? row[colIdx] : ""
                            cellText(cell, weight: .regular, align: align)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: align.frameAlignment)
                        }
                    }
                    if rowIdx + 1 < rows.count {
                        Rectangle()
                            .fill(ink.opacity(0.12))
                            .frame(height: 1)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
        .background(ink.opacity(0.03), in: RoundedRectangle(cornerRadius: theme.radius_sm))
        .clipShape(RoundedRectangle(cornerRadius: theme.radius_sm))
        .overlay {
            RoundedRectangle(cornerRadius: theme.radius_sm)
                .strokeBorder(ink.opacity(0.18), lineWidth: KitMetrics.stroke)
        }
    }

    private func cellText(_ content: String, weight: Font.Weight, align: KitMarkdownTableAlign) -> some View {
        let attributed = KitMarkdownParser.inlineAttributed(
            content,
            bodyPoints: points,
            baseWeight: weight,
            face: bodyFace,
            monoFace: monoFace,
            ink: ink,
            codeBackground: ink.opacity(0.1)
        )
        return Text(attributed)
            .font(kitFont(size: points, weight: kitWeight(weight), face: bodyFace))
            .foregroundStyle(weight == .semibold ? ink.opacity(0.85) : ink)
            .tint(ink)
            .multilineTextAlignment(align.textAlignment)
    }
}

/// Fenced code block with language header bar, one-tap Copy button, and horizontally scrollable code.
private struct KitMarkdownCodeBlockView: View {
    let language: String
    let code: String
    let points: CGFloat
    let ink: Color
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let codePoints = max(11, points * 0.84)
        let monoFace = KitTypeface.face(for: .mono, text: code, locale: locale)
        let headerLabel = language.isEmpty ? RFDesignStrings.text("kit.markdown.code", locale: locale) : language
        let copyLabel = RFDesignStrings.text(copied ? "kit.copied" : "kit.copy", locale: locale)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: headerLabel)
                    .font(kitFont(size: max(11, points * 0.76), weight: kitWeight(.medium), face: monoFace))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    copyToPasteboard(code)
                    copied = true
                    copyTrigger += 1
                    resetTask?.cancel()
                    resetTask = Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        if !Task.isCancelled { copied = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        KitIcon(name: copied ? "check" : "copy", size: 12, tint: copied ? theme.success : ink.opacity(0.75))
                        Text(verbatim: copyLabel)
                            .rfFont(.size(theme.size_mobile_caption), weight: .medium)
                            .foregroundStyle(copied ? theme.success : ink.opacity(0.8))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: copyLabel))
                .sensoryFeedback(.success, trigger: copyTrigger)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ink.opacity(0.07))

            Rectangle()
                .fill(ink.opacity(0.18))
                .frame(height: 1)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: code)
                    .font(kitFont(size: codePoints, weight: kitWeight(.regular), face: monoFace))
                    .foregroundStyle(ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
        }
        .background(ink.opacity(0.04), in: RoundedRectangle(cornerRadius: theme.radius_sm))
        .clipShape(RoundedRectangle(cornerRadius: theme.radius_sm))
        .overlay {
            RoundedRectangle(cornerRadius: theme.radius_sm)
                .strokeBorder(ink.opacity(0.18), lineWidth: KitMetrics.stroke)
        }
        .onDisappear { resetTask?.cancel() }
    }

    private func copyToPasteboard(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}
