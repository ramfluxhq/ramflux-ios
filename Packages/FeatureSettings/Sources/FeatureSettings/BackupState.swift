// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
/// Backup and restore (board MOB-G09). `account` is nil when restoring onto a new install.
public struct BackupState: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case overview
        /// New archive passphrase for a backup; `allowMissingAttachments` after an explicit retry.
        case createPassphrase(allowMissingAttachments: Bool)
        /// Passphrase of the picked archive.
        case importPassphrase(URL)
        /// A new six-digit code for an archive that becomes a new account.
        case installCode(BackupRecord)
        /// Host-drawn confirmation before merging an archive into the existing account.
        case confirmMerge(BackupRecord)
        /// An installation finished: the content is committed. A new account stays closed until it is unlocked with the
        /// code just set, and its networking may still be pending, which is a successful restore.
        case restored(BackupRestored)
    }
    public let account: String?
    /// True when entered from Onboarding "Restore from a backup" (hides "Back up this account").
    public let restoreOnly: Bool
    public var window = RowWindow<BackupRecord>()
    public var step: Step = .overview
    /// The attended subscription is live; the SDK refuses job requests until it is.
    public var attended = false
    public var loading = false
    public var busy = false
    public var failure: AppFailure?
    public var importSelecting = false
    /// The done step's confirmation before the networking recovery starts (it may sign out the account's other devices).
    public var confirmingRecovery = false
    /// The finished backup whose archive is being moved to a place the user picks.
    public var exporting: BackupRecord?
    public init(account: String?, restoreOnly: Bool = false) { self.account = account; self.restoreOnly = restoreOnly }
}
/// A finished installation, as the done step shows it.
public struct BackupRestored: Equatable, Sendable {
    /// The installed account.
    public let account: String
    /// The archive became a new account on this phone (false: it was merged into the open account).
    public let newAccount: Bool
    /// The installed account's networking; nil when not reported (an installation reconciled from the account list).
    public let networking: AccountNetworking?
    /// What the installation wrote, and the newer local values it kept, when the job reports them.
    public let restored: BackupRecord.Counts?
    public let keptNewer: BackupRecord.Counts?
    /// A new account that is not yet live reconnects to its node through the recovery ceremony.
    /// Recovery is offered only when the SDK reports `networking_pending` for a new account (as Settings requires), never for a
    /// merge or an unreported state.
    public var networkingPending: Bool { newAccount && networking == .networkingPending }
    public init(account: String, newAccount: Bool, networking: AccountNetworking? = nil, restored: BackupRecord.Counts? = nil, keptNewer: BackupRecord.Counts? = nil) {
        self.account = account; self.newAccount = newAccount; self.networking = networking; self.restored = restored; self.keptNewer = keptNewer
    }
    /// The done step of a finished restore job; nil when the job names no installed account.
    public init?(job: BackupRecord, newAccount: Bool) {
        guard job.kind == "restore", job.state == "done", let account = job.installedAccountID ?? (newAccount ? nil : job.accountID) else { return nil }
        self.init(account: account, newAccount: newAccount, networking: job.installedNetworking, restored: job.restored, keptNewer: job.keptNewer)
    }
}
public enum BackupAction: Equatable, Sendable, CustomStringConvertible {
    case appeared, disappeared, refresh, loadMore
    case startCreate, retryAllowingMissing, submitCreate(SensitiveSubmission)
    case selectImport, importSelected(URL), importFailed, cancelImport, submitVerify(SensitiveSubmission)
    case requestInstall(String), submitInstallCode(SensitiveSubmission), confirmMerge(String)
    case cancelJob(String), export(String), exportFinished(Bool), discard(String), back, finish
    /// A verified job whose installation has an unknown outcome: `waitForInstall` reads the job list again; `discardAndVerify`
    /// cancels the job and opens the file picker to verify the backup again. Nothing installs that job again.
    case waitForInstall, discardAndVerify(String)
    /// From the done step of a new account whose networking is pending: `recoverNetworking` opens the confirmation that the
    /// recovery may sign out the account's other devices; `confirmRecoverNetworking` starts the ceremony for that account and
    /// `cancelRecoverNetworking` closes the confirmation.
    case recoverNetworking, confirmRecoverNetworking, cancelRecoverNetworking
    public var description: String { "BackupAction" }
}
