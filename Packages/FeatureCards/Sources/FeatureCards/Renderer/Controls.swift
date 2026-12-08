// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RamfluxCore
import AppData
import RFDesign
import RFLocalization

enum CardButtonStyleHelper {
    struct Palette {
        let foreground: Color
        let fill: Color
        let border: Color?
    }

    static func palette(variant: String, enabled: Bool, theme: RFTheme) -> Palette {
        switch variant {
        case "primary":
            Palette(
                foreground: enabled ? theme.on_primary : theme.control,
                fill: enabled ? theme.primary : theme.surface,
                border: nil
            )
        case "danger":
            Palette(
                foreground: enabled ? theme.on_danger : theme.control,
                fill: enabled ? theme.danger : theme.surface,
                border: nil
            )
        case "borderless":
            Palette(
                foreground: enabled ? theme.text : theme.control,
                fill: .clear,
                border: nil
            )
        default:
            Palette(
                foreground: enabled ? theme.text : theme.control,
                fill: enabled ? theme.surface_white : theme.surface,
                border: enabled ? theme.text : theme.surface
            )
        }
    }
}

/// A Button sends `activate` only when the card is actionable; the label shows "Submitting..." while its own submit is
/// in flight. A consumed button stays disabled until the signed update.
struct CardButtonView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let variant = node.attrs["variant"]?.string ?? "default"
        let enabled = context.actionable && node.attrs["disabled"]?.bool != true
        let busy = context.phase == .submitting && context.local.pressedKey == node.key
        let label = context.tree.children(of: node.key).compactMap { $0.attrs["text"]?.string }.joined(separator: " ")
        let style = CardButtonStyleHelper.palette(variant: variant, enabled: enabled, theme: theme)
        Button {
            guard enabled else { return }
            context.local.pressedKey = node.key
            context.onEvent(node.key, .activate)
        } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.small).tint(style.foreground) }
                Text(busy ? FeatureCardsStrings.text("cards.chip.submitting", locale: locale) : RFUntrustedText(label, kind: .identity).text)
                    .lineLimit(2)
            }
            .rfFont(.size(theme.size_button), weight: .medium)
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 12)
            .frame(minWidth: 64, minHeight: 44)
            .background(style.fill, in: RoundedRectangle(cornerRadius: theme.radius_button))
            .overlay {
                if let border = style.border {
                    RoundedRectangle(cornerRadius: theme.radius_button).strokeBorder(border, lineWidth: KitMetrics.stroke)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// A TextField keeps its draft locally while focused and sends `input` on each edit; the pool merges queued inputs.
/// Errors show once the field has lost focus.
struct CardTextFieldView: View {
    let node: CardNode
    let context: CardContext
    @FocusState private var focused: Bool
    @State private var text = ""
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let label = node.attrs["label"]?.string ?? ""
        let placeholder = RFUntrustedText(node.attrs["placeholder"]?.string ?? "", kind: .identity).text
        let variant = node.attrs["variant"]?.string ?? "shortText"
        let editable = context.editable && node.attrs["disabled"]?.bool != true
        let errors = cardErrors(node.attrs["errors"])
        let showErrors = !errors.isEmpty && context.local.touched.contains(node.key)
        VStack(alignment: .leading, spacing: 6) {
            Text(RFUntrustedText(label, kind: .identity).text).rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
            if variant == "obscured" {
                Text(FeatureCardsStrings.text("cards.contentUnavailable", locale: locale)).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
            } else {
                TextField(
                    placeholder,
                    text: $text,
                    prompt: placeholder.isEmpty ? nil : Text(verbatim: placeholder).foregroundStyle(theme.secondary),
                    axis: variant == "longText" ? .vertical : .horizontal
                )
                    .lineLimit(variant == "longText" ? 3...8 : 1...1)
                    .rfFont(.body)
                    .foregroundStyle(editable ? theme.text : theme.control)
                    .focused($focused)
                    .disabled(!editable)
                    .modifier(CardNumberKeyboard(number: variant == "number"))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: variant == "longText" ? 88 : 48, alignment: .topLeading)
                    .background(editable ? theme.input : theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_input))
                    .overlay {
                        RoundedRectangle(cornerRadius: theme.radius_input)
                            .strokeBorder(showErrors ? theme.danger : theme.input_border, lineWidth: focused ? 2 : KitMetrics.stroke)
                    }
            }
            if showErrors {
                ForEach(errors, id: \.self) { Text(RFUntrustedText($0, kind: .messageBody).text).rfFont(.caption).foregroundStyle(theme.danger) }
            }
        }
        .onAppear { text = node.attrs["value"]?.string ?? "" }
        .onChange(of: node.attrs["value"]?.string ?? "") { _, value in if !focused { text = value } }
        .onChange(of: text) { _, value in
            if focused, editable { context.onEvent(node.key, .input(.string(value))) }
        }
        .onChange(of: focused) { _, now in if !now { context.local.touched.insert(node.key) } }
    }
}

/// Numeric keyboard for number fields on phones.
private struct CardNumberKeyboard: ViewModifier {
    let number: Bool
    func body(content: Content) -> some View {
        #if os(iOS)
        content.keyboardType(number ? .decimalPad : .default)
        #else
        content
        #endif
    }
}

enum CardCheckBoxHelper {
    enum Variant: Equatable, Sendable {
        case checkbox
        case toggle
    }

    static func variant(from raw: String?) -> Variant {
        raw == "toggle" ? .toggle : .checkbox
    }
}

struct CardCheckBoxView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme

    var body: some View {
        let on = node.attrs["value"]?.bool == true
        let editable = context.editable && node.attrs["disabled"]?.bool != true
        let variant = CardCheckBoxHelper.variant(from: node.attrs["variant"]?.string)
        let label = RFUntrustedText(node.attrs["label"]?.string ?? "", kind: .identity).text
        let errors = cardErrors(node.attrs["errors"])
        VStack(alignment: .leading, spacing: 4) {
            if variant == .toggle {
                HStack(spacing: 12) {
                    Text(verbatim: label)
                        .rfFont(.body)
                        .foregroundStyle(editable ? theme.text : theme.control)
                    Spacer(minLength: 0)
                    KitSwitch(
                        checked: on,
                        onChecked: { next in
                            guard editable else { return }
                            context.local.touched.insert(node.key)
                            context.onEvent(node.key, .input(.bool(next)))
                        },
                        enabled: editable,
                        label: label
                    )
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard editable else { return }
                    context.local.touched.insert(node.key)
                    context.onEvent(node.key, .input(.bool(!on)))
                }
            } else {
                Button {
                    guard editable else { return }
                    context.local.touched.insert(node.key)
                    context.onEvent(node.key, .input(.bool(!on)))
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: theme.radius_xs)
                            .fill(on ? (editable ? theme.primary : theme.control) : theme.input)
                            .overlay {
                                if on {
                                    KitIcon(name: "check", size: 14, tint: theme.on_primary)
                                } else {
                                    RoundedRectangle(cornerRadius: theme.radius_xs).strokeBorder(editable ? theme.control : theme.line_strong, lineWidth: KitMetrics.stroke)
                                }
                            }
                            .frame(width: 18, height: 18)
                        Text(verbatim: label)
                            .rfFont(.body).foregroundStyle(editable ? theme.text : theme.control)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!editable)
            }
            if context.local.touched.contains(node.key), !errors.isEmpty {
                ForEach(errors, id: \.self) { Text(RFUntrustedText($0, kind: .messageBody).text).rfFont(.caption).foregroundStyle(theme.danger) }
            }
        }
    }
}

struct CardChoiceOption: Equatable, Sendable {
    let label: String
    let value: String
    let description: String?
    let variant: String

    static func parse(_ raw: [JSONValue]?) -> [CardChoiceOption] {
        (raw ?? []).map {
            CardChoiceOption(
                label: $0["label"]?.string ?? "",
                value: $0["value"]?.string ?? "",
                description: $0["description"]?.string,
                variant: $0["variant"]?.string ?? "default"
            )
        }
    }
}

enum CardChoiceStyleHelper {
    struct RowPalette {
        let labelColor: Color
        let labelWeight: Font.Weight
        let accentColor: Color
        let onAccentColor: Color
        let unselectedBorder: Color
    }

    struct ChipPalette {
        let foreground: Color
        let fill: Color
        let border: Color
        let weight: Font.Weight
    }

    static func rowPalette(variant: String, editable: Bool, theme: RFTheme) -> RowPalette {
        switch variant {
        case "danger":
            RowPalette(
                labelColor: editable ? theme.danger : theme.control,
                labelWeight: .medium,
                accentColor: editable ? theme.danger : theme.control,
                onAccentColor: theme.on_danger,
                unselectedBorder: editable ? theme.danger : theme.control
            )
        case "primary":
            RowPalette(
                labelColor: editable ? theme.text : theme.control,
                labelWeight: .semibold,
                accentColor: editable ? theme.primary : theme.control,
                onAccentColor: theme.on_primary,
                unselectedBorder: editable ? theme.primary : theme.control
            )
        default:
            RowPalette(
                labelColor: editable ? theme.text : theme.control,
                labelWeight: .regular,
                accentColor: editable ? theme.primary : theme.control,
                onAccentColor: theme.on_primary,
                unselectedBorder: theme.control
            )
        }
    }

    static func chipPalette(variant: String, selected: Bool, editable: Bool, theme: RFTheme) -> ChipPalette {
        if !editable {
            return ChipPalette(
                foreground: theme.control,
                fill: theme.surface,
                border: theme.line_strong,
                weight: .regular
            )
        }
        switch variant {
        case "danger":
            return ChipPalette(
                foreground: selected ? theme.on_danger : theme.danger,
                fill: selected ? theme.danger : theme.danger_bg,
                border: theme.danger,
                weight: .medium
            )
        case "primary":
            return ChipPalette(
                foreground: selected ? theme.on_primary : theme.text,
                fill: selected ? theme.primary : theme.surface_white,
                border: theme.primary,
                weight: .semibold
            )
        default:
            return ChipPalette(
                foreground: selected ? theme.on_primary : theme.text,
                fill: selected ? theme.primary : theme.surface_white,
                border: selected ? theme.primary : theme.line_strong,
                weight: .regular
            )
        }
    }
}

/// Checkbox rows (multiple selection) or radio rows (mutually exclusive), or chips. Options are sent in the order the
/// tree lists them. Shows an inline filter field when `filterable == true` or there are more than six options.
struct CardChoicePickerView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var filterText = ""

    var body: some View {
        let options = CardChoiceOption.parse(node.attrs["options"]?.array)
        let selected = Set((node.attrs["value"]?.array ?? []).compactMap(\.string))
        let exclusive = node.attrs["variant"]?.string == "mutuallyExclusive"
        let editable = context.editable && node.attrs["disabled"]?.bool != true
        let chips = node.attrs["displayStyle"]?.string == "chips"
        let filterable = node.attrs["filterable"]?.bool == true || options.count > 6
        let errors = cardErrors(node.attrs["errors"])
        let showErrors = !errors.isEmpty && context.local.touched.contains(node.key)
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visibleOptions = query.isEmpty ? options : options.filter {
            $0.label.lowercased().contains(query)
                || $0.value.lowercased().contains(query)
                || ($0.description?.lowercased().contains(query) ?? false)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(RFUntrustedText(node.attrs["label"]?.string ?? "", kind: .identity).text)
                .rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
            if filterable {
                HStack(spacing: 6) {
                    KitIcon(name: "search", size: 14, tint: theme.secondary)
                    TextField(FeatureCardsStrings.text("cards.choice.filter", locale: locale), text: $filterText)
                        .rfFont(.size(theme.size_secondary))
                        .foregroundStyle(theme.text)
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            KitIcon(name: "x", size: 12, tint: theme.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(RFDesignStrings.text("kit.clear", locale: locale)))
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(theme.input, in: RoundedRectangle(cornerRadius: theme.radius_input))
                .overlay {
                    RoundedRectangle(cornerRadius: theme.radius_input)
                        .strokeBorder(theme.input_border, lineWidth: KitMetrics.stroke)
                }
            }
            if visibleOptions.isEmpty && !options.isEmpty {
                Text(FeatureCardsStrings.text("cards.choice.noMatches", locale: locale))
                    .rfFont(.size(theme.size_secondary))
                    .foregroundStyle(theme.secondary)
                    .padding(.vertical, 4)
            } else if chips {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(visibleOptions, id: \.value) { option in
                        let on = selected.contains(option.value)
                        let style = CardChoiceStyleHelper.chipPalette(variant: option.variant, selected: on, editable: editable, theme: theme)
                        let cleanDesc = option.description.map { RFUntrustedText($0, kind: .messageBody).text } ?? ""
                        Button { choose(option.value, in: options, selected: selected, exclusive: exclusive, node: node, context: context) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RFUntrustedText(option.label, kind: .identity).text)
                                    .rfFont(.size(theme.size_button), weight: style.weight)
                                    .foregroundStyle(style.foreground)
                                if !cleanDesc.isEmpty {
                                    Text(verbatim: cleanDesc)
                                        .rfFont(.caption)
                                        .foregroundStyle(on ? style.foreground.opacity(0.85) : theme.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, cleanDesc.isEmpty ? 0 : 6)
                            .frame(minHeight: 40)
                            .background(style.fill, in: RoundedRectangle(cornerRadius: theme.radius_chip))
                            .overlay { RoundedRectangle(cornerRadius: theme.radius_chip).strokeBorder(style.border, lineWidth: KitMetrics.stroke) }
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable)
                    }
                }
            } else {
                ForEach(visibleOptions, id: \.value) { option in
                    let on = selected.contains(option.value)
                    let style = CardChoiceStyleHelper.rowPalette(variant: option.variant, editable: editable, theme: theme)
                    let cleanDesc = option.description.map { RFUntrustedText($0, kind: .messageBody).text } ?? ""
                    Button { choose(option.value, in: options, selected: selected, exclusive: exclusive, node: node, context: context) } label: {
                        HStack(alignment: cleanDesc.isEmpty ? .center : .top, spacing: 12) {
                            Group {
                                if exclusive {
                                    Circle().strokeBorder(on ? style.accentColor : style.unselectedBorder, lineWidth: on ? 1.5 : KitMetrics.stroke)
                                        .overlay { if on { Circle().fill(style.accentColor).padding(5) } }
                                        .frame(width: 18, height: 18)
                                } else {
                                    RoundedRectangle(cornerRadius: theme.radius_xs)
                                        .fill(on ? style.accentColor : theme.input)
                                        .overlay {
                                            if on { KitIcon(name: "check", size: 14, tint: style.onAccentColor) }
                                            else { RoundedRectangle(cornerRadius: theme.radius_xs).strokeBorder(style.unselectedBorder, lineWidth: KitMetrics.stroke) }
                                        }
                                        .frame(width: 18, height: 18)
                                }
                            }
                            .padding(.top, cleanDesc.isEmpty ? 0 : 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RFUntrustedText(option.label, kind: .identity).text)
                                    .rfFont(.body, weight: style.labelWeight)
                                    .foregroundStyle(style.labelColor)
                                if !cleanDesc.isEmpty {
                                    Text(verbatim: cleanDesc)
                                        .rfFont(.size(theme.size_secondary))
                                        .foregroundStyle(editable ? theme.secondary : theme.control)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, cleanDesc.isEmpty ? 0 : 4)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!editable)
                }
            }
            if showErrors {
                ForEach(errors, id: \.self) {
                    Text(RFUntrustedText($0, kind: .messageBody).text).rfFont(.caption).foregroundStyle(theme.danger)
                }
            }
        }
    }

    private func choose(_ value: String, in options: [CardChoiceOption], selected: Set<String>, exclusive: Bool,
                        node: CardNode, context: CardContext) {
        guard context.editable else { return }
        context.local.touched.insert(node.key)
        let next: Set<String>
        if exclusive { next = [value] } else if selected.contains(value) { next = selected.subtracting([value]) } else { next = selected.union([value]) }
        let ordered = options.map(\.value).filter { next.contains($0) }
        context.onEvent(node.key, .input(.array(ordered.map { .string($0) })))
    }
}

/// A slider sends its value once a drag ends. Supports optional discrete `steps`.
struct CardSliderView: View {
    let node: CardNode
    let context: CardContext
    @State private var dragging: Double?
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let low = node.attrs["min"]?.cardDouble ?? 0
        let high = node.attrs["max"]?.cardDouble ?? 1
        let range = low < high ? low...high : 0...1
        let value = min(max(node.attrs["value"]?.cardDouble ?? low, range.lowerBound), range.upperBound)
        let editable = context.editable && node.attrs["disabled"]?.bool != true
        let steps = node.attrs["steps"]?.cardInt
        let strideStep: Double? = steps.flatMap { $0 >= 1 ? (range.upperBound - range.lowerBound) / Double($0) : nil }
        let binding = Binding(get: { dragging ?? value }, set: { dragging = $0 })
        let onEditingChanged: (Bool) -> Void = { editing in
            guard !editing, let final = dragging else { return }
            guard context.editable else { return }
            context.onEvent(node.key, .input(.number(final)))
            context.local.touched.insert(node.key)
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(RFUntrustedText(node.attrs["label"]?.string ?? "", kind: .identity).text)
                    .rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
                Spacer(minLength: 0)
                Text(dragging ?? value, format: .number.locale(context.formatLocale))
                    .rfFont(.size(theme.size_meta))
                    .monospacedDigit()
                    .foregroundStyle(theme.secondary)
            }
            if let strideStep, strideStep > 0 {
                Slider(value: binding, in: range, step: strideStep, onEditingChanged: onEditingChanged)
                    .disabled(!editable)
                    .tint(theme.primary)
            } else {
                Slider(value: binding, in: range, onEditingChanged: onEditingChanged)
                    .disabled(!editable)
                    .tint(theme.primary)
            }
        }
        .onChange(of: value) { _, _ in dragging = nil }
    }
}

/// A date or date-time field with the system picker and optional `min`/`max` range bounds.
/// Date-only values are sent as `yyyy-MM-dd`, date-times as RFC 3339.
struct CardDateTimeView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme

    var body: some View {
        let withDate = node.attrs["enableDate"]?.bool ?? true
        let withTime = node.attrs["enableTime"]?.bool ?? false
        let value = node.attrs["value"]?.string ?? ""
        let editable = context.editable && node.attrs["disabled"]?.bool != true
        let label = RFUntrustedText(node.attrs["label"]?.string ?? "", kind: .identity).text
        let minDate = node.attrs["min"]?.string.flatMap { CardDates.parse($0, withTime: withTime) }
        let maxDate = node.attrs["max"]?.string.flatMap { CardDates.parse($0, withTime: withTime) }
        if !withDate && !withTime {
            HStack {
                Text(label).rfFont(.size(theme.size_secondary), weight: .medium)
                Spacer(minLength: 0)
                Text(RFUntrustedText(value, kind: .identity).text).rfFont(.body)
            }
        } else {
            let rawParsed = CardDates.parse(value, withTime: withTime) ?? Date()
            let clamped = Self.clamp(rawParsed, min: minDate, max: maxDate)
            let binding = Binding(get: { clamped }, set: { next in
                guard editable else { return }
                context.local.touched.insert(node.key)
                context.onEvent(node.key, .input(.string(CardDates.format(next, withTime: withTime))))
            })
            let components: DatePickerComponents = withTime ? (withDate ? [.date, .hourAndMinute] : [.hourAndMinute]) : [.date]
            Group {
                if let minDate, let maxDate, minDate <= maxDate {
                    DatePicker(selection: binding, in: minDate...maxDate, displayedComponents: components) {
                        Text(label).rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
                    }
                } else if let minDate {
                    DatePicker(selection: binding, in: minDate..., displayedComponents: components) {
                        Text(label).rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
                    }
                } else if let maxDate {
                    DatePicker(selection: binding, in: ...maxDate, displayedComponents: components) {
                        Text(label).rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
                    }
                } else {
                    DatePicker(selection: binding, displayedComponents: components) {
                        Text(label).rfFont(.size(theme.size_secondary), weight: .medium).foregroundStyle(theme.text)
                    }
                }
            }
            .environment(\.locale, context.formatLocale)
            .environment(\.calendar, withTime ? Calendar.current : CardDates.utcCalendar)
            .disabled(!editable)
        }
    }

    static func clamp(_ date: Date, min minDate: Date?, max maxDate: Date?) -> Date {
        var result = date
        if let minDate, result < minDate { result = minDate }
        if let maxDate, result > maxDate { result = maxDate }
        return result
    }
}
