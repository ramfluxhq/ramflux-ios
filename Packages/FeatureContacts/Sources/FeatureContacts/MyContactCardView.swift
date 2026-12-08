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

/// This account's contact card: a QR code of the card link, the card text through the identifier
/// component, and the share sheet. A peer adds the card to reach this account through its home node.
struct MyContactCardView: View {
    let card: ContactCardExport
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @State private var copied = false
    @State private var copyFeedbackTrigger = 0
    @State private var copyResetTask: Task<Void, Never>?
    var body: some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            Text(FeatureContactsStrings.text("contacts.myCard.explain", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            if let image = Self.qr(card.link) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 280).padding(theme.gap).background(Color.white, in: RoundedRectangle(cornerRadius: theme.radius_md))
                    .frame(maxWidth: .infinity)
                    .accessibilityElement().accessibilityLabel(Text(FeatureContactsStrings.text("contacts.myCard.qr", locale: locale)))
                    .accessibilityIdentifier("contacts-my-card-qr")
            }
            #if canImport(UIKit)
            KitButton(
                FeatureContactsStrings.text(copied ? "contacts.myCard.copied" : "contacts.myCard.copy", locale: locale),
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
                tag: "contacts-my-card-copy"
            )
            #endif
            ShareLink(item: card.link) { Label(FeatureContactsStrings.text("contacts.myCard.share", locale: locale), systemImage: "square.and.arrow.up") }
                .accessibilityIdentifier("contacts-my-card-share")
            Text(FeatureContactsStrings.text("contacts.myCard.text", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
            KitIdentifierText(card.card, tag: "contacts-my-card-text").textSelection(.enabled)
        }
        .sensoryFeedback(.success, trigger: copyFeedbackTrigger)
        .onDisappear { copyResetTask?.cancel(); copyResetTask = nil; copied = false }
    }
    /// A QR code of `text`, drawn at one pixel per module (scaled up without smoothing).
    static func qr(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8); filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: output.extent)
    }
}
