// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers
import AppData
#if RAMFLUX_CARD_GALLERY
import FeatureCards
#endif
import RFDesign
import RFLocalization
public struct SettingsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    #if RAMFLUX_MLS_GALLERY
    @Environment(\.mlsGalleryDestination) private var mlsGalleryDestination
    #endif
    public let state: SettingsState
    public let onAction: (SettingsAction) -> Void
    #if canImport(PhotosUI)
    @State private var avatarPickerItem: PhotosPickerItem?
    @State private var pickingAvatar = false
    #endif
    private var avatarWorking: Bool {
        #if canImport(PhotosUI)
        return pickingAvatar || state.avatarBusy
        #else
        return state.avatarBusy
        #endif
    }
    @State private var copiedTag: String?
    @State private var copyFeedbackTrigger = 0
    @State private var copyResetTask: Task<Void, Never>?
    /// Review captures only: draw the open confirmation or form itself instead of the page under its sheet (a host snapshot
    /// does not render presented sheets).
    private let modalOnly: Bool
    public init(state: SettingsState, onAction: @escaping (SettingsAction) -> Void, modalOnly: Bool = false) { self.state = state; self.onAction = onAction; self.modalOnly = modalOnly }
    public var body: some View {
        if modalOnly, let modal {
            sheet(modal)
        } else {
            page
                .privacySensitive().rfHidesNavigationBar()
                .sheet(item: Binding(get: { modal }, set: { if $0 == nil { onAction(.dismissModal) } })) { modal in sheet(modal) }
                .sensoryFeedback(.success, trigger: copyFeedbackTrigger)
                .onDisappear { copyResetTask?.cancel(); copyResetTask = nil; copiedTag = nil }
        }
    }
    private func sheet(_ modal: SettingsModal) -> some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(
                    modalTitle(modal),
                    actionLabel: copy("settings.account.changeCode.cancel"),
                    onAction: { dismissModal(modal) },
                    tag: "settings-modal-header"
                )
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        modalContent(modal)
                        if state.busy {
                            KitTipBar(copy("settings.busy"), icon: "loader-circle", loading: true, tag: "settings-modal-busy")
                        }
                        if let failure = state.failure, !state.codePrompt {
                            RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale))
                        }
                    }
                    .padding(theme.gap)
                    .frame(maxWidth: theme.column_max, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .interactiveDismissDisabled(state.busy)
    }
    private func modalTitle(_ modal: SettingsModal) -> String {
        switch modal {
        case .appLockCode: copy("settings.appLock.code.title")
        case .revoke: copy("settings.devices.revoke.title")
        case .changeCode: copy("settings.account.changeCode")
        case .claimUsername: copy("settings.username.claim.title")
        case .signOut: copy("settings.account.signOut.confirm.title")
        case .recoverNetworking: copy("settings.networkingRecovery.confirm.title")
        case .removeLocal: copy("settings.account.removeLocal.title")
        case .deleteAccount: copy("settings.account.delete.title")
        case .unlinkSelf: copy("settings.account.unlinkSelf.title")
        }
    }
    private func dismissModal(_ modal: SettingsModal) {
        switch modal {
        case .appLockCode: onAction(.cancelAccountCode)
        case .changeCode: onAction(.cancelChangeCode)
        case .claimUsername: onAction(.cancelClaimUsername)
        case .deleteAccount: onAction(.cancelDeleteAccount)
        case .unlinkSelf: onAction(.cancelUnlinkSelf)
        case .revoke, .signOut, .recoverNetworking, .removeLocal: onAction(.dismissModal)
        }
    }
    /// The page: pinned header above scrolling content (no manual refresh control; the event stream keeps it current).
    /// Only the devices list pulls to refresh.
    @ViewBuilder private var page: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(title, onBack: { dismiss() }, tag: "settings-header")
                if state.route == .devices {
                    scrolling.refreshable { onAction(.refresh) }
                } else {
                    scrolling
                }
            }
        }
    }
    private var scrolling: some View {
        ScrollView { VStack(alignment: .leading, spacing: theme.gap) {
            if let pending = state.pendingMutation {
                KitTipBar(copy("settings.pending"), icon: "info", action: state.busy ? nil : copy("settings.reconcile"), onAction: { onAction(.reconcileOriginal(pending.operationID)) }, tag: "settings-pending")
            }
            if state.loading && !state.hasLoaded { RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap) }
            content
            if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
        }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
        .scrollDismissesKeyboard(.interactively)
    }
    private static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-" }
    private static var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-" }
    static let privacyPolicyURL = URL(string: "https://ramflux.org/privacy")!
    static let termsOfUseURL = URL(string: "https://ramflux.org/terms")!
    static let supportURL = URL(string: "https://ramflux.org/support")!
    private var modal: SettingsModal? {
        if let device = state.pendingRevoke { return .revoke(device) }
        if state.codePrompt { return .appLockCode }
        if state.changingCode { return .changeCode }
        if state.confirmingSignOut { return .signOut }
        if state.confirmingNetworkingRecovery { return .recoverNetworking }
        if state.deleteAccount != nil, let account = state.snapshot.accountID { return .deleteAccount(account) }
        if state.confirmingUnlinkSelf, let account = state.snapshot.accountID { return .unlinkSelf(account) }
        if state.confirmingRemoval, let account = state.snapshot.accountID { return .removeLocal(account) }
        if state.claim != nil { return .claimUsername }
        return nil
    }
    private var title: String {
        switch state.route { case .devices, .device: FeatureSettingsStrings.text("settings.devices.title", locale: locale); case .deviceDetails, .accountDetails: FeatureSettingsStrings.text("settings.details.title", locale: locale); case .nodes, .node: FeatureSettingsStrings.text("settings.nodes.title", locale: locale); case .appearance: FeatureSettingsStrings.text("settings.appearance.title", locale: locale)
        case .privacy: FeatureSettingsStrings.text("settings.privacy.title", locale: locale); case .appLock: FeatureSettingsStrings.text("settings.appLock.title", locale: locale); case .backup: FeatureSettingsStrings.text("settings.backup.title", locale: locale); case .account: FeatureSettingsStrings.text("settings.account.title", locale: locale); case .username: FeatureSettingsStrings.text("settings.username.title", locale: locale); case .about: FeatureSettingsStrings.text("settings.about.title", locale: locale); case .systemPermissions: FeatureSettingsStrings.text("settings.systemPermissions", locale: locale); case .delivery: FeatureSettingsStrings.text("settings.delivery", locale: locale); case .permissions: FeatureSettingsStrings.text("settings.connectedServices.title", locale: locale); default: FeatureSettingsStrings.text("settings.title", locale: locale) }
    }
    @ViewBuilder private var content: some View {
        switch state.route {
        case .devices:
            group(copy("settings.devices.title"), [
                KitRow(
                    copy("settings.devices.link"),
                    action: { onAction(state.snapshot.accountID == nil ? .unavailable(.pairing) : .open(.pairDevice)) },
                    icon: "link",
                    trailing: state.canLinkNewDevice ? .chevron : .none,
                    enabled: state.canLinkNewDevice,
                    tag: "settings-devices-link"
                ),
            ])
            if state.snapshot.accountID == nil {
                KitTipBar(copy("settings.devices.noAccount"), icon: "info", tag: "settings-devices-no-account")
            } else if state.showsPrimaryRequiredForLinking {
                KitTipBar(copy("settings.devices.primaryRequired"), icon: "info", tag: "settings-devices-primary-required")
            }
            if !state.snapshot.devices.isEmpty {
                KitSectionCard {
                    ForEach(Array(state.snapshot.devices.enumerated()), id: \.element.id) { index, device in
                        KitRow(deviceLabel(device), action: { onAction(.open(.device(device.id))) }, icon: "smartphone", value: deviceSubtitle(device), tag: "settings-device-\(index)")
                    }
                }
            }
        case .device(let id):
            if let device = state.snapshot.devices.first(where: { $0.id == id }) {
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                        HStack(spacing: theme.gap) {
                            KitIcon(name: "smartphone", size: KitMetrics.iconAction, tint: theme.secondary)
                            Text(deviceLabel(device)).rfFont(.page, weight: .semibold)
                        }
                        if let origin = device.webOrigin {
                            Text(untrusted: origin).rfFont(.caption).textSelection(.enabled)
                        }
                    }
                    .padding(theme.gap)
                }
                if device.webOrigin != nil {
                    KitTipBar(copy("settings.devices.webOriginWarning"), icon: "triangle-alert", tag: "settings-device-web-origin-warning")
                }
                group(copy("settings.details.section"), [KitRow(copy("settings.details.title"), action: { onAction(.open(.deviceDetails(device.id))) }, icon: "info", tag: "settings-device-details")])
                if state.canRevoke(device) { KitButton(FeatureSettingsStrings.text("settings.devices.revoke", locale: locale), action: { onAction(.requestRevoke(device.id)) }, kind: .destructive, enabled: !state.busy && !state.unknownMutation, tag: "settings-device-revoke") }
            } else {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "smartphone")
                    Text(copy("settings.devices.missing")).foregroundStyle(theme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
            }
        case .deviceDetails(let id):
            // The one place a device id shows: a plain card with a Copy action.
            if let device = state.snapshot.devices.first(where: { $0.id == id }) {
                KitSectionCard(copy("settings.details.deviceId")) {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitIdentifierText(device.id, tag: "settings-device-id").textSelection(.enabled)
                        copyButton(device.id, tag: "settings-device-copy")
                    }
                    .padding(theme.gap)
                }
                if !device.capabilities.isEmpty {
                    KitSectionCard {
                        VStack(alignment: .leading, spacing: theme.gap / 2) {
                            ForEach(device.capabilities, id: \.self) {
                                Text($0).rfFont(.caption).foregroundStyle(theme.secondary)
                            }
                        }
                        .padding(theme.gap)
                    }
                }
            } else {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "smartphone")
                    Text(copy("settings.devices.missing")).foregroundStyle(theme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
            }
        case .accountDetails:
            // The account id is never on screen by default: it shows only when the user opens its disclosure on purpose.
            if let account = state.snapshot.accountID {
                KitSectionCard {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: theme.gap) {
                            KitIdentifierText(account, tag: "settings-account-id").textSelection(.enabled)
                            copyButton(account, tag: "settings-account-copy")
                        }
                        .padding(.top, theme.gap)
                    } label: {
                        Text(copy("settings.details.accountId")).rfFont(.size(theme.size_mobile_body)).foregroundStyle(theme.text)
                    }
                    // No identifier on the disclosure: one on a container replaces the identifiers of the id text and the Copy
                    // button inside it. The header is reached by its label.
                    .tint(theme.text)
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.vertical, KitMetrics.summaryGap)
                }
            }
        case .nodes:
            // Another account's app lock withholds the device's node list: say why, and offer no "Add node" that would act on a list it cannot see.
            if state.snapshot.nodesWithheldByAppLock {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "network")
                    Text(copy("settings.nodes.withheld.title")).rfFont(.body, weight: .semibold)
                    Text(copy("settings.nodes.withheldByAppLock")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                .accessibilityElement(children: .combine).accessibilityIdentifier("settings-nodes-withheld")
            } else {
                if state.snapshot.nodes.isEmpty {
                    VStack(spacing: theme.gap) {
                        KitStatusHero(icon: "server")
                        Text(copy("settings.nodes.empty")).foregroundStyle(theme.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, theme.gap)
                } else {
                    KitSectionCard {
                        ForEach(Array(state.snapshot.nodes.enumerated()), id: \.element.id) { index, node in
                            KitRow(node.origin, action: { onAction(.open(.node(node.id))) }, icon: "server", value: nodeSubtitle(node).isEmpty ? nil : nodeSubtitle(node), tag: "settings-node-\(index)")
                        }
                    }
                }
                KitButton(copy("settings.nodes.add"), action: { onAction(.open(.onboarding)) }, kind: .primary, tag: "settings-nodes-add")
            }
        case .node(let id):
            if let node = state.snapshot.nodes.first(where: { $0.id == id }) {
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                        Text(untrusted: node.origin).rfFont(.body, weight: .semibold).textSelection(.enabled)
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.vertical, KitMetrics.summaryGap)
                    Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                    KitKeyValueRow(
                        copy("settings.nodes.title"),
                        value: node.enabled ? copy("settings.nodes.enabled") : copy("settings.nodes.disabled"),
                        icon: "server",
                        hairline: false
                    )
                }
                // The key-changed warning is always shown for a node whose key changed. Settings has no operator-key entry
                // of its own: the reason under the disabled button says where the operator key is entered (Add node).
                if node.keyChanged {
                    KitSecurityWarning(copy("settings.nodes.keyChanged.title"), body: copy("settings.nodes.keyChanged.body"), tone: .danger, icon: "shield-alert", tag: "settings-node-key-changed")
                }
                KitButton(copy("settings.nodes.useAsDefault"), action: { onAction(.setDefault(node.id)) }, kind: .primary, enabled: !(state.busy || state.unknownMutation || !node.enabled || node.keyChanged), tag: "settings-node-use-default")
                if let reason = Self.useAsDefaultReason(node) {
                    Text(copy(reason)).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, theme.gap)
                        .accessibilityIdentifier("settings-node-use-default-reason")
                }
            }
        case .appearance:
            let modes: [(AppearanceMode, String)] = [(AppearanceMode.system, copy("settings.appearance.system"))] + RFThemeRegistry.themes.compactMap { entry in
                AppearanceMode(rawValue: entry.id).map { ($0, RFDesignStrings.text(entry.labelKey, locale: locale)) }
            }
            KitSectionCard(copy("settings.appearance.theme")) {
                KitSegmented(
                    labels: modes.map(\.1),
                    selected: modes.firstIndex { $0.0 == state.appearance } ?? 0,
                    onSelect: { index in onAction(.appearance(modes[index].0)) },
                    enabled: !state.busy,
                    tag: "settings-appearance-theme"
                )
                .padding(theme.gap)
            }
            KitSectionCard(copy("settings.language.title"), footer: copy("settings.language.note")) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(SettingsLanguages.launch, id: \.self) { identifier in
                        KitRow(Locale(identifier: identifier).localizedString(forIdentifier: identifier) ?? identifier, action: { onAction(.openSystemLanguage) }, icon: nil,
                               value: SettingsLanguages.translated.contains(identifier) ? nil : copy("settings.language.pending"),
                               trailing: SettingsLanguages.isCurrent(identifier, locale: locale) ? .check : .none, tag: "settings-language-" + identifier)
                    }
                }
            }
            KitButton(copy("settings.language.change"), action: { onAction(.openSystemLanguage) }, kind: .secondary, tag: "settings-language-system")
        case .account:
            if let account = state.snapshot.accountID {
                let record = state.account ?? AccountRecord(id: account, displayName: "", isLocked: false)
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        HStack(spacing: theme.gap) {
                            ZStack {
                                KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), status: state.snapshot.networking == .live ? copy("settings.account.networkLive") : copy("settings.account.networkUnconfirmed"), large: true, avatarData: state.ownAvatar?.pngData, tag: "settings-account-row")
                            }
                            if avatarWorking {
                                KitSpinner(size: KitMetrics.iconInfo, tint: theme.secondary, tag: "settings-avatar-progress")
                            }
                        }
                        HStack(spacing: theme.gap) {
                            #if canImport(PhotosUI)
                            PhotosPicker(selection: $avatarPickerItem, matching: .images) {
                                SettingsAvatarChangeLabel()
                            }
                            .buttonStyle(.plain)
                            .disabled(avatarWorking)
                            .accessibilityIdentifier("settings-avatar-change")
                            .onChange(of: avatarPickerItem) { _, item in
                                guard let item else { return }
                                pickingAvatar = true
                                Task {
                                    defer { pickingAvatar = false; avatarPickerItem = nil }
                                    if let data = try? await item.loadTransferable(type: Data.self) {
                                        onAction(.setAvatar(data))
                                    }
                                }
                            }
                            #endif
                            if state.ownAvatar?.hasAvatar == true {
                                KitButton(copy("settings.avatar.remove"), action: { onAction(.requestRemoveAvatar) }, kind: .destructive, size: .compact, enabled: !avatarWorking, loading: state.avatarBusy, tag: "settings-avatar-remove")
                            }
                        }
                    }
                    .padding(theme.gap)
                }
                .confirmationDialog(
                    copy("settings.avatar.remove.confirm.title"),
                    isPresented: Binding(get: { state.confirmingRemoveAvatar }, set: { if !$0 { onAction(.cancelRemoveAvatar) } }),
                    titleVisibility: .visible
                ) {
                    Button(copy("settings.avatar.remove.confirm.action"), role: .destructive) { onAction(.confirmRemoveAvatar) }
                    Button(copy("settings.avatar.remove.confirm.cancel"), role: .cancel) { onAction(.cancelRemoveAvatar) }
                } message: {
                    Text(copy("settings.avatar.remove.confirm.message"))
                }
                if let failure = state.avatarFailure {
                    VStack(alignment: .leading, spacing: theme.gap / 2) {
                        RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale))
                        if state.avatarConflict {
                            KitButton(copy("settings.avatar.retry"), action: { onAction(.retryAvatarConflict) }, kind: .secondary, size: .compact, enabled: !state.avatarBusy, tag: "settings-avatar-retry")
                        }
                    }
                }
                if state.snapshot.needsNetworkingRecovery {
                    // A restored account: its content is here and it waits for its node. The recovery ceremony reconnects it.
                    group(copy("settings.account.networking"), [
                        KitRow(copy("settings.account.recoverNetworking"), action: { onAction(.recoverNetworking) }, icon: "network", value: copy("settings.account.recoverNetworking.detail"), enabled: !state.busy, tag: "settings-recover-networking"),
                    ])
                }
                group(copy("settings.account.security"), [
                    KitRow(copy("settings.account.changeCode"), action: { onAction(.startChangeCode) }, icon: "lock-keyhole", value: copy("settings.account.changeCode.detail"), enabled: !state.busy, tag: "settings-change-code"),
                    KitRow(copy("settings.account.myCard"), action: { onAction(.open(.myCard)) }, icon: "qr-code", value: copy("settings.account.myCard.detail"), enabled: !state.busy, tag: "settings-my-card"),
                    KitRow(copy("settings.privacy.title"), action: { onAction(.open(.privacy)) }, icon: "shield", value: copy("settings.index.privacy.detail"), tag: "settings-privacy"),
                    KitRow(copy("settings.details.title"), action: { onAction(.open(.accountDetails)) }, icon: "info", tag: "settings-account-details"),
                ])
                group(copy("settings.account.thisPhone"), {
                    var rows: [KitRow] = [
                        KitRow(copy("settings.account.signOut"), action: { onAction(.requestSignOut) }, icon: "user-lock", value: copy("settings.account.signOut.detail"), trailing: .none, enabled: !state.busy && !state.unknownMutation, tag: "settings-sign-out"),
                        KitRow(copy("settings.account.removeLocal"), action: { onAction(.requestRemoveLocal) }, icon: "trash-2", value: copy("settings.account.removeLocal.detail"), trailing: .none, enabled: !state.busy && !state.unknownMutation, tag: "settings-remove-local"),
                    ]
                    if !state.snapshot.localDeviceIsPrimary {
                        rows.append(
                            KitRow(copy("settings.account.unlinkSelf"), action: { onAction(.requestUnlinkSelf) }, icon: "unlink", value: copy("settings.account.unlinkSelf.detail"), trailing: .none, enabled: !state.busy && !state.unknownMutation, tag: "settings-unlink-self")
                        )
                    }
                    rows.append(
                        KitRow(
                            copy("settings.account.delete"),
                            action: { onAction(.requestDeleteAccount) },
                            icon: "user-x",
                            value: state.snapshot.canDeleteAccount ? copy("settings.account.delete.detail") : copy("settings.account.delete.unavailableDetail"),
                            trailing: .none,
                            enabled: state.snapshot.canDeleteAccount && !state.busy && !state.unknownMutation,
                            tag: "settings-delete-account"
                        )
                    )
                    return rows
                }())
                if state.codeChanged { KitTipBar(copy("settings.account.changeCode.done"), icon: "circle-check", tag: "settings-code-changed") }
            } else { KitButton(copy("settings.account.openOrCreate"), action: { onAction(.open(.onboarding)) }) }
            let retentionValues: [Int64] = [3600, 86400, 604800]
            let retentionLabels = [copy("settings.privacy.retention.oneHour"), copy("settings.privacy.retention.oneDay"), copy("settings.privacy.retention.sevenDays")]
            KitSectionCard(copy("settings.privacy.retention.label"), footer: copy("settings.privacy.retention.note")) {
                VStack(alignment: .leading, spacing: theme.gap) {
                    KitSegmented(
                        labels: retentionLabels,
                        selected: retentionValues.firstIndex(of: state.retentionSeconds) ?? 1,
                        onSelect: { index in onAction(.retention(retentionValues[index])) },
                        enabled: !state.busy && !state.unknownMutation && state.snapshot.accountID != nil,
                        tag: "settings-retention-picker"
                    )
                    KitButton(copy("settings.privacy.retention.save"), action: { onAction(.saveRetention) }, kind: .secondary, enabled: !(state.busy || state.unknownMutation || state.snapshot.accountID == nil), tag: "settings-retention-save")
                }
                .padding(theme.gap)
            }
        case .privacy:
            let automatic = state.snapshot.requestPolicy == "auto_accept"
            KitSectionCard(copy("settings.privacy.requests")) {
                switchRow(
                    title: copy("settings.privacy.autoAccept"),
                    subtitle: automatic ? nil : copy("settings.privacy.autoAccept.off"),
                    checked: automatic,
                    enabled: !(state.snapshot.requestPolicy == nil || state.busy || state.unknownMutation),
                    tag: "settings-auto-accept",
                    onToggle: { onAction(.requestPolicy(autoAccept: $0)) }
                )
            }
            let reachOpen = state.accountReach?.mode == .open
            KitSectionCard(copy("settings.privacy.openAccount.section")) {
                switchRow(
                    title: copy("settings.privacy.openReach"),
                    subtitle: copy(reachOpen ? "settings.privacy.openReach.on" : "settings.privacy.openReach.off"),
                    checked: reachOpen,
                    enabled: !(state.accountReach == nil || state.accountReachBusy || state.busy || state.unknownMutation),
                    tag: "settings-open-account",
                    onToggle: { onAction(.setAccountReach(open: $0)) }
                )
            }
            if state.accountReachFailure != nil {
                KitTipBar(copy("settings.privacy.openReach.failed"), icon: "circle-alert", tag: "settings-open-account-failed")
            }
            let alwaysRelay = state.callAlwaysRelay ?? false
            KitSectionCard(copy("settings.privacy.calls.section")) {
                switchRow(
                    title: copy("settings.privacy.alwaysRelay"),
                    subtitle: copy("settings.privacy.alwaysRelay.description"),
                    checked: alwaysRelay,
                    enabled: !(state.callAlwaysRelay == nil || state.callAlwaysRelayBusy || state.busy || state.unknownMutation),
                    tag: "settings-always-relay",
                    onToggle: { onAction(.setCallAlwaysRelay($0)) }
                )
            }
            if state.callAlwaysRelayFailure != nil {
                KitTipBar(copy("settings.privacy.alwaysRelay.failed"), icon: "circle-alert", tag: "settings-always-relay-failed")
            }
            group(copy("settings.privacy.username"), [
                KitRow(copy("settings.privacy.username"), action: { onAction(.open(.username)) }, icon: "at-sign", value: state.username?.name.map { "@" + $0 }, tag: "settings-username"),
            ])
            group(copy("settings.appLock.section"), [
                KitRow(copy("settings.appLock.title"), action: { onAction(.open(.appLock)) }, icon: "lock", value: appLockSummary, tag: "settings-app-lock"),
            ])
        case .appLock:
            appLockContent
        case .username:
            usernameContent
        case .permissions:
            KitSectionCard {
                VStack(spacing: theme.gap) {
                    KitStatusHero(icon: "plug")
                    Text(copy("settings.connectedServices.explanation")).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(theme.gap)
            }
        case .about:
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    Text(copy("common.appName")).rfFont(.page, weight: .semibold)
                    Text(copy("settings.about.license")).rfFont(.caption).foregroundStyle(theme.secondary)
                }
                .padding(.horizontal, KitMetrics.gutter)
                .padding(.vertical, KitMetrics.summaryGap)
                Rectangle().fill(theme.line).frame(height: KitMetrics.hairline)
                KitKeyValueRow(
                    copy("settings.about.title"),
                    value: FeatureSettingsStrings.format("settings.version", Self.appVersion, Self.appBuild, locale: locale),
                    icon: "info",
                    hairline: false,
                    tag: "about-version"
                )
            }
            group(copy("settings.about.legal"), [
                KitRow(copy("settings.about.privacyPolicy"), action: { openURL(Self.privacyPolicyURL) }, icon: "shield", tag: "about-privacy-policy"),
                KitRow(copy("settings.about.termsOfUse"), action: { openURL(Self.termsOfUseURL) }, icon: "file-text", tag: "about-terms-of-use"),
                KitRow(copy("settings.about.support"), action: { openURL(Self.supportURL) }, icon: "globe", tag: "about-support"),
            ])
            KitButton(
                copy("settings.about.exportDiagnostics"),
                action: { onAction(.exportDiagnostics) },
                kind: .secondary,
                enabled: !state.exportingDiagnostics,
                loading: state.exportingDiagnostics,
                tag: "about-export-diagnostics"
            )
            .sheet(isPresented: Binding(get: { state.diagnosticExportURL != nil }, set: { if !$0 { onAction(.dismissDiagnosticExport) } })) {
                if let file = state.diagnosticExportURL {
                    DiagnosticShareSheet(file: file) { onAction(.dismissDiagnosticExport) }.ignoresSafeArea()
                }
            }
            KitSectionCard {
                Text(copy("settings.about.notificationPrivacy"))
                    .rfFont(.caption)
                    .foregroundStyle(theme.secondary)
                    .padding(theme.gap)
            }
#if RAMFLUX_CARD_GALLERY
            NavigationLink("Card gallery") { CardFixtureGalleryView() }.accessibilityIdentifier("about-card-gallery")
#endif
#if RAMFLUX_MLS_GALLERY
            if let destination = mlsGalleryDestination { NavigationLink("MLS gallery") { destination() }.accessibilityIdentifier("about-mls-gallery") }
#endif
        default:
            if let account = state.snapshot.accountID {
                let record = state.account ?? AccountRecord(id: account, displayName: "", isLocked: false)
                Button { onAction(.open(.account)) } label: {
                    HStack(spacing: KitMetrics.rowGap) {
                        KitAccountRow(
                            name: record.title(locale: locale),
                            initial: record.initial(locale: locale),
                            status: profileHeroSubtitle,
                            large: false,
                            avatarData: state.ownAvatar?.pngData,
                            tag: "settings-profile-hero-account"
                        )
                        KitIcon(name: "chevron-right", size: KitMetrics.chevron, tint: theme.secondary)
                    }
                    .padding(theme.gap)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
                    .overlay {
                        RoundedRectangle(cornerRadius: theme.radius_card)
                            .strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
                    }
                }
                .buttonStyle(KitRowPressStyle(cornerRadius: theme.radius_card))
                .accessibilityIdentifier("settings-profile-hero")
            }
            group(copy("settings.section.accountDevices"), [
                indexRow(.account, icon: "user-round", detail: "settings.index.account.detail"),
                indexRow(.devices, icon: "smartphone", detail: "settings.index.devices.detail"),
            ])
            group(copy("settings.section.connectionData"), [
                indexRow(.nodes, icon: "network", detail: "settings.index.nodes.detail"),
                indexRow(.backup, icon: "database-backup", detail: "settings.index.backup.detail"),
                indexRow(.permissions, icon: "plug", detail: "settings.index.connectedServices.detail"),
                KitRow(copy("settings.storage.title"), action: { onAction(.open(.mediaStorage)) }, icon: "database", value: copy("settings.index.storage.detail"), tag: "settings-storage"),
            ])
            group(copy("settings.section.app"), [
                indexRow(.appearance, icon: "palette", detail: "settings.index.appearance.detail"),
                indexRow(.about, icon: "activity", detail: "settings.index.about.detail"),
                KitRow(label(.systemPermissions), action: { onAction(.open(.systemPermissions)) }, icon: "sliders-horizontal", tag: "settings-system-permissions"),
                KitRow(label(.delivery), action: { onAction(.open(.delivery)) }, icon: "bell", tag: "settings-delivery"),
            ])
        }
    }
    @ViewBuilder private func modalContent(_ modal: SettingsModal) -> some View {
        switch modal {
        case .appLockCode:
            // The code is typed into the secure form only; the page keeps no copy of it. Cancel is the only way out while the request is open.
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy(state.appLockTurningOff ? "settings.appLock.code.turnOff" : "settings.appLock.code.longer")).foregroundStyle(theme.secondary)
                    #if os(iOS)
                    RFSecureEntryForm(fields: [RFSecureEntryField(id: "passphrase", label: copy("settings.appLock.code.field"), kind: .accountCode)],
                                      submitLabel: copy(state.appLockTurningOff ? "settings.appLock.code.submit.turnOff" : "settings.appLock.code.submit.change"), enabled: state.codePrompt) {
                        onAction(.submitAccountCode(SensitiveSubmission(values: $0, accountCode: .existing)))
                    }
                    #endif
                }
                .padding(theme.gap)
            }
            if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
            KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelAccountCode) }, kind: .text, enabled: true, tag: "settings-app-lock-code-cancel")
        case .revoke(let device):
            let label = deviceLabel(device)
            let summaryArg: RFTextArgument = device.cleanLabel != nil ? .untrusted(label) : .localized(label)
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap / 2) {
                    Text(label).rfFont(.body, weight: .semibold)
                    if let origin = device.webOrigin { Text(untrusted: origin).rfFont(.caption).textSelection(.enabled) }
                    Text(copy("settings.devices.revoke.fact")).foregroundStyle(theme.secondary)
                }
                .padding(theme.gap)
            }
            RFHostConfirmationActions(summary: FeatureSettingsStrings.sentence("settings.devices.revoke.summary", [summaryArg], locale: locale), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: true, confirm: { onAction(.confirmRevoke(device.id)) }, cancel: { onAction(.dismissModal) }).id(device.id)
        case .changeCode:
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy("settings.account.changeCode.body")).foregroundStyle(theme.secondary)
                    #if os(iOS)
                    RFSecureEntryForm(fields: [RFSecureEntryField(id: "oldPassphrase", label: copy("settings.account.changeCode.current"), kind: .accountCode),
                                               RFSecureEntryField(id: "passphrase", label: copy("settings.account.changeCode.new"), kind: .accountCode),
                                               RFSecureEntryField(id: "passphraseRepeat", label: copy("settings.account.changeCode.repeat"), kind: .accountCode)],
                                      submitLabel: copy("settings.account.changeCode"), enabled: !state.busy) { onAction(.submitChangeCode(SensitiveSubmission(values: $0, accountCode: .new))) }
                    #endif
                }
                .padding(theme.gap)
            }
            KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelChangeCode) }, kind: .text, enabled: !state.busy)
        case .claimUsername:
            if let claim = state.claim {
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        if claim.step == .name {
                            KitTextField(
                                value: Binding(get: { claim.name }, set: { onAction(.claimNameChanged($0)) }),
                                label: copy("settings.username.claim.name"),
                                placeholder: copy("settings.username.claim.name"),
                                enabled: !state.busy,
                                tag: "username-claim-name"
                            )
                            .rfAddressInput()
                            .submitLabel(.continue)
                            .onSubmit {
                                if !state.busy && UsernameInput.name(claim.name) != nil {
                                    onAction(.continueClaimUsername)
                                }
                            }
                            KitButton(copy("settings.username.claim.continue"), action: { onAction(.continueClaimUsername) }, kind: .primary, enabled: !state.busy && UsernameInput.name(claim.name) != nil, tag: "username-claim-continue")
                        } else {
                            Text(copy("settings.username.claim.phrase")).rfFont(.body, weight: .semibold)
                            Text(copy("settings.username.claim.phraseNote")).foregroundStyle(theme.secondary)
                            #if os(iOS)
                            RFSecureEntryForm(fields: [RFSecureEntryField(id: "phrase", label: copy("settings.username.claim.phraseField"))], submitLabel: copy("settings.username.claim.submit"), enabled: !state.busy) { onAction(.submitClaimUsername(SensitiveSubmission(values: $0))) }
                            #endif
                        }
                    }
                    .padding(theme.gap)
                }
                KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelClaimUsername) }, kind: .text, enabled: !state.busy, tag: "username-claim-cancel")
            }
        case .signOut:
            // Cancel is the default action; Sign out keeps the primary style (the account stays on this device). The account row
            // is the removal confirmation's (name or "Account", short id): with several accounts on the device it says which one.
            VStack(alignment: .leading, spacing: theme.gap) {
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        if let account = state.snapshot.accountID {
                            let displayName = (state.account?.displayName.isEmpty == false ? state.account?.displayName : nil) ?? state.snapshot.displayName ?? ""
                            let record = AccountRecord(id: account, displayName: displayName, isLocked: state.account?.isLocked ?? false)
                            KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), shortID: record.shortID, tag: "settings-sign-out-account")
                        }
                        Text(copy("settings.account.signOut.confirm.fact")).foregroundStyle(theme.secondary)
                    }
                    .padding(theme.gap)
                }
                RFHostConfirmationActions(summary: copy("settings.account.signOut"), confirmLabel: copy("settings.account.signOut"), enabled: !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, grantsAuthority: true, confirmTag: "confirm-sign-out", cancelTag: "cancel-sign-out", confirm: { onAction(.signOut) }, cancel: { onAction(.dismissModal) })
            }.accessibilityElement(children: .contain).accessibilityIdentifier("settings-sign-out-confirm")
        case .recoverNetworking:
            VStack(alignment: .leading, spacing: theme.gap) {
                KitSectionCard {
                    Text(copy("settings.networkingRecovery.confirm.fact"))
                        .foregroundStyle(theme.secondary)
                        .padding(theme.gap)
                }
                RFHostConfirmationActions(summary: copy("settings.account.recoverNetworking"), confirmLabel: copy("settings.account.recoverNetworking"), enabled: !state.busy, cancelEnabled: true,
                    confirmTag: "confirm-recover-networking", cancelTag: "cancel-recover-networking", confirm: { onAction(.confirmRecoverNetworking) }, cancel: { onAction(.dismissModal) })
            }.accessibilityElement(children: .contain).accessibilityIdentifier("settings-recover-networking-confirm")
        case .removeLocal(let account):
            let displayName = (state.account?.displayName.isEmpty == false ? state.account?.displayName : nil) ?? state.snapshot.displayName ?? ""
            let record = AccountRecord(id: account, displayName: displayName, isLocked: state.account?.isLocked ?? false)
            // The same confirmation as on the lock page (title, account row, body, "I understand", Remove, Cancel focused).
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), shortID: record.shortID, tag: "settings-remove-account")
                    Text(copy("settings.account.removeLocal.fact")).foregroundStyle(theme.secondary)
                }
                .padding(theme.gap)
            }
            KitSectionCard {
                Button {
                    if !state.busy { onAction(.acknowledgeRemoveLocal(!state.removalAcknowledged)) }
                } label: {
                    HStack(spacing: theme.gap) {
                        KitCheckbox(checked: state.removalAcknowledged, onChecked: { onAction(.acknowledgeRemoveLocal($0)) }, enabled: !state.busy, label: copy("settings.account.removeLocal.ack"))
                        Text(copy("settings.account.removeLocal.ack")).rfFont(.body).foregroundStyle(theme.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.vertical, KitMetrics.summaryGap)
                    .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KitRowPressStyle())
                .disabled(state.busy)
                .accessibilityIdentifier("settings-remove-ack")
            }
            RFHostConfirmationActions(summary: FeatureSettingsStrings.sentence("settings.account.removeLocal.summary", [.untrusted(record.title(locale: locale))], locale: locale), confirmLabel: copy("settings.account.removeLocal.confirm"), enabled: state.removalAcknowledged && !state.busy && !state.unknownMutation, cancelEnabled: !state.busy, destructive: true, confirm: { onAction(.confirmRemoveLocal) }, cancel: { onAction(.dismissModal) }).id(account)
        case .deleteAccount(let account):
            if let deleteState = state.deleteAccount {
                let displayName = (state.account?.displayName.isEmpty == false ? state.account?.displayName : nil) ?? state.snapshot.displayName ?? ""
                let record = AccountRecord(id: account, displayName: displayName, isLocked: state.account?.isLocked ?? false)
                KitSectionCard {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), shortID: record.shortID, tag: "settings-delete-account-row")
                        Text(copy("settings.account.delete.facts.heading")).rfFont(.body, weight: .semibold).foregroundStyle(theme.danger)
                        VStack(alignment: .leading, spacing: theme.gap / 2) {
                            Text(copy("settings.account.delete.facts.permanent")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                            Text(copy("settings.account.delete.facts.username")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                            Text(copy("settings.account.delete.facts.agents")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                            Text(copy("settings.account.delete.facts.devices")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                            Text(copy("settings.account.delete.facts.local")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                        }
                    }
                    .padding(theme.gap)
                }
                if deleteState.flow == .primaryReauth {
                    if deleteState.askingAccountCode {
                        KitSectionCard {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                Text(copy("settings.account.delete.code.prompt")).foregroundStyle(theme.secondary)
                                #if os(iOS)
                                RFSecureEntryForm(
                                    fields: [RFSecureEntryField(id: "passphrase", label: copy("settings.appLock.code.field"), kind: .accountCode)],
                                    submitLabel: copy("settings.account.delete.confirm"),
                                    enabled: deleteState.askingAccountCode
                                ) {
                                    onAction(.submitDeleteAccountCode(SensitiveSubmission(values: $0, accountCode: .existing)))
                                }
                                #endif
                            }
                            .padding(theme.gap)
                        }
                        KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelDeleteAccount) }, kind: .secondary, enabled: true, tag: "settings-delete-account-cancel")
                    } else {
                        // Single-tap destructive Delete Account with Cancel equal or first (no hold-to-confirm, no countdown).
                        KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelDeleteAccount) }, kind: .secondary, enabled: !state.busy, tag: "settings-delete-account-cancel")
                        KitButton(
                            copy("settings.account.delete.confirm"),
                            action: { onAction(.confirmDeleteAccountPrimary(biometricPrompt: copy("settings.account.delete.biometricPrompt"))) },
                            kind: .destructive,
                            enabled: !state.busy && !state.unknownMutation,
                            loading: state.busy,
                            tag: "settings-delete-account-confirm"
                        )
                    }
                    KitButton(
                        copy("settings.account.delete.useRecoveryPhrase"),
                        action: { onAction(.switchDeleteAuthFlow(.recoveryPhrase)) },
                        kind: deleteState.recommendRecoveryPhraseFallback ? .secondary : .text,
                        enabled: !state.busy || deleteState.askingAccountCode,
                        tag: "settings-delete-account-use-phrase"
                    )
                } else {
                    if !state.snapshot.localDeviceIsPrimary {
                        KitTipBar(copy("settings.account.delete.secondaryNotice"), icon: "info", tag: "settings-delete-secondary-notice")
                    }
                    KitSectionCard {
                        VStack(alignment: .leading, spacing: theme.gap) {
                            Text(copy("settings.account.delete.phrase.heading")).rfFont(.body, weight: .semibold)
                            Text(copy("settings.account.delete.phrase.note")).foregroundStyle(theme.secondary)
                            #if os(iOS)
                            RFSecureEntryForm(
                                fields: [RFSecureEntryField(id: "phrase", label: copy("settings.account.delete.phrase.field"))],
                                submitLabel: copy("settings.account.delete.confirm"),
                                enabled: !state.busy
                            ) {
                                onAction(.submitDeleteAccountPhrase(SensitiveSubmission(values: $0)))
                            }
                            #endif
                        }
                        .padding(theme.gap)
                    }
                    KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelDeleteAccount) }, kind: .secondary, enabled: !state.busy, tag: "settings-delete-account-cancel")
                    if state.snapshot.accountDeleteMode == .primaryReauth {
                        KitButton(
                            copy("settings.account.delete.useAccountCode"),
                            action: { onAction(.switchDeleteAuthFlow(.primaryReauth)) },
                            kind: .text,
                            enabled: !state.busy,
                            tag: "settings-delete-account-use-code"
                        )
                    }
                }
            }
        case .unlinkSelf(let account):
            let displayName = (state.account?.displayName.isEmpty == false ? state.account?.displayName : nil) ?? state.snapshot.displayName ?? ""
            let record = AccountRecord(id: account, displayName: displayName, isLocked: state.account?.isLocked ?? false)
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), shortID: record.shortID, tag: "settings-unlink-self-row")
                    Text(copy("settings.account.unlinkSelf.fact")).foregroundStyle(theme.secondary)
                }
                .padding(theme.gap)
            }
            KitButton(copy("settings.account.changeCode.cancel"), action: { onAction(.cancelUnlinkSelf) }, kind: .secondary, enabled: !state.busy, tag: "settings-unlink-self-cancel")
            KitButton(
                copy("settings.account.unlinkSelf.confirm"),
                action: { onAction(.confirmUnlinkSelf(allowOfflineForceLocal: false)) },
                kind: .destructive,
                enabled: !state.busy && !state.unknownMutation,
                loading: state.busy,
                tag: "settings-unlink-self-confirm"
            )
            if state.unlinkSelfOfflineForceOffered {
                KitTipBar(copy("settings.account.unlinkSelf.offlineNotice"), icon: "triangle-alert", tag: "settings-unlink-self-offline-notice")
                KitButton(
                    copy("settings.account.unlinkSelf.forceLocal"),
                    action: { onAction(.confirmUnlinkSelf(allowOfflineForceLocal: true)) },
                    kind: .destructive,
                    enabled: !state.busy,
                    tag: "settings-unlink-self-force-local"
                )
            }
        }
    }
    private func copy(_ key: String) -> String { FeatureSettingsStrings.text(key, locale: locale) }
    /// The Username page: the directory's status of this account's name. Claiming or changing it opens the claim sheet.
    @ViewBuilder private var usernameContent: some View {
        if state.snapshot.accountID == nil {
            KitTipBar(copy("settings.username.noAccount"), icon: "info", tag: "settings-username-no-account")
        } else if state.usernameLoading {
            RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap)
        } else {
            KitSectionCard(footer: copy("settings.username.note")) {
                VStack(alignment: .leading, spacing: theme.gap) {
                    switch state.username?.state {
                    case .committed?:
                        let handle = "@" + (state.username?.name ?? "")
                        Text(untrusted: handle).rfFont(.page, weight: .semibold).textSelection(.enabled)
                        Text(copy("settings.username.committed")).foregroundStyle(theme.secondary)
                        HStack(spacing: theme.gap) {
                            copyButton(handle, tag: "settings-username-copy")
                            KitButton(copy("settings.username.change"), action: { onAction(.startClaimUsername) }, kind: .secondary, enabled: !state.busy, tag: "settings-username-change")
                        }
                    case .pending?:
                        Text(copy("settings.username.pending")).foregroundStyle(theme.secondary)
                        KitButton(copy("settings.username.refresh"), action: { onAction(.refreshUsername) }, kind: .secondary, enabled: !state.busy, tag: "settings-username-refresh")
                    case .aborted?:
                        Text(copy("settings.username.aborted")).foregroundStyle(theme.danger)
                        KitButton(copy("settings.username.claim"), action: { onAction(.startClaimUsername) }, kind: .primary, enabled: !state.busy, tag: "settings-username-claim")
                    case .empty?, nil:
                        Text(copy("settings.username.none")).foregroundStyle(theme.secondary)
                        KitButton(copy("settings.username.claim"), action: { onAction(.startClaimUsername) }, kind: .primary, enabled: !state.busy, tag: "settings-username-claim")
                    }
                }
                .padding(theme.gap)
            }
        }
    }
    private var appLockSummary: String? { state.appLock.map { copy($0.enabled ? "settings.appLock.on" : "settings.appLock.off") } }
    /// The App lock page (Settings > Privacy). Off by default. Unlock is by account code only: the biometric row
    /// stays disabled until the core offers presence unlock.
    @ViewBuilder private var appLockContent: some View {
        if !state.accountOpen {
            KitTipBar(copy("settings.appLock.noAccount"), icon: "info", tag: "settings-app-lock-no-account")
        } else if let record = state.appLock {
            // The clock ticks once a second so the wait countdown and the weakening controls follow the monotonic deadline.
            TimelineView(.periodic(from: .now, by: 1)) { _ in appLockControls(record, now: ContinuousClock.now) }
        } else {
            RFLoadingView().frame(maxWidth: .infinity).padding(.vertical, theme.gap)
        }
    }
    /// Weakening (turning off, or a longer timeout) waits for the account-code wait to end and is never offered when
    /// the code is used up. Strengthening stays enabled: it needs no code.
    @ViewBuilder private func appLockControls(_ record: AppLockRecord, now: ContinuousClock.Instant) -> some View {
        let waiting = state.codeRetryDeadline.map { now < $0 } ?? false
        let weakeningBlocked = waiting || record.codeAttemptsExhausted
        let controlsDisabled = state.busy || state.unknownMutation || record.state == .unavailable
        if record.state == .unavailable {
            KitTipBar(copy("settings.appLock.unavailable"), icon: "circle-alert", tag: "settings-app-lock-unavailable")
        }
        if record.codeAttemptsExhausted {
            KitSecurityWarning(copy("settings.appLock.title"), body: copy("settings.appLock.code.exhausted"), tone: .danger, icon: "shield-alert")
            KitButton(copy("settings.appLock.code.restore"), action: { onAction(.open(.recoverAccount)) }, kind: .primary, enabled: !state.busy, tag: "settings-app-lock-restore")
        } else if let deadline = state.codeRetryDeadline, now < deadline {
            KitTipBar(FeatureSettingsStrings.format("settings.appLock.code.wait", Self.countdown(deadline - now), locale: locale), icon: "clock-3")
        }
        KitSectionCard(footer: copy("settings.appLock.explanation")) {
            switchRow(
                title: copy("settings.appLock.toggle"),
                subtitle: nil,
                checked: record.enabled,
                enabled: !(controlsDisabled || (record.enabled && weakeningBlocked)),
                tag: "settings-app-lock-toggle",
                onToggle: { onAction(.configureAppLock(enabled: $0, timeoutMilliseconds: record.timeoutMilliseconds)) }
            )
        }
        if record.enabled {
            KitSectionCard(copy("settings.appLock.timeout")) {
                ForEach(AppLockTimeout.allCases) { timeout in
                    KitRow(
                        appLockTimeoutLabel(timeout),
                        action: { onAction(.configureAppLock(enabled: true, timeoutMilliseconds: timeout.rawValue)) },
                        trailing: record.timeoutMilliseconds == timeout.rawValue ? .check : .none,
                        enabled: !controlsDisabled,
                        tag: "settings-app-lock-timeout-\(timeout.rawValue)"
                    )
                }
            }
        }
        // The one manual lock (one lock concept): it engages the app lock, so it works only while the app lock is on and
        // says why when it is off.
        group(copy("settings.appLock.lockNow.section"), [
            KitRow(copy("settings.appLock.lockNow"), action: { onAction(.lock) }, icon: "lock",
                   value: copy(record.enabled ? "settings.appLock.lockNow.detail" : "settings.appLock.lockNow.off"), trailing: .none,
                   enabled: record.enabled && !controlsDisabled, tag: "settings-app-lock-lock-now"),
        ])
        group(copy("settings.appLock.biometric.section"), [
            KitRow(copy("settings.appLock.biometric"), icon: "scan-face", value: copy("settings.appLock.biometric.detail"), trailing: .none, enabled: false, tag: "settings-app-lock-biometric"),
        ])
    }
    private func switchRow(title: String, subtitle: String?, checked: Bool, enabled: Bool, tag: String, onToggle: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: theme.gap) {
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                Text(title).rfFont(.size(theme.size_mobile_body)).foregroundStyle(theme.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            KitSwitch(checked: checked, onChecked: onToggle, enabled: enabled, label: title, tag: tag)
        }
        .padding(.horizontal, KitMetrics.gutter)
        .padding(.vertical, KitMetrics.summaryGap)
        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
    }
    /// The remaining wait as `m:ss`, rounded up so the last second still shows.
    private static func countdown(_ remaining: Duration) -> String {
        let seconds = max(0, Int((remaining / .seconds(1)).rounded(.up)))
        return "\(seconds / 60):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)"
    }
    private func appLockTimeoutLabel(_ timeout: AppLockTimeout) -> String {
        switch timeout {
        case .immediately: copy("settings.appLock.timeout.immediately")
        case .oneMinute: copy("settings.appLock.timeout.oneMinute")
        case .fiveMinutes: copy("settings.appLock.timeout.fiveMinutes")
        case .fifteenMinutes: copy("settings.appLock.timeout.fifteenMinutes")
        case .oneHour: copy("settings.appLock.timeout.oneHour")
        }
    }
    private var profileHeroSubtitle: String {
        let handle = state.username?.name.flatMap { $0.isEmpty ? nil : "@" + $0 }
        let nodeOrigin = (state.snapshot.nodes.first(where: \.isDefault) ?? state.snapshot.nodes.first)?.origin
        if let handle, let nodeOrigin, !nodeOrigin.isEmpty { return "\(handle) · \(nodeOrigin)" }
        if let handle { return handle }
        if let nodeOrigin, !nodeOrigin.isEmpty { return nodeOrigin }
        return copy(state.snapshot.networking == .live ? "settings.account.networkLive" : "settings.account.networkUnconfirmed")
    }
    private func indexRow(_ route: AppRoute, icon: String, detail: String) -> KitRow {
        KitRow(label(route), action: { onAction(.open(route)) }, icon: icon, value: copy(detail), tag: "settings-" + String(describing: route))
    }
    /// A titled card of rows (board MOB-G02): delegates to shared `KitSectionCard`.
    private func group(_ title: String, _ rows: [KitRow]) -> some View {
        KitSectionCard(title) {
            ForEach(rows.indices, id: \.self) { index in
                rows[index]
            }
        }
    }
    /// Resolves the visible label for a device row: prefers its real private label from `device.list`,
    /// falling back to "This device" / "Other device" only when unset or blank.
    public static func deviceLabel(_ device: DeviceRecord, locale: Locale) -> String {
        if let label = device.cleanLabel {
            let cleaned = RFUntrustedText.clean(label)
            if !cleaned.isEmpty { return cleaned }
        }
        return FeatureSettingsStrings.text(device.isLocal ? "settings.devices.thisDevice" : "settings.devices.otherDevice", locale: locale)
    }
    /// Secondary badge on My Devices rows so a labeled local device still marks itself as "This device".
    public static func deviceSubtitle(_ device: DeviceRecord, locale: Locale) -> String? {
        guard device.isLocal, let label = device.cleanLabel, !RFUntrustedText.clean(label).isEmpty else { return nil }
        return FeatureSettingsStrings.text("settings.devices.thisDevice", locale: locale)
    }
    private func deviceLabel(_ device: DeviceRecord) -> String { Self.deviceLabel(device, locale: locale) }
    private func deviceSubtitle(_ device: DeviceRecord) -> String? { Self.deviceSubtitle(device, locale: locale) }
    /// Copies a value to the pasteboard of this device only (no handoff to other devices).
    @ViewBuilder private func copyButton(_ value: String, tag: String) -> some View {
        #if canImport(UIKit)
        KitButton(copy(copiedTag == tag ? "settings.details.copied" : "settings.details.copy"), action: {
            UIPasteboard.general.setItems([[UTType.plainText.identifier: value]], options: [.localOnly: true])
            copiedTag = tag
            copyFeedbackTrigger &+= 1
            copyResetTask?.cancel()
            copyResetTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if copiedTag == tag { copiedTag = nil }
            }
        }, kind: .secondary, tag: tag)
        #endif
    }
    /// The node row subtitle: the key-changed state outranks the default-node line, since such a node cannot be used until its operator key is entered.
    private func nodeSubtitle(_ node: NodeRecord) -> String {
        if node.keyChanged { return copy("settings.nodes.keyChanged.row") }
        return node.isDefault ? copy("settings.nodes.default") : ""
    }
    /// The one-line reason under a disabled "Use as default", or nil when the button works (or the node is already the default).
    static func useAsDefaultReason(_ node: NodeRecord) -> String? {
        if node.keyChanged { return "settings.nodes.useAsDefault.keyChanged" }
        if !node.enabled { return "settings.nodes.useAsDefault.disabled" }
        return nil
    }
    private func row(id: String, title: String, subtitle: String, route: AppRoute) -> some View {
        KitRow(title, action: { onAction(.open(route)) }, value: subtitle.isEmpty ? nil : subtitle, tag: id)
    }
    private func label(_ route: AppRoute) -> String { switch route { case .account: FeatureSettingsStrings.text("settings.account.title", locale: locale); case .myCard: FeatureSettingsStrings.text("settings.account.myCard", locale: locale); case .devices: FeatureSettingsStrings.text("settings.devices.title", locale: locale); case .nodes: FeatureSettingsStrings.text("settings.nodes.title", locale: locale); case .appearance: FeatureSettingsStrings.text("settings.appearance.title", locale: locale); case .privacy: FeatureSettingsStrings.text("settings.privacy.title", locale: locale); case .appLock: FeatureSettingsStrings.text("settings.appLock.title", locale: locale); case .backup: FeatureSettingsStrings.text("settings.backup.title", locale: locale); case .systemPermissions: FeatureSettingsStrings.text("settings.systemPermissions", locale: locale); case .delivery: FeatureSettingsStrings.text("settings.delivery", locale: locale); case .permissions: FeatureSettingsStrings.text("settings.connectedServices.title", locale: locale); default: FeatureSettingsStrings.text("settings.about.title", locale: locale) } }
}

private struct SettingsAvatarChangeLabel: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        HStack(spacing: 6) {
            KitIcon(name: "camera", size: KitMetrics.glyph16, tint: theme.text)
            Text(FeatureSettingsStrings.text("settings.avatar.change", locale: locale)).rfFont(.caption, weight: .medium).foregroundStyle(theme.text)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_button))
        .overlay { RoundedRectangle(cornerRadius: theme.radius_button).strokeBorder(theme.line, lineWidth: KitMetrics.hairline) }
    }
}

#if os(iOS)
/// System share sheet for a sanitized temporary diagnostic bundle JSON file.
private struct DiagnosticShareSheet: UIViewControllerRepresentable {
    let file: URL
    let onFinish: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#else
private struct DiagnosticShareSheet: View {
    let file: URL
    let onFinish: () -> Void
    var body: some View { ShareLink(item: file).onDisappear(perform: onFinish) }
}
#endif
