// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import AppData
import RFDesign
#if canImport(UIKit)
import UIKit
#endif

/// This account's contact card: a scannable compact QR code (`@username`, compact link, or born-v3
/// `principal_id`), one-tap copy/share of the full signed contact card, quick jump to QR scan, and
/// collapsible full encrypted card text.
struct MyContactCardView: View {
    let card: ContactCardExport
    var displayName: String? = nil
    var username: String? = nil
    var onScan: (() -> Void)? = nil

    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @State private var copied = false
    @State private var copyFeedbackTrigger = 0
    @State private var copyResetTask: Task<Void, Never>?

    private var resolvedDisplayName: String? {
        let passed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let passed, !passed.isEmpty { return passed }
        return ContactQrParser.extractV3CardDisplayName(card.link)
            ?? ContactQrParser.extractV3CardDisplayName(card.card)
    }

    private var normalizedUsername: String? {
        guard let username else { return nil }
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        return handle.isEmpty ? nil : handle
    }

    private var qrPayload: ContactCardQrPayload {
        ContactQrParser.selectMyCardQr(link: card.link, card: card.card, username: normalizedUsername)
    }

    private func qrCaptionKey(for kind: ContactCardQrKind) -> String {
        switch kind {
        case .username: "contacts.myCard.qrCaption.username"
        case .principalID: "contacts.myCard.qrCaption.principal"
        case .fullLink: "contacts.myCard.qrCaption.fullLink"
        }
    }

    var body: some View {
        let payload = qrPayload
        VStack(alignment: .leading, spacing: theme.gap) {
            KitSectionCard {
                VStack(spacing: theme.gap) {
                    if resolvedDisplayName != nil || normalizedUsername != nil {
                        VStack(spacing: 6) {
                            if let name = resolvedDisplayName {
                                Text(untrusted: name)
                                    .rfFont(.page, weight: .semibold)
                                    .foregroundStyle(theme.text)
                                    .multilineTextAlignment(.center)
                                    .accessibilityIdentifier("contacts-my-card-name")
                            }
                            if let handle = normalizedUsername {
                                Text(untrusted: "@" + handle)
                                    .rfFont(.caption, weight: .semibold)
                                    .foregroundStyle(theme.primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(theme.surface, in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
                                    }
                                    .accessibilityIdentifier("contacts-my-card-username")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if let image = Self.qr(payload.value) {
                        Image(decorative: image, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 240)
                            .padding(16)
                            .background(RFDesign.light.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_md))
                            .overlay {
                                RoundedRectangle(cornerRadius: theme.radius_md)
                                    .strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement()
                            .accessibilityLabel(Text(FeatureContactsStrings.text("contacts.myCard.qr", locale: locale)))
                            .accessibilityIdentifier("contacts-my-card-qr")
                    }

                    Text(FeatureContactsStrings.text(qrCaptionKey(for: payload.kind), locale: locale))
                        .rfFont(.caption)
                        .foregroundStyle(theme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("contacts-my-card-caption")

                    HStack(spacing: theme.gap) {
                        #if canImport(UIKit)
                        KitButton(
                            FeatureContactsStrings.text(copied ? "contacts.myCard.copied" : "contacts.myCard.copyCard", locale: locale),
                            action: {
                                UIPasteboard.general.string = card.link
                                copied = true
                                copyFeedbackTrigger &+= 1
                                copyResetTask?.cancel()
                                copyResetTask = Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    guard !Task.isCancelled else { return }
                                    copied = false
                                }
                            },
                            kind: .secondary,
                            size: .compact,
                            tag: "contacts-my-card-copy"
                        )
                        #endif
                        ShareLink(item: card.link) {
                            HStack(spacing: 6) {
                                KitIcon(name: "forward", size: KitMetrics.glyph16, tint: theme.on_primary)
                                Text(FeatureContactsStrings.text("contacts.myCard.shareCard", locale: locale))
                                    .rfFont(.size(theme.size_mobile_body), weight: .semibold)
                                    .foregroundStyle(theme.on_primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .padding(.horizontal, KitMetrics.buttonPadH)
                            .padding(.vertical, KitMetrics.headerPadV)
                            .frame(maxWidth: .infinity, minHeight: KitMetrics.buttonCompact)
                            .background(theme.primary, in: RoundedRectangle(cornerRadius: theme.radius_button))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("contacts-my-card-share")
                    }
                }
                .padding(theme.gap)
            }

            if let onScan {
                KitSectionCard {
                    KitRow(
                        FeatureContactsStrings.text("contacts.myCard.scanToAdd", locale: locale),
                        action: onScan,
                        icon: "scan-line",
                        tag: "contacts-my-card-scan"
                    )
                }
            }

            KitSectionCard(footer: FeatureContactsStrings.text("contacts.myCard.explain", locale: locale)) {
                DisclosureGroup {
                    KitIdentifierText(card.card, tag: "contacts-my-card-text")
                        .textSelection(.enabled)
                        .padding(.top, theme.gap)
                } label: {
                    Text(FeatureContactsStrings.text("contacts.myCard.text", locale: locale))
                        .rfFont(.size(theme.size_mobile_body))
                        .foregroundStyle(theme.text)
                }
                .tint(theme.text)
                .padding(.horizontal, KitMetrics.gutter)
                .padding(.vertical, KitMetrics.summaryGap)
            }
        }
        .sensoryFeedback(.success, trigger: copyFeedbackTrigger)
        .onDisappear { copyResetTask?.cancel(); copyResetTask = nil; copied = false }
    }

    /// A QR code of `text`, drawn at one pixel per module (scaled up without smoothing).
    /// Uses error correction M for short payloads (resilient camera scan) and falls back to L.
    static func qr(_ text: String) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let data = Data(text.utf8)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        let levels = data.count <= 512 ? ["M", "L"] : ["L"]
        for level in levels {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = data
            filter.correctionLevel = level
            if let output = filter.outputImage,
               let image = context.createCGImage(output, from: output.extent) {
                return image
            }
        }
        return nil
    }
}
