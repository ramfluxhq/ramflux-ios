// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
#if os(iOS)
import UIKit
#endif
import AppData
import RFDesign
import RFLocalization

/// Onboarding and unlock, drawn to boards MOB-S01 (splash), S02 (get started, 2026-11-16 revision), S18
/// (welcome), N01 (create account), A01 (continue with an existing identity), A02 (unlock an existing
/// account) and A07 (device unlock information). Steps without a board (node address and identity, the
/// recovery phrase, the six-digit code, recovery, completion) use the same page frame from the Kit.
public struct OnboardingScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var detailsOpen = false
    @State private var operatorKeyOpen = false
    /// Bumped when the typed operator key turns into a match and when Return is pressed in the operator-key field: the trust
    /// actions are scrolled into view once per bump. Reset on every stage change, so a request never reaches another page.
    @State private var trustActionsRequest = 0
    public let securePresentation: AnyView?
    public let secureSlot: SecureRecoverySlot?
    public let state: OnboardingState
    public let onAction: (OnboardingAction) -> Void
    public let canDismiss: Bool
    public init(state: OnboardingState, onAction: @escaping (OnboardingAction) -> Void, securePresentation: AnyView? = nil, secureSlot: SecureRecoverySlot? = nil, canDismiss: Bool = false) { self.state = state; self.onAction = onAction; self.securePresentation = securePresentation; self.secureSlot = secureSlot; self.canDismiss = canDismiss }
    public var body: some View {
        Group {
            if state.showingUnlockInfo { unlockInfo }
            else {
                switch state.stage {
                case .launch: splash
                case .connection: getStarted
                case .welcome: welcome
                case .start: existingIdentity
                case .create: createAccount
                case .localUnlock where state.unlockingSavedAccount: unlockExisting
                default: page(title: state.stage.title(locale: locale)) { content } footer: { footer }
                }
            }
        }
        .rfFont(.body)
        .foregroundStyle(theme.text)
        .tint(theme.primary)
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(state.stage.board)
        .confirmationDialog(
            copy("onboarding.confirmPhrase.discardTitle"),
            isPresented: Binding(get: { state.confirmingDiscardCeremony }, set: { if !$0 { onAction(.confirmDiscardCeremony(false)) } }),
            titleVisibility: .visible
        ) {
            Button(copy("onboarding.confirmPhrase.discardConfirm"), role: .destructive) {
                onAction(.confirmDiscardCeremony(true))
            }
            .accessibilityIdentifier("onboarding-discard-ceremony-confirm")
            Button(copy("onboarding.confirmPhrase.discardKeep"), role: .cancel) {
                onAction(.confirmDiscardCeremony(false))
            }
            .accessibilityIdentifier("onboarding-discard-ceremony-keep")
        } message: {
            Text(copy("onboarding.confirmPhrase.discardBody"))
        }
        #if os(iOS)
        // Steps with a Kit header carry their own back control; the system one would be a second.
        .navigationBarBackButtonHidden(Self.drawsOwnBack(state, canDismiss: canDismiss))
        #endif
    }

    /// Whether the current step draws a Kit page header with a back control (every step but the
    /// splash, get started and welcome boards, unless an existing account allows cancelling back).
    static func drawsOwnBack(_ state: OnboardingState, canDismiss: Bool = false) -> Bool {
        state.showingUnlockInfo || (canDismiss && [.connection, .welcome].contains(state.stage)) || ![.launch, .connection, .welcome].contains(state.stage)
    }

    // MARK: Board pages

    /// MOB-S01: the app mark, the wordmark, the signature and the starting status, above the centre.
    private var splash: some View {
        VStack(spacing: OnboardingMetrics.splashGap) {
            BrandMark(letter: copy("onboarding.brand.letter"))
            BrandWordmark(text: copy("common.appName"), size: OnboardingMetrics.splashWordmark)
            BrandSignature().frame(width: OnboardingMetrics.signatureWidth * 0.75, alignment: .leading)
            HStack(spacing: KitMetrics.headerGap) {
                KitSpinner(size: KitMetrics.iconInfo, tint: theme.secondary, tag: "s01-spinner")
                Text(copy("onboarding.s01.starting")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.bottom, OnboardingMetrics.splashLift)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg.ignoresSafeArea())
    }

    /// MOB-S02: the brand, the purpose, the selected node and "change node", then Continue.
    private var getStarted: some View {
        start(top: OnboardingMetrics.startTop, signature: 30, purpose: copy("onboarding.s02.purpose")) {
            selectedNodeCard
            KitRow(copy("onboarding.s02.changeNode"), action: { onAction(.customNode) }, icon: "network", value: copy("onboarding.s02.changeNode.detail"), enabled: !state.busy, tag: "s02-change-node")
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_card))
                .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
        } footer: {
            KitButton(copy("onboarding.complete.continue"), action: { onAction(.getStarted) }, enabled: !state.busy, tag: "s02-continue")
        }
    }

    /// MOB-S18: the brand and the three account choices; restoring a backup and recovery deletion stay one tap away.
    private var welcome: some View {
        start(top: OnboardingMetrics.welcomeTop, signature: 40, purpose: copy("onboarding.welcome.primaryDevice"), footerBottom: OnboardingMetrics.welcomeFooterBottom) {
            // Not on the board, which has no backup entry; kept in the board's empty middle so the choices stay in place.
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                KitButton(copy("onboarding.welcome.restoreBackup"), action: { onAction(.restoreBackup) }, kind: .text, size: .compact, enabled: !state.busy, tag: "s18-restore-backup")
                KitButton(copy("onboarding.welcome.deleteWithRecovery"), action: { onAction(.deleteAccountWithRecovery) }, kind: .text, size: .compact, enabled: !state.busy, tag: "s18-delete-recovery")
            }
        } footer: {
            VStack(spacing: KitMetrics.headerGap) {
                KitButton(copy("onboarding.create.title"), action: { onAction(.create) }, enabled: !state.busy, tag: "s18-create")
                KitButton(copy("onboarding.link.title"), action: { onAction(.link) }, kind: .secondary, enabled: !state.busy, tag: "s18-link")
                KitButton(copy("onboarding.s18.existing"), action: { onAction(.existingAccount) }, kind: .secondary, enabled: !state.busy, tag: "s18-existing")
                KitButton(copy("onboarding.s18.recover"), action: { onAction(.recover) }, kind: .text, enabled: !state.busy, tag: "s18-recover")
                legalLinksRow
            }
        }
    }

    /// MOB-A01: node and account are confirmed separately; unlock an account stored on this phone.
    private var existingIdentity: some View {
        page(title: copy("onboarding.a01.header"), heading: copy("onboarding.a01.heading")) {
            card {
                VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                    Text(copy("onboarding.n01.node.selected")).rfFont(.size(theme.size_mobile_body))
                    if let node = selectedNode { Text(untrusted: node.origin).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary).lineLimit(2) }
                    else { noNodeLine }
                }
                .padding(.horizontal, KitMetrics.gutter).padding(.vertical, KitMetrics.headerGap)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kitHairlineDivider(theme.line)
                KitRow(copy("onboarding.s02.changeNode"), action: { onAction(.customNode) }, icon: "network", value: copy("onboarding.a01.changeNode.detail"), enabled: !state.busy, tag: "a01-change-node")
            }
            infoLine(copy("onboarding.a01.local"), info: { onAction(.unlockInfo(true)) }, tag: "a01-info")
            Text(copy("onboarding.a01.noAccount")).rfFont(.size(theme.size_meta)).foregroundStyle(theme.secondary)
        } footer: {
            KitButton(copy("onboarding.welcome.unlockSaved"), action: { onAction(.unlockExisting) }, enabled: !state.busy, tag: "a01-unlock")
        }
    }

    /// MOB-A02: unlock an account stored on this phone with its six-digit code, on this phone only.
    private var unlockExisting: some View {
        page(title: copy("onboarding.welcome.unlockSaved"), heading: nil) {
            if let name = state.knownAccountName {
                VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                    Text(copy("onboarding.a02.knownAccount")).rfFont(.size(theme.size_meta)).foregroundStyle(theme.secondary)
                    Text(untrusted: name).rfFont(.size(theme.size_mobile_body), weight: .semibold).foregroundStyle(theme.text).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("a02-known-account")
            } else {
                KitTextField(value: Binding(get: { state.recoveryAccount }, set: { onAction(.recoveryAccountChanged($0)) }), label: copy("onboarding.localUnlock.accountID"), enabled: !state.busy, tag: "a02-account")
            }
            infoLine(copy("onboarding.a02.localOnly"), info: { onAction(.unlockInfo(true)) }, tag: "a02-info")
            if state.hasBiometricUnlockForSavedAccount {
                let titleKey = state.biometricKind == .touchID ? "onboarding.biometric.unlockTouchID" : "onboarding.biometric.unlockFaceID"
                KitButton(copy(titleKey), action: { onAction(.unlockSavedWithBiometrics(prompt: copy("onboarding.biometric.unlockPrompt"))) }, kind: .primary, enabled: !state.busy && !state.confirmationConsumed, tag: "a02-biometric-unlock")
            }
            VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                #if os(iOS)
                SecureOnboardingForm(steps: unlockSteps, accountCode: .existing, enabled: !state.busy && !state.confirmationConsumed) { onAction(.submit($0)) }
                #else
                Text(copy("common.secureInput.hostRequired"))
                #endif
            }
            .padding(KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_card))
            if state.failure == .accountCode(.attemptsExhausted) || state.failure == .accountCode(.deviceUnlockUnavailable) {
                KitButton(copy("onboarding.stage.recover"), action: { onAction(.recover) }, kind: .secondary, enabled: !state.busy, tag: "a02-recover")
            }
            // The SDK refused this account for a reason other than the code: offer to remove it from this phone.
            if state.confirmingForget {
                Text(copy("onboarding.a02.forget.fact")).rfFont(.size(theme.size_body)).foregroundStyle(theme.text)
                KitButton(copy("onboarding.a02.forget.confirm"), action: { onAction(.confirmForget(true)) }, kind: .destructive, enabled: !state.busy, tag: "a02-forget-confirm")
                KitButton(copy("onboarding.a02.forget.keep"), action: { onAction(.confirmForget(false)) }, kind: .text, enabled: !state.busy, tag: "a02-forget-keep")
            } else if state.knownAccountName != nil, let failure = state.failure, !failure.isAccountCodeEntry {
                KitButton(copy("onboarding.a02.forget"), action: { onAction(.forgetKnownAccount) }, kind: .secondary, enabled: !state.busy, tag: "a02-forget")
            }
        } footer: {
            KitButton(copy("onboarding.a02.info"), action: { onAction(.unlockInfo(true)) }, kind: .secondary, enabled: !state.busy, tag: "a02-unlock-info")
        }
    }

    /// MOB-A07: how unlocking works on this phone (the six-digit account code).
    private var unlockInfo: some View {
        page(title: copy("onboarding.a07.header"), heading: nil, back: { onAction(.unlockInfo(false)) }) {
            Text(copy("onboarding.a07.intro")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
            card {
                infoRow("lock-keyhole", "onboarding.a07.code", "onboarding.a07.code.detail")
                infoRow("smartphone", "onboarding.a07.local", "onboarding.a07.local.detail")
                infoRow("history", "onboarding.a07.forgot", "onboarding.a07.forgot.detail")
            }
        } footer: {
            KitButton(copy("onboarding.a07.unlock"), action: { onAction(.unlockExisting) }, enabled: !state.busy, tag: "a07-unlock")
        }
    }

    /// MOB-N01: the display name, the selected node, Terms & Community Safety acceptance, and the one-time phrase notice.
    private var createAccount: some View {
        let ready = !state.busy && state.termsAccepted && !state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedNode?.canCreateAccount == true
        return page(title: copy("onboarding.n01.header"), heading: nil, contentTop: OnboardingMetrics.sectionGap, spacing: theme.gap, footerBottom: OnboardingMetrics.createFooterBottom) {
            KitTextField(
                value: Binding(get: { state.name }, set: { onAction(.nameChanged($0)) }),
                label: copy("onboarding.n01.name"),
                note: copy("onboarding.n01.name.note"),
                enabled: !state.busy,
                tag: "n01-name"
            )
            Text(copy("onboarding.n01.node")).rfFont(.size(theme.size_secondary), weight: .semibold).foregroundStyle(theme.secondary)
            nodeCard
            KitTipBar(copy("onboarding.n01.phrase"), icon: "pencil-line", tag: "n01-phrase")
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    Button {
                        if !state.busy { onAction(.setTermsAccepted(!state.termsAccepted)) }
                    } label: {
                        HStack(alignment: .top, spacing: theme.gap) {
                            KitCheckbox(checked: state.termsAccepted, onChecked: { onAction(.setTermsAccepted($0)) }, enabled: !state.busy, label: copy("onboarding.terms.accept"))
                            Text(copy("onboarding.terms.accept"))
                                .rfFont(.size(theme.size_secondary))
                                .foregroundStyle(theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: KitMetrics.hit, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.busy)
                    .accessibilityIdentifier("n01-terms-accept")
                    legalLinksRow
                }
                .padding(KitMetrics.gutter)
            }
        } footer: {
            KitButton(copy("onboarding.n01.create"), action: { onAction(.beginCreation) }, enabled: ready, tag: "n01-create")
        }
    }

    private var legalLinksRow: some View {
        HStack(spacing: theme.gap) {
            if let termsURL = URL(string: "https://ramflux.org/terms.html") {
                Link(destination: termsURL) {
                    Text(copy("onboarding.terms.link"))
                        .rfFont(.caption, weight: .medium)
                        .foregroundStyle(theme.primary)
                        .underline()
                }
                .accessibilityIdentifier("onboarding-terms-link")
            }
            if let privacyURL = URL(string: "https://ramflux.org/privacy.html") {
                Link(destination: privacyURL) {
                    Text(copy("onboarding.privacy.link"))
                        .rfFont(.caption, weight: .medium)
                        .foregroundStyle(theme.primary)
                        .underline()
                }
                .accessibilityIdentifier("onboarding-privacy-link")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Frames

    /// The start boards (S02, S18): wordmark, signature, headline and purpose on the light page. At
    /// accessibility text sizes the actions scroll with the content instead of covering it.
    private func start(top: CGFloat, signature: CGFloat, purpose: String, footerBottom: CGFloat = OnboardingMetrics.footerBottom,
                       @ViewBuilder content: () -> some View, @ViewBuilder footer: () -> some View) -> some View {
        VStack(spacing: 0) {
            if canDismiss {
                KitPageHeader("", onBack: { onAction(.cancel) }, actionLabel: copy("onboarding.link.cancel"), onAction: { onAction(.cancel) }, tag: "onboarding-exit-header")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: OnboardingMetrics.sectionGap) {
                    BrandWordmark(text: copy("common.appName"), size: OnboardingMetrics.wordmark)
                    BrandSignature(height: signature)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(copy("onboarding.welcome.headline.first"))
                        Text(copy("onboarding.welcome.headline.second"))
                    }
                    .rfFont(.size(theme.size_title), weight: .semibold).fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    Text(purpose).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
                    content()
                    status
                    if typeSize.isAccessibilitySize { footer() }
                }
                .padding(.horizontal, KitMetrics.gutter).padding(.top, top).padding(.bottom, KitMetrics.gutter)
                .frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity)
            }
            if !typeSize.isAccessibilitySize { footer().padding(.horizontal, KitMetrics.gutter).padding(.bottom, footerBottom).frame(maxWidth: theme.column_max) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg.ignoresSafeArea())
    }

    /// A page with the Kit header (back cancels setup unless `back` is given), an optional heading, the
    /// content, and actions pinned above the home indicator (A01, A02, A07, N01 and the steps without a board);
    /// at accessibility text sizes the actions scroll with the content.
    private func page(title: String, heading: String? = nil, contentTop: CGFloat = OnboardingMetrics.contentTop, spacing: CGFloat = KitMetrics.headerGap,
                      footerBottom: CGFloat = OnboardingMetrics.footerBottom, back: (() -> Void)? = nil,
                      @ViewBuilder _ content: () -> some View, @ViewBuilder footer: () -> some View) -> some View {
        // Built once here: the scroll reader below takes an escaping closure.
        let pageContent = content(), pageFooter = footer()
        let pinned = Self.pinsFooter(state.stage, accessibilitySize: typeSize.isAccessibilitySize)
        return VStack(spacing: 0) {
            // "Account is ready" has no back: the account exists, and going back into the code or word steps means nothing.
            KitPageHeader(title, onBack: state.stage == .complete ? nil : back ?? {
                switch state.stage {
                case .confirmPhrase: onAction(.backFromConfirmPhrase)
                case .address, .defaultNode: onAction(.backFromCustomNode)
                default: onAction(.cancel)
                }
            }, tag: "onboarding-header")
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: spacing) {
                        if let heading { Text(heading).rfFont(.page, weight: .semibold).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true) }
                        pageContent
                        status
                        if !pinned { pageFooter.id(Self.actionsAnchor) }
                    }
                    .padding(.horizontal, KitMetrics.gutter).padding(.top, contentTop).padding(.bottom, KitMetrics.gutter)
                    .frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity)
                }
                // The form scrolls with the keyboard: the helper line and the button stay reachable.
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.always, axes: .vertical)
                #if os(iOS)
                // The scroll area ends above the pinned actions and the keyboard (the safe area), so the operator-key field is
                // scrolled into that area whenever the keyboard comes up or the field appears: it is never under the buttons.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in revealOperatorKey(proxy) }
                #endif
                .onChange(of: operatorKeyOpen) { _, open in if open { revealOperatorKey(proxy) } }
                .onChange(of: detailsOpen) { _, open in if open { revealOperatorKey(proxy) } }
                // At accessibility text sizes the trust actions scroll with the content, below the operator-key field: when the
                // typed key turns into a match (not on every later keystroke) and when Return is pressed, they are scrolled above
                // the keyboard. The stage is part of the task's id, so leaving the step cancels a scroll still pending.
                .onChange(of: state.canReviewFingerprint) { _, matches in if matches { trustActionsRequest += 1 } }
                .onChange(of: state.stage) { _, _ in trustActionsRequest = 0 }
                .task(id: "\(state.stage)-\(trustActionsRequest)") {
                    if trustActionsRequest > 0 { await revealTrustActions(proxy, pinned: pinned) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if pinned { pageFooter.padding(.horizontal, KitMetrics.gutter).padding(.bottom, footerBottom).frame(maxWidth: theme.column_max) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.nav.ignoresSafeArea())
    }
    /// Whether the page's actions are pinned under the scroll area (they then rise with the keyboard) rather than scrolled with
    /// the content. At accessibility text sizes they scroll, except on the node address step: its field brings up the keyboard,
    /// and its primary action must stay above the keyboard at every text size.
    static func pinsFooter(_ stage: OnboardingStage, accessibilitySize: Bool) -> Bool {
        !accessibilitySize || stage == .address || stage == .defaultNode
    }
    /// The scroll anchor of the operator-key field on the trust step.
    static let operatorKeyAnchor = "onboarding-operator-key-anchor"
    /// The scroll anchor of the page's actions when they scroll with the content.
    static let actionsAnchor = "onboarding-actions-anchor"
    /// Scrolls the unpinned trust actions to the bottom of the visible area (above the keyboard). The match lands on the last
    /// typed character, while the text field still keeps its caret in view; that scroll can come after the first one and undo
    /// it, so the scroll is repeated while the field settles (seen at the largest text size on the simulator).
    private func revealTrustActions(_ proxy: ScrollViewProxy, pinned: Bool) async {
        guard state.stage == .identity, !pinned else { return }
        for pause in [0, 250, 600] {
            try? await Task.sleep(for: .milliseconds(pause))
            if Task.isCancelled { return }
            proxy.scrollTo(Self.actionsAnchor, anchor: .bottom)
        }
    }
    /// The trust step needs the operator-key field (the key-changed variant, or the field opened under Details): it is scrolled
    /// to the bottom of the visible area, after the layout that inserts it.
    private func revealOperatorKey(_ proxy: ScrollViewProxy) {
        guard state.stage == .identity, state.candidateKeyChanged || (detailsOpen && operatorKeyOpen && !state.candidateAlreadyTrusted) else { return }
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(Self.operatorKeyAnchor, anchor: .bottom) } }
    }
    @ViewBuilder private var status: some View {
        if state.busy {
            if state.confirmingAccountKey {
                HStack(spacing: KitMetrics.headerGap) {
                    ProgressView()
                    Text(copy("onboarding.localUnlock.encryptingKey"))
                        .rfFont(.size(theme.size_body), weight: .medium)
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(KitMetrics.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding-encrypting-key")
            } else {
                ProgressView(copy("onboarding.busy"))
            }
        }
        if let failure = state.failure {
            // The recovery stage shows a refusal as a status line under the phrase form, not as a headed block (it is drawn there
            // already when the form is on screen).
            if state.stage != .recover { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
            else if state.metadata == nil { recoveryRefusal(failure.message(locale: locale)) }
        }
    }
    /// A recovery refusal: one status line in the error colour with a leading icon and no heading, announced as an error.
    private func recoveryRefusal(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KitMetrics.headerGap) {
            KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: theme.danger).accessibilityHidden(true)
            Text(message).rfFont(.size(theme.size_body)).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
        .accessibilityIdentifier("onboarding-recover-failure")
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0) { rows() }
            .frame(maxWidth: .infinity)
            .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
            .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
    }
    /// A section line with an information button (A01, A02).
    private func infoLine(_ title: String, info: @escaping () -> Void, tag: String) -> some View {
        HStack(spacing: 0) {
            Text(title).rfFont(.size(theme.size_body), weight: .semibold).frame(maxWidth: .infinity, alignment: .leading)
            KitInfoButton(label: copy("onboarding.a02.info"), tag: tag, action: info)
        }
        .frame(minHeight: OnboardingMetrics.infoLine)
    }
    /// An information row of A07: icon tile, title and detail, 76 pt high, not a control.
    private func infoRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: KitMetrics.rowGap) {
            KitIconTile(icon: icon)
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                Text(copy(title)).rfFont(.size(theme.size_mobile_body))
                Text(copy(detail)).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, KitMetrics.gutter).padding(.vertical, OnboardingMetrics.infoRowPad)
        .frame(maxWidth: .infinity, minHeight: OnboardingMetrics.infoRow)
        .kitHairlineDivider(theme.line)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("a07-" + icon)
    }
    /// True only for a built-in official node (`builtin` pin or matching `builtin-nodes.json`), never a custom node even when set as default.
    public static func isOfficialNode(_ node: NodeRecord, builtinNodes: [BuiltinNode] = BuiltinNodes.bundled) -> Bool {
        node.pinSource == "builtin" || builtinNodes.contains { $0.address == node.origin }
    }
    private func isOfficialNode(_ node: NodeRecord) -> Bool { Self.isOfficialNode(node, builtinNodes: state.builtinNodes) }

    /// The selected node on S02: the official node or the confirmed origin, with its check mark.
    @ViewBuilder private var selectedNodeCard: some View {
        HStack(spacing: KitMetrics.rowGap) {
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                if let node = selectedNode {
                    let official = isOfficialNode(node)
                    if official { Text(copy("onboarding.s02.official")).rfFont(.size(theme.size_mobile_body), weight: .semibold) }
                    else { Text(untrusted: node.origin).rfFont(.size(theme.size_mobile_body), weight: .semibold).lineLimit(2) }
                    Text(copy(official && node.isDefault ? "onboarding.s02.official.detail" : "onboarding.n01.node.selected")).rfFont(.size(theme.size_secondary)).foregroundStyle(theme.secondary)
                } else {
                    noNodeLine
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selectedNode != nil { KitIcon(name: "circle-check", size: KitMetrics.iconAction, tint: theme.text) }
        }
        .padding(.horizontal, KitMetrics.gutter)
        .frame(maxWidth: .infinity, minHeight: OnboardingMetrics.selectedCard)
        .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
        .overlay { RoundedRectangle(cornerRadius: theme.radius_card).strokeBorder(theme.text, lineWidth: KitMetrics.stroke) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("s02-node")
    }
    /// Nothing is said about a missing node until the list has been read; then a confirmed node is asked for.
    @ViewBuilder private var noNodeLine: some View {
        if state.nodesLoaded { Text(copy("onboarding.node.noneConfirmed")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary) }
        else { ProgressView().controlSize(.small) }
    }
    private var selectedNode: NodeRecord? { state.nodes.first { $0.id == state.selectedNodeID } }
    private var recoveryDeleteNodeLabel: String? {
        let targetID = state.recoveryDeleteNodeID ?? state.selectedNodeID
        if let saved = state.nodes.first(where: { $0.id == targetID }) ?? state.nodes.first(where: \.isDefault) ?? state.nodes.first {
            return saved.origin
        }
        return state.builtinNodes.first(where: { $0.id == targetID })?.address ?? state.builtinNodes.first?.address
    }

    /// Pre-auth `account.delete_with_recovery` step for users who lost their primary phone.
    @ViewBuilder private var deleteWithRecoveryContent: some View {
        if state.recoveryDeleteDone {
            VStack(spacing: theme.gap) {
                KitStatusHero(icon: "circle-check")
                Text(copy("onboarding.deleteRecovery.doneTitle")).rfFont(.page, weight: .semibold)
                Text(copy("onboarding.deleteRecovery.doneBody"))
                    .rfFont(.size(theme.size_body))
                    .foregroundStyle(theme.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, theme.gap)
            .accessibilityIdentifier("onboarding-delete-recovery-completed")
        } else {
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    Text(copy("onboarding.deleteRecovery.heading")).rfFont(.body, weight: .semibold).foregroundStyle(theme.danger)
                    Text(copy("onboarding.deleteRecovery.body"))
                        .rfFont(.size(theme.size_secondary))
                        .foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(KitMetrics.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !state.nodes.isEmpty {
                card {
                    ForEach(state.nodes) { node in
                        KitRow(
                            RFUntrustedText.clean(node.origin),
                            action: { onAction(.recoveryDeleteNodeSelected(node.id)) },
                            icon: "server",
                            trailing: (state.recoveryDeleteNodeID ?? state.selectedNodeID) == node.id ? .check : .none,
                            enabled: !state.busy,
                            tag: "onboarding-delete-recovery-node-" + node.id
                        )
                    }
                }
            } else if let origin = recoveryDeleteNodeLabel {
                card {
                    VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                        Text(copy("onboarding.n01.node")).rfFont(.size(theme.size_meta)).foregroundStyle(theme.secondary)
                        Text(untrusted: origin).rfFont(.size(theme.size_mobile_body), weight: .semibold)
                    }
                    .padding(KitMetrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    Text(copy("onboarding.deleteRecovery.phraseNote"))
                        .rfFont(.size(theme.size_secondary))
                        .foregroundStyle(theme.secondary)
                    #if os(iOS)
                    RFSecureEntryForm(
                        fields: [RFSecureEntryField(id: "phrase", label: copy("onboarding.recover.phrase"))],
                        submitLabel: copy("onboarding.deleteRecovery.confirm"),
                        enabled: !state.busy
                    ) {
                        onAction(.submitRecoveryDelete(SensitiveSubmission(values: $0)))
                    }
                    #else
                    Text(copy("common.secureInput.hostRequired"))
                    #endif
                }
                .padding(KitMetrics.gutter)
            }
        }
    }
    @ViewBuilder private var nodeCard: some View {
        if let node = selectedNode, node.canCreateAccount {
            Button { onAction(.customNode) } label: {
                HStack(spacing: KitMetrics.rowGap) {
                    KitIconTile(icon: "server")
                    VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                        Text(isOfficialNode(node) ? copy("onboarding.n01.node.official") : node.origin)
                            .rfFont(.size(theme.size_mobile_body))
                            .foregroundStyle(theme.text)
                            .lineLimit(3)
                        Text(copy("onboarding.n01.node.selected"))
                            .rfFont(.size(theme.size_secondary))
                            .foregroundStyle(theme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, KitMetrics.gutter)
                // The row height is a minimum: at the largest text sizes the address and its line grow the card instead of spilling over the note.
                .padding(.vertical, KitMetrics.summaryGap)
                .frame(maxWidth: .infinity)
                .frame(minHeight: KitMetrics.row)
                .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.busy)
            .accessibilityIdentifier("n01-node")
        } else {
            nodeChoices
        }
    }
    private func copy(_ key: String) -> String { FeatureOnboardingStrings.text(key, locale: locale) }

    // MARK: Steps without a board

    @ViewBuilder private var content: some View {
        switch state.stage {
        case .welcome, .launch, .start, .connection, .create:
            EmptyView()
        case .address, .defaultNode:
            savedNodeChoices
            builtinChoices
            Text(copy("onboarding.address.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
            KitTextField(value: Binding(get: { state.address }, set: { onAction(.addressChanged($0)) }), label: copy("onboarding.address.field"), note: copy("onboarding.address.example"), enabled: !state.busy, tag: "onboarding-address")
                .rfAddressInput()
                // Return checks the address, like the pinned button.
                .submitLabel(.continue)
                .onSubmit { if !state.busy { onAction(.checkAddress) } }
        case .normalizedAddress, .checkingAddress:
            if let normalized = state.normalized {
                card {
                    LabeledContent(copy("onboarding.address.entered"), value: normalized.entered).padding(KitMetrics.gutter).kitHairlineDivider(theme.line)
                    LabeledContent(copy("onboarding.address.normalized"), value: normalized.origin).textSelection(.enabled).padding(KitMetrics.gutter)
                }
            }
        case .identity:
            if let candidate = state.candidate { identity(candidate) }
        case .saved:
            KitTipBar(copy("onboarding.node.saved.message"), icon: "circle-check", tag: "onboarding-node-saved")
        case .savePhrase:
            KitSecurityWarning(copy("onboarding.stage.savePhrase"), body: copy("onboarding.phrase.keepPrivate"), tone: .warning, icon: "shield-alert", tag: "onboarding-phrase-warning")
            savePhraseCard
        case .confirmPhrase:
            confirmPhraseContent
        case .localUnlock:
            localUnlockContent
        case .recover:
            // No fingerprint ceremony. Every step names the account (name or "Account", and the short id); the first
            // step is a neutral instruction with Continue; the fingerprint is only inside the collapsed technical details.
            if state.recoveryAccountFixed || state.metadata != nil { recoveryAccountRow }
            if let metadata = state.metadata {
                if state.recoveryPhraseLoadedFromKeychain {
                    card {
                        HStack(spacing: KitMetrics.headerGap) {
                            KitIcon(name: "shield-check", size: KitMetrics.iconAction, tint: theme.primary)
                            Text(copy("onboarding.recover.keychainLoaded"))
                                .rfFont(.size(theme.size_body), weight: .medium)
                                .foregroundStyle(theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            KitButton(copy("onboarding.recover.enterManually"), action: { onAction(.clearKeychainRecoveryPhrase) }, kind: .text, size: .compact, enabled: !state.busy, tag: "onboarding-recover-clear-keychain")
                        }
                        .padding(KitMetrics.gutter)
                    }
                    #if os(iOS)
                    SecureOnboardingForm(fields: [RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.existing"), kind: .accountCode)],
                                         submitLabel: copy("onboarding.recover.action"), helper: copy("onboarding.accountCode.helper"), accountCode: .existing, enabled: !state.busy && !state.confirmationConsumed) { onAction(.submit($0)) }
                        .id("recover-keychain-form")
                    #endif
                } else {
                    KitButton(copy("onboarding.recover.fillICloud"), action: { onAction(.loadRecoveryFromKeychain(prompt: copy("onboarding.recover.fillICloud.prompt"))) }, kind: .secondary, enabled: !state.busy && !state.confirmationConsumed, tag: "onboarding-recover-icloud")
                    #if os(iOS)
                    SecureOnboardingForm(fields: [RFSecureEntryField(id: "phrase", label: copy("onboarding.recover.phrase")), RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.existing"), kind: .accountCode)],
                                         submitLabel: copy("onboarding.recover.action"), helper: copy("onboarding.accountCode.helper"), accountCode: .existing, enabled: !state.busy && !state.confirmationConsumed) { onAction(.submit($0)) }
                        .id("recover-manual-form")
                    #endif
                }
                if let failure = state.failure { recoveryRefusal(failure.message(locale: locale)) }
                if let anchor = metadata.anchor { recoveryDetails(anchor) }
            } else {
                Text(copy("onboarding.recover.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-recover-instructions")
                if state.recoveryAccountFixed {
                    // Inside the lock cover, or for a restored account, the account is the one named in the row above: not
                    // editable, and no other entry.
                    EmptyView()
                } else {
                    Text(copy("onboarding.recover.scope")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                    KitTextField(value: Binding(get: { state.recoveryAccount }, set: { onAction(.recoveryAccountChanged($0)) }), label: copy("onboarding.recover.accountID"), enabled: !state.busy, tag: "onboarding-recover-account")
                    card {
                        KitRow(copy("onboarding.welcome.restoreBackup"), action: { onAction(.restoreBackup) }, icon: "database-backup", value: copy("onboarding.recover.newInstall"), enabled: !state.busy, tag: "onboarding-restore-backup")
                    }
                }
            }
        case .complete:
            if let account = state.completedAccount {
                card {
                    VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                        Text(untrusted: account.displayName).rfFont(.page, weight: .semibold)
                        Text(copy(account.networking == .live ? "onboarding.complete.connected" : state.watchingNetwork ? "onboarding.complete.connecting" : "onboarding.complete.notConnected"))
                            .rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                            .accessibilityIdentifier("onboarding-complete-network")
                    }
                    .padding(KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .link:
            linkContent
        case .deleteWithRecovery:
            deleteWithRecoveryContent
        case .verifying, .restoring, .saving: ProgressView(state.stage.title(locale: locale))
        case .connectionFailed, .verificationFailed, .saveFailed, .configuration, .offline:
            KitTipBar(copy("onboarding.connection.preserved"), icon: "info", tag: "onboarding-connection-preserved")
        }
    }
    /// The pinned action of each step without a board; the same action the step offered before.
    @ViewBuilder private var footer: some View {
        switch state.stage {
        // Both actions read "Continue", the label the address field's Return key also carries (`.submitLabel(.continue)`): in
        // some languages the keyboard's key has exactly the same accessibility label, so these two carry fixed identifiers.
        case .address, .defaultNode: primary(copy("onboarding.address.check"), .checkAddress, tag: "onboarding-address-check")
        case .normalizedAddress, .checkingAddress: if state.normalized != nil { primary(copy("onboarding.address.connect"), .inspectOrigin, tag: "onboarding-address-connect") }
        case .identity:
            if let candidate = state.candidate {
                if state.candidateKeyChanged {
                    // No first-use trust: only the operator key the user typed (and that matches) moves on, styled as the danger it is.
                    RFHostConfirmationActions(summary: copy("node.keyChanged.title"), confirmLabel: copy("node.trustNewKey"),
                                              enabled: !state.busy && state.canReviewFingerprint, cancelEnabled: !state.busy, destructive: true,
                                              confirm: { onAction(.trustNode) }, cancel: { onAction(.customNode) }).id(candidate.id + "-changed")
                } else if state.candidateAlreadyTrusted {
                    primary(copy("onboarding.continue"), .continueTrusted)
                } else {
                    RFHostConfirmationActions(summary: FeatureOnboardingStrings.sentence("node.trust.summary", [.untrusted(candidate.origin)], locale: locale), confirmLabel: copy("node.trust"),
                                              enabled: !state.busy, cancelEnabled: !state.busy, confirm: { onAction(.trustNode) }, cancel: { onAction(.customNode) }).id(candidate.id)
                }
            }
        case .saved:
            VStack(spacing: KitMetrics.headerGap) { primary(copy("onboarding.create.title"), .create); secondary(copy("onboarding.node.useAsDefault"), .setDefault) }
        case .savePhrase:
            VStack(spacing: KitMetrics.headerGap) {
                KitButton(copy("onboarding.phrase.saveICloud"), action: { onAction(.savePhraseToKeychain(prompt: copy("onboarding.phrase.saveICloud.prompt"))) }, kind: .primary, enabled: !state.busy, tag: "onboarding-phrase-icloud")
                KitButton(copy("onboarding.phrase.writtenDown"), action: { onAction(.hidePhrase) }, kind: .secondary, enabled: !state.busy && (state.displayID != nil || state.hasPhraseSnapshot), tag: "onboarding-phrase-written")
            }
        case .confirmPhrase:
            if state.chipPoolCount > 0 {
                let ready = state.selectedChipSlots.allSatisfy { $0 != nil }
                KitButton(copy("onboarding.confirmPhrase.verify"), action: { onAction(.verifyPhraseChips) }, kind: .primary, enabled: !state.busy && ready, tag: "onboarding-confirm-verify")
            } else {
                primary(copy("onboarding.stage.localUnlock"), .continueUnlock)
            }
        case .localUnlock:
            if !state.unlockingSavedAccount, state.biometricKind.isAvailable, !state.useManualAccountCode {
                let protectKey = state.biometricKind == .touchID ? "onboarding.biometric.protectTouchID" : "onboarding.biometric.protectFaceID"
                VStack(spacing: KitMetrics.headerGap) {
                    KitButton(copy(protectKey), action: { onAction(.protectWithBiometrics(prompt: copy("onboarding.biometric.protectPrompt"))) }, kind: .primary, enabled: !state.busy && !state.confirmationConsumed, tag: "onboarding-biometric-protect")
                    KitButton(copy("onboarding.biometric.useCode"), action: { onAction(.chooseManualAccountCode(true)) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-use-manual-code")
                }
            }
        case .recover:
            VStack(spacing: KitMetrics.headerGap) {
                if state.metadata == nil {
                    KitButton(copy("onboarding.continue"), action: { onAction(.beginRecovery) }, enabled: !state.busy, tag: "onboarding-recover-continue")
                }
                legalLinksRow
            }
        case .complete: primary(copy("onboarding.complete.continue"), .done)
        case .link: linkFooter
        case .deleteWithRecovery:
            if state.recoveryDeleteDone {
                KitButton(copy("onboarding.deleteRecovery.done"), action: { onAction(.cancel) }, kind: .primary, tag: "onboarding-delete-recovery-done")
            } else {
                KitButton(copy("onboarding.link.cancel"), action: { onAction(.cancel) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-delete-recovery-cancel")
            }
        case .connectionFailed, .verificationFailed, .saveFailed, .configuration, .offline: primary(copy("onboarding.connection.editAddress"), .customNode)
        default: EmptyView()
        }
    }
    /// imToken-style 2x12 numbered recovery phrase card with default-on interactive privacy veil.
    @ViewBuilder private var savePhraseCard: some View {
        VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
            if (state.displayID != nil || state.hasPhraseSnapshot), state.phraseRevealed {
                HStack {
                    Text(copy("onboarding.phrase.gridTitle"))
                        .rfFont(.size(theme.size_secondary), weight: .semibold)
                        .foregroundStyle(theme.secondary)
                    Spacer(minLength: 0)
                    Button { onAction(.concealPhrase) } label: {
                        HStack(spacing: 6) {
                            KitIcon(name: "eye", size: KitMetrics.glyph16, tint: theme.primary)
                            Text(copy("onboarding.phrase.hide"))
                                .rfFont(.size(theme.size_secondary), weight: .medium)
                                .foregroundStyle(theme.primary)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.busy)
                    .accessibilityIdentifier("onboarding-phrase-toggle")
                }
                #if os(iOS)
                securePresentation
                #else
                Text(copy("onboarding.phrase.hostRequired"))
                #endif
            } else {
                Button { onAction(.revealPhrase) } label: {
                    ZStack {
                        // Masked 2x6 structural hint communicating the 24-word grid behind the privacy veil.
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(0..<12, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(theme.surface)
                                    .frame(height: 36)
                            }
                        }
                        .opacity(0.65)
                        .blur(radius: 3)
                        .accessibilityHidden(true)

                        VStack(spacing: KitMetrics.headerGap) {
                            KitIcon(name: "eye", size: 26, tint: theme.primary)
                                .frame(width: 52, height: 52)
                                .background(theme.surface_white, in: Circle())
                                .overlay { Circle().strokeBorder(theme.line, lineWidth: 1) }
                            Text(copy("onboarding.phrase.tapToReveal"))
                                .rfFont(.size(theme.size_mobile_body), weight: .semibold)
                                .foregroundStyle(theme.text)
                                .multilineTextAlignment(.center)
                            Text(copy("onboarding.phrase.veilNote"))
                                .rfFont(.size(theme.size_secondary))
                                .foregroundStyle(theme.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(KitMetrics.gutter)
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.busy)
                .accessibilityIdentifier("onboarding-phrase-veil")
            }
        }
        .padding(KitMetrics.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
    }

    /// imToken-style single-screen shuffled word-chip verification (3 target slots + 3-column candidate grid).
    @ViewBuilder private var confirmPhraseContent: some View {
        if state.chipPoolCount > 0 {
            Text(copy("onboarding.confirmPhrase.chipsInstructions"))
                .rfFont(.size(theme.size_body))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                ForEach(Array(state.positions.enumerated()), id: \.offset) { slot, position in
                    challengeSlotRow(slot: slot, position: position)
                }
            }
            if state.chipMismatchError {
                HStack(alignment: .firstTextBaseline, spacing: KitMetrics.headerGap) {
                    KitIcon(name: "circle-alert", size: KitMetrics.iconInfo, tint: theme.danger).accessibilityHidden(true)
                    Text(copy("onboarding.confirmPhrase.mismatch"))
                        .rfFont(.size(theme.size_body))
                        .foregroundStyle(theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("onboarding-confirm-mismatch")
            }
            let chipColumns = typeSize.isAccessibilitySize
                ? [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                : [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
            LazyVGrid(columns: chipColumns, spacing: 8) {
                ForEach(0..<state.chipPoolCount, id: \.self) { chipIndex in
                    wordChipButton(chipIndex: chipIndex)
                }
            }
            .padding(.top, 4)
        } else {
            Text(copy("onboarding.confirmPhrase.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
            card {
                ForEach(state.positions, id: \.self) { position in
                    Text(FeatureOnboardingStrings.format("recovery.word.position", position.formatted(.number.locale(locale)), locale: locale))
                        .rfFont(.size(theme.size_mobile_body)).foregroundStyle(theme.text)
                        .padding(.horizontal, KitMetrics.gutter).frame(maxWidth: .infinity, minHeight: KitMetrics.row, alignment: .leading)
                        .kitHairlineDivider(theme.line)
                        .accessibilityIdentifier("onboarding-word-\(position)")
                }
            }
            KitTipBar(copy("onboarding.phrase.erased"), icon: "eye", tag: "onboarding-phrase-erased")
        }
    }

    private func challengeSlotRow(slot: Int, position: Int) -> some View {
        let selectedChip = state.selectedChipSlots.indices.contains(slot) ? state.selectedChipSlots[slot] : nil
        let isMismatched = state.mismatchedSlots.contains(slot)
        let isActive = state.activeChallengeSlot == slot
        let borderColor = isMismatched ? theme.danger : (isActive ? theme.primary : theme.line)
        let borderWidth: CGFloat = (isMismatched || isActive) ? 1.5 : 1
        return Button { onAction(.clearChallengeSlot(slot)) } label: {
            HStack(spacing: KitMetrics.headerGap) {
                Text(FeatureOnboardingStrings.format("recovery.word.position", position.formatted(.number.locale(locale)), locale: locale))
                    .rfFont(.size(theme.size_secondary), weight: .semibold)
                    .foregroundStyle(isMismatched ? theme.danger : theme.secondary)
                    .accessibilityIdentifier("onboarding-word-\(position)")
                Spacer(minLength: 8)
                if let chipIndex = selectedChip {
                    #if os(iOS)
                    if let slotStore = secureSlot {
                        WordChipGlyphView(slot: slotStore, chipIndex: chipIndex, dimmed: false)
                            .frame(minWidth: 72, maxWidth: 140)
                    }
                    #endif
                    KitIcon(name: "x", size: KitMetrics.glyph16, tint: theme.secondary)
                } else {
                    Text(copy("onboarding.confirmPhrase.slotEmpty"))
                        .rfFont(.size(theme.size_secondary))
                        .foregroundStyle(theme.control)
                }
            }
            .padding(.horizontal, KitMetrics.gutter)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(theme.surface_white, in: RoundedRectangle(cornerRadius: theme.radius_card))
            .overlay { RoundedRectangle(cornerRadius: theme.radius_card).strokeBorder(borderColor, lineWidth: borderWidth) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.busy)
        .accessibilityIdentifier("onboarding-challenge-slot-\(slot)")
    }

    private func wordChipButton(chipIndex: Int) -> some View {
        let isUsed = state.selectedChipSlots.contains(chipIndex)
        return Button { onAction(.selectChip(chipIndex)) } label: {
            ZStack {
                #if os(iOS)
                if let slotStore = secureSlot {
                    WordChipGlyphView(slot: slotStore, chipIndex: chipIndex, dimmed: isUsed)
                        .padding(.horizontal, 8)
                }
                #endif
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isUsed ? theme.surface : theme.surface_white, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isUsed ? theme.primary.opacity(0.45) : theme.line, lineWidth: 1)
            }
            .opacity(isUsed ? 0.6 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.busy)
        .accessibilityLabel(FeatureOnboardingStrings.format("onboarding.confirmPhrase.chipAccessibility", (chipIndex + 1).formatted(.number.locale(locale)), locale: locale))
        .accessibilityIdentifier("onboarding-chip-\(chipIndex)")
        .accessibilityAddTraits(isUsed ? .isSelected : [])
    }

    /// Account creation local protection step (Route A biometric primary + manual 6-digit code fallback).
    @ViewBuilder private var localUnlockContent: some View {
        if !state.unlockingSavedAccount, state.phraseBackedUpInKeychain {
            KitTipBar(copy("onboarding.phrase.savedInKeychain"), icon: "shield-check", tag: "onboarding-phrase-keychain-saved")
        }
        if !state.unlockingSavedAccount, state.biometricKind.isAvailable, !state.useManualAccountCode {
            let iconName = state.biometricKind == .touchID ? "lock-keyhole" : "scan-face"
            let titleKey = state.biometricKind == .touchID ? "onboarding.biometric.titleTouchID" : "onboarding.biometric.titleFaceID"
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    KitIcon(name: iconName, size: 32, tint: theme.primary)
                        .frame(width: 56, height: 56)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    Text(copy(titleKey))
                        .rfFont(.page, weight: .semibold)
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(copy("onboarding.biometric.body"))
                        .rfFont(.size(theme.size_body))
                        .foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(KitMetrics.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            #if os(iOS)
            SecureOnboardingForm(steps: unlockSteps, accountCode: state.unlockingSavedAccount ? .existing : .new, enabled: !state.busy && !state.confirmationConsumed,
                                 mismatchMessage: copy("onboarding.accountCode.mismatch")) { onAction(.submit($0)) }
            if !state.unlockingSavedAccount, state.biometricKind.isAvailable {
                let switchKey = state.biometricKind == .touchID ? "onboarding.biometric.useTouchIDInstead" : "onboarding.biometric.useFaceIDInstead"
                KitButton(copy(switchKey), action: { onAction(.chooseManualAccountCode(false)) }, kind: .text, enabled: !state.busy, tag: "onboarding-use-biometrics")
            }
            if state.failure == .accountCode(.attemptsExhausted) || state.failure == .accountCode(.deviceUnlockUnavailable) {
                KitButton(copy("onboarding.stage.recover"), action: { onAction(.recover) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-recover")
            }
            #else
            Text(copy("common.secureInput.hostRequired"))
            #endif
        }
    }

    #if os(iOS)
    /// The account-code form. Unlocking a saved account asks for its code only. Creating one with already-verified
    /// challenge words asks only for the new 6-digit code and its repeat; if words were not pre-verified it keeps the word step.
    private var unlockSteps: [RFSecureEntryStep] {
        if state.unlockingSavedAccount {
            return [RFSecureEntryStep(fields: [RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.existing"), kind: .accountCode)],
                                      helper: copy("onboarding.accountCode.helper"), actionLabel: copy("onboarding.unlock.action"))]
        }
        if state.verifiedWordsReady {
            return [
                RFSecureEntryStep(title: copy("onboarding.stage.localUnlock"),
                                  fields: [RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.new"), kind: .accountCode),
                                           RFSecureEntryField(id: "passphraseRepeat", label: copy("onboarding.accountCode.repeat"), kind: .accountCode, repeats: "passphrase")],
                                  helper: copy("onboarding.accountCode.helper"), actionLabel: copy("onboarding.create.submit")),
            ]
        }
        let words = state.positions.enumerated().map { RFSecureEntryField(id: "word\($0.offset + 1)", label: FeatureOnboardingStrings.format("recovery.word.position", $0.element.formatted(.number.locale(locale)), locale: locale)) }
        return [
            RFSecureEntryStep(title: copy("onboarding.stage.localUnlock"),
                              fields: [RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.new"), kind: .accountCode),
                                       RFSecureEntryField(id: "passphraseRepeat", label: copy("onboarding.accountCode.repeat"), kind: .accountCode, repeats: "passphrase")],
                              helper: copy("onboarding.accountCode.helper"), actionLabel: copy("onboarding.continue")),
            RFSecureEntryStep(title: copy("onboarding.stage.confirmPhrase"), fields: words, notice: copy("onboarding.confirmWords.singleTry"), actionLabel: copy("onboarding.create.submit")),
        ]
    }
    #endif
    /// The account being recovered, on every recovery step: initial, name (or "Account") and the short id line, with "Locked"
    /// for the locked account inside the lock cover.
    private var recoveryAccountRow: some View {
        let record = AccountRecord(id: state.recoveryAccount, displayName: state.knownAccountName ?? "", isLocked: true)
        return KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), status: state.recoversLockedAccount ? copy("onboarding.recover.locked") : nil,
                             shortID: state.recoveryAccount.isEmpty ? nil : record.shortID, tag: "onboarding-recover-locked-account")
    }
    /// The account fingerprint, for support only: behind a collapsed "Technical details" disclosure, never something to compare.
    @ViewBuilder private func recoveryDetails(_ anchor: String) -> some View {
        Button { withAnimation { detailsOpen.toggle() } } label: {
            HStack(spacing: KitMetrics.headerGap) {
                Text(copy("onboarding.recover.details")).rfFont(.size(theme.size_body), weight: .medium).foregroundStyle(theme.text)
                KitIcon(name: "chevron-right", size: KitMetrics.chevron, tint: theme.control).rotationEffect(.degrees(detailsOpen ? 90 : 0))
                Spacer(minLength: 0)
            }
            .frame(minHeight: KitMetrics.buttonCompact).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(copy(detailsOpen ? "node.details.expanded" : "node.details.collapsed"))
        .accessibilityIdentifier("onboarding-recover-details")
        if detailsOpen {
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    Text(copy("onboarding.recover.fingerprintLabel")).rfFont(.size(theme.size_meta)).foregroundStyle(theme.secondary)
                    KitIdentifierText(anchor, tag: "onboarding-recover-fingerprint").textSelection(.enabled)
                }
                .padding(KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    /// The node trust step: name and address, one neutral status line, and the technical details behind a disclosure.
    @ViewBuilder private func identity(_ candidate: NodeRecord) -> some View {
        let host = URLComponents(string: candidate.origin)?.host ?? candidate.origin
        card {
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                Text(untrusted: isOfficialNode(candidate) ? copy("onboarding.s02.official") : host).rfFont(.page, weight: .semibold).lineLimit(2)
                Text(untrusted: candidate.origin).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary).lineLimit(1).textSelection(.enabled)
            }
            .padding(KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding-node-summary")
        }
        if state.candidateKeyChanged {
            KitSecurityWarning(copy("node.keyChanged.title"), body: copy("node.keyChanged.body"), tone: .danger, icon: "shield-alert", tag: "onboarding-node-key-changed")
            Text(copy("node.operatorInstructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
            KitTextField(value: Binding(get: { state.expectedNodeKey }, set: { onAction(.expectedNodeKeyChanged($0)) }), label: copy("node.operatorKey"), enabled: !state.busy, tag: "onboarding-operator-key")
                .rfAddressInput()
                .onSubmit { trustActionsRequest += 1 }
                .id(Self.operatorKeyAnchor)
        } else {
            Text(copy(state.candidateAlreadyTrusted ? "node.status.trusted" : state.canReviewFingerprint ? "node.status.confirmed" : "node.status.first")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                .accessibilityIdentifier("onboarding-node-status")
        }
        // A disclosure row: the chevron turns when the details open.
        Button { withAnimation { detailsOpen.toggle() } } label: {
            HStack(spacing: KitMetrics.headerGap) {
                Text(copy("node.details")).rfFont(.size(theme.size_body), weight: .medium).foregroundStyle(theme.text)
                KitIcon(name: "chevron-right", size: KitMetrics.chevron, tint: theme.control).rotationEffect(.degrees(detailsOpen ? 90 : 0))
                Spacer(minLength: 0)
            }
            .frame(minHeight: KitMetrics.buttonCompact).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(copy(detailsOpen ? "node.details.expanded" : "node.details.collapsed"))
        .accessibilityIdentifier("onboarding-node-details")
        if detailsOpen {
            card {
                VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                    if let fingerprint = candidate.fingerprint {
                        Text(copy("node.fingerprint")).rfFont(.size(theme.size_meta)).foregroundStyle(theme.secondary)
                        KitIdentifierText(fingerprint, tag: "onboarding-node-fingerprint").textSelection(.enabled)
                    }
                    if !state.candidateKeyChanged && !state.candidateAlreadyTrusted { KitButton(copy("node.editOperatorKey"), action: { operatorKeyOpen.toggle() }, kind: .text, size: .compact, tag: "onboarding-operator-key-action") }
                    if operatorKeyOpen && !state.candidateKeyChanged && !state.candidateAlreadyTrusted {
                        Text(copy("node.operatorInstructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                        KitTextField(value: Binding(get: { state.expectedNodeKey }, set: { onAction(.expectedNodeKeyChanged($0)) }), label: copy("node.operatorKey"), enabled: !state.busy, tag: "onboarding-operator-key")
                            .rfAddressInput()
                            .onSubmit { trustActionsRequest += 1 }
                            .id(Self.operatorKeyAnchor)
                    }
                }
                .padding(KitMetrics.gutter).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    /// Nodes already saved/trusted on this device: shown on `MOB-S04` so returning to custom node never forgets them.
    @ViewBuilder private var savedNodeChoices: some View {
        if !state.nodes.isEmpty {
            VStack(alignment: .leading, spacing: KitMetrics.labelGap) {
                Text(copy("onboarding.node.savedSection"))
                    .rfFont(.size(theme.size_secondary), weight: .semibold)
                    .foregroundStyle(theme.secondary)
                    .accessibilityIdentifier("onboarding-saved-nodes-header")
                card {
                    ForEach(state.nodes) { node in
                        let detail: String? = node.keyChanged
                            ? copy("node.keyChanged.row")
                            : (node.isDefault ? copy("onboarding.node.defaultBadge") : nil)
                        KitRow(
                            RFUntrustedText.clean(node.origin),
                            action: { onAction(.selectSavedNode(node.id)) },
                            icon: node.keyChanged ? "shield-alert" : "server",
                            value: detail,
                            trailing: state.selectedNodeID == node.id ? .check : .none,
                            enabled: node.canCreateAccount && !state.busy,
                            tag: "onboarding-saved-node-" + node.id
                        )
                    }
                }
                ForEach(state.nodes.filter(\.keyChanged)) { node in
                    VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                        KitSecurityWarning(copy("node.keyChanged.title"), body: FeatureOnboardingStrings.sentence("node.keyChanged.listed", [.untrusted(node.origin)], locale: locale),
                                           tone: .danger, icon: "shield-alert", tag: "onboarding-saved-node-key-changed")
                        KitButton(copy("node.editOperatorKey"), action: { onAction(.enterOperatorKey(nodeID: node.id)) }, kind: .secondary, enabled: !state.busy,
                                  tag: "onboarding-saved-node-operator-key")
                    }
                }
            }
        }
    }
    /// The build's built-in nodes not yet on the device; choosing one checks its identity against the listed operator key.
    @ViewBuilder private var builtinChoices: some View {
        if !state.offeredBuiltinNodes.isEmpty {
            card {
                ForEach(state.offeredBuiltinNodes) { node in
                    KitRow(RFUntrustedText.clean(node.label), action: { onAction(.builtinNode(node.address)) }, icon: "server", value: node.address, enabled: !state.busy, tag: "onboarding-builtin-node")
                }
            }
        }
    }
    @ViewBuilder private var nodeChoices: some View {
        if state.nodes.isEmpty { noNodeLine }
        // A listed node whose key changed is never offered for a new account: its row is disabled and says "Key changed". The
        // warning below names that node, and its one way on is "Enter operator key": the address step for that node,
        // prefilled, then the trust step where only a matching operator key moves on.
        card {
            ForEach(state.nodes) { node in
                KitRow(RFUntrustedText.clean(node.origin), action: { onAction(.nodeSelected(node.id)) }, icon: node.keyChanged ? "shield-alert" : "server",
                       value: node.keyChanged ? copy("node.keyChanged.row") : nil, trailing: state.selectedNodeID == node.id ? .check : .none,
                       enabled: node.canCreateAccount && !state.busy, tag: "onboarding-node-" + node.id)
            }
            ForEach(state.offeredBuiltinNodes) { node in
                KitRow(RFUntrustedText.clean(node.label), action: { onAction(.builtinNode(node.address)) }, icon: "server", value: node.address, enabled: !state.busy, tag: "onboarding-builtin-node")
            }
            KitRow(copy("onboarding.node.other"), action: { onAction(.customNode) }, icon: "network", enabled: !state.busy, tag: "onboarding-node-other")
        }
        ForEach(state.nodes.filter(\.keyChanged)) { node in
            VStack(alignment: .leading, spacing: KitMetrics.headerGap) {
                KitSecurityWarning(copy("node.keyChanged.title"), body: FeatureOnboardingStrings.sentence("node.keyChanged.listed", [.untrusted(node.origin)], locale: locale),
                                   tone: .danger, icon: "shield-alert", tag: "onboarding-listed-node-key-changed")
                KitButton(copy("node.editOperatorKey"), action: { onAction(.enterOperatorKey(nodeID: node.id)) }, kind: .secondary, enabled: !state.busy,
                          tag: "onboarding-listed-node-operator-key")
            }
        }
    }
    private func primary(_ title: String, _ action: OnboardingAction, tag: String? = nil) -> some View {
        KitButton(title, action: { onAction(action) }, enabled: !state.busy, tag: tag ?? title)
    }
    private func secondary(_ title: String, _ action: OnboardingAction) -> some View {
        KitButton(title, action: { onAction(action) }, kind: .secondary, enabled: !state.busy, tag: title)
    }

    // MARK: Link existing account (`device.pair.join`)

    @ViewBuilder private var linkContent: some View {
        switch state.link.step {
        case .enterInvitation:
            Text(copy("onboarding.link.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            KitTextField(
                value: Binding(get: { state.link.deviceName }, set: { onAction(.linkDeviceNameChanged($0)) }),
                label: copy("onboarding.link.deviceName"),
                enabled: !state.busy,
                tag: "onboarding-link-device-name"
            )
            KitTextField(
                value: Binding(get: { state.link.invitationCode }, set: { onAction(.linkInvitationChanged($0)) }),
                label: copy("onboarding.link.codeField"),
                note: copy("onboarding.link.codeNote"),
                enabled: !state.busy,
                tag: "onboarding-link-code"
            )
            .rfAddressInput()
            #if os(iOS)
            KitButton(copy("onboarding.link.paste"), action: {
                if let pasted = UIPasteboard.general.string { onAction(.linkInvitationChanged(pasted)) }
            }, kind: .secondary, size: .compact, enabled: !state.busy, tag: "onboarding-link-paste")
            #endif
        case .setAccountCode:
            Text(copy("onboarding.link.accountCode.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #if os(iOS)
            SecureOnboardingForm(
                steps: [
                    RFSecureEntryStep(
                        title: copy("onboarding.stage.localUnlock"),
                        fields: [
                            RFSecureEntryField(id: "passphrase", label: copy("onboarding.accountCode.new"), kind: .accountCode),
                            RFSecureEntryField(id: "passphraseRepeat", label: copy("onboarding.accountCode.repeat"), kind: .accountCode, repeats: "passphrase"),
                        ],
                        helper: copy("onboarding.accountCode.helper"),
                        actionLabel: copy("onboarding.link.joinAction")
                    ),
                ],
                accountCode: .new,
                enabled: !state.busy,
                mismatchMessage: copy("onboarding.accountCode.mismatch")
            ) { onAction(.submit($0)) }
            #else
            Text(copy("common.secureInput.hostRequired"))
            #endif
        case .joining:
            ProgressView(copy("onboarding.link.joining"))
        case .compare(let progress):
            Text(copy("onboarding.link.compare.instructions")).rfFont(.size(theme.size_body)).foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let indices = progress.emoji {
                linkSymbolsGrid(indices)
            }
        case .waiting(let progress):
            ProgressView(copy(progress.isFinalizing ? "onboarding.link.installing" : "onboarding.link.waitingApproval"))
        case .failed:
            KitStatusHero(icon: "link", tag: "onboarding-link-failed")
        }
    }

    @ViewBuilder private var linkFooter: some View {
        VStack(spacing: KitMetrics.headerGap) {
            switch state.link.step {
            case .enterInvitation:
                let ready = !state.busy
                    && !state.link.invitationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !state.link.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                KitButton(copy("onboarding.continue"), action: { onAction(.linkContinueInvitation) }, enabled: ready, tag: "onboarding-link-continue")
            case .setAccountCode:
                KitButton(copy("onboarding.link.restart"), action: { onAction(.linkRestart) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-link-restart")
            case .joining:
                EmptyView()
            case .compare:
                VStack(spacing: KitMetrics.headerGap) {
                    KitButton(copy("onboarding.link.compare.match"), action: { onAction(.linkSymbolsMatch(true)) }, enabled: !state.busy, loading: state.busy, tag: "onboarding-link-match")
                    KitButton(copy("onboarding.link.compare.mismatch"), action: { onAction(.linkSymbolsMatch(false)) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-link-mismatch")
                }
            case .waiting(let progress):
                if !progress.isFinalizing {
                    KitButton(copy("onboarding.link.cancel"), action: { onAction(.linkCancel) }, kind: .secondary, enabled: !state.busy, tag: "onboarding-link-cancel")
                }
            case .failed:
                KitButton(copy("onboarding.link.tryAgain"), action: { onAction(.linkRestart) }, enabled: !state.busy, tag: "onboarding-link-retry")
            }
            legalLinksRow
        }
    }

    private func linkSymbolsGrid(_ indices: [Int]) -> some View {
        let entries = indices.compactMap { PairingSymbols.entry($0) }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 10) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                VStack(spacing: 4) {
                    Text(verbatim: entry.glyph).font(.title2)
                    Text(verbatim: entry.numberText).rfFont(.caption).monospacedDigit().foregroundStyle(theme.secondary)
                }
                .frame(minWidth: 44, minHeight: 52)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: entry.accessibilityLabel))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(theme.gap)
        .frame(maxWidth: .infinity)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_md))
        .accessibilityIdentifier("onboarding-link-symbols")
    }
}

private extension View {
    /// The divider between two parts of one card.
    func kitHairlineDivider(_ color: Color) -> some View { overlay(alignment: .bottom) { Rectangle().fill(color).frame(height: KitMetrics.hairline) } }
}
