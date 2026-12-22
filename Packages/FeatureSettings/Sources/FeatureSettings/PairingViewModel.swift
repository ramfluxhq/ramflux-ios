// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import CoreGraphics
import Observation
import Synchronization
import AppData
import RFDesign

/// Persists only the public non-secret `(operation_id, generation)` of an in-flight pairing ceremony per account
/// so reopening `PairingScreen` (or recovering from `Busy` after a backgrounded/killed session) can resume or cancel it.
public protocol PairingOperationStore: Sendable {
    func load(account: String) -> PairingOperation?
    func save(_ operation: PairingOperation, account: String)
    func clear(account: String)
}

public struct UserDefaultsPairingOperationStore: PairingOperationStore {
    private static func key(for account: String) -> String { "org.ramflux.pairing.active." + account }
    public init() {}
    public func load(account: String) -> PairingOperation? {
        guard let raw = UserDefaults.standard.dictionary(forKey: Self.key(for: account)),
              let id = raw["id"] as? String, !id.isEmpty,
              let generation = (raw["generation"] as? NSNumber)?.uint64Value, generation >= 1 else { return nil }
        return PairingOperation(id: id, generation: generation)
    }
    public func save(_ operation: PairingOperation, account: String) {
        UserDefaults.standard.set(["id": operation.id, "generation": NSNumber(value: operation.generation)], forKey: Self.key(for: account))
    }
    public func clear(account: String) {
        UserDefaults.standard.removeObject(forKey: Self.key(for: account))
    }
}

/// In-memory store for isolated unit tests.
public final class InMemoryPairingOperationStore: PairingOperationStore {
    private let entries = Mutex<[String: PairingOperation]>([:])
    public init() {}
    public func load(account: String) -> PairingOperation? { entries.withLock { $0[account] } }
    public func save(_ operation: PairingOperation, account: String) { entries.withLock { $0[account] = operation } }
    public func clear(account: String) { entries.withLock { _ = $0.removeValue(forKey: account) } }
}

/// Follows one pairing ceremony on the inviting phone. The invitation token is read once from its erasable
/// buffer into the QR image and erased; the image is dropped when the other device joins, the ceremony ends
/// or the screen goes away. Progress is read with `device.pair.status` while the screen is visible (the
/// SDK publishes pairing progress on a separate display topic that the shared event source does not carry).
@Observable @MainActor public final class PairingViewModel {
    public private(set) var state: PairingState
    private let repository: any PairingRepository
    private let operationStore: any PairingOperationStore
    private let pollInterval: Duration
    private let busyRetryDelay: Duration
    private let now: @Sendable () -> Date
    private let render: @Sendable (UnsafeRawBufferPointer) -> CGImage?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var epoch: UInt64 = 0
    /// The transcript this device already confirmed; the SDK stays in `sas_pending` until the other side confirms.
    @ObservationIgnored private var confirmedTranscript: String?
    /// Identifies the unchanged ceremony step where a user-initiated mutation failed, so unchanged background
    /// status polls keep surfacing the action failure until the user acts again or the ceremony advances.
    private enum StickyStepAnchor: Equatable {
        case invitation(PairingOperation)
        case compare(PairingOperation, PairingPhase, transcriptHash: String?)
        case review(PairingOperation, PairingPhase, proposalHash: String?, transcriptHash: String?)
        case waiting(PairingOperation, PairingPhase, transcriptHash: String?, proposalHash: String?)

        init?(_ step: PairingState.Step) {
            switch step {
            case .invitation(let code):
                self = .invitation(code.operation)
            case .compare(let progress):
                self = .compare(progress.operation, progress.phase, transcriptHash: progress.transcriptHash)
            case .review(let progress):
                self = .review(progress.operation, progress.phase, proposalHash: progress.proposalHash, transcriptHash: progress.transcriptHash)
            case .waiting(let progress):
                self = .waiting(progress.operation, progress.phase, transcriptHash: progress.transcriptHash, proposalHash: progress.proposalHash)
            case .scan, .name, .finished, .stopped:
                return nil
            }
        }
    }
    @ObservationIgnored private var stickyFailureAnchor: StickyStepAnchor?
    public init(repository: any PairingRepository, account: String?, pollInterval: Duration = .seconds(2), busyRetryDelay: Duration = .milliseconds(500),
                now: @escaping @Sendable () -> Date = Date.init, render: @escaping @Sendable (UnsafeRawBufferPointer) -> CGImage? = KitQrCode.render,
                operationStore: any PairingOperationStore = UserDefaultsPairingOperationStore()) {
        self.repository = repository; self.operationStore = operationStore; self.pollInterval = pollInterval; self.busyRetryDelay = busyRetryDelay; self.now = now; self.render = render; state = PairingState(account: account)
    }
    public func send(_ action: PairingAction) {
        switch action {
        case .appeared:
            if state.operation != nil { schedulePoll(immediately: true) }
            else { resumePersistedIfAny() }
        case .covered(let value): state.covered = value
        case .disappeared: abandon()
        case .scannedQR(let raw): scan(raw)
        case .clearScanFailure: if case .scan = state.step { clearFailure() }
        case .showSponsorQR:
            guard case .scan = state.step, !state.busy else { return }
            clearFailure(); state.step = .name
        case .showScanner:
            guard case .name = state.step, !state.busy else { return }
            clearFailure(); state.step = .scan
        case .setName(let name): if case .name = state.step { state.deviceName = name }
        case .begin: begin()
        case .symbolsMatch(let matches):
            guard case .compare(let shown) = state.step, let account = state.account, !state.busy else { return }
            mutate { [repository] in await repository.confirm(account: account, shown: shown, matches: matches, operationID: UUID().uuidString) }
                success: { [weak self] in if matches { self?.confirmedTranscript = shown.transcriptHash } }
        case .requestApprove: if case .review = state.step, !state.busy { clearFailure(); state.confirmingApproval = true }
        case .cancelApprove: state.confirmingApproval = false
        case .confirmApprove, .decline:
            guard case .review(let reviewed) = state.step, let account = state.account, !state.busy else { return }
            let approved = action == .confirmApprove
            if approved && !state.confirmingApproval { return }
            state.confirmingApproval = false
            mutate { [repository] in await repository.approve(account: account, reviewed: reviewed, approved: approved, operationID: UUID().uuidString) }
        case .cancel:
            if case .waiting(let progress) = state.step, progress.isFinalizing { return }
            guard let account = state.account, let operation = state.operation else { reset(); return }
            guard !state.busy else { return }
            stopPolling()
            if case .invitation = state.step { state.step = .waiting(PairingProgress(operation: operation, phase: .invited, expiresAt: now())) }
            mutate { [repository] in await repository.cancel(account: account, operation: operation, operationID: UUID().uuidString) }
        case .restart, .done: if state.operation == nil, !state.busy { reset() }
        }
    }

    private func scan(_ raw: String) {
        guard case .scan = state.step, !state.busy else { return }
        guard let parsed = PairingRendezvousQR.parse(raw) else {
            stickyFailureAnchor = nil; state.failure = .pairing(.invalidRendezvousQR)
            return
        }
        guard let account = state.account else { return }
        state.busy = true; clearFailure()
        let name = NativePairingRepository.validName(state.deviceName) ?? NativePairingRepository.defaultDeviceLabel()
        let qr = parsed.rawPayload, current = epoch, delay = busyRetryDelay
        work = Task { [weak self, repository] in
            var result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: qr)
            if case .failure(let firstFailure) = result, firstFailure == .pairing(.busy) || firstFailure == .offline, !Task.isCancelled {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled {
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: qr)
                }
            }
            if case .failure(.pairing(.busy)) = result, !Task.isCancelled, let saved = self?.operationStore.load(account: account) {
                switch await repository.status(account: account, operation: saved) {
                case .success(let progress) where !progress.phase.isTerminal:
                    guard let self, self.epoch == current, !Task.isCancelled else { return }
                    self.state.busy = false; self.clearFailure()
                    self.state.step = .waiting(progress)
                    self.apply(progress)
                    return
                case .success:
                    self?.operationStore.clear(account: account)
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: qr)
                case .failure(.pairing(.notFound)), .failure(.pairing(.expired)), .failure(.pairing(.retired)):
                    self?.operationStore.clear(account: account)
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: qr)
                case .failure:
                    break
                }
            }
            guard case .success(let invitation) = result else {
                guard let self, self.epoch == current, case .failure(let failure) = result else { return }
                self.state.busy = false; self.stickyFailureAnchor = nil; self.state.failure = failure; return
            }
            // The sealed invitation was delivered to the joining device via rendezvous; erase the local copy immediately.
            invitation.erase()
            guard let self, self.epoch == current, !Task.isCancelled else {
                _ = await repository.cancel(account: account, operation: invitation.operation, operationID: UUID().uuidString); return
            }
            self.operationStore.save(invitation.operation, account: account)
            self.state.busy = false
            self.state.step = .waiting(PairingProgress(operation: invitation.operation, phase: .invited, expiresAt: invitation.expiresAt))
            self.schedulePoll(immediately: true)
        }
    }

    private func begin() {
        guard case .name = state.step, let account = state.account, !state.busy else { return }
        state.busy = true; clearFailure(); let name = state.deviceName, current = epoch, delay = busyRetryDelay
        work = Task { [weak self, repository, render] in
            var result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: nil)
            if case .failure(.pairing(.busy)) = result, !Task.isCancelled {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled {
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: nil)
                }
            }
            if case .failure(.pairing(.busy)) = result, !Task.isCancelled, let saved = self?.operationStore.load(account: account) {
                switch await repository.status(account: account, operation: saved) {
                case .success(let progress) where !progress.phase.isTerminal:
                    guard let self, self.epoch == current, !Task.isCancelled else { return }
                    self.state.busy = false; self.clearFailure()
                    self.state.step = .waiting(progress)
                    self.apply(progress)
                    return
                case .success:
                    self?.operationStore.clear(account: account)
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: nil)
                case .failure(.pairing(.notFound)), .failure(.pairing(.expired)), .failure(.pairing(.retired)):
                    self?.operationStore.clear(account: account)
                    result = await repository.begin(account: account, deviceName: name, operationID: UUID().uuidString, rendezvousQR: nil)
                case .failure:
                    break
                }
            }
            guard case .success(let invitation) = result else {
                guard let self, self.epoch == current, case .failure(let failure) = result else { return }
                self.state.busy = false; self.stickyFailureAnchor = nil; self.state.failure = failure; return
            }
            // One read of the token into the code, then the buffer is erased: the image is the only copy left.
            let image = invitation.withToken { render($0) }
            invitation.erase()
            guard let self, self.epoch == current, !Task.isCancelled else {
                _ = await repository.cancel(account: account, operation: invitation.operation, operationID: UUID().uuidString); return
            }
            self.state.busy = false
            guard let image else {
                self.state.failure = .pairing(.invitationTooLarge)
                _ = await repository.cancel(account: account, operation: invitation.operation, operationID: UUID().uuidString); return
            }
            self.operationStore.save(invitation.operation, account: account)
            self.state.step = .invitation(PairingCodeImage(image: image, operation: invitation.operation, expiresAt: invitation.expiresAt))
            self.schedulePoll(immediately: false)
        }
    }
    private func resumePersistedIfAny() {
        guard (state.step == .scan || state.step == .name), let account = state.account, !state.busy,
              let saved = operationStore.load(account: account) else { return }
        state.busy = true; clearFailure(); let current = epoch
        work = Task { [weak self, repository, operationStore] in
            let result = await repository.status(account: account, operation: saved)
            guard let self, self.epoch == current, !Task.isCancelled else { return }
            self.state.busy = false
            switch result {
            case .success(let progress) where !progress.phase.isTerminal:
                self.state.step = .waiting(progress)
                self.apply(progress)
            case .success:
                operationStore.clear(account: account)
            case .failure(.pairing(.notFound)), .failure(.pairing(.expired)), .failure(.pairing(.retired)):
                operationStore.clear(account: account)
            case .failure:
                break
            }
        }
    }
    private func mutate(_ operation: @escaping @Sendable () async -> RepositoryResult<PairingProgress>, success: @escaping @MainActor () -> Void = {}) {
        stopPolling()
        state.busy = true; clearFailure(); let current = epoch, delay = busyRetryDelay
        work = Task { [weak self] in
            var result = await operation()
            if case .failure(.pairing(.busy)) = result, !Task.isCancelled {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled { result = await operation() }
            }
            guard let self, self.epoch == current, !Task.isCancelled else { return }
            self.state.busy = false
            switch result {
            case .success(let progress): success(); self.apply(progress)
            case .failure(let failure): self.fail(failure, fromMutation: true)
            }
        }
    }
    /// Moves to the step the SDK's progress calls for. Leaving the invitation step drops the QR image.
    private func apply(_ progress: PairingProgress) {
        guard let operation = state.operation, operation == progress.operation else { return }
        let next: PairingState.Step
        if progress.phase.isTerminal { next = .finished(progress) }
        else if progress.canCompare && progress.transcriptHash != confirmedTranscript { next = .compare(progress) }
        else if progress.canApprove { next = .review(progress) }
        else if progress.phase.awaitsJoiner, case .invitation(let code) = state.step {
            next = now() >= code.expiresAt ? .finished(PairingProgress(operation: operation, phase: .expired, expiresAt: code.expiresAt, result: PairingIssue.expired.rawValue)) : .invitation(code)
        } else { next = .waiting(progress) }
        if case .review(let old) = state.step, case .review(let new) = next, old.proposalHash == new.proposalHash { } else { state.confirmingApproval = false }
        let preserveStickyFailure = stickyFailureAnchor != nil && StickyStepAnchor(next) == stickyFailureAnchor
        if !preserveStickyFailure { clearFailure() }
        state.step = next
        if case .finished = next {
            stopPolling()
            if let account = state.account { operationStore.clear(account: account) }
            return
        }
        schedulePoll(immediately: false)
    }
    private func fail(_ failure: AppFailure, fromMutation: Bool) {
        // A pairing code from the SDK means this ceremony cannot continue; connection failures keep polling.
        if case .pairing(let issue) = failure, issue != .busy, issue != .comparisonChanged, issue != .publicationPending, issue != .deviceName {
            stickyFailureAnchor = nil
            state.failure = failure
            stopPolling()
            if let account = state.account { operationStore.clear(account: account) }
            state.step = .stopped(failure); return
        }
        if fromMutation {
            state.failure = failure
            stickyFailureAnchor = StickyStepAnchor(state.step)
        } else if stickyFailureAnchor == nil {
            state.failure = failure
        }
        if state.operation != nil { schedulePoll(immediately: false) }
    }
    private func clearFailure() {
        state.failure = nil
        stickyFailureAnchor = nil
    }
    private func schedulePoll(immediately: Bool) {
        guard let account = state.account, let operation = state.operation else { return }
        poll?.cancel(); let current = epoch, interval = pollInterval
        poll = Task { [weak self, repository] in
            if !immediately { try? await Task.sleep(for: interval) }
            guard !Task.isCancelled, let self, self.epoch == current, !self.state.busy, self.state.operation == operation else { return }
            if case .invitation(let code) = self.state.step, self.now() >= code.expiresAt {
                self.clearFailure()
                self.state.step = .finished(PairingProgress(operation: operation, phase: .expired, expiresAt: code.expiresAt, result: PairingIssue.expired.rawValue))
                _ = await repository.cancel(account: account, operation: operation, operationID: UUID().uuidString); return
            }
            let result = await repository.status(account: account, operation: operation)
            guard !Task.isCancelled, self.epoch == current, !self.state.busy else { return }
            switch result {
            case .success(let progress): self.apply(progress)
            case .failure(let failure): self.fail(failure, fromMutation: false)
            }
        }
    }
    private func stopPolling() { poll?.cancel(); poll = nil }
    private func reset() {
        epoch &+= 1; stopPolling(); work?.cancel(); confirmedTranscript = nil; stickyFailureAnchor = nil
        let account = state.account, covered = state.covered
        state = PairingState(account: account); state.covered = covered
    }
    /// Leaving the screen ends a ceremony that is still running: the invitation can no longer be shown.
    /// Finalizing ceremonies (`prepared`…`locally_installed` / `PublicationPending`) are left to finish.
    private func abandon() {
        let finalizing: Bool = if case .waiting(let progress) = state.step { progress.isFinalizing } else { false }
        if !finalizing, let account = state.account, let operation = state.operation {
            Task { [repository, operationStore] in
                if case .success = await repository.cancel(account: account, operation: operation, operationID: UUID().uuidString) {
                    operationStore.clear(account: account)
                }
            }
        }
        reset()
    }
    public func settle() async { await work?.value; await poll?.value }
    deinit { work?.cancel(); poll?.cancel() }
}
