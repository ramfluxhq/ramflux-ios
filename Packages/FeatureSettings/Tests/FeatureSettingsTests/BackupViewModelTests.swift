// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import AppData
@testable import FeatureSettings

private actor BackupFake: BackupRepository {
    var rows: [BackupRecord]
    private(set) var created: [Bool] = []
    private(set) var verified: [URL] = []
    private(set) var installs: [(BackupRecord, Bool)] = []
    private(set) var discarded: [String] = []
    private(set) var jobReads = 0
    let live: AsyncStream<RepositoryUpdate>.Continuation
    let stream: AsyncStream<RepositoryUpdate>
    init(rows: [BackupRecord] = []) {
        self.rows = rows
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1)); stream = pair.stream; live = pair.continuation
    }
    func set(_ rows: [BackupRecord]) { self.rows = rows }
    func jobs(account: String?) -> RepositoryResult<[BackupRecord]> { jobReads += 1; return .success(rows) }
    func jobsPage(account: String?, cursor: String?, limit: Int) -> RepositoryResult<RowPage<BackupRecord>> {
        jobReads += 1
        let start = Int(cursor ?? "0") ?? 0, end = min(rows.count, start + limit)
        return .success(RowPage(rows: Array(rows[start..<end]), nextCursor: end < rows.count ? String(end) : nil))
    }
    func observe(account: String?) -> RepositoryObservation { RepositoryObservation(stream: stream) }
    func create(account: String, credentials: SensitiveSubmission, allowMissingAttachments: Bool, operationID: String) -> RepositoryResult<BackupRecord> {
        credentials.erase(); created.append(allowMissingAttachments)
        let job = BackupRecord(id: "b\(created.count)", kind: "backup", state: "preparing", sequence: UInt64(created.count)); rows.insert(job, at: 0); return .success(job)
    }
    var verifyStarts: BackupRecord?
    func startVerifying(as job: BackupRecord) { verifyStarts = job }
    func verify(account: String?, source: URL, credentials: SensitiveSubmission, operationID: String) -> RepositoryResult<BackupRecord> {
        credentials.erase(); verified.append(source)
        guard let job = verifyStarts else { return .failure(.backup(.wrongPassphrase)) }
        rows.insert(job, at: 0); return .success(job)
    }
    static let restoredCounts = BackupRecord.Counts(contacts: 2, conversations: 3, messages: 40, attachments: 1, attachmentBytes: 1_024)
    var installReply: AppFailure?
    func loseInstallReply() { installReply = .outcomeUnknown }
    func refuseInstall(_ failure: AppFailure) { installReply = failure }
    func install(account: String?, expected: BackupRecord, credentials: SensitiveSubmission?, operationID: String) -> RepositoryResult<BackupRecord> {
        installs.append((expected, credentials != nil)); credentials?.erase()
        if let installReply { return .failure(installReply) }
        let done = BackupRecord(id: expected.id, kind: "restore", state: "done", sequence: expected.sequence + 1, accountID: expected.accountID, merge: expected.merge, installedAccountID: expected.accountID,
                                restored: Self.restoredCounts, installedNetworking: expected.merge == true ? nil : .networkingPending)
        rows = [done]; return .success(done)
    }
    var reconciliation: RestoreReconciliation = .nothingPending
    private(set) var reconciles = 0
    func reconcileAs(_ value: RestoreReconciliation) { reconciliation = value }
    func reconcile(account: String?) -> RepositoryResult<RestoreReconciliation> { reconciles += 1; return .success(reconciliation) }
    private(set) var cancels: [String] = []
    func cancel(account: String?, jobID: String, operationID: String) -> RepositoryResult<Void> { cancels.append(jobID); rows.removeAll { $0.id == jobID }; return .success(()) }
    func discard(account: String?, job: BackupRecord) -> RepositoryResult<Void> { discarded.append(job.id); return .success(()) }
    var installCount: Int { installs.count }
    var lastInstallHadSecret: Bool? { installs.last?.1 }
}
@MainActor private func waitUntil(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<400 { if await condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
}
@Suite(.timeLimit(.minutes(1))) @MainActor struct BackupViewModelTests {
    @Test func secretsAreRefusedUntilTheAttendedSubscriptionIsLive() async {
        let fake = BackupFake(), vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        vm.send(.startCreate)
        vm.send(.submitCreate(SensitiveSubmission(values: ["passphrase": "a long archive passphrase", "passphraseRepeat": "a long archive passphrase"], archivePassphrase: .new)))
        #expect(vm.state.failure == .backup(.attendanceRequired)); #expect(await fake.created.isEmpty)
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended }
        vm.send(.submitCreate(SensitiveSubmission(values: ["passphrase": "a long archive passphrase", "passphraseRepeat": "a long archive passphrase"], archivePassphrase: .new)))
        await vm.settleWork()
        #expect(await fake.created == [false]); #expect(vm.state.step == .overview); #expect(vm.state.window.rows.first?.id == "b1")
        vm.send(.disappeared)
    }
    @Test func runningJobsArePolledAndFinishedImportsAreDiscarded() async {
        let running = BackupRecord(id: "r", kind: "backup", state: "writing", sequence: 1, progress: .init(category: "messages", itemsDone: 1, bytesDone: 10, bytesTotal: 100))
        let failedImport = BackupRecord(id: "i", kind: "restore", state: "failed", sequence: 2, failure: .init(code: "wrong_passphrase"))
        let fake = BackupFake(rows: [running, failedImport]), vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        vm.send(.refresh)
        await waitUntil { await fake.jobReads >= 2 }
        #expect(await fake.jobReads >= 2)
        await waitUntil { await fake.discarded == ["i"] }
        #expect(await fake.discarded == ["i"])
        vm.send(.disappeared)
    }
    @Test func newInstallRestoreAsksForACodeAndReportsTheRestoredAccount() async {
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 3, accountID: "restore-1", merge: false, accountLabel: "Ada")
        let fake = BackupFake(rows: [verified]), events = Mutex<[SettingsEvent]>([])
        let vm = BackupViewModel(repository: fake, account: nil, emit: { event in events.withLock { $0.append(event) } })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.startCreate); #expect(vm.state.step == .overview)
        vm.send(.requestInstall("v")); #expect(vm.state.step == .installCode(verified))
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "111111", "passphraseRepeat": "111111"], accountCode: .new)))
        #expect(vm.state.failure == .accountCode(.trivial)); #expect(await fake.installCount == 0)
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)))
        let done = BackupRestored(account: "restore-1", newAccount: true, networking: .networkingPending, restored: BackupFake.restoredCounts)
        await vm.settleWork(); await waitUntil { vm.state.step == .restored(done) }
        #expect(await fake.lastInstallHadSecret == true); #expect(vm.state.step == .restored(done))
        // Networking pending is a successful restore: the done step offers the unlock and the recovery that reconnects it.
        #expect(done.networkingPending)
        // Recovery may sign out the account's other devices: it starts only from its confirmation, and cancel closes it.
        vm.send(.confirmRecoverNetworking); #expect(events.withLock { $0 }.isEmpty)
        vm.send(.recoverNetworking); #expect(vm.state.confirmingRecovery); #expect(events.withLock { $0 }.isEmpty)
        vm.send(.cancelRecoverNetworking); #expect(!vm.state.confirmingRecovery)
        vm.send(.recoverNetworking); vm.send(.confirmRecoverNetworking)
        #expect(events.withLock { $0 } == [.recoverNetworking("restore-1")]); #expect(!vm.state.confirmingRecovery)
        vm.send(.finish); #expect(events.withLock { $0 } == [.recoverNetworking("restore-1"), .restored("restore-1")])
        vm.send(.disappeared); #expect(vm.state.step == .restored(done))
    }
    /// A merge that finishes opens the done step in the open account; Done returns to the overview, and no unlock or
    /// networking recovery is offered.
    @Test func finishedMergeShowsTheDoneStepWithoutUnlockOrRecovery() async {
        let verified = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 3, accountID: "a", merge: true)
        let fake = BackupFake(rows: [verified]), events = Mutex<[SettingsEvent]>([])
        let vm = BackupViewModel(repository: fake, account: "a", emit: { event in events.withLock { $0.append(event) } })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("m")); vm.send(.confirmMerge("m")); await vm.settleWork()
        let done = BackupRestored(account: "a", newAccount: false, restored: BackupFake.restoredCounts)
        await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done)); #expect(!done.networkingPending)
        vm.send(.recoverNetworking); #expect(!vm.state.confirmingRecovery); vm.send(.confirmRecoverNetworking); vm.send(.finish)
        #expect(events.withLock { $0 }.isEmpty); #expect(vm.state.step == .overview)
        #expect(await fake.reconciles == 0)
        vm.send(.disappeared)
    }
    /// After a relaunch the new install asks what became of its installation: committed content opens the done step.
    @Test func relaunchReconcilesCommittedContentIntoTheDoneStep() async {
        let fake = BackupFake(), events = Mutex<[SettingsEvent]>([])
        await fake.reconcileAs(.committed(account: "restore-9", networking: .networkingPending, merge: false))
        let vm = BackupViewModel(repository: fake, account: nil, emit: { event in events.withLock { $0.append(event) } })
        vm.send(.appeared); fake.live.yield(.invalidated)
        let done = BackupRestored(account: "restore-9", newAccount: true, networking: .networkingPending)
        await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done)); #expect(await fake.installCount == 0)
        vm.send(.finish); #expect(events.withLock { $0 } == [.restored("restore-9")])
        vm.send(.disappeared)
    }
    /// A merge started from onboarding (no open account) that reconciles as committed is never shown as a new account: no
    /// unlock, no networking recovery, and Done returns to the overview.
    @Test func onboardingMergeReconciledAsCommittedIsNotANewAccount() async {
        let fake = BackupFake(), events = Mutex<[SettingsEvent]>([])
        await fake.reconcileAs(.committed(account: "a", networking: nil, merge: true))
        let vm = BackupViewModel(repository: fake, account: nil, emit: { event in events.withLock { $0.append(event) } })
        vm.send(.appeared); fake.live.yield(.invalidated)
        let done = BackupRestored(account: "a", newAccount: false)
        await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done)); #expect(!done.networkingPending)
        vm.send(.recoverNetworking); #expect(!vm.state.confirmingRecovery); vm.send(.confirmRecoverNetworking); vm.send(.finish)
        #expect(events.withLock { $0 }.isEmpty); #expect(vm.state.step == .overview)
        vm.send(.disappeared)
    }
    /// A finished merge job listed on a new install opens the merged done step, even when the SDK reports no networking.
    @Test func onboardingMergeDoneJobIsNotANewAccount() async {
        let merged = BackupRecord(id: "m", kind: "restore", state: "done", sequence: 4, accountID: "a", merge: true, installedAccountID: "a", restored: BackupFake.restoredCounts)
        let fake = BackupFake(rows: [merged]), events = Mutex<[SettingsEvent]>([])
        let vm = BackupViewModel(repository: fake, account: nil, emit: { event in events.withLock { $0.append(event) } })
        vm.send(.appeared); fake.live.yield(.invalidated)
        let done = BackupRestored(account: "a", newAccount: false, restored: BackupFake.restoredCounts)
        await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done))
        vm.send(.recoverNetworking); #expect(events.withLock { $0 }.isEmpty)
        vm.send(.disappeared)
    }
    /// A lost reply to a merge confirmed on a new install is reconciled at once, like a new-account installation.
    @Test func onboardingMergeLostReplyIsReconciled() async {
        let verified = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 3, accountID: "a", merge: true)
        let fake = BackupFake(rows: [verified])
        await fake.loseInstallReply()
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        await waitUntil { await fake.reconciles == 1 }
        await fake.reconcileAs(.committed(account: "a", networking: nil, merge: true))
        vm.send(.requestInstall("m")); vm.send(.confirmMerge("m")); await vm.settleWork()
        let done = BackupRestored(account: "a", newAccount: false)
        await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done)); #expect(await fake.installCount == 1); #expect(await fake.reconciles == 2)
        vm.send(.disappeared)
    }
    /// Rule 7: after an unknown install outcome the sheet closes with the rule's message, nothing offers that job for
    /// installation again (list, Back, a new code), the job list is read again to follow it, and the only way forward is to
    /// wait or to discard the job and verify the backup again.
    @Test func anUnknownInstallOutcomeOffersOnlyWaitOrDiscard() async {
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 3, accountID: "restore-1", merge: false)
        let fake = BackupFake(rows: [verified])
        await fake.loseInstallReply()
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("v"))
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)))
        await vm.settleWork(); await waitUntil { vm.state.failure == .backup(.installOutcomeUnknown) }
        #expect(vm.state.step == .overview); #expect(vm.state.failure == .backup(.installOutcomeUnknown))
        vm.send(.back); vm.send(.requestInstall("v")); #expect(vm.state.step == .overview)
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "385026", "passphraseRepeat": "385026"], accountCode: .new)))
        await vm.settleWork(); #expect(await fake.installCount == 1)
        // The verified job is followed by fresh list reads.
        let reads = await fake.jobReads
        await waitUntil { await fake.jobReads > reads + 1 }
        #expect(await fake.jobReads > reads + 1)
        vm.send(.waitForInstall); await vm.settleWork(); #expect(vm.state.failure == nil)
        vm.send(.discardAndVerify("v")); await vm.settleWork()
        #expect(await fake.cancels == ["v"]); #expect(vm.state.importSelecting); #expect(await fake.installCount == 1)
        vm.send(.disappeared)
    }
    /// A full set of unknown install outcomes refuses the installation: the code step closes with its message (no code can
    /// start it), and the job is not marked, so it can be installed once a mark is settled.
    @Test func aFullMarkSetClosesTheStepWithItsMessage() async {
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 3, accountID: "restore-1", merge: false)
        let fake = BackupFake(rows: [verified])
        await fake.refuseInstall(.backup(.unknownInstallsFull))
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("v")); #expect(vm.state.step == .installCode(verified))
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)))
        await vm.settleWork(); await waitUntil { vm.state.step == .overview }
        #expect(vm.state.step == .overview); #expect(vm.state.failure == .backup(.unknownInstallsFull)); #expect(await fake.installCount == 1)
        #expect(AppFailure.backup(.unknownInstallsFull).message(locale: Locale(identifier: "en")) != "backup.failure.unknownInstallsFull")
        vm.send(.requestInstall("v")); #expect(vm.state.step == .installCode(verified))
        vm.send(.disappeared)
    }
    /// After a relaunch the repository marks the job; the list never reopens its installation, even the verify step's own.
    @Test func aMarkedJobIsNeverOfferedForInstallation() async {
        var marked = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 3, accountID: "a", merge: true)
        marked.installOutcomeUnknown = true
        let fake = BackupFake(rows: [marked])
        let vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("m")); #expect(vm.state.step == .overview)
        vm.send(.confirmMerge("m")); await vm.settleWork(); #expect(await fake.installCount == 0)
        vm.send(.discardAndVerify("m")); await vm.settleWork(); #expect(await fake.cancels == ["m"])
        vm.send(.disappeared)
    }
    /// Networking recovery is offered only for a new account the SDK reports as `networking_pending`.
    @Test func networkingRecoveryNeedsAnExplicitPendingState() {
        #expect(BackupRestored(account: "x", newAccount: true, networking: .networkingPending).networkingPending)
        #expect(!BackupRestored(account: "x", newAccount: true, networking: nil).networkingPending)
        #expect(!BackupRestored(account: "x", newAccount: true, networking: .live).networkingPending)
        #expect(!BackupRestored(account: "x", newAccount: false, networking: .networkingPending).networkingPending)
    }
    /// Rule 7 in memory: a job missing from a successful list read (the SDK hides an app-locked account's jobs) keeps the
    /// session mark, so the job is not offered again once it is listed again without the repository's flag.
    @Test func aHiddenRowKeepsTheSessionMark() async {
        let verified = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 3, accountID: "a", merge: true)
        let fake = BackupFake(rows: [verified])
        await fake.loseInstallReply()
        let vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("m")); vm.send(.confirmMerge("m")); await vm.settleWork()
        await waitUntil { vm.state.failure == .backup(.installOutcomeUnknown) }
        #expect(await fake.installCount == 1)
        await fake.set([])
        vm.send(.refresh); await waitUntil { vm.state.window.isEmpty }
        #expect(vm.state.window.isEmpty)
        await fake.set([verified])
        vm.send(.refresh); await waitUntil { !vm.state.window.isEmpty }
        vm.send(.requestInstall("m")); #expect(vm.state.step == .overview)
        vm.send(.confirmMerge("m")); await vm.settleWork(); #expect(await fake.installCount == 1)
        // Discard stays the way forward; a successful cancel clears the mark.
        vm.send(.discardAndVerify("m")); await vm.settleWork(); #expect(await fake.cancels == ["m"])
        vm.send(.disappeared)
    }
    /// The install step never opens by itself for a verified job the repository reports as marked.
    @Test func aMarkedJobNeverOpensTheInstallStepAfterVerify() async {
        let fake = BackupFake(), vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended }
        await fake.startVerifying(as: BackupRecord(id: "v", kind: "restore", state: "verifying", sequence: 1))
        vm.send(.importSelected(URL(fileURLWithPath: "/tmp/archive.rfb")))
        vm.send(.submitVerify(SensitiveSubmission(values: ["passphrase": "a long archive passphrase"], archivePassphrase: .existing))); await vm.settleWork()
        var marked = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 2, accountID: "restore-1", merge: false)
        marked.installOutcomeUnknown = true
        await fake.set([marked])
        // The read that lists the job verified (and settles it) does not open the code step.
        vm.send(.refresh); await waitUntil { vm.state.window.rows.first?.state == "verified" }
        #expect(vm.state.window.rows.first?.state == "verified")
        #expect(vm.state.step == .overview); #expect(await fake.installCount == 0)
        vm.send(.disappeared)
    }
    /// A job marked while its code step is open (another screen, an earlier launch) is never sent with a new code.
    @Test func aCodeIsNeverSubmittedForAJobMarkedWhileItsStepIsOpen() async {
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 3, accountID: "restore-1", merge: false)
        let fake = BackupFake(rows: [verified])
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("v")); #expect(vm.state.step == .installCode(verified))
        var marked = verified; marked.installOutcomeUnknown = true
        await fake.set([marked])
        vm.send(.refresh); await waitUntil { vm.state.window.rows.first?.installOutcomeUnknown == true }
        #expect(vm.state.step == .installCode(verified))
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)))
        await vm.settleWork(); #expect(await fake.installCount == 0)
        vm.send(.disappeared)
    }
    /// A job the SDK does not list and no installed account: a hidden job is no proof that nothing changed, so the rule-7
    /// message is shown (wait, or check the backup again), and nothing is reinstalled.
    @Test func relaunchWithoutCommittedContentAsksForTheArchiveAgain() async {
        let fake = BackupFake()
        await fake.reconcileAs(.notCommitted)
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.failure != nil }
        #expect(vm.state.failure == .backup(.installOutcomeUnknown)); #expect(vm.state.step == .overview); #expect(await fake.installCount == 0)
        vm.send(.disappeared)
    }
    /// A lost install reply is reconciled at once, never answered with a second installation.
    @Test func aLostInstallReplyIsReconciledNotRetried() async {
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 3, accountID: "restore-1", merge: false)
        let fake = BackupFake(rows: [verified])
        await fake.loseInstallReply()
        let vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        await waitUntil { await fake.reconciles == 1 }
        vm.send(.requestInstall("v"))
        await fake.reconcileAs(.committed(account: "restore-1", networking: nil, merge: false))
        vm.send(.submitInstallCode(SensitiveSubmission(values: ["passphrase": "274915", "passphraseRepeat": "274915"], accountCode: .new)))
        let done = BackupRestored(account: "restore-1", newAccount: true)
        await vm.settleWork(); await waitUntil { vm.state.step == .restored(done) }
        #expect(vm.state.step == .restored(done)); #expect(vm.state.failure == nil)
        #expect(await fake.installCount == 1); #expect(await fake.reconciles == 2)
        vm.send(.disappeared)
    }
    @Test func aVerifiedArchiveOpensTheInstallStepWithoutASecondTap() async {
        let fake = BackupFake(), vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended }
        let running = BackupRecord(id: "v", kind: "restore", state: "verifying", sequence: 1)
        let verified = BackupRecord(id: "v", kind: "restore", state: "verified", sequence: 2, accountID: "restore-1", merge: false)
        await fake.startVerifying(as: running)
        let url = URL(fileURLWithPath: "/tmp/archive.rfb")
        vm.send(.importSelected(url))
        vm.send(.submitVerify(SensitiveSubmission(values: ["passphrase": "a long archive passphrase"], archivePassphrase: .existing))); await vm.settleWork()
        #expect(vm.state.step == .overview)
        // The job finishes verifying; the poll reads it and the code step opens for that job.
        await fake.set([verified])
        await waitUntil { vm.state.step == .installCode(verified) }
        #expect(vm.state.step == .installCode(verified))
        // Going back keeps the overview; the step does not reopen on the next read.
        vm.send(.back); vm.send(.refresh); await vm.settleWork()
        #expect(vm.state.step == .overview)
        vm.send(.disappeared)
    }
    @Test func mergeInstallNeedsTheHostConfirmationAndSendsNoSecret() async {
        let verified = BackupRecord(id: "m", kind: "restore", state: "verified", sequence: 3, accountID: "a", merge: true)
        let fake = BackupFake(rows: [verified]), vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended && !vm.state.window.isEmpty }
        vm.send(.requestInstall("m")); #expect(vm.state.step == .confirmMerge(verified))
        vm.send(.confirmMerge("other")); #expect(await fake.installCount == 0)
        vm.send(.confirmMerge("m")); await vm.settleWork()
        // The merge finished: its done step replaces the confirmation.
        #expect(await fake.lastInstallHadSecret == false); #expect(vm.state.step == .restored(BackupRestored(account: "a", newAccount: false, restored: BackupFake.restoredCounts)))
        vm.send(.disappeared)
    }
    @Test func verifyFailureKeepsThePassphraseSheetWithATypedMessage() async {
        let fake = BackupFake(), vm = BackupViewModel(repository: fake, account: nil, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended }
        let url = URL(fileURLWithPath: "/tmp/archive.rfb")
        vm.send(.selectImport); #expect(vm.state.importSelecting)
        vm.send(.importSelected(url)); #expect(vm.state.step == .importPassphrase(url)); #expect(!vm.state.importSelecting)
        vm.send(.submitVerify(SensitiveSubmission(values: ["passphrase": "nope"], archivePassphrase: .existing))); await vm.settleWork()
        #expect(vm.state.failure == .backup(.wrongPassphrase)); #expect(vm.state.step == .importPassphrase(url)); #expect(await fake.verified == [url])
        vm.send(.disappeared); #expect(vm.state.step == .overview)
    }
    @Test func jobWindowStaysBoundedOverFiftyThousandRows() async {
        let rows = (0..<50_000).map { BackupRecord(id: "j\($0)", kind: "backup", state: "done", sequence: UInt64(50_000 - $0)) }
        let fake = BackupFake(rows: rows), vm = BackupViewModel(repository: fake, account: "a", emit: { _ in })
        let clock = ContinuousClock(), start = clock.now
        vm.send(.refresh); await waitUntil { !vm.state.window.isEmpty }
        for _ in 0..<20 { vm.send(.loadMore); await vm.settleWork() }
        let elapsed = clock.now - start
        #expect(vm.state.window.count <= RowWindow<BackupRecord>.defaultMaxRows)
        #expect(vm.state.window.canLoadAfter)
        print("BACKUP_WINDOW_50K rows=\(vm.state.window.count) pages=21 elapsed=\(elapsed)")
        vm.send(.disappeared)
    }
    @Test func restoreOnlyModeDisablesCreateBackupEvenWithOpenAccount() async {
        let fake = BackupFake(), vm = BackupViewModel(repository: fake, account: "a", restoreOnly: true, emit: { _ in })
        vm.send(.appeared); fake.live.yield(.invalidated)
        await waitUntil { vm.state.attended }
        #expect(vm.state.restoreOnly == true)
        vm.send(.startCreate)
        #expect(vm.state.step == .overview)
        vm.send(.retryAllowingMissing)
        #expect(vm.state.step == .overview)
        vm.send(.disappeared)
    }
}
