// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
@Observable @MainActor public final class CallsViewModel {
    public private(set) var state: CallsState
    private let repository: any CallsRepository
    private let microphone: any MicrophoneRepository
    private let avatars: any AvatarRepository
    private let account: String
    private let permissions: (any CallPermissionRequesting)?
    private let peerNames: (any CallPeerNames)?
    private let emit: (CallsEvent) -> Void
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var more: Task<Void, Never>?
    @ObservationIgnored private var mutation: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var livePoll: Task<Void, Never>?
    @ObservationIgnored private var mediaWatch: Task<Void, Never>?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var epoch: UInt64 = 0
    @ObservationIgnored private var readID: UInt64 = 0
    @ObservationIgnored private var mutationID: UInt64 = 0
    @ObservationIgnored private var watchID: UInt64 = 0
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var connectedCalls: Set<String> = []
    /// Call IDs for which the local user explicitly opted into video (`startVideo` / `answerVideo`).
    /// Peer signaling (`peerVideoEnabled`) NEVER inserts into this set.
    @ObservationIgnored private var localVideoOptInCalls: Set<String> = []
    @ObservationIgnored private var pendingOutgoingVideoOptIn = false
    @ObservationIgnored private var cachedNames: [String: String] = [:]
    @ObservationIgnored private var cachedAvatars: [String: Data] = [:]
    @ObservationIgnored private var fetchedNamePeers: Set<String> = []
    @ObservationIgnored private var fetchedAvatarPeers: Set<String> = []
    @ObservationIgnored private var trackedMediaCallID: String?
    @ObservationIgnored private var lastPeerVideoEnabled: [String: Bool] = [:]
    public init(repository: any CallsRepository, microphone: any MicrophoneRepository, avatars: any AvatarRepository = UnavailableAvatarRepository(), account: String, state: CallsState = CallsState(),
                permissions: (any CallPermissionRequesting)? = nil, peerNames: (any CallPeerNames)? = nil, emit: @escaping (CallsEvent) -> Void) {
        self.repository = repository; self.microphone = microphone; self.avatars = avatars; self.account = account; self.permissions = permissions; self.peerNames = peerNames
        var initial = state; initial.accountID = account; initial.media = repository.mediaAvailability(); self.state = initial; self.emit = emit
    }
    public func send(_ action: CallsAction) {
        switch action {
        case .appeared, .refresh: refresh(); observe()
        case .loadMore: loadMore()
        case .filter(let value): state.query = String(value.prefix(256)); project()
        case .mode(let mode):
            guard !state.busy else { return }
            if case .detail(let id) = mode, !state.calls.contains(where: { $0.id == id }) { return }
            state.mode = mode; state.failure = nil; state.permissionNeeded = nil; project(); refresh()
        case .start:
            guard !state.busy, state.pending == nil, case .dial(let conversation) = state.mode else { return }
            // While the engine refuses, a real invite would ring a peer this phone cannot hear.
            guard state.canCall else { state.failure = repository.audioUnavailable(); return }
            pendingOutgoingVideoOptIn = false
            state.preferVideo = false
            withMicrophone { [weak self, repository, account] in self?.perform { await repository.start(account: account, conversation: conversation, video: false) } }
        case .startVideo:
            guard !state.busy, state.pending == nil, case .dial(let conversation) = state.mode else { return }
            guard state.canCall else { state.failure = repository.audioUnavailable(); return }
            guard state.canVideoCall else { state.failure = .unsupported; return }
            withMicrophone { [weak self, repository, account] in
                guard let self else { return }
                self.withCameraForVideo { granted in
                    if granted {
                        self.pendingOutgoingVideoOptIn = true
                        self.state.preferVideo = true
                        self.perform { await repository.start(account: account, conversation: conversation, video: true) }
                    } else {
                        self.state.permissionNeeded = .camera
                        self.pendingOutgoingVideoOptIn = false
                        self.state.preferVideo = false
                        self.perform { await repository.start(account: account, conversation: conversation, video: false) }
                    }
                }
            }
        case .retryCall:
            guard !state.busy, state.pending == nil else { return }
            if case .dial = state.mode {
                state.failure = nil
                state.permissionNeeded = nil
                send(state.preferVideo ? .startVideo : .start)
            } else if let row = state.selected, row.phase == .active, case .failed(.deviceUnavailable)? = state.mediaState {
                state.failure = nil
                connectedCalls.remove(row.id)
                followMedia()
            } else if let row = state.selected, row.phase == .ended, !row.conversationID.isEmpty {
                let wantsVideo = state.preferVideo || row.videoOffered || row.videoNegotiated
                state.failure = nil
                state.permissionNeeded = nil
                state.preferVideo = wantsVideo
                state.mode = .dial(row.conversationID)
                project()
                send(wantsVideo ? .startVideo : .start)
            }
        case .answer:
            guard state.canAnswer, let selected = state.selected else {
                if !state.canCall { state.failure = repository.audioUnavailable() }; return
            }
            localVideoOptInCalls.remove(selected.id)
            let attempt = CallSignalAttempt(expected: selected, signal: .answer, operationID: UUID().uuidString, video: false)
            withMicrophone { [weak self, repository, account] in self?.perform { await repository.signal(account: account, attempt: attempt) } }
        case .answerVideo:
            guard state.canAnswer, let selected = state.selected else {
                if !state.canCall { state.failure = repository.audioUnavailable() }; return
            }
            guard state.canVideoCall else { state.failure = .unsupported; return }
            withMicrophone { [weak self, repository, account] in
                guard let self else { return }
                self.withCameraForVideo { granted in
                    if granted {
                        self.localVideoOptInCalls.insert(selected.id)
                        let attempt = CallSignalAttempt(expected: selected, signal: .answer, operationID: UUID().uuidString, video: true)
                        self.perform(clearVideoOptInOnFailure: selected.id) { await repository.signal(account: account, attempt: attempt) }
                    } else {
                        self.localVideoOptInCalls.remove(selected.id)
                        self.state.permissionNeeded = .camera
                        let attempt = CallSignalAttempt(expected: selected, signal: .answer, operationID: UUID().uuidString, video: false)
                        self.perform { await repository.signal(account: account, attempt: attempt) }
                    }
                }
            }
        case .control(let control):
            guard let capabilities = state.media.capabilities, let selected = state.selected, selected.phase == .active, Self.allowed(control, capabilities) else { return }
            if case .camera(true) = control {
                guard CallVideoPolicy.canEnableCamera(stage: state.stage, row: selected, capabilities: capabilities) else { return }
                let callID = selected.id
                if let permissions {
                    permissions.requestPermission(.camera) { [weak self] granted in
                        guard let self else { return }
                        guard granted else { self.state.permissionNeeded = .camera; return }
                        guard let current = self.state.selected,
                              current.id == callID,
                              CallVideoPolicy.canEnableCamera(stage: self.state.stage, row: current, capabilities: self.state.media.capabilities) else { return }
                        self.apply(control, callID: callID)
                    }
                } else {
                    apply(control, callID: callID)
                }
            } else {
                if case .camera(false) = control { localVideoOptInCalls.remove(selected.id) }
                apply(control, callID: selected.id)
            }
        case .signal(let signal, let callID, let sequence):
            guard signal != .answer, state.pending == nil, !state.busy, let selected = state.selected, state.fresh, selected.id == callID, selected.sequence == sequence,
                  (signal == .decline ? selected.canDecline : selected.canHangup) else { return }
            let attempt = CallSignalAttempt(expected: selected, signal: signal, operationID: UUID().uuidString)
            perform { [repository, account] in await repository.signal(account: account, attempt: attempt) }
        case .reconcile(let operationID):
            guard !state.busy, let pending = state.pending, pending.operationID == operationID else { return }
            perform { [repository, account] in await repository.signal(account: account, attempt: pending) }
        case .openSettings: emit(.openSystemSettings)
        case .settingsResult(let opened): if !opened { state.failure = .localFailure }
        case .permissionResolved(let permission, let granted): if !granted { state.permissionNeeded = permission } else if state.permissionNeeded == permission { state.permissionNeeded = nil }
        case .dismissPermission: state.permissionNeeded = nil
        case .disappeared:
            epoch &+= 1; readID &+= 1; watchID &+= 1
            [read, more, mutation, observer, livePoll, mediaWatch, connecting].forEach { $0?.cancel() }; observer = nil; livePoll = nil; mediaWatch = nil; pendingRefresh = false; hasLoaded = false
            localVideoOptInCalls.removeAll(); pendingOutgoingVideoOptIn = false
            cachedNames.removeAll(); cachedAvatars.removeAll(); fetchedNamePeers.removeAll(); fetchedAvatarPeers.removeAll()
            trackedMediaCallID = nil; lastPeerVideoEnabled.removeAll()
            let mode = state.mode; let preferVideo = state.preferVideo; let dialPeerName = state.dialPeerName
            state = CallsState(mode: mode, preferVideo: preferVideo, dialPeerName: dialPeerName); state.accountID = account; state.media = repository.mediaAvailability()
        }
    }
    static func allowed(_ control: CallMediaControl, _ capabilities: CallMediaCapabilities) -> Bool {
        switch control {
        case .mute: capabilities.audio
        case .route: capabilities.speakerRoute
        case .camera: capabilities.video
        case .switchCamera: capabilities.video && capabilities.cameraSwitch
        }
    }
    /// Runs `next` once the microphone is usable. Without the app hook the system status is
    /// read and a missing grant becomes the permission-needed state.
    private func withMicrophone(_ next: @escaping @MainActor () -> Void) {
        state.permissionNeeded = nil
        if let permissions {
            permissions.requestPermission(.microphone) { [weak self] granted in
                guard let self else { return }
                if granted { next() } else { self.state.permissionNeeded = .microphone }
            }
            return
        }
        Task { [weak self, microphone] in
            let status = await microphone.status()
            guard let self else { return }
            self.state.microphone = status
            if status == .granted { next() } else { self.state.permissionNeeded = .microphone }
        }
    }
    /// Requests camera permission only on explicit user video action.
    private func withCameraForVideo(_ next: @escaping @MainActor (Bool) -> Void) {
        guard let permissions else { next(true); return }
        permissions.requestPermission(.camera, resolved: next)
    }
    private func apply(_ control: CallMediaControl, callID: String) {
        Task { [weak self, repository, account] in
            switch control {
            case .camera(true):
                // Signal `call.media.set_video(true)` FIRST; start local capture only on success.
                let signalResult = await repository.setVideo(account: account, callID: callID, enabled: true)
                if case .failure(let failure) = signalResult {
                    guard let self, self.state.selected?.id == callID else { return }
                    self.state.failure = failure
                    return
                }
                let captureResult = await repository.control(.camera(true), callID: callID)
                if case .failure(let failure) = captureResult {
                    _ = await repository.setVideo(account: account, callID: callID, enabled: false)
                    guard let self, self.state.selected?.id == callID else { return }
                    self.state.camera = false
                    self.state.failure = failure
                    return
                }
                guard let self, self.state.selected?.id == callID else { return }
                self.state.camera = true
            case .camera(false):
                // Stop local capture FIRST, then signal `call.media.set_video(false)`.
                let captureResult = await repository.control(.camera(false), callID: callID)
                let signalResult = await repository.setVideo(account: account, callID: callID, enabled: false)
                guard let self, self.state.selected?.id == callID else { return }
                self.state.camera = false
                if case .failure(let failure) = captureResult {
                    self.state.failure = failure
                } else if case .failure(let failure) = signalResult {
                    self.state.failure = failure
                }
            case .mute(let value):
                let result = await repository.control(.mute(value), callID: callID)
                guard let self, self.state.selected?.id == callID else { return }
                switch result {
                case .success:
                    self.state.muted = value
                    self.emit(.muteChanged(callID: callID, muted: value))
                case .failure(let failure): self.state.failure = failure
                }
            case .route(let value):
                let result = await repository.control(.route(value), callID: callID)
                guard let self, self.state.selected?.id == callID else { return }
                switch result {
                case .success: self.state.route = value
                case .failure(let failure): self.state.failure = failure
                }
            case .switchCamera:
                let result = await repository.control(.switchCamera, callID: callID)
                guard let self, self.state.selected?.id == callID else { return }
                if case .failure(let failure) = result { self.state.failure = failure }
            }
        }
    }
    private func perform(clearVideoOptInOnFailure optInCallID: String? = nil, _ operation: @escaping @Sendable () async -> RepositoryResult<CallRecord>) {
        guard !state.busy else { return }
        readID &+= 1; mutationID &+= 1; read?.cancel(); state.loading = false; state.busy = true; let current = epoch
        mutation = Task { [weak self, repository, account] in
            let result = await operation(); let pending = await repository.pending(account: account)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.busy = false; self.state.pending = pending
            switch result { case .success(let row):
                self.state.failure = nil; self.state.mode = .detail(row.id)
                if self.pendingOutgoingVideoOptIn {
                    self.pendingOutgoingVideoOptIn = false
                    if row.direction == .outgoing { self.localVideoOptInCalls.insert(row.id) }
                }
                if row.direction == .outgoing, row.phase == .outgoingRinging { self.emit(.outgoingStarted(row)) }
                self.refresh()
            case .failure(let failure):
                self.pendingOutgoingVideoOptIn = false
                if let optInCallID { self.localVideoOptInCalls.remove(optInCallID) }
                self.state.failure = failure; self.state.fresh = false
                if failure == .locked { self.state.calls = []; self.state.selected = nil }
                if self.pendingRefresh { self.pendingRefresh = false; self.refresh() }
            }
        }
    }
    private func refresh() {
        guard !state.busy else { pendingRefresh = true; return }
        readID &+= 1; let id = readID; read?.cancel(); more?.cancel()
        if !hasLoaded { state.loading = true; state.fresh = false }
        state.accountID = account; state.media = repository.mediaAvailability()
        let knownNamePeers = fetchedNamePeers
        let knownAvatarPeers = fetchedAvatarPeers
        read = Task { [weak self, repository, microphone, avatars, account, peerNames] in
            let pending = await repository.pending(account: account)
            let result = await repository.history(account: account, cursor: nil), permission = await microphone.status()
            var newNames: [String: String] = [:]
            var queriedNamePeers: [String] = []
            var newAvatars: [String: Data] = [:]
            var queriedAvatarPeers: [String] = []
            if case .success(let page) = result {
                let peers = Array(Set(page.rows.map(\.peerID)))
                let missingNames = peers.filter { !knownNamePeers.contains($0) }
                if let peerNames, !missingNames.isEmpty {
                    newNames = await peerNames.names(account: account, peers: missingNames)
                    queriedNamePeers = missingNames
                }
                let missingAvatars = peers.filter { !knownAvatarPeers.contains($0) }
                for peer in missingAvatars {
                    if case .success(let avatar) = await avatars.contactAvatar(account: account, contact: peer, includeBytes: true) {
                        queriedAvatarPeers.append(peer)
                        if avatar.hasAvatar, avatar.availability == .ready, let data = avatar.pngData {
                            newAvatars[peer] = data
                        }
                    }
                }
            }
            guard !Task.isCancelled, let self, self.readID == id else { return }
            self.state.pending = pending; self.state.microphone = permission; self.state.loading = false
            switch result {
            case .success(let page):
                self.hasLoaded = true
                for peer in queriedNamePeers { self.fetchedNamePeers.insert(peer) }
                for (peer, name) in newNames { self.cachedNames[peer] = name }
                for peer in queriedAvatarPeers { self.fetchedAvatarPeers.insert(peer) }
                for (peer, data) in newAvatars { self.cachedAvatars[peer] = data }
                self.state.calls = Array(page.rows.prefix(CallsState.window))
                self.state.nextCursor = page.nextCursor
                self.state.names = self.cachedNames
                self.state.avatars = self.cachedAvatars
                self.state.fresh = true
                self.state.failure = nil
            case .failure(let failure):
                self.state.failure = failure
                self.state.fresh = false
                if failure == .locked { self.state.calls = [] }
            }
            self.project(); self.followMedia()
            if self.state.autoDial {
                self.state.autoDial = false
                if case .dial = self.state.mode, self.state.failure == nil, self.state.pending == nil, !self.state.busy {
                    self.send(self.state.preferVideo ? .startVideo : .start)
                }
            }
            if self.pendingRefresh { self.pendingRefresh = false; self.refresh() }
        }
    }
    private func loadMore() {
        guard let cursor = state.nextCursor, more == nil || more?.isCancelled == true, !state.loading else { return }
        let id = readID
        more = Task { [weak self, repository, account] in
            let result = await repository.history(account: account, cursor: cursor)
            guard !Task.isCancelled, let self, self.readID == id else { return }
            self.more = nil
            switch result {
            case .success(let page):
                let known = Set(self.state.calls.map(\.id))
                self.state.calls.append(contentsOf: page.rows.filter { !known.contains($0.id) })
                // A bounded window: the oldest rows leave memory first.
                if self.state.calls.count > CallsState.window { self.state.calls.removeLast(self.state.calls.count - CallsState.window) }
                self.state.nextCursor = self.state.calls.count >= CallsState.window ? nil : page.nextCursor
                self.project()
            case .failure(let failure): self.state.failure = failure
            }
        }
    }
    private func project() {
        state.visibleCalls = state.query.isEmpty ? state.calls : state.calls.filter { row in
            row.peerID.localizedCaseInsensitiveContains(state.query) || state.names[row.peerID]?.localizedCaseInsensitiveContains(state.query) == true
        }
        if case .dial(let conversation) = state.mode,
           let live = state.calls.first(where: { $0.conversationID == conversation && [.incomingRinging, .outgoingRinging, .connecting, .active].contains($0.phase) }) {
            state.mode = .detail(live.id)
        }
        if case .detail(let id) = state.mode { state.selected = state.calls.first { $0.id == id } } else { state.selected = nil }
        if state.selected?.id != trackedMediaCallID {
            trackedMediaCallID = state.selected?.id
            state.muted = false
            state.route = .receiver
            state.mediaState = nil
            state.camera = false
            state.remoteVideo = false
        }
        syncLivePoll()
    }
    /// Periodic fallback refresh while a call is live (ringing/connecting/active), matching Android's
    /// 2-second poll so missed or coalesced `call.changed` pushes never stall the call screen.
    private func syncLivePoll() {
        let isLive: Bool = if let phase = state.selected?.phase {
            [.outgoingRinging, .incomingRinging, .connecting, .active].contains(phase)
        } else {
            false
        }
        guard isLive else { livePoll?.cancel(); livePoll = nil; return }
        guard livePoll == nil else { return }
        let current = epoch
        livePoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.epoch == current else { break }
                guard let phase = self.state.selected?.phase,
                      [.outgoingRinging, .incomingRinging, .connecting, .active].contains(phase) else { break }
                if !self.state.loading && !self.state.busy {
                    self.refresh()
                }
            }
            if let self, self.epoch == current { self.livePoll = nil }
        }
    }
    /// Hands an active call's media to the engine once, and stops it when the call ends.
    /// Iron security rule: `peerVideoEnabled` updates remote video display only and NEVER enables local camera.
    private func followMedia() {
        guard let row = state.selected, state.canCall else { return }
        if row.phase == .ended {
            localVideoOptInCalls.remove(row.id)
            lastPeerVideoEnabled.removeValue(forKey: row.id)
            state.camera = false
            state.remoteVideo = false
            if connectedCalls.remove(row.id) != nil {
                let id = row.id; Task { [repository] in await repository.stopMedia(callID: id) }; state.mediaState = .stopped
            }
            return
        }
        let peerVideoActive = row.videoNegotiated && row.peerVideoEnabled
        let wasPeerVideo = lastPeerVideoEnabled[row.id]
        lastPeerVideoEnabled[row.id] = peerVideoActive
        if peerVideoActive {
            state.remoteVideo = true
            if wasPeerVideo != true, connectedCalls.contains(row.id) {
                let id = row.id
                Task { [repository] in await repository.peerVideoChanged(callID: id, enabled: true) }
            }
        } else if wasPeerVideo == true {
            state.remoteVideo = false
            let id = row.id
            Task { [repository] in await repository.peerVideoChanged(callID: id, enabled: false) }
        }
        guard row.phase == .connecting || row.phase == .active else { return }
        if !connectedCalls.contains(row.id) {
            connectedCalls.insert(row.id); watchMedia(); let current = epoch
            connecting = Task { [weak self, repository, account] in
                let result = await repository.connectMedia(account: account, call: row)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                if case .failure(let failure) = result {
                    self.connectedCalls.remove(row.id)
                    self.state.mediaState = .failed(.invalidMaterial); self.state.failure = failure
                    return
                }
                self.activateOptInLocalVideoIfReady(row)
            }
        } else {
            activateOptInLocalVideoIfReady(row)
        }
    }
    /// Opens local camera ONLY when the call is active, video is negotiated, and the local user explicitly opted in.
    private func activateOptInLocalVideoIfReady(_ row: CallRecord) {
        if CallVideoPolicy.isVideoDeclined(row) {
            localVideoOptInCalls.remove(row.id)
            return
        }
        guard row.phase == .active, row.videoNegotiated, state.canVideoCall, !state.camera,
              localVideoOptInCalls.remove(row.id) != nil else { return }
        apply(.camera(true), callID: row.id)
    }
    private func watchMedia() {
        guard mediaWatch == nil else { return }
        mediaWatch = Task { [weak self, repository] in
            for await event in repository.mediaEvents() {
                guard !Task.isCancelled, let self else { break }
                guard let id = self.state.selected?.id else { continue }
                switch event {
                case .state(let call, let value) where call == id: self.state.mediaState = value
                case .remoteVideo(let call, let active) where call == id:
                    if active || !(self.state.selected?.videoNegotiated == true && self.state.selected?.peerVideoEnabled == true) {
                        self.state.remoteVideo = active
                    }
                case .muted(let call, let muted) where call == id: self.state.muted = muted
                case .route(let call, let route) where call == id: self.state.route = route
                default: break
                }
            }
        }
    }
    private func observe() {
        guard observer == nil else { return }; watchID &+= 1; let id = watchID
        observer = Task { [weak self, repository, account] in
            let observation = await repository.observe(account: account)
            for await update in observation.stream {
                guard !Task.isCancelled, let self else { break }
                switch update {
                case .invalidated:
                    if !self.hasLoaded { self.state.fresh = false }
                    if self.state.loading || self.state.busy { self.pendingRefresh = true } else { self.refresh() }
                case .failed(let failure):
                    self.state.fresh = false
                    self.state.failure = failure
                }
            }
            await observation.stop(); if let self, self.watchID == id { self.observer = nil; self.state.fresh = false }
        }
    }
    /// Attaches a video view for the engine (not an action: views are not values).
    public func attachVideo(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) { repository.attachVideo(surface, slot: slot, callID: callID) }
    public func settle() async {
        while true {
            let id = readID
            let mID = mutationID
            await mutation?.value
            await read?.value
            await more?.value
            await connecting?.value
            if id == readID, mID == mutationID { return }
        }
    }
    deinit { [read, more, mutation, observer, livePoll, mediaWatch, connecting].forEach { $0?.cancel() } }
}
