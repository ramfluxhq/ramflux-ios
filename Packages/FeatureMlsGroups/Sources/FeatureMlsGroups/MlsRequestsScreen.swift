// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// The accessibility id of a row: the row index in a production build; a fixture id only in the Debug gallery, so a real
/// request id or anchor never reaches an identifier (A13).
func mlsRowTag(_ prefix: String, index: Int, fixtureID: String) -> String {
    #if RAMFLUX_MLS_GALLERY
    return prefix + fixtureID
    #else
    return prefix + String(index)
    #endif
}

/// Join requests (D-M3-1): a lazy list that pages in 20 rows before the end, oldest first. Approve and Decline each open
/// a confirmation; the row shows Approving, Adding and Declining; a row past its time shows Expired and its buttons are off.
public struct MlsRequestsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: MlsGroupModel
    @State private var confirmation: MlsAdminConfirmation?
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 36
    public init(model: MlsGroupModel) { self.model = model }
    private var requests: MlsRequestsSnapshot { model.admin.requests }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureMlsGroupsStrings.text("group.requests.title", locale: locale), onBack: { dismiss() }, tag: "mls-requests-header")
            VStack(alignment: .leading, spacing: theme.gap) { notices }.padding(.horizontal, theme.gap).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) { content }.padding(.horizontal, theme.gap) }.accessibilityIdentifier("mls-requests-list")
        } }
        .privacySensitive().rfHidesNavigationBar()
        .task { model.start(); model.openRequests() }
        .onDisappear { model.stop(); model.clearNotice() }
        .mlsAdminConfirm($confirmation) { model.perform($0) }
    }
    @ViewBuilder private var notices: some View {
        if requests.approvalOff {
            Text(FeatureMlsGroupsStrings.text("group.requests.approvalOff", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-requests-approval-off")
        }
        if let notice = model.admin.notice, !(noticeIsAtRow(notice)) {
            Text(MlsChatText.error(notice.error, locale: locale)).rfFont(.caption).foregroundStyle(notice.isToast ? theme.secondary : theme.danger).accessibilityIdentifier(notice.isToast ? "mls-requests-toast" : "mls-requests-error")
        }
        if let until = model.admin.pacedUntil {
            Text(MlsChatText.error(.paced(retryAt: until), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-requests-paced")
        } else if model.admin.busy != nil {
            Text(FeatureMlsGroupsStrings.text("group.member.action.busy", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-requests-busy")
        }
    }
    @ViewBuilder private var content: some View {
        switch requests.phase {
        case .idle where requests.rows.isEmpty, .loading where requests.rows.isEmpty:
            RFLoadingView().padding(.vertical, theme.gap)
        case .loadError(let error) where requests.rows.isEmpty:
            RFFailureView(
                title: FeatureMlsGroupsStrings.text("group.requests.loadError", locale: locale),
                message: MlsChatText.error(error, locale: locale),
                retry: { model.retryRequests() }
            )
            .accessibilityIdentifier("mls-requests-error-state")
        default:
            if requests.rows.isEmpty, requests.phase == .loaded {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "mail")
                    Text(FeatureMlsGroupsStrings.text("group.requests.empty", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-requests-empty")
                }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
            }
            ForEach(Array(requests.rows.enumerated()), id: \.element.id) { index, row in
                requestRow(row, index: index).onAppear { model.requestRowAppeared(index: index) }
            }
            switch requests.phase {
            case .loadingMore, .loading: KitSpinner(size: KitMetrics.iconAction, tint: theme.secondary).frame(maxWidth: .infinity).padding(theme.gap)
            case .pageError:
                KitTipBar(FeatureMlsGroupsStrings.text("group.requests.pageError", locale: locale), icon: "circle-alert", action: FeatureMlsGroupsStrings.text("group.requests.retry", locale: locale), onAction: { model.retryRequests() }, tag: "mls-requests-page-error")
            case .loadError:
                KitTipBar(FeatureMlsGroupsStrings.text("group.requests.loadError", locale: locale), icon: "circle-alert", action: FeatureMlsGroupsStrings.text("group.requests.retry", locale: locale), onAction: { model.retryRequests() }, tag: "mls-requests-retry")
            default: EmptyView()
            }
        }
    }
    private func requestRow(_ row: MlsRequestRow, index: Int) -> some View {
        let request = row.request
        let deviceLabel = model.requestDeviceLabel(for: request)
        let formattedTitle = Self.requestTitle(display: request.display, deviceLabel: deviceLabel, locale: locale)
        let avatarLetter = String((formattedTitle ?? FeatureChatStrings.text("group.member.unnamed", locale: locale)).prefix(1))
        let idle = row.state == .idle && !row.expired
        let blocked = model.entriesBlocked()
        return KitSectionCard {
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                HStack(spacing: theme.gap) {
                    KitAvatar(avatarLetter, size: avatarSize, kind: request.aiFlag ? .agent : .person)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: theme.gap / 2) {
                            if let formattedTitle { Text(untrusted: formattedTitle).rfFont(.body, weight: .medium) } else { Text(FeatureChatStrings.text("group.member.unnamed", locale: locale)).rfFont(.body).foregroundStyle(theme.secondary) }
                            if request.aiFlag { KitAIMarker(tag: "mls-request-ai") }
                        }
                        if deviceLabel == nil, model.isOwnSiblingRequest(request) {
                            Text(FeatureMlsGroupsStrings.text("group.requests.siblingDevice", locale: locale))
                                .rfFont(.caption)
                                .foregroundStyle(theme.secondary)
                                .accessibilityIdentifier(mlsRowTag("mls-request-sibling-", index: index, fixtureID: request.requestID))
                        }
                        Text(FeatureMlsGroupsStrings.format("group.requests.requested", MlsGroupsText.dateTime(request.requestedAt, locale: locale), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                        if row.expired { Text(FeatureMlsGroupsStrings.text("group.requests.expired", locale: locale)).rfFont(.caption).foregroundStyle(theme.danger).accessibilityIdentifier(mlsRowTag("mls-request-expired-", index: index, fixtureID: request.requestID)) }
                        else if request.expiresAt > 0 { Text(FeatureMlsGroupsStrings.format("group.requests.expires", MlsGroupsText.dateTime(request.expiresAt, locale: locale), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary) }
                    }
                }
                if let progress = progressText(row.state) {
                    HStack(spacing: 6) {
                        KitSpinner(size: KitMetrics.glyph16, tint: theme.secondary)
                        Text(progress).rfFont(.caption).foregroundStyle(theme.secondary)
                    }.accessibilityIdentifier(mlsRowTag("mls-request-state-", index: index, fixtureID: request.requestID))
                }
                if let notice = model.admin.notice, case .request(let id)? = notice.target, id == request.requestID, !notice.isToast {
                    KitTipBar(MlsChatText.error(notice.error, locale: locale), icon: "circle-alert", tag: "mls-request-error-" + String(index))
                }
                // Side by side while they fit; stacked at large text sizes, so the labels wrap instead of clipping.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: theme.gap) { rowButtons(row, request: request, idle: idle, blocked: blocked, index: index) }
                    VStack(spacing: theme.gap / 2) { rowButtons(row, request: request, idle: idle, blocked: blocked, index: index) }
                }
            }
            .padding(theme.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    @ViewBuilder private func rowButtons(_ row: MlsRequestRow, request: MlsJoinRequest, idle: Bool, blocked: Bool, index: Int) -> some View {
        let approving = row.state == .approving || row.state == .adding
        let declining = row.state == .declining
        KitButton(FeatureMlsGroupsStrings.text("group.requests.approve", locale: locale), action: { confirmation = confirm(.approve(requestID: request.requestID), row) }, size: .compact, enabled: idle && !blocked, loading: approving, tag: mlsRowTag("mls-request-approve-", index: index, fixtureID: request.requestID))
        KitButton(FeatureMlsGroupsStrings.text("group.requests.decline", locale: locale), action: { confirmation = confirm(.decline(requestID: request.requestID), row) }, kind: .secondary, size: .compact, enabled: idle, loading: declining, tag: mlsRowTag("mls-request-decline-", index: index, fixtureID: request.requestID))
    }
    private func noticeIsAtRow(_ notice: MlsAdminNotice) -> Bool {
        if case .request(let id)? = notice.target, !notice.isToast { return requests.rows.contains { $0.id == id } }
        return false
    }
    /// Formats the join-request title, combining account display name and device label when both are available.
    public static func requestTitle(display: String?, deviceLabel: String?, locale: Locale) -> String? {
        let cleanDisplay = display?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDevice = deviceLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDisplay = cleanDisplay?.isEmpty == false
        let hasDevice = cleanDevice?.isEmpty == false
        if hasDisplay, hasDevice, let cleanDisplay, let cleanDevice {
            return FeatureMlsGroupsStrings.sentence("group.requests.displayWithDevice", [.untrusted(cleanDisplay), .untrusted(cleanDevice)], locale: locale)
        }
        if hasDisplay, let cleanDisplay { return cleanDisplay }
        if hasDevice, let cleanDevice { return cleanDevice }
        return nil
    }
    private func confirm(_ kind: MlsAdminConfirmation.Kind, _ row: MlsRequestRow) -> MlsAdminConfirmation {
        let title = Self.requestTitle(display: row.request.display, deviceLabel: model.requestDeviceLabel(for: row.request), locale: locale)
        return MlsAdminConfirmation(kind: kind, display: title, aiFlag: row.request.aiFlag, groupName: model.info?.name ?? "", expiresAt: row.request.expiresAt)
    }
    private func progressText(_ state: MlsRequestRowState) -> String? {
        switch state {
        case .approving: FeatureMlsGroupsStrings.text("group.requests.approving", locale: locale)
        case .adding: FeatureMlsGroupsStrings.text("group.requests.adding", locale: locale)
        case .declining: FeatureMlsGroupsStrings.text("group.requests.declining", locale: locale)
        case .idle: nil
        }
    }
}
