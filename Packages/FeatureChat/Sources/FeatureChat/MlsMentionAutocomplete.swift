// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import SwiftUI
import AppData
import RFDesign
import RFLocalization

/// Pure Telegram-style inline `@` mention autocomplete engine for MLS group chat composers.
public enum MlsMentionAutocomplete {
    /// An active `@query` span detected at the cursor (or end of draft).
    public struct ActiveToken: Equatable, Sendable {
        public let range: Range<String.Index>
        public let query: String
        public init(range: Range<String.Index>, query: String) {
            self.range = range
            self.query = query
        }
    }

    /// Detects an active `@query` token ending at `cursor` (or `text.endIndex` when `nil`).
    ///
    /// Rules:
    /// - Scan backward from `cursor` until hitting `@` or whitespace/newline.
    /// - Any whitespace or newline between `@` and `cursor` cancels the token.
    /// - `@` triggers ONLY at `text.startIndex` or immediately after whitespace/newline
    ///   (so `user@example.com` never triggers).
    public static func activeToken(in text: String, cursor: String.Index? = nil) -> ActiveToken? {
        let end: String.Index
        if let cursor, cursor >= text.startIndex, cursor <= text.endIndex {
            end = cursor
        } else {
            end = text.endIndex
        }
        guard end > text.startIndex else { return nil }

        var index = end
        while index > text.startIndex {
            let previous = text.index(before: index)
            let ch = text[previous]
            if ch.isWhitespace || ch.isNewline {
                return nil
            }
            if ch == "@" {
                if previous > text.startIndex {
                    let beforeAt = text[text.index(before: previous)]
                    guard beforeAt.isWhitespace || beforeAt.isNewline else { return nil }
                }
                let queryStart = text.index(after: previous)
                let query = String(text[queryStart..<end])
                return ActiveToken(range: previous..<end, query: query)
            }
            index = previous
        }
        return nil
    }

    /// Bidi-safe, sanitized display name inserted after `@` or shown in the inline overlay.
    /// Uses localized unnamed fallback when `member.display` is empty — never raw anchor.
    public static func insertableDisplayName(for member: MlsMemberRow, locale: Locale = .current) -> String {
        if let raw = member.display?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let cleaned = RFUntrustedText(raw, kind: .identity).text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return FeatureChatStrings.text("group.member.unnamed", locale: locale)
    }

    /// Optional secondary `@handle` label when a member carries a handle distinct from its display name.
    public static func formattedHandle(for member: MlsMemberRow, displayName: String) -> String? {
        guard let raw = member.handle?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let cleaned = RFUntrustedText(raw, kind: .identity).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let stripped = cleaned.hasPrefix("@") ? String(cleaned.dropFirst()) : cleaned
        guard !stripped.isEmpty, stripped.caseInsensitiveCompare(displayName) != .orderedSame else { return nil }
        return "@" + stripped
    }

    /// Filters eligible (`!isMe`) members live against `query`.
    /// - Empty query returns all non-self candidates in stable order.
    /// - Non-empty query matches display name, handle/username (if present), or anchor prefix (case-insensitive).
    /// - Prefix matches on display name rank ahead of substring matches and anchor-prefix fallbacks.
    public static func filter(_ candidates: [MlsMemberRow], query: String, locale: Locale = .current) -> [MlsMemberRow] {
        let eligible = candidates.filter { !$0.isMe }
        guard !query.isEmpty else { return eligible }

        let lowered = query.lowercased()
        var displayPrefix: [MlsMemberRow] = []
        var nameOrHandleMatch: [MlsMemberRow] = []
        var anchorPrefixMatch: [MlsMemberRow] = []

        for member in eligible {
            let display = insertableDisplayName(for: member, locale: locale)
            let displayLower = display.lowercased()
            let handleClean = member.handle
                .map { RFUntrustedText($0, kind: .identity).text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 } ?? ""
            let handleLower = handleClean.lowercased()

            if displayLower.hasPrefix(lowered) || (!handleLower.isEmpty && handleLower.hasPrefix(lowered)) {
                displayPrefix.append(member)
            } else if display.localizedCaseInsensitiveContains(query) || (!handleClean.isEmpty && handleClean.localizedCaseInsensitiveContains(query)) {
                nameOrHandleMatch.append(member)
            } else if member.anchor.lowercased().hasPrefix(lowered) {
                anchorPrefixMatch.append(member)
            }
        }
        return displayPrefix + nameOrHandleMatch + anchorPrefixMatch
    }

    /// Replaces ONLY the active `@query` span with `@<DisplayName> ` (trailing ASCII space).
    /// Returns the updated draft text, the recorded `@<DisplayName>` token, and the cursor index after the space.
    public static func applySelection(
        in text: String,
        displayName: String,
        cursor: String.Index? = nil
    ) -> (text: String, insertedToken: String, nextCursor: String.Index) {
        let tokenText = "@" + displayName
        let replacement = tokenText + " "
        var updated = text
        if let active = activeToken(in: text, cursor: cursor) {
            let prefixCount = text.distance(from: text.startIndex, to: active.range.lowerBound)
            updated.replaceSubrange(active.range, with: replacement)
            let nextIndex = updated.index(updated.startIndex, offsetBy: prefixCount + replacement.count)
            return (updated, tokenText, nextIndex)
        }
        let needsSpace = !updated.isEmpty && !(updated.last?.isWhitespace ?? false) && !(updated.last?.isNewline ?? false)
        updated += (needsSpace ? " " : "") + replacement
        return (updated, tokenText, updated.endIndex)
    }

    /// Returns sorted unique recorded anchors whose `@<DisplayName>` token still appears as a mention in `text`.
    public static func resolvedMentions(in text: String, recorded: [String: String]) -> [String] {
        guard !text.isEmpty, !recorded.isEmpty else { return [] }
        return recorded
            .filter { containsMentionToken($0.value, in: text) }
            .map(\.key)
            .sorted()
    }

    private static func containsMentionToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: token, range: searchStart..<text.endIndex) {
            let leadingOK: Bool
            if range.lowerBound == text.startIndex {
                leadingOK = true
            } else {
                let prev = text[text.index(before: range.lowerBound)]
                leadingOK = prev.isWhitespace || prev.isNewline
            }
            let trailingOK: Bool
            if range.upperBound == text.endIndex {
                trailingOK = true
            } else {
                let next = text[range.upperBound]
                trailingOK = !next.isLetter && !next.isNumber && next != "_"
            }
            if leadingOK && trailingOK { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }
}

/// Isolated observer of `ChatComposerDraft` that hosts the floating inline `@` mention overlay
/// over the bottom edge of the timeline without invalidating `ChatTimeline` or `KitChatHeader` on keystrokes.
struct MlsMentionOverlayHost: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let draftHolder: ChatComposerDraft?
    let fallbackDraft: String
    let candidates: [MlsMemberRow]
    let canEdit: Bool
    let dismissSignal: Int
    let onSelect: (String) -> Void
    @State private var dismissedDraft: String?

    private var currentDraft: String { draftHolder?.text ?? fallbackDraft }

    private var matchedCandidates: [MlsMemberRow] {
        guard canEdit, dismissedDraft != currentDraft,
              let token = MlsMentionAutocomplete.activeToken(in: currentDraft) else {
            return []
        }
        return MlsMentionAutocomplete.filter(candidates, query: token.query, locale: locale)
    }

    var body: some View {
        let matches = matchedCandidates
        Group {
            if !matches.isEmpty {
                MlsMentionOverlay(candidates: matches, onSelect: onSelect)
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.bottom, theme.gap / 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onChange(of: dismissSignal) { _, _ in
            if !matchedCandidates.isEmpty {
                dismissedDraft = currentDraft
            }
        }
        .onChange(of: currentDraft) { _, updated in
            if let dismissedDraft, updated != dismissedDraft {
                self.dismissedDraft = nil
            }
        }
        .onChange(of: canEdit) { _, editable in
            if !editable {
                dismissedDraft = nil
            }
        }
    }
}

/// Telegram-style floating inline mention suggestion list anchored directly above the composer input bar.
/// Bounded scrollable height (~220 pt), never opens a modal sheet, never navigates, and never steals keyboard focus.
struct MlsMentionOverlay: View {
    static let maxHeight: CGFloat = 220
    let candidates: [MlsMemberRow]
    let onSelect: (String) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius_card)
        Group {
            if candidates.count <= 4 {
                rowsList
            } else {
                ScrollView {
                    rowsList
                }
                .scrollIndicators(.visible)
                .frame(height: Self.maxHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface_white, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
        }
        .shadow(color: Color.black.opacity(0.10), radius: 10, x: 0, y: -2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(FeatureChatStrings.text("group.mention.title", locale: locale)))
        .accessibilityIdentifier("mls-mention-overlay")
    }

    private var rowsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, member in
                let display = MlsMentionAutocomplete.insertableDisplayName(for: member, locale: locale)
                let secondaryHandle = MlsMentionAutocomplete.formattedHandle(for: member, displayName: display)
                Button { onSelect(member.anchor) } label: {
                    HStack(spacing: theme.gap) {
                        KitAvatar(String(display.prefix(1)), size: 32, kind: member.aiFlag ? .agent : .person)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: theme.gap / 2) {
                                Text(verbatim: RFBidi.isolate(display))
                                    .rfFont(.body, weight: .medium)
                                    .foregroundStyle(theme.text)
                                    .lineLimit(1)
                                if member.aiFlag {
                                    KitAIMarker(tag: "mls-mention-ai")
                                }
                            }
                            if let secondaryHandle {
                                Text(verbatim: secondaryHandle)
                                    .rfFont(.caption)
                                    .foregroundStyle(theme.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                    .overlay(alignment: .bottom) {
                        if index < candidates.count - 1 {
                            Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(KitRowPressStyle())
                .accessibilityIdentifier("mls-mention-row-\(index)")
            }
        }
    }
}
