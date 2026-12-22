// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import Synchronization
import Testing
import AppData
import RFDesign
private typealias KitQrCodeProbe = KitQrCode
@testable import FeatureSettings

private let operation = PairingOperation(id: "OP", generation: 1)
private func progress(_ phase: PairingPhase, transcript: String? = nil, emoji: [Int]? = nil, proposal: String? = nil, result: String? = nil) -> PairingProgress {
    PairingProgress(operation: operation, phase: phase, expiresAt: .distantFuture, transcriptHash: transcript, emoji: emoji,
                    peerDeviceID: transcript == nil ? nil : "DEV2", peerName: transcript == nil ? nil : "Desk", capabilities: ["message", "sync"], proposalHash: proposal, result: result)
}

private actor PairingFake: PairingRepository {
    var statuses: [RepositoryResult<PairingProgress>]
    var beginResults: [RepositoryResult<PairingInvitation>]
    var confirmResults: [RepositoryResult<PairingProgress>] = []
    var approveResults: [RepositoryResult<PairingProgress>] = []
    var cancelResults: [RepositoryResult<PairingProgress>] = []
    var beginDelay: Duration = .zero
    private(set) var invitation: PairingInvitation?
    private(set) var log: [String] = []
    private(set) var receivedRendezvousQRs: [String?] = []
    init(statuses: [RepositoryResult<PairingProgress>], expiresAt: Date = .distantFuture, beginResults: [RepositoryResult<PairingInvitation>]? = nil, beginDelay: Duration = .zero) {
        self.statuses = statuses
        self.beginDelay = beginDelay
        let invitation = PairingInvitation(operation: operation, expiresAt: expiresAt, token: Array("TOKEN".utf8))
        self.invitation = invitation; self.beginResults = beginResults ?? [.success(invitation)]
    }
    func begin(account: String, deviceName: String, operationID: String, rendezvousQR: String?) async -> RepositoryResult<PairingInvitation> {
        log.append("begin:" + deviceName)
        receivedRendezvousQRs.append(rendezvousQR)
        if beginDelay > .zero { try? await Task.sleep(for: beginDelay) }
        if beginResults.count > 1 { return beginResults.removeFirst() }
        return beginResults.first ?? .failure(.failed)
    }
    func status(account: String, operation: PairingOperation) -> RepositoryResult<PairingProgress> {
        log.append("status")
        if statuses.count > 1 { return statuses.removeFirst() }
        return statuses.first ?? .failure(.offline)
    }
    func confirm(account: String, shown: PairingProgress, matches: Bool, operationID: String) -> RepositoryResult<PairingProgress> {
        log.append("confirm:\(matches)")
        if !confirmResults.isEmpty { return confirmResults.removeFirst() }
        return .success(matches ? progress(.sasPending, transcript: shown.transcriptHash, emoji: shown.emoji) : progress(.cancelled, result: "SasMismatch"))
    }
    func approve(account: String, reviewed: PairingProgress, approved: Bool, operationID: String) -> RepositoryResult<PairingProgress> {
        log.append("approve:\(approved)")
        if !approveResults.isEmpty { return approveResults.removeFirst() }
        return .success(approved ? progress(.prepared, transcript: "TH", proposal: reviewed.proposalHash) : progress(.rejected, result: "WrongRole"))
    }
    func cancel(account: String, operation: PairingOperation, operationID: String) -> RepositoryResult<PairingProgress> {
        log.append("cancel")
        if !cancelResults.isEmpty { return cancelResults.removeFirst() }
        return .success(progress(.cancelled, result: "Expired"))
    }
    func setStatuses(_ values: [RepositoryResult<PairingProgress>]) { statuses = values }
    func setConfirmResults(_ values: [RepositoryResult<PairingProgress>]) { confirmResults = values }
    func setApproveResults(_ values: [RepositoryResult<PairingProgress>]) { approveResults = values }
    func statusCount() -> Int { log.filter { $0 == "status" }.count }
}

private let sampleDesktopQR: String = {
    let json = #"{"exp":1765872000,"jpk":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE","nk":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI","o":"https://node.ramflux.org","rid":"AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM","v":2}"#
    let b64 = Data(json.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "ramflux-pair-qr-v2:" + b64
}()

private let image: CGImage = {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    return context!.makeImage()!
}()

@MainActor private func until(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingViewModelTests {
    @Test func fullCeremonyComparesReviewsWithHostConfirmationAndFinishes() async throws {
        let sas = progress(.sasPending, transcript: "TH", emoji: [1, 2, 3, 4, 5, 6, 7])
        let fake = PairingFake(statuses: [.success(progress(.invited)), .success(sas)])
        let renders = Mutex(0)
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), render: { bytes in renders.withLock { $0 += 1 }; return bytes.count == 5 ? image : nil })
        model.send(.showSponsorQR); model.send(.setName("Office Mac")); model.send(.begin)
        await until { if case .invitation = model.state.step { true } else { false } }
        #expect(renders.withLock { $0 } == 1)
        #expect(await fake.invitation?.isErased == true, "token buffer kept after rendering")
        await until { if case .compare = model.state.step { true } else { false } }
        guard case .compare(let shown) = model.state.step else { Issue.record("no comparison"); return }
        #expect(PairingScreen.symbols(shown.emoji ?? []) == "🐱 🦁 🐴 🦄 🐷 🐘 🐰")
        // After confirming, the SDK stays in sas_pending until the peer confirms: the screen waits instead of asking again.
        model.send(.symbolsMatch(true))
        await until { if case .waiting = model.state.step { true } else { false } }
        await fake.setStatuses([.success(progress(.proposalPending, transcript: "TH", proposal: "PH"))])
        await until { if case .review = model.state.step { true } else { false } }
        model.send(.confirmApprove)
        #expect(!(await fake.log.contains("approve:true")), "approved without host confirmation")
        model.send(.requestApprove); #expect(model.state.confirmingApproval)
        await fake.setStatuses([.success(progress(.completed, result: "PublicationPending"))])
        model.send(.confirmApprove)
        await until { if case .finished = model.state.step { true } else { false } }
        guard case .finished(let done) = model.state.step else { Issue.record("not finished"); return }
        #expect(done.phase == .completed && !model.state.confirmingApproval)
        let log = await fake.log
        #expect(log.first == "begin:Office Mac" && log.contains("confirm:true") && log.contains("approve:true") && !log.contains("cancel"))
    }
    @Test func mismatchEndsTheCeremony() async {
        let fake = PairingFake(statuses: [.success(progress(.sasPending, transcript: "TH", emoji: [0, 0, 0, 0, 0, 0, 0]))])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .compare = model.state.step { true } else { false } }
        model.send(.symbolsMatch(false))
        await until { if case .finished = model.state.step { true } else { false } }
        guard case .finished(let end) = model.state.step else { Issue.record("not finished"); return }
        #expect(end.result == "SasMismatch" && PairingScreen.finishedBody(end) == "pairing.failure.SasMismatch.body")
    }
    @Test func declineAndCancelAndLeavingTheScreen() async {
        let fake = PairingFake(statuses: [.success(progress(.proposalPending, transcript: "TH", proposal: "PH"))])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .review = model.state.step { true } else { false } }
        model.send(.decline)
        await until { if case .finished = model.state.step { true } else { false } }
        #expect(await fake.log.contains("approve:false"))
        model.send(.restart); #expect(model.state.step == .scan && model.state.deviceName.isEmpty)

        let waiting = PairingFake(statuses: [.success(progress(.invited))])
        let other = PairingViewModel(repository: waiting, account: "acc", pollInterval: .milliseconds(5), render: { _ in image })
        other.send(.showSponsorQR); other.send(.setName("Mac")); other.send(.begin)
        await until { other.state.operation != nil }
        other.send(.covered(true)); #expect(other.state.covered)
        other.send(.disappeared)
        #expect(other.state.step == .scan)
        await until { false }
        #expect(await waiting.log.contains("cancel"), "leaving the screen kept the ceremony running")
    }
    @Test func expiryDropsTheCodeAndCancels() async {
        let fake = PairingFake(statuses: [.success(progress(.invited))], expiresAt: Date(timeIntervalSince1970: 100))
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), now: { Date(timeIntervalSince1970: 200) }, render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .finished = model.state.step { true } else { false } }
        guard case .finished(let end) = model.state.step else { Issue.record("not expired"); return }
        #expect(end.phase == .expired)
        await until { false }
        #expect(await fake.log.contains("cancel"))
    }
    @Test func unrenderableInvitationIsCancelledAndReported() async {
        let fake = PairingFake(statuses: [])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), render: { _ in nil })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { model.state.failure != nil }
        #expect(model.state.failure == .pairing(.invitationTooLarge) && model.state.step == .name)
        await until { false }
        #expect(await fake.log.contains("cancel")); #expect(await fake.invitation?.isErased == true)
    }
    @Test func anSDKPairingCodeStopsFollowingWhileOfflineKeepsPolling() async {
        let fake = PairingFake(statuses: [.failure(.offline), .failure(.pairing(.notFound))])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .stopped = model.state.step { true } else { false } }
        #expect(model.state.step == .stopped(.pairing(.notFound)))
        #expect(await fake.log.filter { $0 == "status" }.count >= 2)
    }
    @Test func theKitRendersAnInvitationSizedCodeAndRefusesAnOversizedOne() {
        let fits = Array(repeating: UInt8(ascii: "a"), count: 1_800).withUnsafeBytes { KitQrCodeProbe.render($0) }
        let tooLarge = Array(repeating: UInt8(ascii: "a"), count: 4_000).withUnsafeBytes { KitQrCodeProbe.render($0) }
        #expect(fits != nil && tooLarge == nil)
    }
    @Test func noAccountNeverBegins() async {
        let fake = PairingFake(statuses: [])
        let model = PairingViewModel(repository: fake, account: nil, render: { _ in image })
        model.send(.scannedQR(sampleDesktopQR))
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { false }
        #expect(await fake.log.isEmpty)
    }
    @Test func busyRetriesOnceSilentlyThenSucceeds() async {
        let invitation = PairingInvitation(operation: operation, expiresAt: .distantFuture, token: Array("TOKEN".utf8))
        let fake = PairingFake(statuses: [.success(progress(.invited))], beginResults: [.failure(.pairing(.busy)), .success(invitation)])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(5), busyRetryDelay: .milliseconds(1), render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .invitation = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
        #expect(await fake.log.filter { $0 == "begin:Mac" }.count == 2)
    }
    @Test func finalizingStepIgnoresCancelAndDoesNotCancelOnDisappear() async {
        let fake = PairingFake(statuses: [.success(progress(.prepared, transcript: "TH"))])
        let model = PairingViewModel(repository: fake, account: "acc", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image })
        model.send(.showSponsorQR); model.send(.setName("Mac")); model.send(.begin)
        await until { if case .waiting(let p) = model.state.step { p.isFinalizing } else { false } }
        model.send(.cancel)
        model.send(.disappeared)
        await until { false }
        #expect(!(await fake.log.contains("cancel")))
    }
    @Test func symbolsTableHasSixtyFourNamedEntries() {
        #expect(PairingSymbols.table.count == 64)
        #expect(PairingSymbols.entry(0) == PairingSymbols.Entry(index: 0, glyph: "🐶", name: "Dog"))
        #expect(PairingSymbols.entry(63) == PairingSymbols.Entry(index: 63, glyph: "📌", name: "Pin"))
        #expect(PairingSymbols.entry(64) == nil)
    }
    @Test func reopeningScreenResumesPersistedCeremonyAndCancelClearsStore() async {
        let store = InMemoryPairingOperationStore()
        store.save(operation, account: "acc-resume")
        let sas = progress(.sasPending, transcript: "TH", emoji: [1, 2, 3, 4, 5, 6, 7])
        let fake = PairingFake(statuses: [.success(sas)])
        let model = PairingViewModel(repository: fake, account: "acc-resume", pollInterval: .seconds(60), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: store)
        model.send(.appeared)
        await until { if case .compare = model.state.step { true } else { false } }
        guard case .compare(let resumed) = model.state.step else { Issue.record("did not resume sas_pending"); return }
        #expect(resumed.operation == operation)
        model.send(.cancel)
        await until { if case .finished = model.state.step { true } else { false } }
        #expect(await fake.log.contains("cancel"))
        #expect(store.load(account: "acc-resume") == nil)
    }
    @Test func busyOnBeginResumesPersistedActiveCeremony() async {
        let store = InMemoryPairingOperationStore()
        store.save(operation, account: "acc-busy")
        let sas = progress(.sasPending, transcript: "TH", emoji: [0, 1, 2, 3, 4, 5, 6])
        let fake = PairingFake(statuses: [.success(sas)], beginResults: [.failure(.pairing(.busy)), .failure(.pairing(.busy))])
        let model = PairingViewModel(repository: fake, account: "acc-busy", pollInterval: .seconds(60), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: store)
        model.send(.showSponsorQR)
        model.send(.setName("New iPhone"))
        model.send(.begin)
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
        guard case .compare(let resumed) = model.state.step else { Issue.record("did not recover from Busy"); return }
        #expect(resumed.operation == operation)
    }

    @Test func scannerIsPrimaryEntryAndValidScanTransitionsDirectlyToSasAndApprove() async {
        let store = InMemoryPairingOperationStore()
        let sas = progress(.sasPending, transcript: "TH", emoji: [1, 2, 3, 4, 5, 6, 7])
        let fake = PairingFake(statuses: [.success(sas)])
        let renders = Mutex(0)
        let model = PairingViewModel(repository: fake, account: "acc-scan", pollInterval: .milliseconds(1), render: { _ in renders.withLock { $0 += 1 }; return image }, operationStore: store)
        #expect(model.state.step == .scan)

        model.send(.scannedQR("  \(sampleDesktopQR)\n"))
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(renders.withLock { $0 } == 0, "scanning desktop QR should not render a sponsor QR image")
        #expect(await fake.invitation?.isErased == true, "invitation token must be erased immediately")
        #expect(await fake.receivedRendezvousQRs == [sampleDesktopQR])
        #expect(store.load(account: "acc-scan") == operation)

        model.send(.symbolsMatch(true))
        await until { if case .waiting = model.state.step { true } else { false } }
        await fake.setStatuses([.success(progress(.proposalPending, transcript: "TH", proposal: "PH"))])
        await until { if case .review = model.state.step { true } else { false } }
        model.send(.requestApprove)
        await fake.setStatuses([.success(progress(.completed))])
        model.send(.confirmApprove)
        await until { if case .finished = model.state.step { true } else { false } }
        guard case .finished(let done) = model.state.step else { Issue.record("not finished"); return }
        #expect(done.phase == .completed)
        #expect(store.load(account: "acc-scan") == nil)
    }

    @Test func invalidQRShowsInlineErrorOnScannerAndAllowsRescan() async {
        let sas = progress(.sasPending, transcript: "TH", emoji: [0, 1, 2, 3, 4, 5, 6])
        let fake = PairingFake(statuses: [.success(sas)])
        let model = PairingViewModel(repository: fake, account: "acc-invalid", pollInterval: .milliseconds(1), render: { _ in image })

        model.send(.scannedQR("ramflux-card:some-contact-card"))
        #expect(model.state.step == .scan)
        #expect(model.state.failure == .pairing(.invalidRendezvousQR))
        #expect(!model.state.busy)
        #expect(await fake.log.isEmpty)

        model.send(.clearScanFailure)
        #expect(model.state.failure == nil)

        model.send(.scannedQR(sampleDesktopQR))
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
    }

    @Test func nodeMismatchExpiredReplayAndNotFoundStayRetryableOnScanner() async {
        let invitation = PairingInvitation(operation: operation, expiresAt: .distantFuture, token: Array("TOKEN".utf8))
        let sas = progress(.sasPending, transcript: "TH", emoji: [0, 1, 2, 3, 4, 5, 6])
        let fake = PairingFake(
            statuses: [.success(sas)],
            beginResults: [
                .failure(.pairing(.nodeMismatch)),
                .failure(.pairing(.expired)),
                .failure(.pairing(.replay)),
                .failure(.pairing(.notFound)),
                .success(invitation),
            ]
        )
        let model = PairingViewModel(repository: fake, account: "acc-errors", pollInterval: .milliseconds(1), render: { _ in image })

        for expected in [PairingIssue.nodeMismatch, .expired, .replay, .notFound] {
            model.send(.scannedQR(sampleDesktopQR))
            await until { !model.state.busy && model.state.failure == .pairing(expected) }
            #expect(model.state.step == .scan, "error \(expected) must keep user on scanner for retry")
            #expect(model.state.failure == .pairing(expected))
        }

        // Next valid scan succeeds and advances into SAS comparison.
        model.send(.scannedQR(sampleDesktopQR))
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
    }

    @Test func duplicateRapidScanWhileBusyIsIgnored() async {
        let sas = progress(.sasPending, transcript: "TH", emoji: [0, 1, 2, 3, 4, 5, 6])
        let fake = PairingFake(statuses: [.success(sas)], beginDelay: .milliseconds(30))
        let model = PairingViewModel(repository: fake, account: "acc-dup", pollInterval: .milliseconds(1), render: { _ in image })

        model.send(.scannedQR(sampleDesktopQR))
        #expect(model.state.busy)
        model.send(.scannedQR(sampleDesktopQR))
        model.send(.scannedQR("ramflux-card:ignored-while-busy"))
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(await fake.receivedRendezvousQRs.count == 1)
    }

    @Test func showQrInsteadSwitchesToSponsorFlowAndBackToScanner() async {
        let fake = PairingFake(statuses: [.success(progress(.invited))])
        let model = PairingViewModel(repository: fake, account: "acc-fallback", pollInterval: .seconds(60), render: { _ in image })
        #expect(model.state.step == .scan)

        model.send(.scannedQR("not-a-pairing-qr"))
        #expect(model.state.failure == .pairing(.invalidRendezvousQR))

        model.send(.showSponsorQR)
        #expect(model.state.step == .name)
        #expect(model.state.failure == nil)

        model.send(.showScanner)
        #expect(model.state.step == .scan)

        model.send(.showSponsorQR)
        model.send(.setName("Second Phone"))
        model.send(.begin)
        await until { if case .invitation = model.state.step { true } else { false } }
        #expect(await fake.receivedRendezvousQRs == [nil])
    }

    @Test func scanAutoRetriesOnceOnTransientOfflineAndRecovers() async {
        let invitation = PairingInvitation(operation: operation, expiresAt: .distantFuture, token: Array("TOKEN".utf8))
        let sas = progress(.sasPending, transcript: "TH", emoji: [1, 2, 3, 4, 5, 6, 7])
        let fake = PairingFake(
            statuses: [.success(sas)],
            beginResults: [.failure(.offline), .success(invitation)]
        )
        let model = PairingViewModel(repository: fake, account: "acc-retry-offline", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image })

        model.send(.scannedQR(sampleDesktopQR))
        await until { if case .compare = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
        #expect(await fake.receivedRendezvousQRs == [sampleDesktopQR, sampleDesktopQR])
    }

    @Test func scanSurfacesOfflineAfterSingleRetryAndNodeMismatchWithoutOutcomeUnknown() async {
        let fake = PairingFake(
            statuses: [],
            beginResults: [
                .failure(.offline),
                .failure(.offline),
                .failure(.pairing(.nodeMismatch)),
                .failure(.nodeKeyMismatch),
            ]
        )
        let model = PairingViewModel(repository: fake, account: "acc-scan-refusals", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image })

        // Two consecutive .offline (ResumeRequired) failures stop after a single retry and show retryable .offline.
        model.send(.scannedQR(sampleDesktopQR))
        await until { !model.state.busy && model.state.failure == .offline }
        #expect(model.state.step == .scan)
        #expect(model.state.failure == .offline)
        #expect(model.state.failure?.canRetry == true)
        #expect(await fake.receivedRendezvousQRs.count == 2)

        // Definite pairing refusals (.pairing(.nodeMismatch) and .nodeKeyMismatch) surface immediately without spurious retry or .outcomeUnknown.
        model.send(.scannedQR(sampleDesktopQR))
        await until { !model.state.busy && model.state.failure == .pairing(.nodeMismatch) }
        #expect(model.state.step == .scan)
        #expect(model.state.failure == .pairing(.nodeMismatch))
        #expect(await fake.receivedRendezvousQRs.count == 3)

        model.send(.scannedQR(sampleDesktopQR))
        await until { !model.state.busy && model.state.failure == .nodeKeyMismatch }
        #expect(model.state.step == .scan)
        #expect(model.state.failure == .nodeKeyMismatch)
        #expect(await fake.receivedRendezvousQRs.count == 4)
    }

    @Test func approveFailureStaysVisibleAcrossUnchangedPollsAndClearsOnRetry() async {
        let store = InMemoryPairingOperationStore()
        let review = progress(.proposalPending, transcript: "TH", proposal: "PH1")
        let fake = PairingFake(statuses: [.success(review)])
        let model = PairingViewModel(repository: fake, account: "acc-sticky-approve", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: store)

        model.send(.scannedQR(sampleDesktopQR))
        await until { model.state.step == .review(review) }

        // First non-pairing failure (.invalidInput) must survive repeated unchanged status polls with the sheet dismissed.
        await fake.setApproveResults([.failure(.invalidInput)])
        model.send(.requestApprove)
        #expect(model.state.confirmingApproval)
        model.send(.confirmApprove)
        await until { !model.state.busy && model.state.failure == .invalidInput }
        #expect(!model.state.confirmingApproval)
        #expect(model.state.step == .review(review))
        #expect(store.load(account: "acc-sticky-approve") == operation)

        let pollsAfterInvalidInput = await fake.statusCount()
        for _ in 0..<2000 where await fake.statusCount() < pollsAfterInvalidInput + 4 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(await fake.statusCount() >= pollsAfterInvalidInput + 4)
        #expect(model.state.failure == .invalidInput)
        #expect(!model.state.confirmingApproval)
        #expect(model.state.step == .review(review))

        // Starting a retry clears the previous sticky failure immediately; another non-pairing failure (.typedRefusal)
        // also survives unchanged polls and an intervening transient offline poll hiccup.
        await fake.setApproveResults([.failure(.typedRefusal("invalid_argument"))])
        model.send(.requestApprove)
        #expect(model.state.failure == nil)
        #expect(model.state.confirmingApproval)
        await fake.setStatuses([.success(review), .failure(.offline), .success(review)])
        model.send(.confirmApprove)
        await until { !model.state.busy && model.state.failure == .typedRefusal("invalid_argument") }
        #expect(!model.state.confirmingApproval)

        let pollsAfterRefusal = await fake.statusCount()
        for _ in 0..<2000 where await fake.statusCount() < pollsAfterRefusal + 4 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(await fake.statusCount() >= pollsAfterRefusal + 4)
        #expect(model.state.failure == .typedRefusal("invalid_argument"))
        #expect(!model.state.confirmingApproval)
        #expect(model.state.step == .review(review))

        // Retrying and succeeding clears the failure and finishes the ceremony.
        model.send(.requestApprove)
        #expect(model.state.failure == nil)
        await fake.setStatuses([.success(progress(.completed))])
        model.send(.confirmApprove)
        await until { if case .finished = model.state.step { true } else { false } }
        #expect(model.state.failure == nil)
        #expect(!model.state.confirmingApproval)
        #expect(store.load(account: "acc-sticky-approve") == nil)
    }

    @Test func stickyApproveFailureClearsOnProposalChangeExpiryAndDecline() async {
        let store = InMemoryPairingOperationStore()
        let review1 = progress(.proposalPending, transcript: "TH", proposal: "PH1")
        let review2 = progress(.proposalPending, transcript: "TH", proposal: "PH2")
        let fake = PairingFake(statuses: [.success(review1)])
        let model = PairingViewModel(repository: fake, account: "acc-clear-advance", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: store)

        model.send(.scannedQR(sampleDesktopQR))
        await until { model.state.step == .review(review1) }

        // Fail with .invalidData and confirm stickiness on PH1, then clear when proposalHash changes to PH2.
        await fake.setApproveResults([.failure(.invalidData)])
        model.send(.requestApprove)
        model.send(.confirmApprove)
        await until { !model.state.busy && model.state.failure == .invalidData }
        let pollsBeforeChange = await fake.statusCount()
        for _ in 0..<2000 where await fake.statusCount() < pollsBeforeChange + 3 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(model.state.failure == .invalidData)

        await fake.setStatuses([.success(review2)])
        await until { model.state.step == .review(review2) }
        #expect(model.state.failure == nil)

        // Fail on PH2, then clear when ceremony advances to terminal .finished(.expired).
        await fake.setApproveResults([.failure(.invalidInput)])
        model.send(.requestApprove)
        model.send(.confirmApprove)
        await until { !model.state.busy && model.state.failure == .invalidInput }
        let pollsBeforeExpiry = await fake.statusCount()
        for _ in 0..<2000 where await fake.statusCount() < pollsBeforeExpiry + 2 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(model.state.failure == .invalidInput)

        await fake.setStatuses([.success(progress(.expired, result: "Expired"))])
        await until { if case .finished(let end) = model.state.step { end.phase == .expired } else { false } }
        #expect(model.state.failure == nil)
        #expect(store.load(account: "acc-clear-advance") == nil)

        // New ceremony: sticky failure also clears immediately when user chooses decline.
        let declineStore = InMemoryPairingOperationStore()
        let declineFake = PairingFake(statuses: [.success(review1)])
        let declineModel = PairingViewModel(repository: declineFake, account: "acc-clear-decline", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: declineStore)
        declineModel.send(.scannedQR(sampleDesktopQR))
        await until { declineModel.state.step == .review(review1) }
        await declineFake.setApproveResults([.failure(.invalidInput)])
        declineModel.send(.requestApprove)
        declineModel.send(.confirmApprove)
        await until { !declineModel.state.busy && declineModel.state.failure == .invalidInput }

        declineModel.send(.decline)
        #expect(declineModel.state.failure == nil)
        await until { if case .finished(let end) = declineModel.state.step { end.phase == .rejected } else { false } }
        #expect(declineModel.state.failure == nil)
        #expect(declineStore.load(account: "acc-clear-decline") == nil)

        // New ceremony: sticky failure also clears immediately when user chooses cancel.
        let cancelStore = InMemoryPairingOperationStore()
        let cancelFake = PairingFake(statuses: [.success(review1)])
        let cancelModel = PairingViewModel(repository: cancelFake, account: "acc-clear-cancel", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: cancelStore)
        cancelModel.send(.scannedQR(sampleDesktopQR))
        await until { cancelModel.state.step == .review(review1) }
        await cancelFake.setApproveResults([.failure(.invalidInput)])
        cancelModel.send(.requestApprove)
        cancelModel.send(.confirmApprove)
        await until { !cancelModel.state.busy && cancelModel.state.failure == .invalidInput }

        cancelModel.send(.cancel)
        #expect(cancelModel.state.failure == nil)
        await until { if case .finished(let end) = cancelModel.state.step { end.phase == .cancelled } else { false } }
        #expect(cancelModel.state.failure == nil)
        #expect(cancelStore.load(account: "acc-clear-cancel") == nil)
    }

    @Test func stickyConfirmFailurePersistsOnSameTranscriptAndClearsOnNewTranscript() async {
        let compare1 = progress(.sasPending, transcript: "TH1", emoji: [1, 2, 3, 4, 5, 6, 7])
        let compare2 = progress(.sasPending, transcript: "TH2", emoji: [7, 6, 5, 4, 3, 2, 1])
        let fake = PairingFake(statuses: [.success(compare1)])
        let model = PairingViewModel(repository: fake, account: "acc-sticky-confirm", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image })

        model.send(.scannedQR(sampleDesktopQR))
        await until { model.state.step == .compare(compare1) }

        await fake.setConfirmResults([.failure(.invalidData)])
        model.send(.symbolsMatch(true))
        await until { !model.state.busy && model.state.failure == .invalidData }

        let polls = await fake.statusCount()
        for _ in 0..<2000 where await fake.statusCount() < polls + 3 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(model.state.step == .compare(compare1))
        #expect(model.state.failure == .invalidData)

        await fake.setStatuses([.success(compare2)])
        await until { model.state.step == .compare(compare2) }
        #expect(model.state.failure == nil)
    }

    @Test func negativeControlsTransientPollOfflineClearsAndTerminalPairingIssuesStop() async {
        // Control 1: A transient .offline failure from status polling clears on the next successful poll.
        let store = InMemoryPairingOperationStore()
        let review = progress(.proposalPending, transcript: "TH", proposal: "PH1")
        let fake = PairingFake(statuses: [.success(review)])
        let model = PairingViewModel(repository: fake, account: "acc-neg-controls", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: store)

        model.send(.scannedQR(sampleDesktopQR))
        await until { model.state.step == .review(review) }

        await fake.setStatuses([.failure(.offline)])
        await until { model.state.failure == .offline }
        #expect(model.state.step == .review(review))
        #expect(store.load(account: "acc-neg-controls") == operation)

        await fake.setStatuses([.success(review)])
        await until { model.state.failure == nil }
        #expect(model.state.step == .review(review))
        #expect(model.state.failure == nil)

        // Control 2: Terminal .pairing(.expired) from status polling stops the ceremony and clears operationStore,
        // even when a sticky mutation failure was being shown.
        await fake.setApproveResults([.failure(.invalidInput)])
        model.send(.requestApprove)
        model.send(.confirmApprove)
        await until { !model.state.busy && model.state.failure == .invalidInput }
        #expect(store.load(account: "acc-neg-controls") == operation)

        await fake.setStatuses([.failure(.pairing(.expired))])
        await until { model.state.step == .stopped(.pairing(.expired)) }
        #expect(model.state.failure == .pairing(.expired))
        #expect(store.load(account: "acc-neg-controls") == nil)

        // Control 3: Terminal .pairing(.retired) from approve mutation stops the ceremony and clears operationStore.
        let retiredStore = InMemoryPairingOperationStore()
        let retiredFake = PairingFake(statuses: [.success(review)])
        let retiredModel = PairingViewModel(repository: retiredFake, account: "acc-neg-retired", pollInterval: .milliseconds(1), busyRetryDelay: .milliseconds(1), render: { _ in image }, operationStore: retiredStore)
        retiredModel.send(.scannedQR(sampleDesktopQR))
        await until { retiredModel.state.step == .review(review) }

        await retiredFake.setApproveResults([.failure(.pairing(.retired))])
        retiredModel.send(.requestApprove)
        retiredModel.send(.confirmApprove)
        await until { retiredModel.state.step == .stopped(.pairing(.retired)) }
        #expect(retiredModel.state.failure == .pairing(.retired))
        #expect(!retiredModel.state.confirmingApproval)
        #expect(retiredStore.load(account: "acc-neg-retired") == nil)
    }
}
