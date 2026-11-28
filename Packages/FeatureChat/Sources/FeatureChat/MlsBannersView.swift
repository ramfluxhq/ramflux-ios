// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import SwiftUI
import AppData
import RFDesign

/// The banners above a group timeline (D-M3-2, D-M3-3): the catch-up banner and the warnings, critical first, at most two at
/// once and a "+N" row that opens the rest in group info. The critical ones (fork alarm, rejoining, rejected head commit)
/// cannot be hidden and carry the danger tint; the others can be hidden for the session. Every action is a real button inside
/// its banner, at least 44 pt high and scaling with the text size, so nothing floats over the timeline. Nothing here calls
/// the SDK: the actions send intents that the session turns into one explicit call (Skip opens its dialog first, Undo opens
/// its confirmation first).
struct MlsBannersView: View {
    let mls: MlsChatState
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        let shown = Array(mls.banners.prefix(MlsBannerPlan.visibleLimit))
        let more = mls.banners.count - shown.count
        VStack(spacing: theme.gap / 2) {
            ForEach(shown) { banner in bannerView(banner) }
            if more > 0 {
                Button { onAction(.detailsRequested) } label: {
                    HStack(spacing: theme.gap / 2) {
                        Text(FeatureChatStrings.format("group.warning.more", more, locale: locale)).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.forward").imageScale(.small)
                    }
                }
                .buttonStyle(MlsButtonStyle(.banner)).frame(maxWidth: .infinity)
                .accessibilityIdentifier("mls-warning-more")
            }
        }.padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap / 2)
    }
    @ViewBuilder private func bannerView(_ banner: MlsBanner) -> some View {
        switch banner.kind {
        case .catchUp(let view): catchUpBanner(banner, view)
        case .warning(let code): warningBanner(banner, code)
        }
    }
    private func catchUpBanner(_ banner: MlsBanner, _ view: MlsCatchUpView) -> some View {
        MlsBannerCard(severity: banner.severity, icon: "arrow.triangle.2.circlepath", text: MlsChatText.catchUp(view, locale: locale), tag: "mls-catchup-banner") {
            if case .running(_, _, let skipping, let error) = view {
                if let error { Text(MlsChatText.error(error, locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).accessibilityIdentifier("mls-catchup-error") }
                if skipping {
                    HStack(spacing: theme.gap / 2) { ProgressView().controlSize(.small); Text(FeatureChatStrings.text("group.skip.skipping", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary) }
                        .accessibilityElement(children: .combine).accessibilityIdentifier("mls-catchup-skipping")
                } else {
                    Button(FeatureChatStrings.text("group.catchup.skip", locale: locale)) { onAction(.mlsSkipCatchUp) }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-catchup-skip")
                }
            }
        }
    }
    private func warningBanner(_ banner: MlsBanner, _ code: MlsWarningCode) -> some View {
        MlsBannerCard(severity: banner.severity, icon: banner.severity == .critical ? "exclamationmark.triangle.fill" : "info.circle", text: MlsChatText.warning(code, locale: locale), tag: "mls-warning-" + code.name) {
            if case .admissionNeedsOnline = code { Text(MlsChatText.hintMobile(locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-warning-hint-" + code.name) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: theme.gap / 2) { actions(banner, code) }
                VStack(alignment: .leading, spacing: theme.gap / 2) { actions(banner, code) }
            }
        }
    }
    @ViewBuilder private func actions(_ banner: MlsBanner, _ code: MlsWarningCode) -> some View {
        switch code {
        case .undecryptable:
            Button(FeatureChatStrings.text("group.warning.undecryptable.show", locale: locale)) { onAction(.mlsShowUndecryptable) }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-warning-action-" + code.name)
        case .admissionNeedsOnline:
            Button(MlsChatText.hintInvite(locale: locale)) { onAction(.mlsOpenInvite) }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-warning-action-" + code.name)
        case .headCommitRejected(let seq?):
            Button(FeatureChatStrings.text("group.warning.headCommitRejected.action", locale: locale)) { onAction(.mlsVoid(seq)) }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-warning-action-" + code.name)
        default: EmptyView()
        }
        if banner.canHide { Button(FeatureChatStrings.text("group.warning.hide", locale: locale)) { onAction(.mlsHideBanner(code.key)) }.buttonStyle(MlsButtonStyle(.banner)).accessibilityIdentifier("mls-warning-hide-" + code.name) }
    }
}

/// One banner: a tinted card by severity (danger for critical, warning for the running catch-up and its kin, the surface tone
/// for information), an icon, the text and the actions below it. The tint comes from the state tokens, not from new styling.
public struct MlsBannerCard<Actions: View>: View {
    let severity: MlsBanner.Severity
    let icon: String
    let text: String
    let tag: String
    let actions: () -> Actions
    public init(severity: MlsBanner.Severity, icon: String, text: String, tag: String, @ViewBuilder actions: @escaping () -> Actions) {
        self.severity = severity; self.icon = icon; self.text = text; self.tag = tag; self.actions = actions
    }
    @Environment(\.rfTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 20
    public var body: some View {
        let tint: Color = switch severity { case .critical: theme.danger; case .warning: theme.warning; case .info: theme.secondary }
        let fill: Color = switch severity { case .critical: theme.danger_bg; case .warning: theme.warning_bg; case .info: theme.surface }
        HStack(alignment: .top, spacing: theme.gap * 0.75) {
            Image(systemName: icon).font(.system(size: iconSize * 0.8, weight: .semibold)).foregroundStyle(tint).frame(width: iconSize, height: iconSize).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                Text(text).rfFont(.body).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(tag)
                actions()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(theme.gap * 0.75)
        .background(fill, in: RoundedRectangle(cornerRadius: theme.radius_md))
        .overlay(alignment: .leading) { if severity == .critical { Rectangle().fill(tint).frame(width: 4).clipShape(RoundedRectangle(cornerRadius: 2)).padding(.vertical, 6) } }
        .accessibilityElement(children: .contain)
    }
}
