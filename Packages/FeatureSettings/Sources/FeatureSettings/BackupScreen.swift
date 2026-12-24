// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import UniformTypeIdentifiers
import AppData
import RFDesign
import RFLocalization
/// Backup and restore (board MOB-G09, built from the Kit; no export of the board yet).
public struct BackupScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscardJobID: String?
    public let state: BackupState
    public let onAction: (BackupAction) -> Void
    public init(state: BackupState, onAction: @escaping (BackupAction) -> Void) { self.state = state; self.onAction = onAction }
    private func copy(_ key: String) -> String { FeatureSettingsStrings.text(key, locale: locale) }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(copy("settings.backup.title"), onBack: { dismiss() }, tag: "backup-header")
            ScrollView { LazyVStack(alignment: .leading, spacing: theme.gap) {
                if case .restored(let done) = state.step { restored(done) } else { overview }
            }.padding(theme.gap).frame(maxWidth: theme.column_max, alignment: .leading).frame(maxWidth: .infinity) }
        } }
            .privacySensitive().rfHidesNavigationBar()
            .fileImporter(isPresented: Binding(get: { state.importSelecting }, set: { if !$0 { onAction(.cancelImport) } }), allowedContentTypes: [.data]) { result in
                switch result { case .success(let url): onAction(.importSelected(url)); case .failure: onAction(.importFailed) }
            }
            .fileMover(isPresented: Binding(get: { state.exporting != nil }, set: { if !$0 && state.exporting != nil { onAction(.exportFinished(false)) } }), file: state.exporting?.shareURL) { result in
                if case .success = result { onAction(.exportFinished(true)) } else { onAction(.exportFinished(false)) }
            }
            .sheet(isPresented: Binding(get: { sheetVisible }, set: { if !$0 { onAction(.back) } })) {
                RFPage {
                    VStack(spacing: 0) {
                        KitPageHeader(
                            sheetTitle,
                            actionLabel: copy("settings.account.changeCode.cancel"),
                            onAction: { onAction(.back) },
                            tag: "backup-sheet-header"
                        )
                        ScrollView {
                            VStack(alignment: .leading, spacing: theme.gap) {
                                sheet
                                if state.busy { KitTipBar(copy("settings.busy"), icon: "loader-circle", loading: true) }
                                if let failure = state.failure { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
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
            .confirmationDialog(
                copy("settings.backup.delete.confirm.title"),
                isPresented: Binding(get: { confirmDiscardJobID != nil }, set: { if !$0 { confirmDiscardJobID = nil } }),
                titleVisibility: .visible
            ) {
                Button(copy("settings.backup.action.delete"), role: .destructive) {
                    if let id = confirmDiscardJobID { onAction(.discard(id)) }
                    confirmDiscardJobID = nil
                }
                Button(copy("settings.account.changeCode.cancel"), role: .cancel) { confirmDiscardJobID = nil }
            } message: {
                Text(copy("settings.backup.delete.confirm.message"))
            }
    }
    private var sheetVisible: Bool {
        switch state.step { case .createPassphrase, .importPassphrase, .installCode, .confirmMerge: true; case .overview, .restored: false }
    }
    private var sheetTitle: String {
        switch state.step {
        case .createPassphrase: copy("settings.backup.passphrase.title")
        case .importPassphrase: copy("settings.backup.verify.title")
        case .installCode: copy("settings.backup.install.code.title")
        case .confirmMerge: copy("settings.backup.install.merge.title")
        case .overview, .restored: copy("settings.backup.title")
        }
    }
    @ViewBuilder private var overview: some View {
        if !state.attended { KitTipBar(copy("settings.backup.connecting"), icon: "info", loading: true, tag: "backup-connecting") }
        if state.account != nil && !state.restoreOnly {
            KitSectionCard(copy("settings.backup.create.title")) {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy("settings.backup.create.body")).foregroundStyle(theme.secondary)
                    KitButton(copy("settings.backup.create.action"), action: { onAction(.startCreate) }, enabled: state.attended && !state.busy, tag: "backup-create")
                }
                .padding(theme.gap)
            }
        }
        KitSectionCard(copy("settings.backup.restore.title"), footer: copy("settings.backup.restore.limit")) {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(copy((state.account == nil || state.restoreOnly) ? "settings.backup.restore.newInstall" : "settings.backup.restore.body")).foregroundStyle(theme.secondary)
                KitButton(copy("settings.backup.restore.action"), action: { onAction(.selectImport) }, kind: .secondary, enabled: !state.busy, tag: "backup-import")
            }
            .padding(theme.gap)
        }
        if let failure = state.failure, !sheetVisible { RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) }
        if state.window.isEmpty {
            KitSectionCard(copy("settings.backup.jobs.title")) {
                if state.loading {
                    RFLoadingView().frame(maxWidth: .infinity).padding(theme.gap)
                } else {
                    Text(copy("settings.backup.jobs.empty")).foregroundStyle(theme.secondary).padding(theme.gap)
                }
            }
        } else {
            Text(copy("settings.backup.jobs.title")).rfFont(.caption).foregroundStyle(theme.secondary).padding(.horizontal, theme.gap)
            ForEach(state.window.rows) { job in jobRow(job).onAppear { if job.id == state.window.rows.last?.id { onAction(.loadMore) } } }
        }
    }
    @ViewBuilder private func jobRow(_ job: BackupRecord) -> some View {
        KitSectionCard {
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                KitRow(FeatureSettingsStrings.format("settings.backup.job.title", copy(job.kind == "backup" ? "settings.backup.kind.backup" : "settings.backup.kind.restore"), copy(Self.stateKey(job.state)), locale: locale),
                       icon: "database-backup",
                       value: detail(job), trailing: .none, tag: "backup-job-" + job.id)
                if job.isRunning, let fraction = fraction(job) {
                    ProgressView(value: fraction).padding(.horizontal, KitMetrics.gutter)
                }
                if job.installOutcomeUnknown && job.state == "verified" {
                    // Rule 7: the installation may have started. It is never offered again; wait for the job list, or discard the
                    // job and verify the backup again.
                    HStack(spacing: theme.gap) {
                        KitButton(copy("settings.backup.action.wait"), action: { onAction(.waitForInstall) }, kind: .secondary, size: .compact, enabled: !state.busy, tag: "backup-wait-" + job.id)
                        KitButton(copy("settings.backup.action.discardVerify"), action: { onAction(.discardAndVerify(job.id)) }, kind: .text, size: .compact, enabled: state.attended && !state.busy, tag: "backup-discard-verify-" + job.id)
                    }
                    .padding(.horizontal, KitMetrics.gutter)
                    .padding(.bottom, theme.gap)
                } else {
                    let hasActions = job.isRunning || job.state == "verified" || job.shareURL != nil || (job.kind == "backup" && job.failure?.code == "attachments_unavailable" && state.account != nil && !state.restoreOnly)
                    if hasActions {
                        HStack(spacing: theme.gap) {
                            if job.isRunning || job.state == "verified" { KitButton(copy("settings.backup.action.cancel"), action: { onAction(.cancelJob(job.id)) }, kind: .text, size: .compact, enabled: state.attended && !state.busy) }
                            if job.state == "verified" { KitButton(copy("settings.backup.action.install"), action: { onAction(.requestInstall(job.id)) }, size: .compact, enabled: state.attended && !state.busy) }
                            if job.shareURL != nil { KitButton(copy("settings.backup.action.save"), action: { onAction(.export(job.id)) }, kind: .secondary, size: .compact) }
                            if job.kind == "backup" && job.failure?.code == "attachments_unavailable" && state.account != nil && !state.restoreOnly {
                                KitButton(copy("settings.backup.action.allowMissing"), action: { onAction(.retryAllowingMissing) }, kind: .secondary, size: .compact, enabled: state.attended && !state.busy)
                            }
                            if job.shareURL != nil { KitButton(copy("settings.backup.action.delete"), action: { confirmDiscardJobID = job.id }, kind: .destructive, size: .compact, enabled: !state.busy) }
                        }
                        .padding(.horizontal, KitMetrics.gutter)
                        .padding(.bottom, theme.gap)
                    }
                }
            }
        }
    }
    private static func stateKey(_ state: String) -> String {
        switch state {
        case "preparing": "settings.backup.state.preparing"
        case "writing": "settings.backup.state.writing"
        case "verifying": "settings.backup.state.verifying"
        case "verified": "settings.backup.state.verified"
        case "installing": "settings.backup.state.installing"
        case "done": "settings.backup.state.done"
        case "cancelled": "settings.backup.state.cancelled"
        default: "settings.backup.state.failed"
        }
    }
    private func detail(_ job: BackupRecord) -> String? {
        if let failure = job.failure { return AppFailure.backup(BackupIssue.sdk(failure.code)).message(locale: locale) }
        if job.installOutcomeUnknown && job.state == "verified" { return AppFailure.backup(.installOutcomeUnknown).message(locale: locale) }
        if job.isRunning, let progress = job.progress {
            let done = ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.bytesDone), countStyle: .file)
            guard let total = progress.bytesTotal else { return FeatureSettingsStrings.format("settings.backup.progress.partial", done, locale: locale) }
            return FeatureSettingsStrings.format("settings.backup.progress.bytes", done, ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .file), locale: locale)
        }
        if job.kind == "restore", let label = job.accountLabel { return RFUntrustedText(label, kind: .identity).text }
        return nil
    }
    private func fraction(_ job: BackupRecord) -> Double? {
        guard let progress = job.progress, let total = progress.bytesTotal, total > 0 else { return nil }
        return min(1, Double(progress.bytesDone) / Double(total))
    }
    @ViewBuilder private var sheet: some View {
        switch state.step {
        case .createPassphrase:
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy("settings.backup.create.body"))
                    Text(copy("settings.backup.passphrase.rule")).rfFont(.caption).foregroundStyle(theme.secondary)
                    secureForm(.newArchive) {
                        onAction(.submitCreate(SensitiveSubmission(values: $0, archivePassphrase: .new)))
                    }
                }
                .padding(theme.gap)
            }
        case .importPassphrase:
            KitSectionCard {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy("settings.backup.verify.body"))
                    secureForm(.existingArchive) {
                        onAction(.submitVerify(SensitiveSubmission(values: $0, archivePassphrase: .existing)))
                    }
                }
                .padding(theme.gap)
            }
        case .installCode(let job):
            archiveFacts(job)
            KitSectionCard(footer: copy("settings.backup.install.code.help")) {
                VStack(alignment: .leading, spacing: theme.gap) {
                    Text(copy("settings.backup.install.code.body"))
                    secureForm(.newCode) {
                        onAction(.submitInstallCode(SensitiveSubmission(values: $0, accountCode: .new)))
                    }
                }
                .padding(theme.gap)
            }
            .accessibilityIdentifier("backup-install-code-help")
        case .confirmMerge(let job):
            archiveFacts(job)
            KitSectionCard {
                Text(copy("settings.backup.install.merge.fact"))
                    .foregroundStyle(theme.secondary)
                    .padding(theme.gap)
            }
            RFHostConfirmationActions(summary: FeatureSettingsStrings.sentence("settings.backup.install.merge.summary", [.identifier(job.accountID ?? "")], locale: locale),
                enabled: state.attended && !state.busy, cancelEnabled: !state.busy, confirm: { onAction(.confirmMerge(job.id)) }, cancel: { onAction(.back) }).id(job.id)
        case .overview, .restored: EmptyView()
        }
    }
    /// The authenticated preview: who, when, how it installs, and what the archive holds (job `counts`).
    @ViewBuilder private func archiveFacts(_ job: BackupRecord) -> some View {
        KitSectionCard {
            VStack(alignment: .leading, spacing: theme.gap / 2) {
                if let label = job.accountLabel { Text(untrusted: label).rfFont(.body, weight: .semibold) }
                if let created = job.archiveCreatedAt, created > 0 {
                    Text(FeatureSettingsStrings.format("settings.backup.archive.created", Date(timeIntervalSince1970: TimeInterval(created)).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)), locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary)
                }
                if let id = job.accountID { KitIdentifierText(id).textSelection(.enabled) }
                if job.merge == false { Text(copy("settings.backup.archive.newAccount")).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("backup-preview-new-account") }
            }
            .padding(theme.gap)
        }
        if let counts = job.counts { countFacts(copy("settings.backup.counts.archive"), counts, tag: "backup-preview-counts") }
    }
    /// One labelled number per category; numbers and sizes are formatted for the locale.
    private func countFacts(_ title: String, _ counts: BackupRecord.Counts, tag: String) -> some View {
        let number: (UInt64) -> String = { $0.formatted(.number.locale(locale)) }
        let size = Int64(clamping: counts.attachmentBytes).formatted(.byteCount(style: .file).locale(locale))
        return KitSectionCard(title, tag: tag) {
            KitKeyValueRow(copy("settings.backup.counts.contacts"), value: number(counts.contacts))
            KitKeyValueRow(copy("settings.backup.counts.conversations"), value: number(counts.conversations))
            KitKeyValueRow(copy("settings.backup.counts.messages"), value: number(counts.messages))
            KitKeyValueRow(copy("settings.backup.counts.groups"), value: number(counts.groups))
            KitKeyValueRow(copy("settings.backup.counts.tasks"), value: number(counts.tasks))
            KitKeyValueRow(copy("settings.backup.counts.attachments"), value: FeatureSettingsStrings.format("settings.backup.counts.attachmentsValue", number(counts.attachments), size, locale: locale), hairline: false)
        }
    }
    /// The secret editors of each sheet; UIKit owns the editor strings and the submission erases them.
    private enum SecretForm { case newArchive, existingArchive, newCode }
    @ViewBuilder private func secureForm(_ form: SecretForm, submit: @escaping ([String: String]) -> Void) -> some View {
        #if os(iOS)
        let fields: [RFSecureEntryField] = switch form {
        case .newArchive: [RFSecureEntryField(id: "passphrase", label: copy("settings.backup.passphrase.new")), RFSecureEntryField(id: "passphraseRepeat", label: copy("settings.backup.passphrase.repeat"))]
        case .existingArchive: [RFSecureEntryField(id: "passphrase", label: copy("settings.backup.passphrase.existing"))]
        case .newCode: [RFSecureEntryField(id: "passphrase", label: copy("settings.backup.install.code.new"), kind: .accountCode), RFSecureEntryField(id: "passphraseRepeat", label: copy("settings.backup.install.code.repeat"), kind: .accountCode)]
        }
        let action = switch form { case .newArchive: "settings.backup.create.action"; case .existingArchive: "settings.backup.verify.action"; case .newCode: "settings.backup.install.code.action" }
        RFSecureEntryForm(fields: fields, submitLabel: copy(action), enabled: state.attended && !state.busy, submit: submit)
        #else
        RFUnavailableView(title: copy("settings.backup.title"), message: AppFailure.unsupported.message(locale: locale))
        #endif
    }
    /// The done step, opened only once the installation is committed (the job reads done, or reconcile found the account).
    /// A new account is closed until it is unlocked with the new code, and while its networking is pending (still a
    /// successful restore) the recovery ceremony reconnects it to its node, after a confirmation. A merge offers neither.
    @ViewBuilder private func restored(_ done: BackupRestored) -> some View {
        KitStatusHero(icon: "check", tag: "backup-restored")
        Text(copy("settings.backup.restored.title")).rfFont(.page)
        if done.networkingPending {
            Text(copy("settings.backup.restored.body")).accessibilityIdentifier("backup-restored-networking")
        } else {
            Text(copy(done.newAccount ? "settings.backup.restored.bodyClosed" : "settings.backup.restored.merged"))
        }
        if let counts = done.restored { countFacts(copy("settings.backup.counts.restored"), counts, tag: "backup-restored-counts") }
        if let kept = done.keptNewer { countFacts(copy("settings.backup.counts.kept"), kept, tag: "backup-restored-kept") }
        if state.confirmingRecovery && done.networkingPending {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(copy("settings.networkingRecovery.confirm.title")).rfFont(.body, weight: .semibold).accessibilityAddTraits(.isHeader)
                Text(copy("settings.networkingRecovery.confirm.fact")).foregroundStyle(theme.secondary)
                RFHostConfirmationActions(summary: copy("settings.backup.restored.recoverNetworking"), confirmLabel: copy("settings.backup.restored.recoverNetworking"),
                    enabled: true, cancelEnabled: true, confirmTag: "confirm-recover-networking", cancelTag: "cancel-recover-networking",
                    confirm: { onAction(.confirmRecoverNetworking) }, cancel: { onAction(.cancelRecoverNetworking) })
            }.accessibilityElement(children: .contain).accessibilityIdentifier("backup-recover-networking-confirm")
        } else {
            KitButton(copy(done.newAccount ? "settings.backup.restored.action" : "settings.backup.restored.done"), action: { onAction(.finish) }, tag: "backup-restored-continue")
            if done.networkingPending {
                KitButton(copy("settings.backup.restored.recoverNetworking"), action: { onAction(.recoverNetworking) }, kind: .secondary, tag: "backup-restored-recover-networking")
            }
        }
    }
}
