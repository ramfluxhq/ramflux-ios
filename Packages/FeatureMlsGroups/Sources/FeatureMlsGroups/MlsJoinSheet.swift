// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign
#if canImport(UIKit)
import UIKit
#endif

/// Join with a link. The field is cleared when the sheet closes and after a join; Paste reads the clipboard only on the tap;
/// Join is one call per tap and is disabled while a call runs. The sheet shows only the outcome of its own attempt.
public struct MlsJoinSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupsCoordinator
    let pushed: Bool
    @State private var link: String
    public init(model: MlsGroupsCoordinator, initialLink: String = "", pushed: Bool = false) {
        self.model = model; self.pushed = pushed; _link = State(initialValue: initialLink)
    }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            if pushed {
                KitPageHeader(FeatureMlsGroupsStrings.text("group.join.title", locale: locale), onBack: { link = ""; model.closeJoin(); dismiss() }, tag: "mls-join-header")
            }
            ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
            if !pushed {
                Text(FeatureMlsGroupsStrings.text("group.join.title", locale: locale)).rfFont(.page)
            }
            KitTextField(value: $link, label: FeatureMlsGroupsStrings.text("group.join.field", locale: locale), enabled: !model.join.joining, sensitive: true, tag: "mls-join-field")
                .submitLabel(.go)
                .onSubmit {
                    if !model.join.joining && !link.isEmpty {
                        model.joinTapped(link: link)
                    }
                }
            HStack(spacing: theme.gap) {
                KitButton(FeatureMlsGroupsStrings.text("group.join.paste", locale: locale), action: paste, kind: .secondary, size: .compact, enabled: !model.join.joining, tag: "mls-join-paste")
                KitButton(FeatureMlsGroupsStrings.text(model.join.joining ? "group.join.joining" : "group.join.submit", locale: locale), action: { model.joinTapped(link: link) }, size: .compact, enabled: !model.join.joining && !link.isEmpty, loading: model.join.joining, tag: "mls-join-submit")
            }
            if let outcome = model.join.outcome {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(MlsGroupsText.outcome(outcome, groupName: model.joinedName, locale: locale)).rfFont(.body)
                        .foregroundStyle(isFailure(outcome) ? theme.danger : theme.text)
                    if case .pending(_, .awaitingMemberOnline, _) = outcome {
                        Text(FeatureMlsGroupsStrings.text("group.join.pending.onlineNote", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-join-online-note")
                    }
                    if let group = openable(outcome) {
                        KitButton(FeatureMlsGroupsStrings.text("group.join.open", locale: locale), action: { link = ""; model.openJoined(group) }, kind: .secondary, tag: "mls-join-open-group")
                    }
                }.accessibilityElement(children: .contain).accessibilityIdentifier("mls-join-outcome")
            }
            if !pushed {
                KitButton(FeatureMlsGroupsStrings.text("group.common.close", locale: locale), action: { link = ""; model.closeJoin(); dismiss() }, kind: .text, tag: "mls-join-close")
            }
        }.padding(theme.gap) } } }
        .privacySensitive().rfHidesNavigationBar()
        .onChange(of: model.join.outcome) { _, outcome in if case .joined? = outcome { link = "" } }
        .onDisappear { link = ""; model.closeJoin() }
    }
    private func paste() {
        #if canImport(UIKit)
        if let text = UIPasteboard.general.string { link = text }
        #endif
    }
    private func isFailure(_ outcome: MlsJoinOutcome) -> Bool { switch outcome { case .refused, .failed: true; default: false } }
    private func openable(_ outcome: MlsJoinOutcome) -> String? {
        switch outcome {
        case .joined(let group): group
        case .refused(.alreadyMember(let group?), _): group
        default: nil
        }
    }
}
