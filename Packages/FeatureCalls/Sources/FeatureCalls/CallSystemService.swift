// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
import Push
import RFLocalization

@MainActor private final class CallPeerNameCache {
    var names: [String: String] = [:]
}

/// App-lifetime owner of the system call integration for the active account: observes
/// `call.changed`, keeps the system UI in step, and carries out its actions through the
/// repository. Construct once (one CallKit provider per process) and call `start(account:)`
/// after unlock and `stop()` on lock or account switch.
@MainActor public final class CallSystemService {
    private let repository: any CallsRepository
    private let peerNames: (any CallPeerNames)?
    private let nameCache = CallPeerNameCache()
    public let bridge: CallSystemBridge
    private var observer: Task<Void, Never>?
    private var account: String?
    private var rows: [String: CallRecord] = [:]
    private var surfacedIncoming: Set<String> = []
    private let audio: CallAudioSession?
    public var onIncomingCall: ((String, CallRecord) -> Void)?
    public var onLiveCallObserved: ((String, CallRecord) -> Void)?
    /// True while any call is ringing, connecting, active, or a PushKit wake placeholder is live.
    public var hasActiveCall: Bool {
        rows.values.contains { $0.phase != .ended } || bridge.hasActiveCall
    }
    public func activeCall(for account: String) -> CallRecord? {
        guard self.account == account else { return nil }
        return rows.values.first { $0.phase != .ended }
    }
    public init(repository: any CallsRepository, provider: any CallSystemProvider, audio: CallAudioSession? = nil,
                peerNames: (any CallPeerNames)? = nil, display: @escaping (CallRecord) -> String = { CallDisplay.handle($0) }) {
        self.repository = repository; self.audio = audio; self.peerNames = peerNames
        let cache = nameCache
        bridge = CallSystemBridge(provider: provider, availability: { repository.mediaAvailability() }, display: { row in
            if let name = cache.names[row.peerID] {
                let clean = RFUntrustedText.clean(name, kind: .identity)
                if !clean.isEmpty { return clean }
            }
            return display(row)
        })
        bridge.onIntent = { [weak self] intent in self?.perform(intent) }
        bridge.onIntentAsync = { [weak self] intent in await self?.performAsync(intent) ?? false }
        // An interruption (a cellular call, an alarm) pauses the engine's audio I/O.
        audio?.onEvent = { [weak self] event in
            switch event {
            case .interrupted: self?.perform(.audio(active: false))
            case .interruptionEnded(let resume): if resume { self?.perform(.audio(active: true)) }
            case .routeChanged(let route):
                guard let self else { return }
                Task { [repository = self.repository] in await repository.audioRouteChanged(route) }
            }
        }
    }
    public func start(account: String) {
        guard self.account != account || observer == nil else { return }
        stop(); self.account = account
        if bridge.enabled { audio?.startObserving() }
        observer = Task { [weak self, repository] in
            let observation = await repository.observe(account: account)
            for await update in observation.stream {
                guard !Task.isCancelled, let self else { break }
                if update == .invalidated { await self.refresh(account: account) }
            }
            await observation.stop()
        }
    }
    public func stop() {
        observer?.cancel(); observer = nil; account = nil
        let activeIDs = Array(rows.keys)
        rows = [:]; surfacedIncoming.removeAll(); nameCache.names = [:]; audio?.stopObserving()
        bridge.resetAll(reason: .failed)
        for id in activeIDs {
            Task { [repository] in await repository.stopMedia(callID: id) }
        }
    }
    /// The app invited a call: show it in the system UI.
    public func outgoingStarted(_ row: CallRecord) async {
        configureAudio(video: row.videoOffered || row.videoNegotiated)
        rows[row.id] = row
        if let account, let peerNames, nameCache.names[row.peerID] == nil {
            let fetched = await peerNames.names(account: account, peers: [row.peerID])
            for (peer, name) in fetched { nameCache.names[peer] = name }
        }
        await bridge.outgoingStarted(row)
    }
    /// Syncs an in-app mute toggle into the system call UI.
    public func requestMute(callID: String, muted: Bool) async {
        await bridge.requestMute(callID: callID, muted: muted)
    }
    private func configureAudio(video: Bool) {
        #if os(iOS)
        try? audio?.configure(video: video)
        #endif
    }
    private func refresh(account: String) async {
        guard bridge.enabled, case .success(let page) = await repository.history(account: account, cursor: nil), self.account == account else { return }
        for row in page.rows { rows[row.id] = row }
        if let peerNames {
            let livePeers = Array(Set(page.rows.filter { $0.phase != .ended }.map(\.peerID))).filter { nameCache.names[$0] == nil }
            if !livePeers.isEmpty {
                let fetched = await peerNames.names(account: account, peers: livePeers)
                guard self.account == account else { return }
                for (peer, name) in fetched { nameCache.names[peer] = name }
            }
        }
        if let incoming = page.rows.first(where: { $0.phase == .incomingRinging }) {
            configureAudio(video: incoming.videoOffered || incoming.videoNegotiated)
            if surfacedIncoming.insert(incoming.id).inserted {
                onIncomingCall?(account, incoming)
            }
        }
        if let live = page.rows.first(where: { [.outgoingRinging, .connecting, .active].contains($0.phase) }) {
            onLiveCallObserved?(account, live)
        }
        await bridge.update(page.rows)
        for row in page.rows where row.phase == .connecting || row.phase == .active { _ = await repository.connectMedia(account: account, call: row) }
        for row in page.rows where row.phase == .ended { await repository.stopMedia(callID: row.id); rows[row.id] = nil; surfacedIncoming.remove(row.id) }
    }
    private func resolveRow(id: String, account: String) async -> CallRecord? {
        if let cached = rows[id] { return cached }
        if case .success(let page) = await repository.history(account: account, cursor: nil) {
            for row in page.rows { rows[row.id] = row }
            return rows[id]
        }
        return nil
    }
    private func perform(_ intent: CallSystemIntent) {
        Task { _ = await performAsync(intent) }
    }
    private func performAsync(_ intent: CallSystemIntent) async -> Bool {
        guard let account else { return false }
        switch intent {
        case .answer(let id):
            guard let row = await resolveRow(id: id, account: account) else {
                PushLog.call.notice("push.call.answer.missing")
                bridge.reportEnded(callID: id, reason: .failed)
                return false
            }
            let result = await repository.signal(account: account, attempt: CallSignalAttempt(expected: row, signal: .answer, operationID: UUID().uuidString))
            switch result {
            case .success(let updated):
                rows[id] = updated
                if updated.phase == .ended {
                    bridge.reportEnded(callID: id, reason: CallSystemMapping.reason(updated))
                    await repository.stopMedia(callID: id)
                    rows[id] = nil; surfacedIncoming.remove(id)
                    return false
                }
                if updated.phase == .connecting || updated.phase == .active {
                    _ = await repository.connectMedia(account: account, call: updated)
                }
                return true
            case .failure:
                PushLog.call.notice("push.call.answer.failed")
                bridge.reportEnded(callID: id, reason: .failed)
                return false
            }
        case .end(let id):
            guard let row = await resolveRow(id: id, account: account), row.canHangup else {
                await repository.stopMedia(callID: id)
                return true
            }
            let result = await repository.signal(account: account, attempt: CallSignalAttempt(expected: row, signal: row.canDecline ? .decline : .hangup, operationID: UUID().uuidString))
            await repository.stopMedia(callID: id)
            switch result {
            case .success(let updated):
                if updated.phase == .ended {
                    rows[id] = nil; surfacedIncoming.remove(id)
                } else {
                    rows[id] = updated
                }
            case .failure:
                PushLog.call.notice("push.call.end.failed")
                await refresh(account: account)
            }
            return true
        case .mute(let id, let muted):
            let result = await repository.control(.mute(muted), callID: id)
            if case .failure = result {
                PushLog.call.notice("push.call.mute.failed")
                return false
            }
            return true
        case .audio(let active):
            await repository.audioSession(active: active)
            return true
        }
    }
    deinit { observer?.cancel() }
}

/// The text the system call UI shows for a call: the peer id as a left-to-right identifier.
public enum CallDisplay {
    public static func handle(_ row: CallRecord) -> String { RFIdentifier.display(row.peerID) }
}
