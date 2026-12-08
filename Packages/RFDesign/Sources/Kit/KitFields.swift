// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI

public struct KitTextField: View {
    @Binding var value: String
    var label: String
    var placeholder: String
    var error: String?
    var note: String?
    var enabled: Bool
    var focused: Bool
    var sensitive: Bool
    var tag: String?
    @FocusState private var editing: Bool
    @Environment(\.rfTheme) private var theme
    @Environment(\.kitCapturing) private var capturing

    /// `sensitive`: the text is a secret typed verbatim (a link): no autocorrection, no autocapitalisation, no predictive
    /// text, and it is hidden from snapshots.
    public init(value: Binding<String>, label: String, placeholder: String = "", error: String? = nil, note: String? = nil, enabled: Bool = true, focused: Bool = false, sensitive: Bool = false, tag: String? = nil) {
        self._value = value
        self.label = label
        self.placeholder = placeholder
        self.error = error
        self.note = note
        self.enabled = enabled
        self.focused = focused
        self.sensitive = sensitive
        self.tag = tag
    }

    public var body: some View {
        let active = focused || editing
        let border = error != nil ? theme.danger : (active ? theme.focus : theme.input_border)
        VStack(alignment: .leading, spacing: KitMetrics.fieldGap) {
            KitLabel(label, size: theme.size_secondary, weight: .regular, color: theme.secondary, line: KitMetrics.lineSecondary, lines: nil)
            HStack(spacing: KitMetrics.headerGap) {
                fieldText(size: theme.size_mobile_body)
                if error != nil { KitIcon(name: "circle-alert", size: KitMetrics.fieldIcon, tint: theme.danger) }
            }
            .padding(.horizontal, KitMetrics.fieldPad)
            .padding(.vertical, KitMetrics.chipPadV)
            .frame(maxWidth: .infinity, minHeight: KitMetrics.fieldBox)
            .background(theme.input, in: RoundedRectangle(cornerRadius: theme.radius_input))
            .overlay { RoundedRectangle(cornerRadius: theme.radius_input).strokeBorder(border, lineWidth: KitMetrics.stroke) }
            if let error {
                KitLabel(error, size: theme.size_secondary, weight: .regular, color: theme.danger, line: KitMetrics.lineSecondary, lines: nil)
            } else if let note {
                KitLabel(note, size: theme.size_secondary, weight: .regular, color: theme.secondary, line: KitMetrics.lineSecondary, lines: nil)
            }
        }
        .opacity(enabled ? 1 : KitMetrics.fieldDisabledAlpha)
        .allowsHitTesting(enabled)
        .kitTag(tag)
    }

    @ViewBuilder private func fieldText(size: CGFloat) -> some View {
        if capturing {
            KitLabel(value.isEmpty ? placeholder : value, size: size, weight: .regular, color: value.isEmpty ? theme.secondary : theme.text, line: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField("", text: $value, prompt: Text(placeholder).foregroundStyle(theme.secondary))
                .textFieldStyle(.plain)
                .modifier(KitFieldFont(size: size))
                .foregroundStyle(theme.text)
                .focused($editing)
                .disabled(!enabled)
                .modifier(KitSensitiveInput(sensitive: sensitive))
        }
    }
}

/// Verbatim input for a secret: autocorrection, autocapitalisation and predictive text off.
struct KitSensitiveInput: ViewModifier {
    let sensitive: Bool
    func body(content: Content) -> some View {
        if sensitive {
            #if os(iOS)
            content.autocorrectionDisabled().textInputAutocapitalization(.never).privacySensitive()
            #else
            content.autocorrectionDisabled().privacySensitive()
            #endif
        } else { content }
    }
}

public struct KitSearchField: View {
    @Binding var value: String
    var placeholder: String
    var enabled: Bool
    var focused: Bool
    var showsClear: Bool
    var tag: String?
    @Environment(\.rfTheme) private var theme
    @Environment(\.kitCapturing) private var capturing

    public init(value: Binding<String>, placeholder: String, enabled: Bool = true, focused: Bool = false, showsClear: Bool = true, tag: String? = nil) {
        self._value = value
        self.placeholder = placeholder
        self.enabled = enabled
        self.focused = focused
        self.showsClear = showsClear
        self.tag = tag
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius_input)
        HStack(spacing: KitMetrics.headerGap) {
            KitIcon(name: "search", size: KitMetrics.searchIcon, tint: theme.secondary)
            if capturing {
                KitLabel(value.isEmpty ? placeholder : value, size: theme.size_mobile_body, weight: .regular, color: value.isEmpty ? theme.secondary : theme.text, line: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // The placeholder text sizes the field and the TextField is laid over it, so the field
                // is one line of the field font on every platform and SDK. A TextField prompt does not
                // give that: built with Xcode 26.6 on macOS, an empty field with a prompt measured 58 pt.
                Text(placeholder.isEmpty ? " " : placeholder)
                    .modifier(KitFieldFont(size: theme.size_mobile_body))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .opacity(value.isEmpty ? 1 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                    .overlay(alignment: .leading) {
                        TextField("", text: $value)
                            .textFieldStyle(.plain)
                            .modifier(KitFieldFont(size: theme.size_mobile_body))
                            .foregroundStyle(theme.text)
                            .disabled(!enabled)
                            .accessibilityLabel(Text(placeholder))
                    }
            }
            if showsClear && !value.isEmpty {
                KitHit(
                    enabled: enabled,
                    label: RFDesignStrings.text("kit.clear"),
                    hitTag: tag.map { $0 + "-clear" },
                    action: { value = "" }
                ) {
                    KitIcon(name: "circle-x", size: KitMetrics.searchIcon, tint: theme.secondary)
                        .frame(width: KitMetrics.searchIcon, height: KitMetrics.searchIcon)
                        .kitTag(tag.map { $0 + "-clear-icon" })
                }
            }
        }
        .padding(.horizontal, KitMetrics.searchPad)
        .padding(.vertical, KitMetrics.tagPadV)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.search)
        .background(theme.surface, in: shape)
        .overlay { if focused { shape.strokeBorder(theme.focus, lineWidth: KitMetrics.focusRing) } }
        .opacity(enabled ? 1 : KitMetrics.disabledAlpha)
        .kitTag(tag)
    }
}
