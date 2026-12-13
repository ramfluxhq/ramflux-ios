// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// The per-device notification picker of group info (r4 item 2). Every member of a group that is not read-only has it. The
/// check mark follows the confirmed value of `group.info`; a choice shows "Saving…" until the reply, and a failed choice
/// keeps the old value with a line. It is never a group setting and never a timeline row.
struct MlsPushPicker: View {
    let current: MlsPush
    let saving: MlsPush?
    let failed: Bool
    let onChoose: (MlsPush) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    private static let choices: [(MlsPush, String)] = [(.mentionsReplies, "mentions_replies"), (.all, "all"), (.none, "none")]
    var body: some View {
        VStack(alignment: .leading, spacing: theme.gap / 2) {
            KitSectionCard(
                FeatureMlsGroupsStrings.text("group.push.title", locale: locale),
                footer: FeatureMlsGroupsStrings.text("group.push.help", locale: locale)
            ) {
                ForEach(Self.choices, id: \.1) { choice, tag in
                    let selected = choice == current
                    let isSaving = saving == choice
                    Button {
                        if !selected, saving == nil { onChoose(choice) }
                    } label: {
                        HStack(spacing: KitMetrics.rowGap) {
                            Text(MlsGroupsText.push(choice, locale: locale))
                                .rfFont(.body, weight: selected ? .semibold : .regular)
                                .foregroundStyle(theme.text)
                            Spacer(minLength: 0)
                            if isSaving {
                                KitSpinner(size: KitMetrics.iconInfo, tint: theme.secondary)
                            } else if selected {
                                KitIcon(name: "check", size: KitMetrics.iconInfo, tint: theme.primary)
                            }
                        }
                        .padding(.horizontal, KitMetrics.gutter)
                        .padding(.vertical, KitMetrics.summaryGap)
                        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                        .overlay(alignment: .bottom) {
                            if tag != Self.choices.last?.1 {
                                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(KitRowPressStyle())
                    .disabled(saving != nil)
                    .accessibilityIdentifier("mls-push-" + tag)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if saving != nil {
                Text(FeatureMlsGroupsStrings.text("group.push.saving", locale: locale))
                    .rfFont(.caption).foregroundStyle(theme.secondary)
                    .padding(.horizontal, theme.gap)
                    .accessibilityIdentifier("mls-push-saving")
            }
            if failed {
                KitTipBar(FeatureMlsGroupsStrings.text("group.push.failed", locale: locale), icon: "circle-alert", tag: "mls-push-failed")
            }
        }
    }
}
