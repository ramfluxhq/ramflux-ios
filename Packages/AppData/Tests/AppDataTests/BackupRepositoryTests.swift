// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Span Brain
import Foundation
import Synchronization
import Testing
import RamfluxCore
@testable import AppData

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}
private func repository(_ transport: ProxyTransport, _ directory: URL) -> NativeBackupRepository {
    let client = RamfluxClient(transport: transport)
    return NativeBackupRepository(client: client, directory: directory.appendingPathComponent("private"), updates: NativeUpdateSource(client: client))
}
private func restoreRow(id: String = "job", state: String = "verified", merge: Bool, account: String = "a", seq: UInt64 = 7) -> JSONValue {
    .object(["job_id": .string(id), "kind": .string("restore"), "state": .string(state), "seq": .unsigned(seq),
             "archive": .object(["local_account_id": .string(account), "merge": .bool(merge), "account_label": .string("Ada"), "created_at": .unsigned(1_700_000_000)])])
}
private func methods(_ transport: ProxyTransport) -> [String] { transport.calls.withLock { $0.map(\.method) } }
/// Verifies an archive on a new install, as the restore flow always does before an installation.
private func verifyNewInstall(_ backups: NativeBackupRepository, _ directory: URL) async throws -> Bool {
    let source = directory.appendingPathComponent(UUID().uuidString + ".rfb"); try Data([9]).write(to: source)
    guard case .success = await backups.verify(account: nil, source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: UUID().uuidString) else { return false }
    return true
}

@Suite(.timeLimit(.minutes(1))) struct BackupRepositoryTests {
    @Test func mergeInstallSendsNoSecretAndChecksTheCurrentProjection() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: true, seq: UInt64.max)
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.verify", "account.restore.install": .object(["job": row])
            case "account.backup.jobs": .object(["jobs": .array([row])])
            default: .object([:])
            }
        }
        let backups = repository(transport, directory)
        let source = directory.appendingPathComponent("source.rfb"); try Data([1, 2, 3]).write(to: source)
        guard case .success(let verified) = await backups.verify(account: "a", source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: "verify") else { Issue.record("verify refused"); return }
        #expect(verified.sequence == UInt64.max); #expect(verified.merge == true); #expect(verified.accountLabel == "Ada"); #expect(verified.archiveCreatedAt == 1_700_000_000)
        let stale = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 1, accountID: "a", merge: true)
        guard case .failure(.invalidData) = await backups.install(account: "a", expected: stale, credentials: nil, operationID: "stale") else { Issue.record("stale job accepted"); return }
        guard case .failure(.invalidInput) = await backups.install(account: "a", expected: verified, credentials: SensitiveSubmission(values: ["passphrase": "246810"]), operationID: "secret") else { Issue.record("merge accepted a setup secret"); return }
        #expect(!methods(transport).contains("account.restore.install"))
        guard case .success = await backups.install(account: "a", expected: verified, credentials: nil, operationID: "install") else { Issue.record("exact job refused"); return }
        guard case .success(let others) = await backups.jobs(account: "another") else { Issue.record("listing failed"); return }
        #expect(others.isEmpty)
    }
    @Test func newInstallRestoreListsOnlyOwnJobsAndNeedsAValidNewAccountCode() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: false, account: "restore-x")
        let foreign = restoreRow(id: "foreign", merge: false, account: "restore-y")
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.verify": .object(["job": row])
            case "account.restore.install": .object(["job": restoreRow(state: "installing", merge: false, account: "restore-x")])
            case "account.backup.jobs": .object(["jobs": .array([foreign, row])])
            default: .object([:])
            }
        }
        let backups = repository(transport, directory)
        let source = directory.appendingPathComponent("source.rfb"); try Data([9]).write(to: source)
        guard case .success(let verified) = await backups.verify(account: nil, source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: "v") else { Issue.record("verify refused"); return }
        #expect(transport.calls.withLock { $0.last?.accountID } == nil)
        guard case .success(let listed) = await backups.jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(listed.map(\.id) == ["job"])
        guard case .failure(.backup(.restoreSetupRequired)) = await backups.install(account: nil, expected: verified, credentials: nil, operationID: "i0") else { Issue.record("install without a code accepted"); return }
        let trivial = SensitiveSubmission(values: ["passphrase": "123456", "passphraseRepeat": "123456"], accountCode: .new)
        guard case .failure(.accountCode(.trivial)) = await backups.install(account: nil, expected: verified, credentials: trivial, operationID: "i1") else { Issue.record("trivial code accepted"); return }
        #expect(!methods(transport).contains("account.restore.install"))
        let code = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .success(let installing) = await backups.install(account: nil, expected: verified, credentials: code, operationID: "i2") else { Issue.record("valid code refused"); return }
        #expect(installing.state == "installing")
        #expect(transport.calls.withLock { $0.last?.method } == "account.restore.install")
    }
    @Test func archivePassphrasePrecheckNeverReachesTheSDK() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let transport = ProxyTransport { _ in .object([:]) }
        let backups = repository(transport, directory)
        let short = SensitiveSubmission(values: ["passphrase": "short", "passphraseRepeat": "short"], archivePassphrase: .new)
        guard case .failure(.backup(.passphraseTooShort)) = await backups.create(account: "a", credentials: short, allowMissingAttachments: false, operationID: "c1") else { Issue.record("short passphrase accepted"); return }
        let mismatch = SensitiveSubmission(values: ["passphrase": "correct horse battery", "passphraseRepeat": "correct horse battery!"], archivePassphrase: .new)
        guard case .failure(.backup(.passphraseMismatch)) = await backups.create(account: "a", credentials: mismatch, allowMissingAttachments: false, operationID: "c2") else { Issue.record("mismatch accepted"); return }
        guard case .failure(.backup(.passphraseEmpty)) = await backups.verify(account: "a", source: directory, credentials: SensitiveSubmission(values: [:], archivePassphrase: .existing), operationID: "v") else { Issue.record("empty accepted"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
    }
    @Test func createParsesProgressAndFailureAndAllowsMissingAttachmentsOnRequest() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row: JSONValue = .object(["job_id": .string("b"), "kind": .string("backup"), "state": .string("failed"), "seq": .number(3),
            "progress": .object(["category": .string("messages"), "items_done": .number(4), "items_total": .number(9), "bytes_done": .number(100)]),
            "error": .object(["code": .string("attachments_unavailable"), "unavailable_count": .number(2)])])
        let transport = ProxyTransport { request in request.method == "account.backup.create" ? .object(["job": row]) : .object(["jobs": .array([row])]) }
        let backups = repository(transport, directory)
        let valid = SensitiveSubmission(values: ["passphrase": "a long archive passphrase", "passphraseRepeat": "a long archive passphrase"], archivePassphrase: .new)
        guard case .success(let job) = await backups.create(account: "a", credentials: valid, allowMissingAttachments: true, operationID: "c") else { Issue.record("create refused"); return }
        #expect(job.progress == BackupRecord.Progress(category: "messages", itemsDone: 4, itemsTotal: 9, bytesDone: 100))
        #expect(job.failure?.code == "attachments_unavailable"); #expect(job.failure?.unavailableCount == 2); #expect(job.isTerminal)
        let body = transport.calls.withLock { $0.last?.body }
        #expect(body?["allow_missing_attachments"] == .bool(true))
        #expect(body?["output_path"]?.string?.hasPrefix(directory.appendingPathComponent("private").path) == true)
        guard case .success(let listed) = await backups.jobs(account: "a"), case .success(let unrelated) = await backups.jobs(account: "unrelated") else { Issue.record("listing failed"); return }
        #expect(listed.map(\.id) == ["b"]); #expect(unrelated.isEmpty)
    }
    @Test func refusalsMapToTypedBackupIssuesAndARefusedVerifyLeavesNoCopy() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let reply = Mutex<JSONValue>(.object(["code": .string("CapabilityDenied")]))
        let transport = ProxyTransport { _ in
            throw CoreFailure(code: 7, effect: .none, response: .object(["error": reply.withLock { $0 }]))
        }
        let backups = repository(transport, directory)
        let source = directory.appendingPathComponent("source.rfb"); try Data([1]).write(to: source)
        let passphrase = { SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing) }
        guard case .failure(.backup(.attendanceRequired)) = await backups.verify(account: nil, source: source, credentials: passphrase(), operationID: "v1") else { Issue.record("capability denial not typed"); return }
        reply.withLock { $0 = .object(["code": .string("BackupRefused"), "reason_code": .string("wrong_passphrase")]) }
        let wrong = CoreFailure(code: 7, effect: .none, reasonCode: "wrong_passphrase")
        #expect(NativeBackupRepository.failure(wrong) == .backup(.wrongPassphrase))
        #expect(NativeBackupRepository.failure(CoreFailure(code: 7, effect: .none, response: .object(["error": .object(["code": .string("too_common")])]))) == .backup(.passphraseTooCommon))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("private").path)
        #expect(leftovers.isEmpty)
    }
    /// Another account's app lock refuses restore and cancel for every account. Nothing started, so the answer is a definite
    /// sentence, never "outcome not confirmed", and no lock call is made for the open account.
    @Test func anotherAccountsAppLockIsADefiniteRefusalOfRestoreAndCancel() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: true)
        let refused = CoreFailure(code: 5, effect: .unknown, operationID: "op", reasonCode: "app_locked", reason: "app_locked")
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.backup.jobs": .object(["jobs": .array([row])])
            case "account.restore.verify", "account.restore.install", "account.backup.cancel": throw refused
            default: .object([:])
            }
        }
        let backups = repository(transport, directory)
        // Without the mapping the bridge's unknown effect would read as an unconfirmed outcome.
        #expect(AppFailure.map(refused) == .outcomeUnknown)
        let source = directory.appendingPathComponent("source.rfb"); try Data([1]).write(to: source)
        guard case .failure(let verify) = await backups.verify(account: nil, source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: "v") else { Issue.record("verify accepted"); return }
        #expect(verify == .backup(.otherAccountLocked))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(let install) = await backups.install(account: "a", expected: verified, credentials: nil, operationID: "i") else { Issue.record("install accepted"); return }
        #expect(install == .backup(.otherAccountLocked))
        guard case .failure(let cancel) = await backups.cancel(account: "a", jobID: "job", operationID: "c") else { Issue.record("cancel accepted"); return }
        #expect(cancel == .backup(.otherAccountLocked))
        #expect(AppFailure.backup(.otherAccountLocked).message(locale: Locale(identifier: "en")) == "Unlock your other accounts first, then restore from backup.")
        #expect(AppFailure.backup(.otherAccountLocked).message(locale: Locale(identifier: "zh-Hans")) == "请先解锁其他账户，再从备份恢复。")
        #expect(!methods(transport).contains { $0.hasPrefix("account.app_lock.") })
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("private").path)
        #expect(leftovers.isEmpty)
    }
    /// The preview carries the archive's counts; a finished installation its restored and kept counts and the installed
    /// account's networking (`networking_pending` is a successful result).
    @Test func jobRowsCarryCountsAndInstalledNetworking() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let counts: JSONValue = .object(["contacts": .unsigned(2), "conversations": .unsigned(3), "messages": .unsigned(40), "groups": .unsigned(1), "surfaces": .unsigned(3),
                                         "tasks": .unsigned(0), "attachments": .unsigned(5), "attachment_bytes": .unsigned(2_048)])
        let partial: JSONValue = .object(["contacts": .unsigned(2)])
        let done: JSONValue = .object(["job_id": .string("job"), "kind": .string("restore"), "state": .string("done"), "seq": .unsigned(9), "counts": counts, "restored": counts, "kept_newer": partial,
            "archive": .object(["local_account_id": .string("restore-x"), "merge": .bool(false), "created_at": .unsigned(1)]),
            "installed_account": .object(["local_account_id": .string("restore-x"), "networking": .string("networking_pending")])])
        let transport = ProxyTransport { _ in .object(["jobs": .array([done])]) }
        guard case .success(let rows) = await repository(transport, directory).jobs(account: "restore-x"), let row = rows.first else { Issue.record("listing failed"); return }
        let expected = BackupRecord.Counts(contacts: 2, conversations: 3, messages: 40, groups: 1, surfaces: 3, tasks: 0, attachments: 5, attachmentBytes: 2_048)
        #expect(row.counts == expected); #expect(row.restored == expected)
        // Counts are all eight fields or none.
        #expect(row.keptNewer == nil)
        #expect(row.installedAccountID == "restore-x"); #expect(row.installedNetworking == .networkingPending); #expect(row.merge == false)
    }
    /// A relaunch (a new repository over the same private directory) still lists the restore jobs this install started, and
    /// never another install's.
    @Test func newInstallJobIdsSurviveARelaunch() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(state: "verifying", merge: false, account: "restore-x")
        let foreign = restoreRow(id: "foreign", merge: false, account: "restore-y")
        let transport = ProxyTransport { request in request.method == "account.restore.verify" ? .object(["job": row]) : .object(["jobs": .array([foreign, row])]) }
        let source = directory.appendingPathComponent("source.rfb"); try Data([9]).write(to: source)
        guard case .success = await repository(transport, directory).verify(account: nil, source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: "v") else { Issue.record("verify refused"); return }
        guard case .success(let listed) = await repository(transport, directory).jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(listed.map(\.id) == ["job"])
        let record = try String(contentsOf: directory.appendingPathComponent("private/state/pending-restores.json"), encoding: .utf8)
        #expect(!record.contains("archive")); #expect(!record.contains(source.path))
    }
    /// A lost install reply is never answered with a second installation; a typed preflight refusal leaves the same verified
    /// job installable (`restore_setup_required` resumes it).
    @Test func aLostInstallReplyBlocksReinstallAndATypedRefusalDoesNot() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: false, account: "restore-x")
        let refusal = Mutex<CoreFailure?>(CoreFailure(code: 7, effect: .none, reasonCode: "restore_setup_required"))
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": if let failure = refusal.withLock({ $0 }) { throw failure }; return .object(["job": row])
            case "account.restore.verify": return .object(["job": row])
            default: return .object(["jobs": .array([row])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        guard case .failure(.backup(.restoreSetupRequired)) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "i1") else { Issue.record("refusal not typed"); return }
        refusal.withLock { $0 = CoreFailure(code: 5, effect: .unknown, operationID: "op") }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "i2") else { Issue.record("lost reply not unknown"); return }
        refusal.withLock { $0 = nil }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: verified, credentials: code(), operationID: "i3") else { Issue.record("reinstalled after a lost reply"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 2)
    }
    /// After a relaunch, committed content decides first (the account list), then the SDK's retained jobs; a job the SDK no
    /// longer holds with no installed account is not committed. Every answer is given once.
    @Test func reconciliationChecksCommittedContentFirst() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = Mutex<[JSONValue]>([])
        let jobs = Mutex<[JSONValue]>([restoreRow(merge: false, account: "restore-x")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify": return .object(["job": restoreRow(merge: false, account: "restore-x")])
            case "account.list": return .object(["accounts": .array(accounts.withLock { $0 }), "account_details": .array([.object(["local_account_id": .string("restore-x"), "networking": .string("networking_pending")])])])
            default: return .object(["jobs": .array(jobs.withLock { $0 })])
            }
        }
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("nothing pending misread"); return }
        #expect(methods(transport).isEmpty)
        let first = repository(transport, directory)
        #expect(try await verifyNewInstall(first, directory))
        guard case .failure(.outcomeUnknown) = await first.install(account: nil, expected: verified, credentials: code, operationID: "i") else { Issue.record("lost reply not unknown"); return }
        // Still verified or installing in the SDK: running.
        jobs.withLock { $0 = [restoreRow(state: "installing", merge: false, account: "restore-x")] }
        guard case .success(.running) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("running misread"); return }
        let calls = methods(transport)
        #expect(Array(calls.suffix(2)) == ["account.list", "account.backup.jobs"])
        // The account exists: committed, without asking for the jobs.
        accounts.withLock { $0 = [.object(["id": .string("restore-x"), "locked": .bool(true)])] }
        let before = methods(transport).count
        guard case .success(.committed(let account, let networking)) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("committed misread"); return }
        #expect(account == "restore-x"); #expect(networking == .networkingPending)
        #expect(Array(methods(transport).dropFirst(before)) == ["account.list"])
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("answered twice"); return }
        // A second lost reply whose job the SDK no longer holds, with no account: not committed.
        accounts.withLock { $0 = [] }; jobs.withLock { $0 = [restoreRow(merge: false, account: "restore-x")] }
        let again = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        let second = repository(transport, directory)
        #expect(try await verifyNewInstall(second, directory))
        guard case .failure(.outcomeUnknown) = await second.install(account: nil, expected: verified, credentials: again, operationID: "j") else { Issue.record("lost reply not unknown"); return }
        jobs.withLock { $0 = [] }
        guard case .success(.notCommitted) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("not committed misread"); return }
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("answered twice"); return }
        // An open account has nothing to reconcile here.
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: "restore-x") else { Issue.record("account reconciled"); return }
    }
    @Test func oversizeImportIsRefusedBeforeCopying() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("large.rfb")
        #expect(FileManager.default.createFile(atPath: source.path, contents: nil))
        let handle = try FileHandle(forWritingTo: source); try handle.truncate(atOffset: UInt64(BackupFiles.importLimitBytes) + 1); try handle.close()
        let transport = ProxyTransport { _ in .object([:]) }
        let backups = repository(transport, directory)
        guard case .failure(.backup(.importTooLarge)) = await backups.verify(account: "a", source: source, credentials: SensitiveSubmission(values: ["passphrase": "archive"], archivePassphrase: .existing), operationID: "v") else { Issue.record("oversize accepted"); return }
        #expect(transport.calls.withLock { $0.isEmpty })
    }
    @Test func discardRemovesOnlyTheJobsPrivateFile() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let path = Mutex<String>("")
        let transport = ProxyTransport { request in
            let row: JSONValue = .object(["job_id": .string("b"), "kind": .string("backup"), "state": .string("done"), "seq": .number(1), "path": .string(path.withLock { $0 })])
            if request.method == "account.backup.create" {
                let output = request.body["output_path"]?.string ?? ""
                path.withLock { $0 = output }; FileManager.default.createFile(atPath: output, contents: Data([1]))
                return .object(["job": .object(["job_id": .string("b"), "kind": .string("backup"), "state": .string("done"), "seq": .number(1), "path": .string(output)])])
            }
            return .object(["jobs": .array([row])])
        }
        let backups = repository(transport, directory)
        let valid = SensitiveSubmission(values: ["passphrase": "a long archive passphrase", "passphraseRepeat": "a long archive passphrase"], archivePassphrase: .new)
        guard case .success(let job) = await backups.create(account: "a", credentials: valid, allowMissingAttachments: false, operationID: "c") else { Issue.record("create refused"); return }
        #expect(job.shareURL != nil)
        let outside = directory.appendingPathComponent("keep.rfb"); try Data([2]).write(to: outside)
        let forged = BackupRecord(id: "b", kind: "backup", state: "done", sequence: 1, shareURL: outside)
        guard case .success = await backups.discard(account: "a", job: forged) else { Issue.record("discard refused"); return }
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(!FileManager.default.fileExists(atPath: path.withLock { $0 }))
    }
}
