// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import Observation
import AppData
import RFDesign

/// Unlocks an engaged app lock, or a locked account, with the account code (`account.unlock`, the code-only
/// path). The page names the one account it is bound to (its avatar initial and display name, read from `account.list`
/// for that account id and never logged), offers no forget or dismiss, and never moves the navigation: success only
/// asks the shell to re-activate, so the same screen is back underneath. Once the code checks are used up it offers
/// two exits for this account only: recovery with the recovery phrase and the account code, or removal from this device.
@Observable @MainActor public final class AppLockModel {
    public private(set) var busy = false
    public private(set) var failure: AppFailure?
    /// The account this page is bound to, as `account.list` names it. Only its own name and initial are drawn.
    public var account: AccountRecord?
    /// A recovery that ended with a wrong account code returns here: the exhausted page shows this notice above its title.
    public private(set) var codeNotice = false
    /// The account-code wait the SDK named, on a monotonic clock; nil when no wait applies. The field is off until it ends.
    public private(set) var waitUntil: ContinuousClock.Instant?
    /// The account-code checks are used up: no field, only the recovery phrase restores the account.
    public private(set) var exhausted = false
    /// The running wait follows an accepted recovery phrase: one code try is granted when it ends.
    public private(set) var phraseAccepted = false
    /// The removal confirmation is shown in place of the exhausted page.
    public private(set) var confirmingRemoval = false
    public private(set) var removalAcknowledged = false
    public private(set) var removing = false
    public private(set) var removalFailure: AppFailure?
    /// True when this device holds a hardware-biometric unlock secret for `accountID`.
    public private(set) var biometricAvailable = false
    private var waitTimer: Task<Void, Never>?
    private let repository: any OnboardingRepository
    private let settings: any SettingsRepository
    private let credentials: any SystemCredentialStoring
    let accountID: String
    private let onUnlocked: @MainActor () -> Void
    private let onRestore: @MainActor () -> Void
    private let onRemoved: @MainActor () -> Void
    public init(repository: any OnboardingRepository, settings: any SettingsRepository, credentials: any SystemCredentialStoring = UnavailableSystemCredentialStore(), account: String, record: AccountRecord? = nil,
                onUnlocked: @escaping @MainActor () -> Void, onRestore: @escaping @MainActor () -> Void, onRemoved: @escaping @MainActor () -> Void = {}) {
        self.repository = repository; self.settings = settings; self.credentials = credentials; self.accountID = account; self.account = record; self.onUnlocked = onUnlocked; self.onRestore = onRestore; self.onRemoved = onRemoved
        self.biometricAvailable = credentials.hasBiometricUnlock(accountID: account)
    }
    public var biometricKind: BiometricKind { credentials.biometricKind }
    public var waiting: Bool { waitUntil != nil }
    /// The account row every state of the page draws: the display name (or "Account" while the core withholds it) and
    /// the short id line, which tells two locked accounts apart. Never the full id.
    public var record: AccountRecord { account ?? AccountRecord(id: accountID, displayName: "", isLocked: true) }
    public func submit(_ input: SensitiveSubmission) {
        guard !busy, !waiting, !exhausted else { input.erase(); return }
        if let issue = input.accountCodeIssue { input.erase(); failure = .accountCode(issue); return }
        busy = true; failure = nil
        Task { [repository, accountID] in
            let result = await repository.unlock(accountID: accountID, submission: input)
            self.busy = false
            switch result {
            case .success: self.onUnlocked()
            case .failure(let error):
                self.failure = error
                self.apply(error)
                // A throttle that names no wait is read from the SDK's app-lock state, which carries it. A wrong code may be
                // the one that starts the wait (or uses the checks up): the state is read then too, so the countdown shows at once.
                if error == .accountCode(.retryLater) || error.isWrongCode { await self.readState() }
            }
        }
    }
    /// Unlocks this account using the hardware-biometric sealed code stored in Keychain (`org.ramflux.biometric-unlock`).
    public func unlockWithBiometrics(prompt: String) {
        guard !busy, !waiting, !exhausted, biometricAvailable else { return }
        busy = true; failure = nil
        Task { [credentials, repository, accountID] in
            let loaded = await credentials.loadBiometricUnlockCode(accountID: accountID, prompt: prompt)
            switch loaded {
            case .success(let code):
                let submission = SensitiveSubmission(accountCode: code, rule: .existing)
                let result = await repository.unlock(accountID: accountID, submission: submission)
                self.busy = false
                switch result {
                case .success: self.onUnlocked()
                case .failure(let error):
                    self.failure = error
                    self.apply(error)
                    if error == .accountCode(.retryLater) || error.isWrongCode { await self.readState() }
                }
            case .failure(.cancelled):
                self.busy = false
            case .failure(.notFound):
                self.busy = false
                self.biometricAvailable = false
                self.failure = .unavailableResource(SystemCredentialError.notFound.failureKey)
            case .failure(let error):
                self.busy = false
                self.failure = .unavailableResource(error.failureKey)
            }
        }
    }
    public func restore() { guard exhausted, !busy, !removing else { return }; codeNotice = false; onRestore() }
    /// The user started typing: a status that described the last try goes; a running wait stays.
    public func fieldEdited() { if !waiting, failure != nil { failure = nil } }
    public func dismissNotice() { codeNotice = false }
    /// Reads the app-lock state again (every cover show): the exhausted page and the wait come from the SDK, never from
    /// anything this model remembers.
    public func refresh() async {
        // The "attempts left" line describes the last try; a fresh read of the lock state replaces it.
        if case .accountCodeWrong? = failure { failure = nil }
        biometricAvailable = credentials.hasBiometricUnlock(accountID: accountID)
        await readState()
    }
    /// The recovery in the cover ended with a refusal that moves the lock screen. An accepted phrase leaves one code try
    /// under the wait that applies; a wrong code spends it. The state is read again either way.
    public func recoveryEnded(_ error: AppFailure) {
        switch error {
        case .accountCodeWait(_, let until): exhausted = false; phraseAccepted = true; failure = nil; startWait(until)
        case .accountCode(.retryLater): exhausted = false; phraseAccepted = true; failure = nil
        case .accountCode(.wrong), .accountCodeWrong: phraseAccepted = false; failure = nil; codeNotice = true
        default: phraseAccepted = false; failure = nil
        }
        Task { await readState() }
    }
    public func requestRemoval() {
        guard exhausted, !busy, !removing else { return }
        confirmingRemoval = true; removalAcknowledged = false; removalFailure = nil
    }
    public func acknowledgeRemoval(_ value: Bool) { if confirmingRemoval, !removing { removalAcknowledged = value } }
    public func cancelRemoval() { guard !removing else { return }; dismissRemoval() }
    /// The cover left the foreground: a removal that has not started is dismissed; nothing is kept.
    public func conceal() { guard !removing else { return }; dismissRemoval() }
    private func dismissRemoval() { confirmingRemoval = false; removalAcknowledged = false; removalFailure = nil }
    /// Removes this account from this device (`account.remove_local`, the account id in the envelope and as the
    /// confirmation). It needs the explicit acknowledgement; a failure leaves the account and the cover as they are.
    public func confirmRemoval() {
        guard confirmingRemoval, removalAcknowledged, !removing else { return }
        removing = true; removalFailure = nil
        Task { [settings, accountID] in
            let result = await settings.mutate(account: accountID, change: .removeLocal, operationID: UUID().uuidString)
            self.removing = false
            switch result {
            case .success: self.dismissRemoval(); self.onRemoved()
            case .failure(let error): self.removalFailure = error
            }
        }
    }
    private func apply(_ error: AppFailure) {
        switch error {
        case .accountCodeWait(_, let until): exhausted = false; phraseAccepted = false; startWait(until)
        case .accountCode(.attemptsExhausted): exhausted = true; phraseAccepted = false; failure = nil; clearWait()
        // A missing device unlock secret keeps the field and shows its own failure text; it is not the restore-only state.
        default: clearWait()
        }
    }
    private func readState() async {
        guard case .success(let record) = await settings.appLock(account: accountID) else { return }
        exhausted = record.codeAttemptsExhausted
        if exhausted { phraseAccepted = false; failure = nil; clearWait(); return }
        guard let seconds = record.codeRetryAfterSeconds, seconds > 0 else { if waitUntil == nil { phraseAccepted = false }; return }
        startWait(ContinuousClock.now.advanced(by: .seconds(Int(min(seconds, 86_400)))))
    }
    private func startWait(_ until: ContinuousClock.Instant) {
        waitUntil = until; waitTimer?.cancel()
        waitTimer = Task { [weak self] in
            try? await Task.sleep(until: until, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.waitUntil = nil; self.phraseAccepted = false
            // The "try again in" text describes the wait that has just ended; it goes with the countdown.
            if Self.isWaitFailure(self.failure) { self.failure = nil }
        }
    }
    private func clearWait() { waitTimer?.cancel(); waitTimer = nil; waitUntil = nil }
    private static func isWaitFailure(_ failure: AppFailure?) -> Bool {
        guard let failure else { return false }
        if case .accountCodeWait = failure { return true }
        return failure == .accountCode(.retryLater)
    }
}

/// The quiet way out of the app-lock cover, the same in every state of the cover (code entry, wait, exhausted, recovery):
/// "Back to accounts" while the phone holds more than one account, else "Add another account". Either leaves the cover for
/// the shell's account list (or the single account's lock page), where the account stays locked and named.
public enum AppLockCoverExit: Equatable, Sendable {
    case backToAccounts, addAccount
    /// The exit for a phone that lists `accountCount` accounts (the covered one included).
    public init(accountCount: Int) { self = accountCount > 1 ? .backToAccounts : .addAccount }
    public var titleKey: String { self == .backToAccounts ? "shell.accounts.backToAccounts" : "account.addAnother" }
    public var tag: String { self == .backToAccounts ? "app-lock-back-to-accounts" : "app-lock-add-account" }
    /// What the shell is asked to do: leave the cover, then open onboarding for a new account.
    public var action: AppShellAction { .leaveAppLock(then: self == .addAccount ? .onboarding : nil) }
}

/// The exit button of the cover. It is hidden while the removal confirmation is up (that page has its own Cancel) and off
/// while a request of the page is in flight.
public struct AppLockCoverExitButton: View {
    @Environment(\.locale) private var locale
    public let exit: AppLockCoverExit
    public let enabled: Bool
    public let action: (AppLockCoverExit) -> Void
    public init(exit: AppLockCoverExit, enabled: Bool = true, action: @escaping (AppLockCoverExit) -> Void) { self.exit = exit; self.enabled = enabled; self.action = action }
    public var body: some View {
        KitButton(FeatureAppShellStrings.text(exit.titleKey, locale: locale), action: { action(exit) }, kind: .text, enabled: enabled, tag: exit.tag)
    }
}

/// The cover over the whole window while the privacy shield is up or the app lock is engaged: an opaque page with
/// the app name, the failure and a retry, or, when locked, the account-code field. Only the bound account's own display
/// name and initial are drawn (read from `account.list` for that account id, never logged); conversations, contacts,
/// previews, other people's avatars and unread counts stay hidden.
public struct AppShellCover: View {
    @Environment(\.locale) private var locale
    public let state: AppShellState
    public let onRetry: () -> Void
    public let lock: AppLockModel?
    /// Leaves the cover (see `AppLockCoverExit`); nil draws no exit.
    public let onExit: ((AppLockCoverExit) -> Void)?
    public init(state: AppShellState, onRetry: @escaping () -> Void, lock: AppLockModel?, onExit: ((AppLockCoverExit) -> Void)? = nil) {
        self.state = state; self.onRetry = onRetry; self.lock = lock; self.onExit = onExit
    }
    /// The exit the locked cover offers, or nil when it offers none (no lock, the removal confirmation, or no handler).
    static func exit(state: AppShellState, lock: AppLockModel?, handled: Bool) -> AppLockCoverExit? {
        guard handled, let lock, state.appLocked, !lock.confirmingRemoval else { return nil }
        return AppLockCoverExit(accountCount: state.session.accounts.count)
    }
    public var body: some View {
        RFPage {
            if let lock, state.appLocked {
                AppLockForm(model: lock, accountID: lock.accountID) {
                    if let exit = Self.exit(state: state, lock: lock, handled: onExit != nil), let onExit {
                        AppLockCoverExitButton(exit: exit, enabled: !lock.busy && !lock.removing && !state.busy, action: onExit)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: KitMetrics.rowGap) {
                    Text(FeatureAppShellStrings.text("common.appName", locale: locale))
                        .rfFont(.page)
                        .accessibilityLabel(FeatureAppShellStrings.text("shell.locked.accessibility", locale: locale))
                    if let failure = state.failure {
                        RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale), retry: failure.canRetry ? onRetry : nil)
                    }
                }
                .padding(KitMetrics.gutter)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app-lock-cover")
    }
}

/// The lock page of a locked account (not the app lock): the same page as the app-lock cover, drawn in the shell (decision
/// rule). Opened from the account picker or switcher it is pushed: a back control and a quiet "Back to accounts". As the root of
/// the shell (the only account listed, none open) it has no back control and a quiet "Add another account", also on the
/// exhausted page, so it is never a dead end.
public struct AccountLockPage: View {
    @Environment(\.locale) private var locale
    public let model: AppLockModel
    public let onBack: (() -> Void)?
    public let onBackToAccounts: (() -> Void)?
    public let onAddAccount: (() -> Void)?
    public init(model: AppLockModel, onBack: (() -> Void)? = nil, onBackToAccounts: (() -> Void)? = nil, onAddAccount: (() -> Void)? = nil) {
        self.model = model; self.onBack = onBack; self.onBackToAccounts = onBackToAccounts; self.onAddAccount = onAddAccount
    }
    public var body: some View {
        RFPage {
            VStack(spacing: 0) {
                if let onBack { KitPageHeader("", onBack: onBack, tag: "locked-page-header") }
                // The quiet way out scrolls with the page, so at the largest text sizes it never takes the page's room.
                AppLockForm(model: model, accountID: model.accountID) {
                    if !model.confirmingRemoval {
                        if let onBackToAccounts {
                            KitButton(FeatureAppShellStrings.text("shell.accounts.backToAccounts", locale: locale), action: onBackToAccounts, kind: .text, tag: "locked-back-to-accounts")
                        } else if let onAddAccount {
                            KitButton(FeatureAppShellStrings.text("account.addAnother", locale: locale), action: onAddAccount, kind: .text, enabled: !model.busy, tag: "locked-add-account")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("locked-screen")
    }
}

/// The lock page of one account: its avatar initial and display name with "Locked" under it, the labelled account-code
/// field, one status line and the Unlock button. When the code checks are used up the field is gone and the page offers
/// recovery or removal of this account only. There is no skip.
struct AppLockForm<Trailing: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    let model: AppLockModel
    let accountID: String
    /// The page's quiet way out, at the end of the scrolled content: "Back to accounts" or "Add another account".
    let trailing: Trailing
    init(model: AppLockModel, accountID: String, @ViewBuilder trailing: () -> Trailing) { self.model = model; self.accountID = accountID; self.trailing = trailing() }
    private var record: AccountRecord { model.record }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KitMetrics.rowGap) {
                if model.confirmingRemoval { removal } else if model.exhausted { exhausted } else { codeEntry }
                trailing
            }
            .padding(KitMetrics.gutter)
            .frame(maxWidth: theme.column_max, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.always, axes: .vertical)
        .accessibilityIdentifier("app-lock-screen")
        // Every cover show reads the state again: the exhausted page and the wait come from the SDK.
        .task { await model.refresh() }
    }
    /// The account the page is about, before any field: initial, display name, "Locked" and the short id line (the same
    /// `xxxx xxxx` the picker row shows), so two locked accounts that both read "Account" can be told apart.
    private var accountHeader: some View {
        KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale),
                      status: FeatureAppShellStrings.text("shell.appLock.locked", locale: locale), shortID: record.shortID, large: true, tag: "app-lock-account")
    }
    @ViewBuilder private var codeEntry: some View {
        accountHeader
        Text(FeatureAppShellStrings.text("shell.appLock.instructions", locale: locale)).foregroundStyle(theme.secondary)
        if model.biometricAvailable && !model.waiting {
            let biometricKey = model.biometricKind == .touchID ? "shell.appLock.unlockTouchID" : "shell.appLock.unlockFaceID"
            let prompt = FeatureAppShellStrings.text("shell.appLock.biometricPrompt", locale: locale)
            KitButton(FeatureAppShellStrings.text(biometricKey, locale: locale), action: { model.unlockWithBiometrics(prompt: prompt) }, kind: .primary, enabled: !model.busy, tag: "app-lock-biometric-unlock")
        }
        #if os(iOS)
        // Only the countdown ticks; the field is re-enabled by the model when the wait ends.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            RFSecureEntryForm(
                steps: [RFSecureEntryStep(fields: [RFSecureEntryField(id: "passphrase", label: FeatureAppShellStrings.text("shell.appLock.code", locale: locale), kind: .accountCode)],
                                          helper: FeatureAppShellStrings.text("shell.appLock.helper", locale: locale),
                                          actionLabel: FeatureAppShellStrings.text("shell.appLock.unlock", locale: locale))],
                enabled: !model.busy && !model.waiting, fieldsEnabled: !model.waiting, status: statusLine, onEdit: { model.fieldEdited() }
            ) { model.submit(SensitiveSubmission(values: $0, accountCode: .existing)) }
        }
        #endif
        if model.busy { ProgressView() }
    }
    /// The one status line under the field: the wait while one applies, otherwise the last refusal as a sentence.
    private var statusLine: String? {
        if let until = model.waitUntil {
            return FeatureAppShellStrings.format(model.phraseAccepted ? "shell.appLock.phraseAccepted" : "shell.appLock.wait", AppLockForm.countdown(until - ContinuousClock.now), locale: locale)
        }
        return model.failure?.message(locale: locale)
    }
    @ViewBuilder private var exhausted: some View {
        if model.codeNotice {
            HStack(alignment: .firstTextBaseline, spacing: KitMetrics.headerGap) {
                Text(FeatureAppShellStrings.text("shell.appLock.wrongCode", locale: locale)).foregroundStyle(theme.danger).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("app-lock-notice")
                KitButton(FeatureAppShellStrings.text("shell.appLock.dismiss", locale: locale), action: { model.dismissNotice() }, kind: .text, size: .compact, tag: "app-lock-notice-dismiss")
            }
            .padding(KitMetrics.headerGap)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius_card))
        }
        accountHeader
        Text(FeatureAppShellStrings.text("shell.appLock.exhausted.title", locale: locale)).rfFont(.page, weight: .semibold).accessibilityAddTraits(.isHeader)
        Text(FeatureAppShellStrings.text("shell.appLock.exhausted.body", locale: locale)).foregroundStyle(theme.secondary)
        if model.busy { ProgressView() }
        KitButton(FeatureAppShellStrings.text("shell.appLock.restore", locale: locale), action: { model.restore() }, kind: .primary, enabled: !model.busy, tag: "app-lock-restore")
        // The quiet destructive entry: red text here, the strong red only inside the confirmation.
        Button(role: .destructive) { model.requestRemoval() } label: {
            Text(FeatureAppShellStrings.text("shell.appLock.remove", locale: locale))
                .rfFont(.size(theme.size_mobile_body), weight: .medium)
                .foregroundStyle(theme.danger)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: KitMetrics.buttonCompact)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
        .opacity(model.busy ? KitMetrics.disabledAlpha : 1)
        .accessibilityIdentifier("app-lock-remove")
    }
    /// The removal confirmation: names the account (display name and the short id line), states the consequence and needs the
    /// acknowledgement before the red Remove works.
    @ViewBuilder private var removal: some View {
        Text(FeatureAppShellStrings.text("shell.appLock.remove.title", locale: locale)).rfFont(.page, weight: .semibold).accessibilityAddTraits(.isHeader)
        KitAccountRow(name: record.title(locale: locale), initial: record.initial(locale: locale), shortID: record.shortID, tag: "app-lock-remove-account")
        Text(FeatureAppShellStrings.text("shell.appLock.remove.body", locale: locale)).foregroundStyle(theme.secondary)
        Toggle(FeatureAppShellStrings.text("shell.appLock.remove.ack", locale: locale), isOn: Binding(get: { model.removalAcknowledged }, set: { model.acknowledgeRemoval($0) }))
            .disabled(model.removing)
            .accessibilityIdentifier("app-lock-remove-ack")
        if model.removing { ProgressView() }
        if let failure = model.removalFailure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
        RFHostConfirmationActions(summary: FeatureAppShellStrings.text("shell.appLock.remove.title", locale: locale), confirmLabel: FeatureAppShellStrings.text("shell.appLock.remove.confirm", locale: locale),
                                  enabled: model.removalAcknowledged && !model.removing, cancelEnabled: !model.removing, destructive: true, confirm: { model.confirmRemoval() }, cancel: { model.cancelRemoval() })
            .accessibilityIdentifier("app-lock-remove-actions")
    }
    /// The remaining wait as `m:ss`, rounded up so the last second still shows.
    static func countdown(_ remaining: Duration) -> String {
        let seconds = max(0, Int((remaining / .seconds(1)).rounded(.up)))
        return "\(seconds / 60):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)"
    }
}

private extension AppFailure {
    /// A wrong account code, with or without the count of tries left.
    var isWrongCode: Bool {
        if case .accountCodeWrong = self { return true }
        return self == .accountCode(.wrong)
    }
}
