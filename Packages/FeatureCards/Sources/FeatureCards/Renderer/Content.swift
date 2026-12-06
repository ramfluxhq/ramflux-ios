// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import SwiftUI
import RamfluxCore
import AppData
import RFDesign
import RFLocalization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// An image node. The pixels come from the Image host slot of the node: the SDK resolved the card's attachment selector to
/// an object, and the host reads it through the object API (checked and decoded within the limits). Until they arrive the
/// box shows the photo icon; a slot with no object, a failed read or a refused decode shows "Image unavailable". A URL,
/// a path or a data URI in the tree is never loaded. The description is the accessible name; a tap opens the full view.
struct CardImageView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.cardImageProvider) private var provider
    @State private var loaded: CardImageResult?
    @State private var fullScreen = false

    var body: some View {
        let variant = node.attrs["variant"]?.string ?? "mediumFeature"
        let description = RFUntrustedText(node.attrs["description"]?.string ?? "", kind: .identity).text
        let attachment = context.slot(for: node.key)?.fields["attachment"]
        let box = RoundedRectangle(cornerRadius: variant == "avatar" ? theme.radius_full : theme.radius_md)
        ZStack {
            box.fill(theme.surface)
            switch loaded {
            case .image(let image)?:
                CardPixels(image: image, fit: node.attrs["fit"]?.string ?? "fill")
            case .unavailable?:
                if variant == "icon" || variant == "avatar" {
                    Image(systemName: "photo").foregroundStyle(theme.control)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.system(size: 24)).foregroundStyle(theme.control)
                        Text(FeatureCardsStrings.text("cards.image.unavailable", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                    }
                }
            case nil:
                Image(systemName: "photo").font(.system(size: variant == "icon" || variant == "avatar" ? 14 : 24)).foregroundStyle(theme.control)
            }
        }
        .modifier(CardImageGeometry(variant: variant))
        .clipShape(box)
        .contentShape(box)
        .onTapGesture { if case .image? = loaded { fullScreen = true } }
        .accessibilityLabel(Text(verbatim: description))
        .accessibilityAddTraits(isLoaded ? .isButton : .isImage)
        .accessibilityHint(isLoaded ? Text(FeatureCardsStrings.text("cards.image.view", locale: locale)) : Text(verbatim: ""))
        .task(id: identity(attachment)) {
            loaded = nil
            loaded = await provider.load(context.surfaceRef, attachment)
        }
        .sheet(isPresented: $fullScreen) {
            if case .image(let image)? = loaded {
                CardImageFullView(image: image, description: description, onClose: { fullScreen = false })
                    .presentationDetents([.large])
            }
        }
    }

    private var isLoaded: Bool { if case .image? = loaded { true } else { false } }

    /// The object and digest the slot names: a signed update that selects another object loads again.
    private func identity(_ attachment: JSONValue?) -> String {
        guard case .object(let selector) = CardImageSource.parse(attachment) else { return "unavailable" }
        return selector.objectID + "|" + selector.manifestDigest
    }
}

/// The decoded pixels in the node's box, placed by the `fit` attribute (object-fit: fill, contain, cover, none, scale-down).
private struct CardPixels: View {
    let image: CardImage
    let fit: String

    var body: some View {
        let picture = Image(decorative: image.cgImage, scale: 1)
        switch fit {
        case "contain": picture.resizable().scaledToFit()
        case "cover": picture.resizable().scaledToFill()
        case "none": picture
        case "scale-down": picture.resizable().scaledToFit().frame(maxWidth: CGFloat(image.cgImage.width), maxHeight: CGFloat(image.cgImage.height))
        default: picture.resizable()
        }
    }
}

/// The full-screen view of a card image (spec 4.15): on the page background, image fitted with contain, the description
/// below in the secondary colour, closed by the button or a swipe down.
private struct CardImageFullView: View {
    let image: CardImage
    let description: String
    let onClose: () -> Void
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: theme.gap) {
            HStack {
                Spacer(minLength: 0)
                Button(action: onClose) { Image(systemName: "xmark").padding(theme.gap) }
                    .accessibilityLabel(Text(FeatureCardsStrings.text("cards.modal.close", locale: locale)))
                    .accessibilityIdentifier("card-image-close")
            }
            Image(decorative: image.cgImage, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
            if !description.isEmpty { Text(verbatim: description).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary).multilineTextAlignment(.center) }
        }
        .padding(theme.gap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg.ignoresSafeArea())
        .gesture(DragGesture(minimumDistance: 24).onEnded { if $0.translation.height > 80 { onClose() } })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card-image-full")
    }
}

private struct CardImageGeometry: ViewModifier {
    let variant: String
    func body(content: Content) -> some View {
        switch variant {
        case "icon": content.frame(width: 24, height: 24)
        case "avatar": content.frame(width: 40, height: 40)
        case "smallFeature": content.frame(width: 96, height: 96)
        case "header": content.frame(maxWidth: .infinity).aspectRatio(2, contentMode: .fit).frame(maxHeight: 240)
        case "largeFeature": content.frame(maxWidth: .infinity).aspectRatio(4.0 / 3.0, contentMode: .fit).frame(maxHeight: 420)
        default: content.frame(maxWidth: .infinity).aspectRatio(16.0 / 9.0, contentMode: .fit).frame(maxHeight: 280)
        }
    }
}

/// The task status as the runtime reports it. The status is untrusted and only shapes the chip, the glyphs and the progress.
struct CardTaskView: View {
    let node: CardNode
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let status = node.attrs["status"]?.string ?? "pending"
        let steps = (node.attrs["steps"]?.array ?? []).map { (status: $0["status"]?.string ?? "pending", text: $0["text"]?.string ?? "") }
        let completed = steps.filter { $0.status == "completed" }.count
        let progress = node.attrs["progress"]?.cardInt
        let owner = RFUntrustedText(node.attrs["owner"]?.string ?? "", kind: .identity).text
        let title = RFUntrustedText(node.attrs["title"]?.string ?? "", kind: .identity).text
        VStack(alignment: .leading, spacing: 8) {
            CardChip(text: FeatureCardsStrings.text("cards.task.status.\(status)", locale: locale), tone: taskTone(status))
            Text(owner.isEmpty ? title : FeatureCardsStrings.format("cards.task.ownerTitle", owner, title, locale: locale)).rfFont(.size(theme.size_subheading), weight: .semibold).foregroundStyle(theme.text)
            if let requester = node.attrs["requester"]?.string, !requester.isEmpty {
                Text(RFUntrustedText(requester, kind: .messageBody).text).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
            }
            if let progress {
                HStack(spacing: 8) {
                    ProgressView(value: Double(min(max(progress, 0), 100)), total: 100).tint(theme.primary)
                    Text(FeatureCardsStrings.format("cards.task.progress", progress, locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                }
            } else if status == "running" {
                ProgressView().progressViewStyle(.linear).tint(theme.primary)
            }
            if steps.count <= 3 {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in CardStepRow(status: step.status, text: step.text) }
            } else {
                DisclosureGroup(FeatureCardsStrings.format("cards.task.steps", completed, steps.count, locale: locale)) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in CardStepRow(status: step.status, text: step.text) }
                }
                .rfFont(.size(theme.size_secondary))
            }
            if status == "refused" {
                Text(FeatureCardsStrings.text("cards.task.refusedNote", locale: locale)).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func taskTone(_ status: String) -> CardChipTone {
        switch status {
        case "completed": .success
        case "refused": .danger
        default: .neutral
        }
    }
}

private struct CardStepRow: View {
    let status: String
    let text: String
    @Environment(\.rfTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            glyph.frame(width: 14, height: 14)
            Text(RFUntrustedText(text, kind: .identity).text)
                .rfFont(.size(theme.size_secondary), weight: status == "running" ? .semibold : .regular)
                .foregroundStyle(status == "running" ? theme.text : theme.secondary)
        }
        .frame(minHeight: 28, alignment: .leading)
    }

    @ViewBuilder private var glyph: some View {
        switch status {
        case "running": ProgressView().controlSize(.small)
        case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success)
        case "refused": Image(systemName: "xmark.circle.fill").foregroundStyle(theme.danger)
        case "delivered": Image(systemName: "circle.fill").foregroundStyle(theme.secondary).scaleEffect(0.5)
        case "cancelled": Image(systemName: "slash.circle").foregroundStyle(theme.control)
        default: Image(systemName: "circle").foregroundStyle(theme.control)
        }
    }
}

/// Pure math & formatting helpers for `CardChartView`, matching PRX Console's `A2UiCharts`.
enum CardChartMath {
    /// Computes a clean Y-axis upper bound divisible into 4 nice intervals.
    static func niceAxisUpper(_ rawMax: Double) -> Double {
        guard rawMax > 0, rawMax.isFinite else { return 1 }
        let roughStep = rawMax / 4.0
        let pow10 = pow(10.0, floor(log10(roughStep)))
        let frac = roughStep / pow10
        let niceFrac: Double
        if frac <= 1 {
            niceFrac = 1
        } else if frac <= 2 {
            niceFrac = 2
        } else if frac <= 2.5 {
            niceFrac = 2.5
        } else if frac <= 5 {
            niceFrac = 5
        } else {
            niceFrac = 10
        }
        return niceFrac * pow10 * 4.0
    }

    /// Computes padded Y-axis bounds for a set of scaled values.
    static func bounds(values: [Double]) -> (min: Double, max: Double) {
        var maxVal = 0.0
        var minVal = 0.0
        for value in values where value.isFinite {
            if value > maxVal { maxVal = value }
            if value < minVal { minVal = value }
        }
        if maxVal == minVal { maxVal = minVal + 1 }
        if minVal >= 0 {
            let upper = niceAxisUpper(maxVal * 1.08)
            return (0, upper > 0 ? upper : 1)
        }
        let range = maxVal - minVal
        let paddedMax = maxVal + range * 0.12
        let paddedMin = minVal - range * 0.1
        return (paddedMin, paddedMax > paddedMin ? paddedMax : paddedMin + 1)
    }

    /// Formats an axis tick or bar value compactly with `K` / `M` suffixes.
    static func formatAxisNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let absVal = abs(value)
        if absVal >= 1_000_000 {
            return stripTrailingZero(String(format: "%.1f", value / 1_000_000)) + "M"
        }
        if absVal >= 1_000 {
            return stripTrailingZero(String(format: "%.1f", value / 1_000)) + "K"
        }
        if value.rounded() == value, absVal < 9_007_199_254_740_991 {
            return String(Int64(value))
        }
        return stripTrailingZero(String(format: "%.1f", value))
    }

    /// Computes the nearest X point index for a horizontal gesture position.
    static func nearestIndex(x: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard count > 0, width > 0 else { return nil }
        let pitch = width / CGFloat(count)
        let raw = Int(floor(x / pitch))
        return min(max(raw, 0), count - 1)
    }

    private static func stripTrailingZero(_ text: String) -> String {
        text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}

/// A line or bar chart with Y-axis tick labels, nice bounds, interactive tap/drag readout,
/// x labels (at most four) and a complete table alternative.
struct CardChartView: View {
    let node: CardNode
    let context: CardContext
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var selectedIndex: Int?

    var body: some View {
        let series = (node.attrs["series"]?.array ?? []).map { row in
            CardSeries(label: row["label"]?.string ?? "",
                       points: (row["points"]?.array ?? []).map { (label: $0["label"]?.string ?? "", value: $0["value"]?.cardDouble ?? 0) })
        }
        let scale = max(node.attrs["scale"]?.cardDouble ?? 1, 1)
        let unit = RFUntrustedText(node.attrs["unit"]?.string ?? "", kind: .identity).text
        let bars = node.attrs["kind"]?.string == "bar"
        let count = series.map { $0.points.count }.max() ?? 0
        let table = context.local.tableMode.contains(node.key)
        let activeIndex = selectedIndex.flatMap { $0 < count ? $0 : nil }
        let scaledValues = series.flatMap { $0.points.map { $0.value / scale } }
        let bounds = CardChartMath.bounds(values: scaledValues)
        let span = max(bounds.max - bounds.min, 1e-9)
        let yTicks: [Double] = (0...4).reversed().map { step in
            bounds.min + (bounds.max - bounds.min) * Double(step) / 4.0
        }
        let yAxisWidth: CGFloat = 40
        let canvasHeight: CGFloat = 152
        let topPad: CGFloat = 16
        let bottomPad: CGFloat = 6

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: unit).rfFont(.caption).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                Button {
                    selectedIndex = nil
                    if table { context.local.tableMode.remove(node.key) } else { context.local.tableMode.insert(node.key) }
                } label: {
                    Image(systemName: table ? "chart.xyaxis.line" : "tablecells").foregroundStyle(theme.secondary).frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(FeatureCardsStrings.text(table ? "cards.chart.chart" : "cards.chart.table", locale: locale)))
            }
            if count == 0 {
                Text(FeatureCardsStrings.text("cards.chart.empty", locale: locale)).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else if table {
                CardChartTable(series: series, scale: scale)
            } else {
                headerStrip(series: series, scale: scale, unit: unit, activeIndex: activeIndex)

                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(Array(yTicks.enumerated()), id: \.offset) { idx, tick in
                            Text(verbatim: CardChartMath.formatAxisNumber(tick))
                                .rfFont(.caption)
                                .monospacedDigit()
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if idx < yTicks.count - 1 { Spacer(minLength: 0) }
                        }
                    }
                    .frame(width: yAxisWidth, height: canvasHeight, alignment: .trailing)
                    .padding(.top, max(0, topPad - 7))
                    .padding(.bottom, max(0, bottomPad - 7))

                    GeometryReader { proxy in
                        Canvas { gc, size in
                            let plotTop = topPad
                            let plotHeight = max(size.height - topPad - bottomPad, 1)
                            let yAt: (Double) -> CGFloat = { value in
                                plotTop + plotHeight * CGFloat(1 - (value - bounds.min) / span)
                            }

                            for (tickIdx, tickVal) in yTicks.enumerated() {
                                let y = plotTop + plotHeight * CGFloat(tickIdx) / 4.0
                                var grid = Path()
                                grid.move(to: CGPoint(x: 0, y: y))
                                grid.addLine(to: CGPoint(x: size.width, y: y))
                                let isBaseline = abs(tickVal) < 1e-9 || tickIdx == yTicks.count - 1
                                let style = StrokeStyle(lineWidth: 1, dash: isBaseline ? [] : [3, 3])
                                gc.stroke(grid, with: .color(theme.line), style: style)
                            }

                            let pitch = count > 0 ? size.width / CGFloat(count) : size.width

                            if let activeIndex {
                                let guideX = (CGFloat(activeIndex) + 0.5) * pitch
                                var guide = Path()
                                guide.move(to: CGPoint(x: guideX, y: plotTop))
                                guide.addLine(to: CGPoint(x: guideX, y: plotTop + plotHeight))
                                gc.stroke(guide, with: .color(theme.line_strong.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            }

                            for (index, item) in series.enumerated() {
                                let color = index == 0 ? theme.chart_1 : theme.chart_2
                                let points = item.points.enumerated().map { position, point in
                                    (position: position, value: point.value / scale,
                                     pt: CGPoint(x: (CGFloat(position) + 0.5) * pitch, y: yAt(point.value / scale)))
                                }
                                if bars {
                                    let seriesCount = max(series.count, 1)
                                    let innerW = min(pitch * 0.72, CGFloat(seriesCount) * 28)
                                    let barGap: CGFloat = seriesCount > 1 ? 2 : 0
                                    let barW = max(6, (innerW - barGap * CGFloat(seriesCount - 1)) / CGFloat(seriesCount))
                                    let baseY = yAt(max(bounds.min, 0))
                                    for entry in points {
                                        let groupLeft = (CGFloat(entry.position) + 0.5) * pitch - innerW / 2
                                        let x = groupLeft + CGFloat(index) * (barW + barGap)
                                        let topY = min(entry.pt.y, baseY)
                                        let barH = max(2, abs(baseY - entry.pt.y))
                                        let rect = CGRect(x: x, y: topY, width: barW, height: barH)
                                        let upward = entry.value >= 0
                                        let cornerRadius = min(4, barW / 2, barH / 2)
                                        let radii = RectangleCornerRadii(
                                            topLeading: upward ? cornerRadius : 0,
                                            bottomLeading: upward ? 0 : cornerRadius,
                                            bottomTrailing: upward ? 0 : cornerRadius,
                                            topTrailing: upward ? cornerRadius : 0
                                        )
                                        let dimmed = activeIndex != nil && activeIndex != entry.position
                                        gc.fill(Path(roundedRect: rect, cornerRadii: radii), with: .color(color.opacity(dimmed ? 0.45 : 0.94)))
                                        if seriesCount == 1, count <= 8 {
                                            let labelText = Text(verbatim: CardChartMath.formatAxisNumber(entry.value))
                                                .font(.system(size: 10).monospacedDigit())
                                                .foregroundStyle(theme.secondary)
                                            gc.draw(labelText, at: CGPoint(x: x + barW / 2, y: max(7, topY - 8)), anchor: .center)
                                        }
                                    }
                                } else if let first = points.first {
                                    var path = Path()
                                    path.move(to: first.pt)
                                    for entry in points.dropFirst() { path.addLine(to: entry.pt) }
                                    let dash: [CGFloat] = index == 0 ? [] : [4, 3]
                                    gc.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round, dash: dash))
                                    for entry in points {
                                        let isSelected = activeIndex == entry.position
                                        let radius: CGFloat = isSelected ? 5 : 3.25
                                        let circleRect = CGRect(x: entry.pt.x - radius, y: entry.pt.y - radius, width: radius * 2, height: radius * 2)
                                        let circle = Path(ellipseIn: circleRect)
                                        gc.fill(circle, with: .color(theme.surface_white))
                                        gc.stroke(circle, with: .color(color), lineWidth: 2)
                                    }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { gesture in
                                    selectedIndex = CardChartMath.nearestIndex(x: gesture.location.x, width: proxy.size.width, count: count)
                                }
                        )
                    }
                    .frame(height: canvasHeight)
                }

                let labels = series.first?.points.map(\.label) ?? []
                HStack {
                    ForEach(Array(xLabels(labels).enumerated()), id: \.offset) { _, label in
                        Text(RFUntrustedText(label, kind: .identity).text)
                            .rfFont(.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.leading, yAxisWidth + 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func headerStrip(series: [CardSeries], scale: Double, unit: String, activeIndex: Int?) -> some View {
        if let activeIndex {
            let xLabel = RFUntrustedText(series.first?.points[safe: activeIndex]?.label ?? "", kind: .identity).text
            Button {
                selectedIndex = nil
            } label: {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        if !xLabel.isEmpty {
                            Text(verbatim: xLabel)
                                .rfFont(.caption, weight: .semibold)
                                .foregroundStyle(theme.text)
                        }
                        ForEach(Array(series.enumerated()), id: \.offset) { index, item in
                            if let point = item.points[safe: activeIndex] {
                                HStack(spacing: 5) {
                                    Circle().fill(index == 0 ? theme.chart_1 : theme.chart_2).frame(width: 8, height: 8)
                                    if series.count > 1, !item.label.isEmpty {
                                        Text(RFUntrustedText(item.label, kind: .identity).text)
                                            .rfFont(.caption)
                                            .foregroundStyle(theme.secondary)
                                    }
                                    Text(point.value / scale, format: .number.locale(context.formatLocale))
                                        .rfFont(.caption, weight: .semibold)
                                        .monospacedDigit()
                                        .foregroundStyle(theme.text)
                                    if !unit.isEmpty {
                                        Text(verbatim: unit)
                                            .rfFont(.caption)
                                            .foregroundStyle(theme.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
                .background(theme.surface, in: Capsule())
                .overlay { Capsule().strokeBorder(theme.line, lineWidth: KitMetrics.stroke) }
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 16) {
                ForEach(Array(series.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 7) {
                        Circle().fill(index == 0 ? theme.chart_1 : theme.chart_2).frame(width: 8, height: 8)
                        Text(RFUntrustedText(item.label, kind: .identity).text).rfFont(.caption).foregroundStyle(theme.secondary)
                        if let last = item.points.last {
                            Text(last.value / scale, format: .number.locale(context.formatLocale))
                                .rfFont(.caption)
                                .monospacedDigit()
                                .foregroundStyle(theme.text)
                        }
                    }
                }
            }
        }
    }

    /// First, last and evenly spaced labels, at most four.
    private func xLabels(_ labels: [String]) -> [String] {
        guard labels.count > 4 else { return labels }
        return [0, labels.count / 3, 2 * labels.count / 3, labels.count - 1].map { labels[$0] }
    }
}

private struct CardSeries {
    let label: String
    let points: [(label: String, value: Double)]
}

/// The chart's table alternative: one row per point, one column per series, numbers end-aligned.
private struct CardChartTable: View {
    let series: [CardSeries]
    let scale: Double
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale

    var body: some View {
        let rows = series.map { $0.points.count }.max() ?? 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(Array(series.enumerated()), id: \.offset) { _, item in
                    Text(RFUntrustedText(item.label, kind: .identity).text).rfFont(.size(theme.size_meta), weight: .semibold)
                        .foregroundStyle(theme.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(minHeight: 28)
            Rectangle().fill(theme.line).frame(height: 1)
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 8) {
                    Text(RFUntrustedText(series.first?.points[safe: row]?.label ?? "", kind: .identity).text).rfFont(.size(theme.size_meta))
                        .foregroundStyle(theme.text).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Array(series.enumerated()), id: \.offset) { _, item in
                        Text((item.points[safe: row]?.value ?? 0) / scale, format: .number.locale(locale))
                            .rfFont(.size(theme.size_meta))
                            .monospacedDigit()
                            .foregroundStyle(theme.text)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(minHeight: 28)
                Rectangle().fill(theme.line_soft).frame(height: 1)
            }
        }
    }
}

/// Sorting, filtering, and RFC 4180 CSV export helpers for `CardTableView`.
enum CardTableHelper {
    enum SortDirection: Equatable, Sendable {
        case ascending
        case descending
    }

    static func plainText(_ value: JSONValue, locale: Locale) -> String {
        switch value {
        case .bool(let flag):
            FeatureCardsStrings.text(flag ? "cards.table.yes" : "cards.table.no", locale: locale)
        case .unsigned(let n):
            Double(n).formatted(.number.locale(locale))
        case .number(let n):
            n.formatted(.number.locale(locale))
        case .string(let text):
            RFUntrustedText(text, kind: .messageBody).text
        default:
            ""
        }
    }

    static func isNumericColumn(_ colIndex: Int, rows: [[JSONValue]]) -> Bool {
        var sawValue = false
        for row in rows {
            guard let cell = row[safe: colIndex], cell != .null else { continue }
            sawValue = true
            switch cell {
            case .number, .unsigned:
                continue
            default:
                return false
            }
        }
        return sawValue
    }

    static func filterAndSort(
        rows: [[JSONValue]],
        query: String,
        sortColumn: Int?,
        sortDirection: SortDirection,
        locale: Locale
    ) -> [[JSONValue]] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [[JSONValue]]
        if trimmed.isEmpty {
            filtered = rows
        } else {
            filtered = rows.filter { row in
                row.contains { cell in
                    plainText(cell, locale: locale).lowercased().contains(trimmed)
                }
            }
        }
        guard let col = sortColumn else { return filtered }
        let ascending = sortDirection == .ascending
        return filtered.sorted { lhs, rhs in
            let a = lhs[safe: col] ?? .null
            let b = rhs[safe: col] ?? .null
            let order = compare(a, b, locale: locale)
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    static func compare(_ a: JSONValue, _ b: JSONValue, locale: Locale) -> ComparisonResult {
        if let na = numericValue(a), let nb = numericValue(b) {
            if na < nb { return .orderedAscending }
            if na > nb { return .orderedDescending }
            return .orderedSame
        }
        if case .bool(let ba) = a, case .bool(let bb) = b {
            if ba == bb { return .orderedSame }
            return ba ? .orderedDescending : .orderedAscending
        }
        return plainText(a, locale: locale).localizedStandardCompare(plainText(b, locale: locale))
    }

    static func csv(columns: [String], rows: [[JSONValue]], locale: Locale) -> String {
        var lines: [String] = []
        lines.append(columns.map { escapeCSV(RFUntrustedText($0, kind: .identity).text) }.joined(separator: ","))
        for row in rows {
            let line = columns.indices.map { col in
                escapeCSV(plainText(row[safe: col] ?? .null, locale: locale))
            }.joined(separator: ",")
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static func numericValue(_ value: JSONValue) -> Double? {
        switch value {
        case .number(let n): n
        case .unsigned(let n): Double(n)
        case .string(let s):
            Double(s.trimmingCharacters(in: .whitespaces))
        default:
            nil
        }
    }

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

/// An interactive table of up to four columns and up to 16 rows with client-side sorting,
/// local search filtering, CSV copy export, horizontal scroll, and an expand toggle past 8 rows.
struct CardTableView: View {
    let node: CardNode
    @Environment(\.rfTheme) private var theme
    @Environment(\.locale) private var locale
    @State private var searchQuery = ""
    @State private var sortColumn: Int?
    @State private var sortDirection: CardTableHelper.SortDirection = .ascending
    @State private var expanded = false
    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let columns = (node.attrs["columns"]?.array ?? []).map { $0["label"]?.string ?? "" }
        let rows = (node.attrs["rows"]?.array ?? []).map { ($0["cells"]?.array ?? []) }
        let showSearch = rows.count > 3
        let processed = CardTableHelper.filterAndSort(
            rows: rows,
            query: searchQuery,
            sortColumn: sortColumn,
            sortDirection: sortDirection,
            locale: locale
        )
        let visibleRows = expanded ? processed : Array(processed.prefix(8))
        let numericCols = Set(columns.indices.filter { CardTableHelper.isNumericColumn($0, rows: rows) })

        VStack(alignment: .leading, spacing: 8) {
            if showSearch || !rows.isEmpty {
                HStack(spacing: 8) {
                    if showSearch {
                        HStack(spacing: 6) {
                            KitIcon(name: "search", size: 14, tint: theme.secondary)
                            TextField(FeatureCardsStrings.text("cards.table.search", locale: locale), text: $searchQuery)
                                .rfFont(.size(theme.size_secondary))
                                .foregroundStyle(theme.text)
                            if !searchQuery.isEmpty {
                                Button {
                                    searchQuery = ""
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
                        .frame(minHeight: 34)
                        .background(theme.input, in: RoundedRectangle(cornerRadius: theme.radius_input))
                        .overlay {
                            RoundedRectangle(cornerRadius: theme.radius_input)
                                .strokeBorder(theme.input_border, lineWidth: KitMetrics.stroke)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }

                    if !rows.isEmpty {
                        let copyLabel = FeatureCardsStrings.text(copied ? "cards.table.copied" : "cards.table.copyCsv", locale: locale)
                        Button {
                            let csv = CardTableHelper.csv(columns: columns, rows: processed, locale: locale)
                            copyToPasteboard(csv)
                            copied = true
                            copyTrigger += 1
                            resetTask?.cancel()
                            resetTask = Task {
                                try? await Task.sleep(for: .seconds(1.6))
                                if !Task.isCancelled { copied = false }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                KitIcon(name: copied ? "check" : "copy", size: 13, tint: copied ? theme.success : theme.secondary)
                                Text(verbatim: copyLabel)
                                    .rfFont(.caption, weight: .medium)
                                    .foregroundStyle(copied ? theme.success : theme.text)
                            }
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_input))
                            .overlay {
                                RoundedRectangle(cornerRadius: theme.radius_input)
                                    .strokeBorder(theme.line, lineWidth: KitMetrics.stroke)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: copyLabel))
                        .sensoryFeedback(.success, trigger: copyTrigger)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(columns.enumerated()), id: \.offset) { colIndex, label in
                            let isNumeric = numericCols.contains(colIndex)
                            let isActive = sortColumn == colIndex
                            Button {
                                toggleSort(colIndex)
                            } label: {
                                HStack(spacing: 4) {
                                    if isNumeric { Spacer(minLength: 0) }
                                    Text(RFUntrustedText(label, kind: .identity).text)
                                        .rfFont(.size(theme.size_meta), weight: .semibold)
                                        .foregroundStyle(isActive ? theme.text : theme.secondary)
                                        .lineLimit(1)
                                    if isActive {
                                        KitIcon(name: sortDirection == .ascending ? "arrow-up" : "arrow-down", size: 11, tint: theme.primary)
                                    }
                                    if !isNumeric { Spacer(minLength: 0) }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(minWidth: 68, maxWidth: .infinity, alignment: isNumeric ? .trailing : .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(theme.surface)

                    Rectangle()
                        .fill(theme.line)
                        .frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)

                    if rows.isEmpty {
                        Text(FeatureCardsStrings.text("cards.table.empty", locale: locale))
                            .rfFont(.size(theme.size_secondary))
                            .foregroundStyle(theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .padding(.horizontal, 12)
                            .gridCellColumns(max(columns.count, 1))
                    } else if visibleRows.isEmpty {
                        Text(FeatureCardsStrings.text("cards.table.noMatches", locale: locale))
                            .rfFont(.size(theme.size_secondary))
                            .foregroundStyle(theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .padding(.horizontal, 12)
                            .gridCellColumns(max(columns.count, 1))
                    } else {
                        ForEach(Array(visibleRows.enumerated()), id: \.offset) { rowIndex, cells in
                            GridRow {
                                ForEach(Array(columns.indices), id: \.self) { column in
                                    cell(cells[safe: column] ?? .null, numericColumn: numericCols.contains(column))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                }
                            }
                            if rowIndex + 1 < visibleRows.count {
                                Rectangle()
                                    .fill(theme.line_soft)
                                    .frame(height: 1)
                                    .gridCellUnsizedAxes(.horizontal)
                            }
                        }
                    }
                }
            }
            .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_md))
            .clipShape(RoundedRectangle(cornerRadius: theme.radius_md))
            .overlay {
                RoundedRectangle(cornerRadius: theme.radius_md)
                    .strokeBorder(theme.line, lineWidth: KitMetrics.stroke)
            }

            if !rows.isEmpty {
                HStack(spacing: 8) {
                    Text(FeatureCardsStrings.format("cards.table.showing", visibleRows.count, rows.count, locale: locale))
                        .rfFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.secondary)
                    Spacer(minLength: 0)
                    if processed.count > 8 {
                        Button {
                            expanded.toggle()
                        } label: {
                            Text(expanded
                                ? FeatureCardsStrings.text("cards.table.showFewer", locale: locale)
                                : FeatureCardsStrings.format("cards.list.showAll", processed.count, locale: locale))
                                .rfFont(.caption, weight: .medium)
                                .foregroundStyle(theme.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .onDisappear { resetTask?.cancel() }
    }

    private func toggleSort(_ column: Int) {
        if sortColumn == column {
            if sortDirection == .ascending {
                sortDirection = .descending
            } else {
                sortColumn = nil
                sortDirection = .ascending
            }
        } else {
            sortColumn = column
            sortDirection = .ascending
        }
    }

    @ViewBuilder private func cell(_ value: JSONValue, numericColumn: Bool) -> some View {
        switch value {
        case .bool(let flag):
            Text(FeatureCardsStrings.text(flag ? "cards.table.yes" : "cards.table.no", locale: locale))
                .rfFont(.size(theme.size_meta))
                .foregroundStyle(flag ? theme.text : theme.control)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .unsigned, .number:
            Text(value.cardDouble ?? 0, format: .number.locale(locale))
                .rfFont(.size(theme.size_meta))
                .monospacedDigit()
                .foregroundStyle(theme.text)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .string(let text):
            Text(RFUntrustedText(text, kind: .messageBody).text)
                .rfFont(.size(theme.size_meta))
                .foregroundStyle(theme.text)
                .frame(maxWidth: .infinity, alignment: numericColumn ? .trailing : .leading)
        default:
            Text("").frame(maxWidth: .infinity)
        }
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

extension Array {
    /// The element at an index, or nil when out of range.
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
