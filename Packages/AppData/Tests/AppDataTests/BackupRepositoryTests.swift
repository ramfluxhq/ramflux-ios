// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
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
private func repository(_ transport: ProxyTransport, _ directory: URL, clock: TestClock? = nil) -> NativeBackupRepository {
    let client = RamfluxClient(transport: transport)
    guard let clock else { return NativeBackupRepository(client: client, directory: directory.appendingPathComponent("private"), updates: NativeUpdateSource(client: client)) }
    return NativeBackupRepository(client: client, directory: directory.appendingPathComponent("private"), updates: NativeUpdateSource(client: client), now: { clock.now })
}
/// A wall clock the test moves by hand.
private final class TestClock: Sendable {
    private let time: Mutex<Date>
    init(_ start: Date) { time = Mutex(start) }
    var now: Date { time.withLock { $0 } }
    func set(_ date: Date) { time.withLock { $0 = date } }
}
/// Writes a pending-restore record as an earlier run (or an earlier build) left it.
private func writeRecord(_ entries: [PendingRestore], _ directory: URL) throws {
    let state = directory.appendingPathComponent("private/state", isDirectory: true)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try JSONEncoder().encode(entries).write(to: state.appendingPathComponent("pending-restores.json"))
}
private func readRecord(_ directory: URL) throws -> [PendingRestore] {
    try JSONDecoder().decode([PendingRestore].self, from: Data(contentsOf: directory.appendingPathComponent("private/state/pending-restores.json")))
}
private func mergeMark(_ id: String, at time: Date?) -> PendingRestore {
    var entry = PendingRestore(jobID: id, accountID: "a", merge: true, installRequested: true, markedAt: time); entry.scope = "a"; return entry
}
private func installCount(_ transport: ProxyTransport) -> Int { methods(transport).filter { $0 == "account.restore.install" }.count }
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
        // `restore_setup_required` is a refusal next to the code fields, in the shared glossary's words.
        #expect(AppFailure.backup(.restoreSetupRequired).message(locale: Locale(identifier: "en")) == "Choose a new account code for this device to finish the restore.")
        #expect(AppFailure.backup(.restoreSetupRequired).message(locale: Locale(identifier: "zh-Hans")) == "请为本设备设置新的账户码，以完成恢复。")
        #expect(AppFailure.backup(.wrongPassphrase).message(locale: Locale(identifier: "zh-Hans")) == "这个备份口令无法打开该备份。")
        #expect(!methods(transport).contains { $0.hasPrefix("account.app_lock.") })
        // No archive copy is left. The install refusal came with an unknown effect, so its install mark is kept (rule 7):
        // the only file is the pending record.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("private").path)
        #expect(leftovers == ["state"])
        guard case .failure(.outcomeUnknown) = await backups.install(account: "a", expected: verified, credentials: nil, operationID: "i2") else { Issue.record("install sent again"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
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
        // The install mark holds no secret or path: exactly the job id, the account, the merge mode and the mark.
        let recordURL = directory.appendingPathComponent("private/state/pending-restores.json")
        let record = try String(contentsOf: recordURL, encoding: .utf8)
        #expect(!record.contains("274915")); #expect(!record.contains("archive")); #expect(!record.contains(".rfb")); #expect(!record.contains(directory.path))
        let entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: recordURL)) as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries.map { Set($0.keys) } == [["jobID", "accountID", "merge", "installRequested", "markedAt"]])
        #expect(entries.first?["installRequested"] as? Bool == true)
        refusal.withLock { $0 = nil }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: verified, credentials: code(), operationID: "i3") else { Issue.record("reinstalled after a lost reply"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 2)
        // After a relaunch the still-verified job is listed as having an unknown installation outcome.
        guard case .success(let listed) = await repository(transport, directory).jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true)
    }
    /// Rule 7 also holds in an open account: a lost merge reply marks the job on disk, a relaunch never sends it again, the
    /// listing marks the verified row, and the mark is settled once the job leaves `verified`.
    @Test func aLostMergeReplyInAnOpenAccountIsNeverSentAgain() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let rows = Mutex<[JSONValue]>([restoreRow(merge: true, account: "a")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            default: return .object(["jobs": .array(rows.withLock { $0 })])
            }
        }
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: verified, credentials: nil, operationID: "i") else { Issue.record("lost reply not unknown"); return }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: verified, credentials: nil, operationID: "j") else { Issue.record("reinstalled after a relaunch"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
        guard case .success(let listed) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true)
        // The open account's mark never leaks into a new install's list or reconciliation.
        guard case .success(let newInstall) = await repository(transport, directory).jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(newInstall.isEmpty)
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("open account reconciled"); return }
        rows.withLock { $0 = [restoreRow(state: "installing", merge: true, account: "a", seq: 8)] }
        guard case .success(let following) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(following.first?.installOutcomeUnknown == false)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("private/state/pending-restores.json").path))
    }
    /// The record is written whole and only readable while the device is unlocked.
    @Test func pendingRecordIsWrittenWithCompleteFileProtection() {
        #expect(BackupFiles.pendingWriteOptions.contains(.atomic))
        #expect(BackupFiles.pendingWriteOptions.contains(.completeFileProtection))
    }
    /// A record that exists but cannot be read may hold an install mark: the installation is refused before the SDK is
    /// asked, reconcile reports the storage failure, and the record is left as it was.
    @Test func anUnreadablePendingRecordRefusesTheInstallation() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: false, account: "restore-x")
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install", "account.restore.verify": return .object(["job": row])
            default: return .object(["jobs": .array([row])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let recordURL = directory.appendingPathComponent("private/state/pending-restores.json")
        let garbage = Data("{not json".utf8); try garbage.write(to: recordURL)
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.localStorage) = await backups.install(account: nil, expected: verified, credentials: code, operationID: "i") else { Issue.record("install not refused"); return }
        #expect(!methods(transport).contains("account.restore.install"))
        guard case .failure(.localStorage) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("reconcile not refused"); return }
        #expect(try Data(contentsOf: recordURL) == garbage)
        // An oversize record is refused the same way.
        try Data(repeating: 0x20, count: 64 * 1024 + 1).write(to: recordURL)
        let again = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.localStorage) = await backups.install(account: nil, expected: verified, credentials: again, operationID: "j") else { Issue.record("oversize not refused"); return }
        #expect(!methods(transport).contains("account.restore.install"))
    }
    /// A listing that learns a job's preview updates the record as it is on disk, so an install mark written meanwhile is
    /// kept, and the mark still blocks a second installation.
    @Test func aPreviewUpdateKeepsAnInstallMark() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let verifying: JSONValue = .object(["job_id": .string("early"), "kind": .string("restore"), "state": .string("verifying"), "seq": .unsigned(1)])
        let previewed = Mutex(false)
        let row = restoreRow(merge: false, account: "restore-x")
        let early = restoreRow(id: "early", merge: true, account: "a", seq: 2)
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.verify": return .object(["job": previewed.withLock { $0 } ? row : verifying])
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            default: return .object(["jobs": .array(previewed.withLock { $0 } ? [row, early] : [verifying])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        previewed.withLock { $0 = true }
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code, operationID: "i") else { Issue.record("lost reply not unknown"); return }
        guard case .success = await repository(transport, directory).jobs(account: nil) else { Issue.record("listing failed"); return }
        let entries = try JSONDecoder().decode([PendingRestore].self, from: Data(contentsOf: directory.appendingPathComponent("private/state/pending-restores.json")))
        #expect(entries.first { $0.jobID == "early" } == PendingRestore(jobID: "early", accountID: "a", merge: true, installRequested: false))
        #expect(entries.first { $0.jobID == "job" }?.installRequested == true)
        let again = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: verified, credentials: again, operationID: "j") else { Issue.record("reinstalled"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
    }
    /// A typed refusal the SDK reports with an unknown effect (`install_in_progress`) keeps the install mark: the same job is
    /// never sent again, reconcile decides.
    @Test func aTypedRefusalWithAnUnknownEffectKeepsTheMark() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: false, account: "restore-x")
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 7, effect: .unknown, operationID: "op", reasonCode: "install_in_progress")
            case "account.restore.verify": return .object(["job": row])
            default: return .object(["jobs": .array([row])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        guard case .failure(.backup(.interrupted)) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "i") else { Issue.record("refusal not typed"); return }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "j") else { Issue.record("mark cleared"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
        #expect(!NativeBackupRepository.startedNothing(.backup(.interrupted), error: CoreFailure(code: 7, effect: .unknown, reasonCode: "install_in_progress")))
        #expect(NativeBackupRepository.startedNothing(.backup(.interrupted), error: CoreFailure(code: 7, effect: .none, reasonCode: "install_in_progress")))
        #expect(!NativeBackupRepository.startedNothing(.outcomeUnknown, error: CoreFailure(code: 5, effect: .none)))
    }
    /// A merge confirmed on a new install whose reply was lost reconciles as a committed merge, never as a new account.
    @Test func aReconciledMergeKeepsItsMergeMode() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = Mutex<[JSONValue]>([restoreRow(merge: true, account: "a")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify": return .object(["job": restoreRow(merge: true, account: "a")])
            case "account.list": return .object(["accounts": .array([.object(["id": .string("a")])])])
            default: return .object(["jobs": .array(jobs.withLock { $0 })])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: nil, operationID: "i") else { Issue.record("lost reply not unknown"); return }
        // The merged account is listed, but a listed account is no proof for a merge: the job decides.
        jobs.withLock { $0 = [.object(["job_id": .string("job"), "kind": .string("restore"), "state": .string("done"), "seq": .unsigned(8),
                                        "archive": .object(["local_account_id": .string("a"), "merge": .bool(true)])])] }
        guard case .success(.committed(let account, let networking, let merge)) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("merge misread"); return }
        #expect(account == "a"); #expect(networking == nil); #expect(merge)
    }
    /// After a relaunch, committed content decides first (the account list), then the SDK's retained jobs; a job the SDK does
    /// not list with no installed account is not committed, and keeps its mark (absence proves nothing). Every committed
    /// answer is given once.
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
        guard case .success(.committed(let account, let networking, let merge)) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("committed misread"); return }
        #expect(account == "restore-x"); #expect(networking == .networkingPending); #expect(!merge)
        #expect(Array(methods(transport).dropFirst(before)) == ["account.list"])
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("answered twice"); return }
        // A second lost reply whose job the SDK no longer holds, with no account: not committed.
        accounts.withLock { $0 = [] }; jobs.withLock { $0 = [restoreRow(merge: false, account: "restore-x")] }
        let again = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        let second = repository(transport, directory)
        #expect(try await verifyNewInstall(second, directory))
        guard case .failure(.outcomeUnknown) = await second.install(account: nil, expected: verified, credentials: again, operationID: "j") else { Issue.record("lost reply not unknown"); return }
        jobs.withLock { $0 = [] }
        let unlisted = methods(transport).count
        guard case .success(.notCommitted) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("not committed misread"); return }
        // The account list is read again after the jobs, so a commit between the two reads is never missed.
        #expect(Array(methods(transport).dropFirst(unlisted)) == ["account.list", "account.backup.jobs", "account.list"])
        guard case .success(.notCommitted) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("unlisted job forgotten"); return }
        jobs.withLock { $0 = [restoreRow(merge: false, account: "restore-x")] }
        let third = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: verified, credentials: third, operationID: "k") else { Issue.record("reinstalled after an unlisted job"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 2)
        // An open account has nothing to reconcile here.
        guard case .success(.nothingPending) = await repository(transport, directory).reconcile(account: "restore-x") else { Issue.record("account reconciled"); return }
    }
    /// Rule 7, two lost replies: the mark is a set, so a second mark never frees the first (a single slot would).
    @Test func probeTwoMarksAreASet() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let rows = Mutex<[JSONValue]>([restoreRow(id: "r1", merge: true, account: "a", seq: 7)])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            default: return .object(["jobs": .array(rows.withLock { $0 })])
            }
        }
        let r1 = BackupRecord(id: "r1", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        let r2 = BackupRecord(id: "r2", kind: "restore", state: "verified", sequence: 9, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: r1, credentials: nil, operationID: "1") else { Issue.record("r1 lost reply not unknown"); return }
        rows.withLock { $0 = [restoreRow(id: "r1", merge: true, account: "a", seq: 7), restoreRow(id: "r2", merge: true, account: "a", seq: 9)] }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: r2, credentials: nil, operationID: "2") else { Issue.record("r2 lost reply not unknown"); return }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: r1, credentials: nil, operationID: "3") else { Issue.record("r1 freed by r2"); return }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: r2, credentials: nil, operationID: "4") else { Issue.record("r2 freed"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 2)
        guard case .success(let listed) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(listed.map(\.id) == ["r2", "r1"]); #expect(listed.allSatisfy { $0.installOutcomeUnknown })
    }
    /// Rule 7, open account: a successful listing that hides the job (the SDK redacts an app-locked account's jobs) keeps its
    /// mark; only positive evidence clears it (here a successful cancel).
    @Test func probeHiddenRowKeepsTheMarkOpenAccount() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let rows = Mutex<[JSONValue]>([restoreRow(id: "r1", merge: true, account: "a")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.backup.cancel": return .object([:])
            default: return .object(["jobs": .array(rows.withLock { $0 })])
            }
        }
        let r1 = BackupRecord(id: "r1", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: r1, credentials: nil, operationID: "1") else { Issue.record("lost reply not unknown"); return }
        rows.withLock { $0 = [] }  // redacted listing while the account is app-locked
        guard case .success(let hidden) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(hidden.isEmpty)
        rows.withLock { $0 = [restoreRow(id: "r1", merge: true, account: "a")] }  // visible again after the app unlock
        guard case .success(let listed) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true, "mark lost after a redacted listing")
        let second = await repository(transport, directory).install(account: "a", expected: r1, credentials: nil, operationID: "2")
        guard case .failure(.outcomeUnknown) = second else { Issue.record("install not refused: \(second)"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1, "install sent again: \(second)")
        // A successful cancel of that job is positive evidence: the mark is cleared.
        guard case .success = await repository(transport, directory).cancel(account: "a", jobID: "r1", operationID: "c") else { Issue.record("cancel refused"); return }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("private/state/pending-restores.json").path))
    }
    /// Rule 7, new install: reconcile on a listing that hides the job keeps its mark (and says the outcome is unknown, never
    /// that nothing changed), so the job is never installed again.
    @Test func probeHiddenRowKeepsTheMarkNewInstall() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let rows = Mutex<[JSONValue]>([restoreRow(id: "r1", merge: false, account: "x")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify": return .object(["job": restoreRow(id: "r1", merge: false, account: "x")])
            case "account.list": return .object(["accounts": .array([])])
            default: return .object(["jobs": .array(rows.withLock { $0 })])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let r1 = BackupRecord(id: "r1", kind: "restore", state: "verified", sequence: 7, accountID: "x", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: r1, credentials: code(), operationID: "1") else { Issue.record("lost reply not unknown"); return }
        rows.withLock { $0 = [] }
        let reconciled = await backups.reconcile(account: nil)
        guard case .success(.notCommitted) = reconciled else { Issue.record("reconcile: \(reconciled)"); return }
        rows.withLock { $0 = [restoreRow(id: "r1", merge: false, account: "x")] }
        guard case .success(let listed) = await repository(transport, directory).jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true, "mark lost after reconcile")
        let second = await backups.install(account: nil, expected: r1, credentials: code(), operationID: "2")
        guard case .failure(.outcomeUnknown) = second else { Issue.record("install not refused: \(second)"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1, "reconcile=\(reconciled) then install sent again: \(second)")
    }
    /// An installation that commits between reconcile's account read and its job read (the SDK restarted and no longer lists
    /// the job) is found committed by the second account read, never reported as not committed.
    @Test func aCommitBetweenReconcileReadsIsFound() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let accountReads = Mutex(0)
        let jobs = Mutex<[JSONValue]>([restoreRow(merge: false, account: "restore-x")])
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify": return .object(["job": restoreRow(merge: false, account: "restore-x")])
            case "account.list":
                let read = accountReads.withLock { $0 += 1; return $0 }
                return .object(["accounts": .array(read >= 2 ? [.object(["id": .string("restore-x")])] : [])])
            default: return .object(["jobs": .array(jobs.withLock { $0 })])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code, operationID: "i") else { Issue.record("lost reply not unknown"); return }
        jobs.withLock { $0 = [] }
        guard case .success(.committed(let account, _, let merge)) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("commit between reads missed"); return }
        #expect(account == "restore-x"); #expect(!merge)
        #expect(accountReads.withLock { $0 } == 2)
    }
    /// A verify that names a job id already holding an install mark never downgrades the mark.
    @Test func aVerifyNeverClearsAnInstallMark() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let row = restoreRow(merge: false, account: "restore-x")
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify": return .object(["job": row])
            default: return .object(["jobs": .array([row])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let verified = BackupRecord(id: "job", kind: "restore", state: "verified", sequence: 7, accountID: "restore-x", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "i") else { Issue.record("lost reply not unknown"); return }
        #expect(try await verifyNewInstall(backups, directory))
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: verified, credentials: code(), operationID: "j") else { Issue.record("mark cleared by a verify"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
    }
    /// Rule 7, bounded set: once `markLimit` installations have an unknown outcome, a new installation is refused before it
    /// is sent (never by dropping a mark), every mark survives a relaunch, and the set takes a new job only after one mark is
    /// settled by positive evidence.
    @Test func aFullMarkSetRefusesNewInstallsAndKeepsEveryMark() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let limit = BackupFiles.markLimit
        let rows = Mutex<[JSONValue]>((0...limit).map { restoreRow(id: "r\($0)", merge: true, account: "a", seq: UInt64($0 + 1)) })
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            default: return .object(["jobs": .array(rows.withLock { $0 })])
            }
        }
        let job = { (index: Int) in BackupRecord(id: "r\(index)", kind: "restore", state: "verified", sequence: UInt64(index + 1), accountID: "a", merge: true) }
        for index in 0..<limit {
            guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: job(index), credentials: nil, operationID: "m\(index)") else { Issue.record("r\(index) lost reply not unknown"); return }
        }
        let full = await repository(transport, directory).install(account: "a", expected: job(limit), credentials: nil, operationID: "full")
        guard case .failure(.backup(.unknownInstallsFull)) = full else { Issue.record("install past the mark limit not refused: \(full)"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == limit)
        // A relaunch keeps every mark: each marked job is still refused and listed as having an unknown outcome.
        for index in 0..<limit {
            guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: job(index), credentials: nil, operationID: "again\(index)") else { Issue.record("mark r\(index) dropped"); return }
        }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == limit)
        guard case .success(let listed) = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(Set(listed.filter(\.installOutcomeUnknown).map(\.id)) == Set((0..<limit).map { "r\($0)" }))
        // Positive evidence for one job (listed installing) frees one place; the other marks stay.
        rows.withLock { $0[0] = restoreRow(id: "r0", state: "installing", merge: true, account: "a", seq: 100) }
        guard case .success = await repository(transport, directory).jobs(account: "a") else { Issue.record("listing failed"); return }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: job(limit), credentials: nil, operationID: "freed") else { Issue.record("freed place not used"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == limit + 1)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: job(1), credentials: nil, operationID: "kept") else { Issue.record("mark r1 dropped"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == limit + 1)
    }
    /// Rule 7: jobs remembered only for listing make room for each other, never by dropping a mark, however many archives
    /// are verified after the lost reply.
    @Test func manyVerifiesNeverDropAMark() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let verifies = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify":
                let index = verifies.withLock { $0 += 1; return $0 - 1 }
                return .object(["job": restoreRow(id: "v\(index)", merge: false, account: "x\(index)", seq: UInt64(index + 1))])
            default: return .object(["jobs": .array([restoreRow(id: "v0", merge: false, account: "x0", seq: 1)])])
            }
        }
        let backups = repository(transport, directory)
        #expect(try await verifyNewInstall(backups, directory))
        let marked = BackupRecord(id: "v0", kind: "restore", state: "verified", sequence: 1, accountID: "x0", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: marked, credentials: code(), operationID: "i") else { Issue.record("lost reply not unknown"); return }
        for _ in 0..<(BackupFiles.pendingLimit + 8) { #expect(try await verifyNewInstall(backups, directory)) }
        let entries = await BackupFiles(root: directory.appendingPathComponent("private")).pendingRestores()
        #expect(entries.count <= BackupFiles.pendingLimit)
        #expect(entries.contains { $0.jobID == "v0" && $0.installRequested })
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: marked, credentials: code(), operationID: "j") else { Issue.record("mark dropped by later verifies"); return }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 1)
    }
    /// A record holding more entries than the limits (written by an earlier build) is read whole: no mark in it is dropped,
    /// and it refuses a new installation while it holds that many marks.
    @Test func anOversizedRecordIsReadWhole() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let count = BackupFiles.pendingLimit + 8
        let state = directory.appendingPathComponent("private/state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let legacy = (0..<count).map { index -> PendingRestore in var entry = PendingRestore(jobID: "r\(index)", accountID: "a", merge: true, installRequested: true); entry.scope = "a"; return entry }
        try JSONEncoder().encode(legacy).write(to: state.appendingPathComponent("pending-restores.json"))
        let rows = (0...count).map { restoreRow(id: "r\($0)", merge: true, account: "a", seq: UInt64($0 + 1)) }
        let transport = ProxyTransport { request in
            if request.method == "account.restore.install" { return .object(["job": restoreRow(id: "r0", state: "installing", merge: true, account: "a")]) }
            return .object(["jobs": .array(rows)])
        }
        let oldest = BackupRecord(id: "r0", kind: "restore", state: "verified", sequence: 1, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: "a", expected: oldest, credentials: nil, operationID: "o") else { Issue.record("oldest mark dropped on read"); return }
        let fresh = BackupRecord(id: "r\(count)", kind: "restore", state: "verified", sequence: UInt64(count + 1), accountID: "a", merge: true)
        guard case .failure(.backup(.unknownInstallsFull)) = await repository(transport, directory).install(account: "a", expected: fresh, credentials: nil, operationID: "f") else { Issue.record("install past the mark limit not refused"); return }
        #expect(!methods(transport).contains("account.restore.install"))
        #expect(await BackupFiles(root: directory.appendingPathComponent("private")).pendingRestores().count == count)
    }
    /// A mark that would make the record larger than it can read back is refused (nothing is sent), never truncated.
    @Test func aMarkTooLargeToKeepRefusesTheInstallation() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let long = String(repeating: "j", count: BackupFiles.pendingRecordBytes / 4)
        let ids = (0..<5).map { long + String($0) }
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            default: return .object(["jobs": .array(ids.enumerated().map { restoreRow(id: $1, merge: true, account: "a", seq: UInt64($0 + 1)) })])
            }
        }
        var refused = 0
        for (index, id) in ids.enumerated() {
            let job = BackupRecord(id: id, kind: "restore", state: "verified", sequence: UInt64(index + 1), accountID: "a", merge: true)
            switch await repository(transport, directory).install(account: "a", expected: job, credentials: nil, operationID: "\(index)") {
            case .failure(.outcomeUnknown): break
            case .failure(.localStorage): refused += 1
            case let other: Issue.record("unexpected: \(other)")
            }
        }
        #expect(refused >= 1)
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == ids.count - refused)
        // Every mark that was written is still there and still refuses its job.
        let kept = await BackupFiles(root: directory.appendingPathComponent("private")).pendingRestores()
        #expect(kept.count == ids.count - refused); #expect(kept.allSatisfy { $0.installRequested })
    }
    /// Reconcile clears a mark on a found account only when one marked job names it: with two, the account does not say
    /// which committed, so both keep their marks and neither is installed again.
    @Test func aFoundAccountNamedByTwoMarksClearsNeither() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let verifies = Mutex(0)
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install": throw CoreFailure(code: 5, effect: .unknown, operationID: "op")
            case "account.restore.verify":
                let index = verifies.withLock { $0 += 1; return $0 }
                return .object(["job": restoreRow(id: "r\(index)", merge: false, account: "x", seq: UInt64(index))])
            case "account.list": return .object(["accounts": .array([.object(["id": .string("x")])])])
            default: return .object(["jobs": .array([restoreRow(id: "r1", merge: false, account: "x", seq: 1), restoreRow(id: "r2", merge: false, account: "x", seq: 2)])])
            }
        }
        let backups = repository(transport, directory)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        let r1 = BackupRecord(id: "r1", kind: "restore", state: "verified", sequence: 1, accountID: "x", merge: false)
        let r2 = BackupRecord(id: "r2", kind: "restore", state: "verified", sequence: 2, accountID: "x", merge: false)
        #expect(try await verifyNewInstall(backups, directory)); #expect(try await verifyNewInstall(backups, directory))
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: r1, credentials: code(), operationID: "1") else { Issue.record("r1 lost reply not unknown"); return }
        guard case .failure(.outcomeUnknown) = await backups.install(account: nil, expected: r2, credentials: code(), operationID: "2") else { Issue.record("r2 lost reply not unknown"); return }
        guard case .success(.committed(let account, _, false)) = await repository(transport, directory).reconcile(account: nil) else { Issue.record("committed account not found"); return }
        #expect(account == "x")
        for job in [r1, r2] {
            guard case .failure(.outcomeUnknown) = await repository(transport, directory).install(account: nil, expected: job, credentials: code(), operationID: "again") else { Issue.record("\(job.id) mark cleared by an ambiguous account"); return }
        }
        #expect(methods(transport).filter { $0 == "account.restore.install" }.count == 2)
    }
    /// Rule 7, expiry: a mark clears 35 minutes after it was set (core's 30-minute staging window has ended), so its job may
    /// be installed again; the listing no longer reports the outcome as unknown.
    @Test func aMarkOlderThanThirtyFiveMinutesClearsAndItsJobMayInstallAgain() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), clock = TestClock(start)
        let lost = Mutex(true)
        let transport = ProxyTransport { request in
            switch request.method {
            case "account.restore.install":
                if lost.withLock({ $0 }) { throw CoreFailure(code: 5, effect: .unknown, operationID: "op") }
                return .object(["job": restoreRow(id: "m", state: "installing", merge: true)])
            default: return .object(["jobs": .array([restoreRow(id: "m", merge: true)])])
            }
        }
        let job = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "1") else { Issue.record("lost reply not unknown"); return }
        #expect(try readRecord(directory).map(\.markedAt) == [start])
        lost.withLock { $0 = false }
        clock.set(start.addingTimeInterval(35 * 60))
        guard case .success(let listed) = await repository(transport, directory, clock: clock).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == false)
        guard case .success(let row) = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "2") else { Issue.record("expired mark still refuses"); return }
        #expect(row.state == "installing")
        #expect(installCount(transport) == 2)
    }
    /// Rule 7, expiry: a mark younger than 35 minutes still refuses its job and is listed as an unknown outcome.
    @Test func aThirtyFourMinuteMarkStillRefuses() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), clock = TestClock(start)
        let transport = ProxyTransport { request in
            if request.method == "account.restore.install" { throw CoreFailure(code: 5, effect: .unknown, operationID: "op") }
            return .object(["jobs": .array([restoreRow(id: "m", merge: true)])])
        }
        let job = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "1") else { Issue.record("lost reply not unknown"); return }
        clock.set(start.addingTimeInterval(34 * 60 + 59))
        guard case .success(let listed) = await repository(transport, directory, clock: clock).jobs(account: "a") else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "2") else { Issue.record("young mark cleared"); return }
        #expect(installCount(transport) == 1)
        #expect(try readRecord(directory).map(\.markedAt) == [start])
    }
    /// Rule 7, expiry: a set-time in the future (a clock that moved back) counts as now, so the mark still expires 35
    /// minutes later instead of never.
    @Test func aFutureSetTimeCountsAsNow() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), clock = TestClock(start)
        try writeRecord([mergeMark("m", at: start.addingTimeInterval(10 * 3600))], directory)
        let transport = ProxyTransport { request in
            if request.method == "account.restore.install" { return .object(["job": restoreRow(id: "m", state: "installing", merge: true)]) }
            return .object(["jobs": .array([restoreRow(id: "m", merge: true)])])
        }
        let job = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 7, accountID: "a", merge: true)
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "1") else { Issue.record("future mark not kept"); return }
        #expect(try readRecord(directory).map(\.markedAt) == [start])
        clock.set(start.addingTimeInterval(35 * 60))
        guard case .success = await repository(transport, directory, clock: clock).install(account: "a", expected: job, credentials: nil, operationID: "2") else { Issue.record("future set-time never expires"); return }
        #expect(installCount(transport) == 1)
    }
    /// Rule 7, expiry: a record from an earlier build has no set-times; each mark is stamped with the time it is first read,
    /// written back, and kept until 35 minutes after that.
    @Test func aLegacyMarkWithoutSetTimeIsStampedAndKept() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), clock = TestClock(start)
        try writeRecord([PendingRestore(jobID: "n", accountID: "x", merge: false, installRequested: true)], directory)
        #expect(!(try String(contentsOf: directory.appendingPathComponent("private/state/pending-restores.json"), encoding: .utf8)).contains("markedAt"))
        let transport = ProxyTransport { request in
            if request.method == "account.restore.install" { return .object(["job": restoreRow(id: "n", state: "installing", merge: false, account: "x")]) }
            return .object(["jobs": .array([restoreRow(id: "n", merge: false, account: "x")])])
        }
        guard case .success(let listed) = await repository(transport, directory, clock: clock).jobs(account: nil) else { Issue.record("listing failed"); return }
        #expect(listed.first?.installOutcomeUnknown == true)
        #expect(try readRecord(directory) == [PendingRestore(jobID: "n", accountID: "x", merge: false, installRequested: true, markedAt: start)])
        let job = BackupRecord(id: "n", kind: "restore", state: "verified", sequence: 7, accountID: "x", merge: false)
        let code = { SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new) }
        clock.set(start.addingTimeInterval(34 * 60))
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: nil, expected: job, credentials: code(), operationID: "1") else { Issue.record("legacy mark not kept"); return }
        #expect(installCount(transport) == 0)
        clock.set(start.addingTimeInterval(35 * 60))
        guard case .success = await repository(transport, directory, clock: clock).install(account: nil, expected: job, credentials: code(), operationID: "2") else { Issue.record("legacy mark never expires"); return }
        #expect(installCount(transport) == 1)
    }
    /// Rule 7, expiry before the cap: a full set of 16 marks with one expired admits exactly one new installation.
    @Test func aFullSetWithOneExpiredMarkAdmitsExactlyOneInstall() async throws {
        let directory = try temporaryDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000), clock = TestClock(start)
        let limit = BackupFiles.markLimit
        try writeRecord((0..<limit).map { mergeMark("r\($0)", at: start.addingTimeInterval($0 == 0 ? -36 * 60 : -60)) }, directory)
        let rows = (0...(limit + 1)).map { restoreRow(id: "r\($0)", merge: true, account: "a", seq: UInt64($0 + 1)) }
        let transport = ProxyTransport { request in
            if request.method == "account.restore.install" { throw CoreFailure(code: 5, effect: .unknown, operationID: "op") }
            return .object(["jobs": .array(rows)])
        }
        let job = { (index: Int) in BackupRecord(id: "r\(index)", kind: "restore", state: "verified", sequence: UInt64(index + 1), accountID: "a", merge: true) }
        guard case .failure(.outcomeUnknown) = await repository(transport, directory, clock: clock).install(account: "a", expected: job(limit), credentials: nil, operationID: "one") else { Issue.record("expired mark still holds a place"); return }
        guard case .failure(.backup(.unknownInstallsFull)) = await repository(transport, directory, clock: clock).install(account: "a", expected: job(limit + 1), credentials: nil, operationID: "two") else { Issue.record("second install admitted past the cap"); return }
        #expect(installCount(transport) == 1)
        let kept = try readRecord(directory)
        #expect(kept.count == limit); #expect(!kept.contains { $0.jobID == "r0" }); #expect(kept.allSatisfy { $0.installRequested })
        #expect(kept.first { $0.jobID == "r\(limit)" }?.markedAt == start)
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
