// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import Push
import RFDesign

/// "Message delivery": how messages reach this iPhone and what could delay them. Every row is read again when
/// the user comes back from the system Settings.
public struct DeliveryScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    public let state: DeliveryState
    public let onAction: (DeliveryAction) -> Void
    public init(state: DeliveryState, onAction: @escaping (DeliveryAction) -> Void) { self.state = state; self.onAction = onAction }
    private func copy(_ key: String) -> String { FeatureDeliveryStrings.text(key, locale: locale) }
    private func value(_ setting: DeliverySetting) -> String { copy(setting == .on ? "value.on" : (setting == .off ? "value.off" : "value.notSupported")) }
    private func row(_ label: String, _ value: String, hairline: Bool = true, tag: String) -> some View {
        KitKeyValueRow(label, value: value, hairline: hairline, tag: tag)
    }
    private func relative(_ date: Date?) -> String {
        guard let date else { return copy("wake.never") }
        if abs(date.timeIntervalSinceNow) < 60 { return copy("wake.justNow") }
        let formatter = RelativeDateTimeFormatter(); formatter.locale = locale; formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
    public var body: some View {
        let settings = state.snapshot.settings
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(copy("title"), onBack: { dismiss() }, tag: "delivery-header")
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitSectionCard(copy("section.status")) {
                            Text(copy("status." + state.snapshot.status.rawValue))
                                .rfFont(.body)
                                .padding(theme.gap)
                                .accessibilityIdentifier("delivery-status")
                        }
                        KitSectionCard(copy("section.lastWake")) {
                            row(copy("wake.message"), relative(state.snapshot.lastWake[.message]), tag: "delivery-last-message")
                            row(copy("wake.test"), relative(state.snapshot.lastWake[.test]), tag: "delivery-last-test")
                            row(copy("wake.call"), relative(state.snapshot.lastWake[.call]), tag: "delivery-last-call")
                            row(copy("wake.clear"), relative(state.snapshot.lastWake[.clear]), hairline: false, tag: "delivery-last-clear")
                        }
                        KitSectionCard(copy("section.phone"), footer: settings.scheduledSummary == .on ? copy("phone.summaryOn") : nil) {
                            row(copy("phone.allowed"), copy(settings.allowed ? "value.on" : "value.off"), tag: "delivery-allowed")
                            row(copy("phone.lockScreen"), value(settings.lockScreen), tag: "delivery-lock-screen")
                            row(copy("phone.notificationCenter"), value(settings.notificationCenter), tag: "delivery-notification-center")
                            row(copy("phone.banners"), value(settings.banners), tag: "delivery-banners")
                            row(copy("phone.sounds"), value(settings.sounds), tag: "delivery-sounds")
                            row(copy("phone.badges"), value(settings.badges), tag: "delivery-badges")
                            row(copy("phone.timeSensitive"), value(settings.timeSensitive), tag: "delivery-time-sensitive")
                            row(copy("phone.scheduledSummary"), value(settings.scheduledSummary), tag: "delivery-scheduled-summary")
                            row(copy("phone.previews"), copy("previews." + settings.showPreviews), hairline: false, tag: "delivery-previews")
                        }
                        KitSectionCard(copy("section.background"), footer: (state.snapshot.backgroundRefresh != .enabled || state.snapshot.lowPowerMode) ? copy("background.late") : nil) {
                            row(copy("background.refresh"), copy("refresh." + String(describing: state.snapshot.backgroundRefresh)), tag: "delivery-background-refresh")
                            row(copy("background.lowPower"), copy(state.snapshot.lowPowerMode ? "value.on" : "value.off"), hairline: false, tag: "delivery-low-power")
                        }
                        KitSectionCard(copy("section.guidance")) {
                            VStack(alignment: .leading, spacing: theme.gap / 2) {
                                Text(copy("guidance.focus")).rfFont(.caption).foregroundStyle(theme.secondary)
                                Text(copy("guidance.swipe")).rfFont(.caption).foregroundStyle(theme.secondary)
                            }
                            .padding(theme.gap)
                        }
                        KitSectionCard(copy("section.calls")) {
                            Text(copy("calls.interim")).rfFont(.caption).foregroundStyle(theme.secondary).padding(theme.gap)
                        }
                        KitSectionCard(copy("section.selfTest"), footer: copy("late")) {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                Text(copy("selfTest.hint")).rfFont(.caption).foregroundStyle(theme.secondary)
                                KitButton(copy("selfTest.action"), action: { onAction(.selfTest) }, kind: .secondary, size: .compact, tag: "delivery-self-test")
                                if let result = state.selfTest {
                                    KitTipBar(copy(result == .sent ? "selfTest.sent" : "selfTest.failed"), icon: result == .sent ? "circle-check" : "circle-alert", tag: "delivery-self-test-result")
                                }
                            }
                            .padding(theme.gap)
                        }
                    }
                    .padding(theme.gap)
                    .frame(maxWidth: theme.column_max, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .rfHidesNavigationBar()
    }
}
