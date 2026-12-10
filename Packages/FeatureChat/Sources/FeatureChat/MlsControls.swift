// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RFDesign

/// The kinds of the MLS admin controls. A kind fixes the fill and the label colour together, so a label can never take the
/// colour of its own fill (the page's tint and text colour are the same ink in the dark theme).
public enum MlsButtonKind: Sendable { case primary, destructive, secondary, banner }

/// A native button drawn from the theme tokens: primary is inverse-on-ink, destructive is white on the danger red, secondary
/// and banner are outlined. The height is at least 44 pt and grows with the text size; the label wraps instead of clipping.
public struct MlsButtonStyle: ButtonStyle {
    public let kind: MlsButtonKind
    public init(_ kind: MlsButtonKind) { self.kind = kind }
    public func makeBody(configuration: Configuration) -> some View { MlsButtonBody(kind: kind, configuration: configuration) }
}

private struct MlsButtonBody: View {
    let kind: MlsButtonKind
    let configuration: ButtonStyleConfiguration
    @Environment(\.rfTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .body) private var minHeight: CGFloat = KitMetrics.hit
    var body: some View {
        let fill: Color = switch kind { case .primary: theme.primary; case .destructive: theme.danger; default: .clear }
        let ink: Color = switch kind { case .primary: theme.on_primary; case .destructive: theme.on_danger; default: theme.text }
        let shape = RoundedRectangle(cornerRadius: theme.radius_button)
        configuration.label
            .rfFont(kind == .banner ? .size(15) : .body, weight: .semibold)
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, kind == .banner ? 12 : KitMetrics.buttonPadH)
            .padding(.vertical, 6)
            .frame(maxWidth: kind == .banner ? nil : .infinity, minHeight: minHeight)
            .background(fill, in: shape)
            .overlay { if kind == .secondary || kind == .banner { shape.strokeBorder(theme.text.opacity(kind == .banner ? 0.45 : 1), lineWidth: KitMetrics.stroke) } }
            .opacity((configuration.isPressed ? KitMetrics.pressedAlpha : 1) * (enabled ? 1 : KitMetrics.disabledAlpha))
            .contentShape(shape)
    }
}

/// The one confirmation sheet of the MLS admin actions (approve, decline, role, remove, ban, approval off, undo): a title, the
/// optional agent note with the AI marker, a body, an optional hint, a primary button in the role's colours and Cancel.
/// Nothing is sent until the primary button is tapped; no keyboard or default action activates it.
public struct MlsConfirmSheet: View {
    public let title: String
    public let agentNote: String?
    public let message: String
    public let hint: String?
    public let confirmLabel: String
    public let cancelLabel: String
    public let destructive: Bool
    public let confirmTag: String
    public let onConfirm: () -> Void
    public let onCancel: () -> Void
    @Environment(\.rfTheme) private var theme
    @State private var height: CGFloat = 320
    public init(title: String, agentNote: String? = nil, message: String, hint: String? = nil, confirmLabel: String, cancelLabel: String, destructive: Bool, confirmTag: String = "mls-confirm-primary", onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.title = title; self.agentNote = agentNote; self.message = message; self.hint = hint; self.confirmLabel = confirmLabel; self.cancelLabel = cancelLabel; self.destructive = destructive; self.confirmTag = confirmTag; self.onConfirm = onConfirm; self.onCancel = onCancel
    }
    public var body: some View {
        RFPage {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(title).rfFont(.page).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("mls-confirm-title").accessibilityAddTraits(.isHeader)
                    if let agentNote {
                        HStack(spacing: theme.gap / 2) { KitAIMarker(tag: "mls-confirm-ai"); Text(agentNote).rfFont(.caption).foregroundStyle(theme.secondary) }
                    }
                    Text(message).rfFont(.body).fixedSize(horizontal: false, vertical: true)
                    if let hint { Text(hint).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-confirm-hint") }
                    Button(action: onConfirm) { Text(confirmLabel) }
                        .buttonStyle(MlsButtonStyle(destructive ? .destructive : .primary)).accessibilityIdentifier(confirmTag)
                    Button(role: .cancel, action: onCancel) { Text(cancelLabel) }
                        .buttonStyle(MlsButtonStyle(.secondary)).accessibilityIdentifier("mls-confirm-cancel")
                }
                .padding(theme.gap)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
        }
        .presentationDetents([.height(min(max(height + 24, 240), 640)), .large])
    }
}
