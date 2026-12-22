// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData
@Observable @MainActor public final class AgentsViewModel {
    public private(set) var state: AgentsState
    private let repository: any AgentsRepository
    private let account: String
    private let emit: (AgentsEvent) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var window = RowWindow<AgentRecord>()
    @ObservationIgnored private var journal = ""
    @ObservationIgnored private var hasLoaded = false
    public init(repository: any AgentsRepository, account: String, state: AgentsState = AgentsState(), emit: @escaping (AgentsEvent) -> Void) { self.repository = repository; self.account = account; self.state = state; self.emit = emit }
    public func send(_ action: AgentsAction) {
        switch action {
        case .appeared: load(); observe()
        case .retry: load()
        case .loadMore: loadMore()
        case .query(let value): state.query = String(value.prefix(256)); project()
        case .mode(let mode):
            guard !state.busy else { return }
            state.mode = mode; state.failure = nil; state.confirmingDelete = false; state.confirmingEdit = false; state.syncingDetails = false
            switch mode {
            case .directory: project()
            case .profile(let id), .edit(let id):
                state.selected = window.rows.first { $0.id == id } ?? (state.selected?.id == id ? state.selected : nil)
                if case .edit = mode, let selected = state.selected { state.draft = selected.persona }
                loadRecord(id)
            }
        case .chat(let id):
            guard !state.busy else { return }
            generation &+= 1; let current = generation; task?.cancel(); state.loading = true; state.failure = nil
            task = Task { [weak self, repository, account] in
                let result = await repository.chatConversation(account: account, agent: id)
                guard !Task.isCancelled, let self, self.generation == current else { return }
                self.state.loading = false
                switch result { case .success(let conversation): self.emit(.navigate(.conversation(conversation))); case .failure(let failure): self.state.failure = failure }
            }
        case .draftName(let value): state.draft.name = String(value.unicodeScalars.prefix(256))
        case .draftResponsibility(let value): state.draft.responsibility = String(value.unicodeScalars.prefix(1024))
        case .save:
            guard case .edit = state.mode, state.selected != nil, !state.busy, !state.syncingDetails else { return }
            guard !state.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { state.failure = .invalidInput; return }
            state.confirmingEdit = true
        case .delete: guard case .profile = state.mode, state.selected != nil, !state.busy else { return }; state.confirmingDelete = true
        case .cancelConfirmation: if !state.busy { state.confirmingDelete = false; state.confirmingEdit = false }
        case .confirmSave:
            guard state.confirmingEdit, let agent = state.selected else { return }
            let persona = state.draft
            mutate { [repository, account] in await repository.editPersona(account: account, agent: agent.id, persona: persona) } done: { [weak self] record in
                self?.window = self?.window.patching(record) ?? RowWindow(); self?.state.selected = record; self?.state.mode = .profile(record.id); self?.project()
            }
        case .confirmDelete:
            guard state.confirmingDelete, let agent = state.selected else { return }
            mutate { [repository, account] in await repository.delete(account: account, agent: agent.id) } done: { [weak self] record in
                guard let self else { return }
                self.window = self.window.removing(record.id); self.state.selected = nil; self.state.mode = .directory; self.project()
            }
        case .decideCreation(let approved):
            guard !state.busy, let creation = state.creation else { return }
            guard !creation.requestHash.isEmpty else { state.failure = repository.unavailable(.creationDecision); return }
            generation &+= 1; let id = generation; state.busy = true; state.failure = nil; task?.cancel()
            task = Task { [weak self, repository, account] in
                let result = await repository.decideCreation(account: account, requestID: creation.id, requestHash: creation.requestHash, approved: approved)
                guard !Task.isCancelled, let self, self.generation == id else { return }
                self.state.busy = false
                switch result {
                case .success:
                    self.state.creation = nil
                    self.load()
                case .failure(let failure):
                    self.state.failure = failure
                }
            }
        case .unavailable(let capability): state.failure = repository.unavailable(capability)
        case .disappeared:
            generation &+= 1; task?.cancel(); observer?.cancel(); observer = nil
            hasLoaded = false
            window = RowWindow(); journal = ""; state = AgentsState(mode: state.mode)
        }
    }
    private func mutate(_ operation: @escaping @Sendable () async -> RepositoryResult<AgentRecord>, done: @escaping @MainActor (AgentRecord) -> Void) {
        generation &+= 1; let id = generation; state.busy = true; state.failure = nil; task?.cancel()
        task = Task { [weak self] in
            let result = await operation()
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.state.busy = false; self.state.confirmingDelete = false; self.state.confirmingEdit = false
            switch result { case .success(let record): done(record); case .failure(let failure): self.state.failure = failure }
        }
    }
    private func load() {
        generation &+= 1; let id = generation; task?.cancel(); if !hasLoaded { state.loading = true }
        task = Task { [weak self, repository, account] in
            let journal = JournalBox("")
            let first = await RowWindow.first({ cursor, limit in
                let result = await repository.page(account: account, cursor: cursor, limit: limit)
                return result.map { page in journal.set(page.journalCursor); return page.page }
            })
            let creation = await repository.pendingCreation(account: account)
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.state.loading = false
            self.hasLoaded = true
            switch first {
            case .success(let window): self.window = window; self.journal = journal.value; self.state.failure = nil
            case .failure(let failure): self.state.failure = failure; if failure == .locked { self.window = RowWindow() }
            }
            // No pending creation, or none readable: the section stays hidden rather than guessing.
            if case .success(let request) = creation { self.state.creation = request } else { self.state.creation = nil }
            self.project()
        }
    }
    private func loadMore() {
        guard window.canLoadAfter, !state.loading, !state.loadingMore, !state.busy else { return }
        generation &+= 1; let id = generation; state.loadingMore = true; let current = window
        task = Task { [weak self, repository, account] in
            let next = await current.after { cursor, limit in await repository.page(account: account, cursor: cursor, limit: limit).map(\.page) }
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.state.loadingMore = false
            switch next { case .success(let window): self.window = window; case .failure(let failure): self.state.failure = failure }
            self.project()
        }
    }
    private func loadRecord(_ agent: String) {
        generation &+= 1; let id = generation; task?.cancel(); state.loading = true
        task = Task { [weak self, repository, account] in
            let result = await repository.record(account: account, agent: agent)
            guard !Task.isCancelled, let self, self.generation == id else { return }
            self.state.loading = false
            switch result {
            case .success(let record):
                self.state.selected = record
                self.state.syncingDetails = false
                self.state.failure = nil
                self.window = self.window.patching(record)
                if case .edit = self.state.mode, self.state.draft.name.isEmpty { self.state.draft = record.persona }
                self.project()
            case .failure(let failure):
                if Self.isAgentNotFound(failure), self.state.selected?.id == agent {
                    self.state.syncingDetails = true
                    self.state.failure = nil
                } else {
                    self.state.syncingDetails = false
                    self.state.failure = failure
                    self.state.selected = nil
                }
            }
        }
    }
    /// Account invalidations carry no agent topic; `agent.watch` returns what changed since the journal
    /// cursor and only those rows are patched. When no journal cursor exists yet (for example, while only
    /// hosted-roster stubs are visible), a fresh page read picks up newly synced metadata.
    private func observe() {
        guard observer == nil else { return }
        observer = Task { [weak self, repository, account] in
            let observation = await repository.observe(account: account)
            for await update in observation.stream {
                guard !Task.isCancelled, let self else { break }
                guard case .invalidated = update, !self.state.loading, !self.state.busy else { continue }
                if self.journal.isEmpty {
                    let journal = JournalBox("")
                    let first = await RowWindow.first({ cursor, limit in
                        let result = await repository.page(account: account, cursor: cursor, limit: limit)
                        return result.map { page in journal.set(page.journalCursor); return page.page }
                    })
                    guard !Task.isCancelled, !self.state.loading, !self.state.busy else { continue }
                    if case .success(let window) = first {
                        self.window = window
                        self.journal = journal.value
                        if let selectedID = self.state.selected?.id,
                           let updated = window.rows.first(where: { $0.id == selectedID }) {
                            self.state.selected = updated
                            if Self.hasSyncedMetadata(updated) {
                                self.state.syncingDetails = false
                            }
                            if case .edit = self.state.mode, self.state.draft.name.isEmpty { self.state.draft = updated.persona }
                        }
                        self.project()
                    }
                } else if case .success(let changes) = await repository.changes(account: account, since: self.journal) {
                    guard !Task.isCancelled, !self.state.loading, !self.state.busy else { continue }
                    var needsSinglePageRefresh = false
                    for record in changes.page.rows {
                        if record.lifecycle == "retired" {
                            self.window = self.window.removing(record.id)
                            if self.state.selected?.id == record.id {
                                self.state.selected = nil
                                self.state.syncingDetails = false
                            }
                        } else {
                            if !self.window.canLoadBefore && !self.window.canLoadAfter && !self.window.rows.contains(where: { $0.id == record.id }) {
                                needsSinglePageRefresh = true
                            }
                            self.window = self.window.patching(record)
                            if self.state.selected?.id == record.id {
                                self.state.selected = record
                                self.state.syncingDetails = false
                                if case .edit = self.state.mode, self.state.draft.name.isEmpty { self.state.draft = record.persona }
                            }
                        }
                    }
                    if !changes.journalCursor.isEmpty { self.journal = changes.journalCursor }
                    if needsSinglePageRefresh {
                        let refreshedJournal = JournalBox("")
                        let first = await RowWindow.first({ cursor, limit in
                            let result = await repository.page(account: account, cursor: cursor, limit: limit)
                            return result.map { page in refreshedJournal.set(page.journalCursor); return page.page }
                        })
                        if !Task.isCancelled, !self.state.loading, !self.state.busy, case .success(let window) = first {
                            self.window = window
                            if !refreshedJournal.value.isEmpty { self.journal = refreshedJournal.value }
                        }
                    }
                    self.project()
                }
                guard !Task.isCancelled, !self.state.loading, !self.state.busy else { continue }
                if case .success(let request) = await repository.pendingCreation(account: account) {
                    self.state.creation = request
                } else {
                    self.state.creation = nil
                }
            }
            await observation.stop()
        }
    }
    private static func isAgentNotFound(_ failure: AppFailure) -> Bool {
        failure == .sdkReason("agent_not_found") || failure == .typedRefusal("agent_not_found")
    }
    private static func hasSyncedMetadata(_ record: AgentRecord) -> Bool {
        !record.persona.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !record.persona.responsibility.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !record.access.dm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !record.access.groupInviters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Projects the held window (at most a few hundred rows) into directory rows. `agent.list` has no
    /// query parameter, so the search filters the held window only.
    private func project() {
        let needle = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        state.entries = window.rows.filter {
            needle.isEmpty
                || $0.persona.name.localizedStandardContains(needle)
                || $0.id.localizedStandardContains(needle)
        }.map { record in
            let trimmedName = record.persona.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentEntry(id: record.id, name: trimmedName, detail: record.persona.responsibility, icon: KitAgentIcon.name(record.persona.avatar))
        }
        state.canLoadMore = window.canLoadAfter
    }
    public func settle() async { while true { let current = generation; await task?.value; if current == generation { return } } }
    deinit { task?.cancel(); observer?.cancel() }
}

/// A locked box for the journal cursor written inside a page reader.
private final class JournalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String
    init(_ value: String) { stored = value }
    func set(_ value: String) { lock.lock(); stored = value; lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return stored }
}

/// The persona avatar is an icon name when it names a Kit icon; anything else (a URL, an emoji) shows the default glyph.
enum KitAgentIcon {
    static func name(_ avatar: String) -> String { ["orbit", "gem", "user-round", "bot", "sparkles"].contains(avatar) ? avatar : "orbit" }
}
