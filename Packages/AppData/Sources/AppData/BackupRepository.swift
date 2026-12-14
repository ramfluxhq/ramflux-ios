// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
/// Backup and restore jobs (`account.backup.create/jobs/cancel`, `account.restore.verify/install`).
///
/// The SDK runs these jobs in process for an attended frontend only (`bus/backup_jobs/routing.rs`): the
/// connection must hold a subscription opened with `attended_frontend`. With an account that is the shared
/// account subscription (`observe(account:)`); without one (restoring onto a new install) it is the
/// daemon-scoped job stream (`NativeUpdateSource.observeBackupJobs()`). Callers keep the observation live
/// while they start, cancel or install a job. `account` is nil only for a new install.
///
/// A new install keeps the ids of the restore jobs it started on disk (no secret), so a relaunch after a process kill still
/// lists them and can tell what happened to an installation whose reply never arrived (`reconcile`). A lost reply is never
/// permission to install again.
public protocol BackupRepository: Sendable {
    /// Jobs of `account`, plus jobs this app session started; with no account, only the latter.
    func jobs(account: String?) async -> RepositoryResult<[BackupRecord]>
    /// The same jobs, newest first, behind the paged row interface (`account.backup.jobs` is unpaged).
    func jobsPage(account: String?, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<BackupRecord>>
    /// The attended subscription that admits job requests and reports job changes.
    func observe(account: String?) async -> RepositoryObservation
    /// Writes an archive into private storage, sealed with a new archive passphrase (`passphrase`).
    func create(account: String, credentials: SensitiveSubmission, allowMissingAttachments: Bool, operationID: String) async -> RepositoryResult<BackupRecord>
    /// Copies the picked archive into private storage (at most 256 MiB) and verifies it with its passphrase.
    func verify(account: String?, source: URL, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<BackupRecord>
    /// Installs a verified archive. Merging into an existing account takes no secret; a new account needs
    /// its new six-digit account code as `passphrase` (SDK `native_restore_setup`).
    func install(account: String?, expected: BackupRecord, credentials: SensitiveSubmission?, operationID: String) async -> RepositoryResult<BackupRecord>
    func cancel(account: String?, jobID: String, operationID: String) async -> RepositoryResult<Void>
    /// Deletes the private archive file of a finished job (written backup or imported copy).
    func discard(account: String?, job: BackupRecord) async -> RepositoryResult<Void>
    /// What became of a new-install installation this install asked for and has not seen finish (after a relaunch or a
    /// lost reply). Committed content is checked first (the account list), then the SDK's retained jobs. Needs the attended
    /// job subscription, like every job read.
    func reconcile(account: String?) async -> RepositoryResult<RestoreReconciliation>
}
/// The outcome `BackupRepository.reconcile` found for a pending new-install installation.
public enum RestoreReconciliation: Equatable, Sendable {
    /// No installation is waiting for an answer.
    case nothingPending
    /// The job is still listed and not finished; the job list follows it.
    case running
    /// The content is committed: the account exists on this phone, closed until it is unlocked with its new code.
    /// `networkingPending` is still a successful restore.
    /// `merge`: the archive was merged into an account this phone already had; it is never a new account.
    case committed(account: String, networking: AccountNetworking?, merge: Bool)
    /// The job is not listed and no committed account was found. A missing job is no proof that nothing happened (the SDK
    /// hides an app-locked account's jobs), so the mark is kept: the job is never installed again, and the person is asked
    /// to wait or to verify the archive again.
    case notCommitted
}
public actor NativeBackupRepository: BackupRepository {
    /// Session key for jobs started before any account exists.
    private static let newInstall = ""
    private let gateway: ProxyGateway
    private let files: BackupFiles
    private let updates: NativeUpdateSource
    private var ownedJobs: [String: Set<String>] = [:]
    private var paths: [String: String] = [:]
    private let pager = SnapshotPager<BackupRecord>()
    /// `now` is the wall clock install marks are set and expired by (rule 7, expiry); tests pass their own.
    public init(client: RamfluxClient, directory: URL, updates: NativeUpdateSource, now: @escaping @Sendable () -> Date = { Date() }) {
        gateway = ProxyGateway(proxy: SDKProxy(client: client)); files = BackupFiles(root: directory, now: now); self.updates = updates
    }
    public func observe(account: String?) async -> RepositoryObservation {
        if let account { return await updates.observe(account: account, filter: ObservationFilter(domains: [.backup, .account])) }
        return await updates.observeBackupJobs()
    }
    public func jobs(account: String?) async -> RepositoryResult<[BackupRecord]> {
        do {
            let body = try await gateway.call(.accountBackupJobs, account: account)
            var owned = ownedJobs[account ?? Self.newInstall] ?? []
            // A relaunch forgets the in-memory ids; the restore jobs this install started are also kept on disk. Expired marks
            // are already cleared in what is read here, before the listing marks or settles anything.
            let records = await files.pendingRestores()
            let pending = records.filter { $0.scope == nil }
            if account == nil { owned.formUnion(pending.map(\.jobID)) }
            var rows = try ProxyGateway.rows(body, "jobs").map(map).filter { (account != nil && $0.accountID == account) || owned.contains($0.id) }
            guard Set(rows.map(\.id)).count == rows.count else { throw AppFailure.invalidData }
            if account == nil, !pending.isEmpty { await notePreviews(rows) }
            // A verified job whose installation has an unknown outcome is marked, and never offered for installation again.
            let marked = Set(records.filter { $0.installRequested && $0.scope == account }.map(\.jobID))
            for index in rows.indices where rows[index].state == "verified" && marked.contains(rows[index].id) { rows[index].installOutcomeUnknown = true }
            // In an open account the job list itself settles a mark, but only on positive evidence: the job is listed in a
            // state other than `verified`, so nothing can install it again. A job missing from the listing keeps its mark: the
            // SDK hides an app-locked account's jobs from a successful listing, so absence proves nothing. A new install's marks
            // are settled by `reconcile`.
            if let account {
                let settled = marked.filter { id in rows.contains { $0.id == id && $0.state != "verified" } }
                if !settled.isEmpty { _ = try? await files.updatePendingRestores { entries in entries.removeAll { $0.scope == account && settled.contains($0.jobID) } } }
            }
            return .success(rows.sorted { $0.sequence > $1.sequence })
        } catch { return .failure(Self.failure(error)) }
    }
    public func jobsPage(account: String?, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<BackupRecord>> {
        await pager.page(cursor: cursor, limit: limit, read: { await self.jobs(account: account) })
    }
    public func create(account: String, credentials: SensitiveSubmission, allowMissingAttachments: Bool, operationID: String) async -> RepositoryResult<BackupRecord> {
        defer { credentials.erase() }
        if let issue = credentials.archivePassphraseIssue { return .failure(.backup(issue)) }
        guard let fields = credentials.take(), fields["passphrase"] != nil else { return .failure(.backup(.passphraseEmpty)) }
        do {
            let path = try await files.exportPath()
            let body = try await gateway.call(.accountBackupCreate, account: account, body: .object(["output_path": .string(path.path), "allow_missing_attachments": .bool(allowMissingAttachments)]), operationID: operationID, secrets: fields)
            return .success(own(try map(body), account: account))
        } catch { return .failure(Self.failure(error)) }
    }
    public func verify(account: String?, source: URL, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<BackupRecord> {
        defer { credentials.erase() }
        if let issue = credentials.archivePassphraseIssue { return .failure(.backup(issue)) }
        guard let fields = credentials.take(), fields["passphrase"] != nil else { return .failure(.backup(.passphraseEmpty)) }
        var copied: URL?
        do {
            let path = try await files.copyImport(source); copied = path
            let body = try await gateway.call(.accountRestoreVerify, account: account, body: .object(["input_path": .string(path.path)]), operationID: operationID, secrets: fields)
            let row = own(try map(body), account: account)
            if account == nil { try? await remember(PendingRestore(jobID: row.id, accountID: row.accountID, merge: row.merge, installRequested: false)) }
            return .success(row)
        } catch {
            // A refused request started no job, so nothing else will ever remove the private copy.
            if let copied { await files.remove(path: copied.path) }
            return .failure(Self.failure(error, otherAccountLock: true))
        }
    }
    public func install(account: String?, expected: BackupRecord, credentials: SensitiveSubmission?, operationID: String) async -> RepositoryResult<BackupRecord> {
        defer { credentials?.erase() }
        guard expected.kind == "restore", expected.state == "verified", expected.accountID != nil, let merge = expected.merge else { return .failure(.invalidInput) }
        var secrets: [String: SecretField] = [:]
        if merge {
            // The SDK refuses a setup secret when the archive merges into an existing account.
            guard credentials == nil else { return .failure(.invalidInput) }
        } else {
            guard let credentials else { return .failure(.backup(.restoreSetupRequired)) }
            if let issue = credentials.accountCodeIssue { return .failure(.accountCode(issue)) }
            guard let fields = credentials.take(), fields["passphrase"] != nil else { return .failure(.backup(.restoreSetupRequired)) }
            secrets = fields
        }
        switch await jobs(account: account) {
        case .failure(let failure): return .failure(failure)
        case .success(let rows):
            guard rows.contains(where: { $0.id == expected.id && $0.sequence == expected.sequence && $0.state == "verified" && $0.accountID == expected.accountID && $0.merge == merge }) else { return .failure(.invalidData) }
        }
        do {
            // An installation whose reply was lost may have been admitted: it is followed, never sent again, in a new install
            // and in an open account alike. The check and the mark are one step on the record, and a record that cannot be
            // read refuses the installation.
            let entry = { var entry = PendingRestore(jobID: expected.id, accountID: expected.accountID, merge: merge, installRequested: true); entry.scope = account; return entry }()
            // The marks are a bounded set: when it is full the installation is refused, and no mark is ever dropped for it.
            // The record reaches this check with expired marks cleared, so an expired mark neither refuses its job nor holds
            // a place in the set; the new mark carries the time it is set.
            let refusal: AppFailure?
            do {
                let markedAt = files.now()
                refusal = try await files.updatePendingRestores { entries -> AppFailure? in
                    var entry = entry; entry.markedAt = markedAt
                    if entries.contains(where: { $0.jobID == entry.jobID && $0.installRequested }) { return .outcomeUnknown }
                    guard entries.count(where: \.installRequested) < BackupFiles.markLimit else { return .backup(.unknownInstallsFull) }
                    entries.removeAll { $0.jobID == entry.jobID }
                    guard BackupFiles.makeRoom(in: &entries) else { return .backup(.unknownInstallsFull) }
                    entries.append(entry); return nil
                }
            } catch { return .failure(.localStorage) }
            if let refusal { return .failure(refusal) }
        }
        do { return .success(try map(await gateway.call(.accountRestoreInstall, account: account, body: .object(["job_id": .string(expected.id)]), operationID: operationID, secrets: secrets))) }
        catch {
            let failure = Self.failure(error, otherAccountLock: true)
            // A typed preflight refusal started nothing and keeps the verified job: the same job can be installed again. A
            // refusal the SDK reports with an unknown effect keeps the mark; reconcile decides what happened.
            if Self.startedNothing(failure, error: error) { await forget([expected.id]) }
            return .failure(failure)
        }
    }
    public func cancel(account: String?, jobID: String, operationID: String) async -> RepositoryResult<Void> {
        switch await jobs(account: account) {
        case .failure(let failure): return .failure(failure)
        case .success(let rows):
            guard rows.contains(where: { $0.id == jobID && ["preparing", "writing", "verifying", "verified"].contains($0.state) }) else { return .failure(.invalidInput) }
        }
        do {
            _ = try await gateway.call(.accountBackupCancel, account: account, body: .object(["job_id": .string(jobID)]), operationID: operationID)
            await forget([jobID])
            return .success(())
        }
        catch { return .failure(Self.failure(error, otherAccountLock: true)) }
    }
    public func discard(account: String?, job: BackupRecord) async -> RepositoryResult<Void> {
        guard job.isTerminal, ownedJobs[account ?? Self.newInstall]?.contains(job.id) == true || job.accountID == account else { return .failure(.invalidInput) }
        if let path = paths[job.id] ?? job.shareURL?.path { await files.remove(path: path) }
        paths[job.id] = nil
        if account == nil { await forget([job.id]) }
        return .success(())
    }
    public func reconcile(account: String?) async -> RepositoryResult<RestoreReconciliation> {
        guard account == nil else { return .success(.nothingPending) }
        let pending: [PendingRestore]
        do { pending = try await files.updatePendingRestores { $0 }.filter { $0.installRequested && $0.scope == nil } } catch { return .failure(.localStorage) }
        guard !pending.isEmpty else { return .success(.nothingPending) }
        do {
            // Committed content first: a new-install archive's account exists on this phone only once its generation is committed.
            if let committed = try await committedAccount(pending) { return .success(committed) }
            let jobs = try ProxyGateway.rows(try await gateway.call(.accountBackupJobs), "jobs").map(map)
            var unlisted = false, finished: [String] = [], running = false
            for entry in pending {
                // A missing job keeps its mark: the listing hides an app-locked account's jobs, so absence proves nothing.
                guard let row = jobs.first(where: { $0.id == entry.jobID }) else { unlisted = true; continue }
                // The install request carried the merge mode; a merge restored into an account this phone already had.
                let merge = entry.merge ?? row.merge ?? false
                if row.state == "done", let id = row.installedAccountID ?? (merge ? row.accountID : nil) {
                    await forget([entry.jobID]); return .success(.committed(account: id, networking: row.installedNetworking, merge: merge))
                }
                // A failed or cancelled job stays listed with its reason; the job list shows it.
                if row.isTerminal { finished.append(entry.jobID) } else { running = true }
            }
            // Listed in a finished state is positive evidence; only those marks are cleared.
            await forget(finished)
            if running { return .success(.running) }
            guard unlisted else { return .success(.nothingPending) }
            // The installation may have committed after the account list was read and before the job left the listing (an SDK
            // restart in between): the account list is read again before the job is reported as not committed.
            if let committed = try await committedAccount(pending) { return .success(committed) }
            return .success(.notCommitted)
        } catch { return .failure(Self.failure(error)) }
    }
    /// A pending new-account installation whose account the account list holds: its content is committed. That is positive
    /// evidence for the job only when it is the one marked job naming that account, so only then is its mark cleared; with
    /// several, the account says nothing about which of them committed, and each keeps its mark until the job list settles it.
    private func committedAccount(_ pending: [PendingRestore]) async throws -> RestoreReconciliation? {
        let list = try await gateway.call(.accountList)
        let listed = Set(try ProxyGateway.rows(list, "accounts").compactMap { $0["id"]?.string })
        for entry in pending where entry.merge == false {
            guard let id = entry.accountID, listed.contains(id) else { continue }
            if pending.count(where: { $0.accountID == id }) == 1 { await forget([entry.jobID]) }
            let detail = (try? ProxyGateway.rows(list, "account_details"))?.first { ($0["local_account_id"]?.string ?? $0["id"]?.string) == id }
            return .committed(account: id, networking: detail?["networking"]?.string.flatMap(AccountNetworking.init(rawValue:)), merge: false)
        }
        return nil
    }
    /// A refusal the SDK or the local pre-check named, after which nothing was started.
    static func definite(_ failure: AppFailure) -> Bool {
        switch failure { case .backup, .accountCode, .invalidInput: true; default: false }
    }
    /// A definite refusal whose effect the SDK did not report as unknown: only then may the install mark be cleared.
    static func startedNothing(_ failure: AppFailure, error: any Error) -> Bool {
        guard definite(failure) else { return false }
        if let core = error as? CoreFailure { return core.effect != .unknown }
        return error is AppFailure
    }
    /// Records a job this new install started. An install mark already held for the same job id is kept: only positive
    /// evidence clears a mark. A full record makes room by dropping its oldest unmarked entry; when every entry is a mark the
    /// job is not recorded (it is listed for this session only) rather than dropping one.
    private func remember(_ entry: PendingRestore) async throws {
        try await files.updatePendingRestores { entries in
            if entries.contains(where: { $0.jobID == entry.jobID && $0.installRequested }) { return }
            entries.removeAll { $0.jobID == entry.jobID }
            guard BackupFiles.makeRoom(in: &entries) else { return }
            entries.append(entry)
        }
    }
    private func forget(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        _ = try? await files.updatePendingRestores { entries in entries.removeAll { ids.contains($0.jobID) } }
    }
    /// A pending record learns the account and merge mode once its archive is authenticated. The change is made on the
    /// record as it is now, never on an earlier snapshot, so a fresh install mark is kept.
    private func notePreviews(_ rows: [BackupRecord]) async {
        let previews = rows.compactMap { row in row.accountID.map { (row.id, $0, row.merge) } }
        _ = try? await files.updatePendingRestores { entries in
            entries = entries.map { entry in
                guard entry.scope == nil, entry.accountID == nil, let preview = previews.first(where: { $0.0 == entry.jobID }) else { return entry }
                var entry = entry; entry.accountID = preview.1; entry.merge = preview.2; return entry
            }
        }
    }
    private func own(_ row: BackupRecord, account: String?) -> BackupRecord {
        ownedJobs[account ?? Self.newInstall, default: []].insert(row.id); return row
    }
    /// `otherAccountLock`: the call is refused for every account while any other account is app-locked, so an `app_locked` refusal
    /// means nothing started and says so, instead of an unknown outcome. It never marks the open account locked.
    static func failure(_ error: any Error, otherAccountLock: Bool = false) -> AppFailure {
        if otherAccountLock, AppFailure.isAppLocked(error) { return .backup(.otherAccountLocked) }
        if let failure = error as? CoreFailure {
            let code = failure.reasonCode ?? failure.response?["error"]?["code"]?.string
            if failure.response?["error"]?["code"]?.string == "CapabilityDenied" { return .backup(.attendanceRequired) }
            if let code, code != "BackupRefused", BackupIssue.sdk(code) != .other { return .backup(BackupIssue.sdk(code)) }
        }
        return AppFailure.map(error)
    }
    private func map(_ response: JSONValue) throws -> BackupRecord {
        let body = response["job"] ?? response
        let kind = try ProxyGateway.text(body, "kind"), state = try ProxyGateway.text(body, "state")
        guard ["backup","restore"].contains(kind), ["preparing","writing","verifying","verified","installing","done","failed","cancelled"].contains(state) else { throw AppFailure.invalidData }
        guard let sequence = Self.unsigned(body["seq"]) else { throw AppFailure.invalidData }
        let id = try ProxyGateway.text(body, "job_id")
        let privateFile = body["path"]?.string.flatMap { files.shareURL(path: $0) }
        if let privateFile { paths[id] = privateFile.path }
        let share = kind == "backup" && state == "done" ? privateFile : nil
        let progress = body["progress"].flatMap { value -> BackupRecord.Progress? in
            guard let category = value["category"]?.string, let items = Self.unsigned(value["items_done"]), let bytes = Self.unsigned(value["bytes_done"]) else { return nil }
            return BackupRecord.Progress(category: category, itemsDone: items, itemsTotal: Self.unsigned(value["items_total"]), bytesDone: bytes, bytesTotal: Self.unsigned(value["bytes_total"]))
        }
        let failure = body["error"].flatMap { value -> BackupRecord.Failure? in
            guard let code = value["code"]?.string else { return nil }
            return BackupRecord.Failure(code: code, retryable: value["retryable"]?.bool ?? false, neededBytes: Self.unsigned(value["needed_bytes"]),
                availableBytes: Self.unsigned(value["available_bytes"]), unavailableCount: Self.unsigned(value["unavailable_count"]))
        }
        let label = body["archive"]?["account_label"]?.string.map { String($0.prefix(256)) }
        let networking = body["installed_account"]?["networking"]?.string.flatMap(AccountNetworking.init(rawValue:))
        return BackupRecord(id: id, kind: kind, state: state, sequence: sequence,
            accountID: body["archive"]?["local_account_id"]?.string ?? body["installed_account"]?["local_account_id"]?.string,
            merge: body["archive"]?["merge"]?.bool, shareURL: share, progress: progress, failure: failure, accountLabel: label,
            archiveCreatedAt: Self.unsigned(body["archive"]?["created_at"]), archiveBytes: Self.unsigned(body["archive_bytes"]),
            installedAccountID: body["installed_account"]?["local_account_id"]?.string,
            counts: Self.counts(body["counts"]), restored: Self.counts(body["restored"]), keptNewer: Self.counts(body["kept_newer"]), installedNetworking: networking)
    }
    /// Protocol `BackupCounts`: all eight fields or none.
    private static func counts(_ value: JSONValue?) -> BackupRecord.Counts? {
        guard let value, let contacts = unsigned(value["contacts"]), let conversations = unsigned(value["conversations"]), let messages = unsigned(value["messages"]),
              let groups = unsigned(value["groups"]), let surfaces = unsigned(value["surfaces"]), let tasks = unsigned(value["tasks"]),
              let attachments = unsigned(value["attachments"]), let bytes = unsigned(value["attachment_bytes"]) else { return nil }
        return BackupRecord.Counts(contacts: contacts, conversations: conversations, messages: messages, groups: groups, surfaces: surfaces, tasks: tasks, attachments: attachments, attachmentBytes: bytes)
    }
    private static func unsigned(_ value: JSONValue?) -> UInt64? {
        switch value { case .unsigned(let value): value; case .string(let value): UInt64(value); case .number(let value): UInt64(exactly: value); default: nil }
    }
}
public struct UnavailableBackupRepository: BackupRepository {
    public init() {}
    public func jobs(account: String?) async -> RepositoryResult<[BackupRecord]> { .failure(.sdkUnavailable) }
    public func observe(account: String?) async -> RepositoryObservation { RepositoryObservation(failure: .sdkUnavailable) }
    public func jobsPage(account: String?, cursor: String?, limit: Int) async -> RepositoryResult<RowPage<BackupRecord>> { .failure(.sdkUnavailable) }
    public func create(account: String, credentials: SensitiveSubmission, allowMissingAttachments: Bool, operationID: String) async -> RepositoryResult<BackupRecord> { credentials.erase(); return .failure(.sdkUnavailable) }
    public func verify(account: String?, source: URL, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<BackupRecord> { credentials.erase(); return .failure(.sdkUnavailable) }
    public func install(account: String?, expected: BackupRecord, credentials: SensitiveSubmission?, operationID: String) async -> RepositoryResult<BackupRecord> { credentials?.erase(); return .failure(.sdkUnavailable) }
    public func cancel(account: String?, jobID: String, operationID: String) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func discard(account: String?, job: BackupRecord) async -> RepositoryResult<Void> { .failure(.sdkUnavailable) }
    public func reconcile(account: String?) async -> RepositoryResult<RestoreReconciliation> { .failure(.sdkUnavailable) }
}
