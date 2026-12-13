// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import Observation
import AppData
import RFDesign

/// A conversation chosen as the target of a forwarded message: the conversation id and, for a
/// group, its SDK `group_id`.
public struct ForwardTarget: Equatable, Sendable {
    public let conversation: String
    public let groupID: String?
    public init(conversation: String, groupID: String?) { self.conversation = conversation; self.groupID = groupID }
}

public struct ForwardTargetsState: Equatable, Sendable {
    public var rows: [ConversationRecord] = []
    public var loading = false
    public var loadingMore = false
    public var canLoadMore = false
    public var failure: AppFailure?
    public var avatars: [String: Data] = [:]
    public var groupAvatars: [String: Data] = [:]
    public init() {}
}

/// The conversation picker for forwarding: the same bounded, cursor-following directory window as
/// the inbox (`ConversationsWindow`), without search or live updates. The source conversation is left out.
@Observable @MainActor public final class ForwardTargetsViewModel {
    public private(set) var state = ForwardTargetsState()
    private let repository: any ConversationsRepository
    private let avatars: any AvatarRepository
    private let mlsGroups: (any MlsGroupRepository)?
    private let account: String
    private let excluding: String
    @ObservationIgnored private var window = ConversationsWindow()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var avatarWork: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    public init(repository: any ConversationsRepository, avatars: any AvatarRepository = UnavailableAvatarRepository(), mlsGroups: (any MlsGroupRepository)? = nil, account: String, excluding: String) {
        self.repository = repository; self.avatars = avatars; self.mlsGroups = mlsGroups; self.account = account; self.excluding = excluding
    }
    public func appeared(locale: Locale) {
        generation &+= 1; let current = generation; work?.cancel()
        state.loading = true; state.failure = nil
        work = Task { [weak self, repository, account] in
            let result = await Task.detached { await ConversationsWindow.load(repository, account: account, pages: 1, locale: locale, now: Date()) }.value
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.state.loading = false; self.apply(result)
        }
    }
    public func loadMore(locale: Locale) {
        guard window.canLoadMore, !state.loading, !state.loadingMore else { return }
        state.loadingMore = true; let current = generation; let window = self.window
        work = Task { [weak self, repository, account] in
            let result = await Task.detached { await window.appending(repository, account: account, locale: locale, now: Date()) }.value
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.state.loadingMore = false; self.apply(result)
        }
    }
    public func target(_ id: String) -> ForwardTarget? {
        state.rows.first { $0.id == id }.map { ForwardTarget(conversation: $0.id, groupID: $0.groupID) }
    }
    public func disappeared() { generation &+= 1; work?.cancel(); work = nil; avatarWork?.cancel(); avatarWork = nil; window = ConversationsWindow(); state = ForwardTargetsState() }
    public func settle() async { await work?.value }
    private func apply(_ result: RepositoryResult<ConversationsWindow>) {
        switch result {
        case .failure(let failure): state.failure = failure
        case .success(let next):
            window = next; state.failure = nil
            state.rows = next.rows.filter { $0.id != excluding }; state.canLoadMore = next.canLoadMore
            loadAvatars(for: state.rows)
        }
    }
    private func loadAvatars(for rows: [ConversationRecord]) {
        let peers = Array(Set(rows.compactMap { $0.kind == "channel" ? nil : $0.peer }))
        let groupIDs = Array(Set(rows.compactMap { $0.kind == "channel" ? $0.groupID : nil }))
        guard !peers.isEmpty || (!groupIDs.isEmpty && mlsGroups != nil) else { return }
        let current = generation
        avatarWork?.cancel()
        avatarWork = Task { [weak self, avatars, mlsGroups, account] in
            var loaded: [String: Data] = [:]
            for peer in peers {
                guard !Task.isCancelled else { return }
                if case .success(let record) = await avatars.contactAvatar(account: account, contact: peer, includeBytes: true),
                   record.hasAvatar, record.availability == .ready, let data = record.pngData {
                    loaded[peer] = data
                }
            }
            var loadedGroups: [String: Data] = [:]
            if let mlsGroups {
                for groupID in groupIDs {
                    guard !Task.isCancelled else { return }
                    if case .success(let result) = await mlsGroups.avatarGet(account: account, groupID: groupID),
                       let path = result.path, !path.isEmpty {
                        let data: Data? = await Task.detached(priority: .utility) {
                            try? Data(contentsOf: URL(fileURLWithPath: path))
                        }.value
                        if let data, !data.isEmpty { loadedGroups[groupID] = data }
                    }
                }
            }
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.state.avatars = loaded
            self.state.groupAvatars = loadedGroups
        }
    }
    deinit { work?.cancel(); avatarWork?.cancel() }
}

/// Presents the picker; `onPick` receives the chosen target, `onCancel` closes without one.
public struct ForwardTargetsScreen: View {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @State private var model: ForwardTargetsViewModel
    private let onPick: (ForwardTarget) -> Void
    private let onCancel: () -> Void
    public init(repository: any ConversationsRepository, avatars: any AvatarRepository = UnavailableAvatarRepository(), mlsGroups: (any MlsGroupRepository)? = nil, account: String, excluding: String, onPick: @escaping (ForwardTarget) -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: ForwardTargetsViewModel(repository: repository, avatars: avatars, mlsGroups: mlsGroups, account: account, excluding: excluding))
        self.onPick = onPick; self.onCancel = onCancel
    }
    public var body: some View {
        RFPage { VStack(spacing: 0) {
            KitPageHeader(FeatureConversationsStrings.text("conversations.forward.title", locale: locale), onBack: onCancel, tag: "forward-header")
            if model.state.rows.isEmpty {
                if let failure = model.state.failure {
                    RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale)) { model.appeared(locale: locale) }.padding(theme.gap)
                } else if model.state.loading {
                    RFLoadingView().padding(theme.gap)
                } else {
                    VStack(spacing: theme.gap) {
                        KitStatusHero(icon: "message-circle")
                        Text(FeatureConversationsStrings.text("conversations.forward.empty", locale: locale)).foregroundStyle(theme.secondary)
                    }.frame(maxWidth: .infinity).padding(theme.gap)
                }
                Spacer(minLength: 0)
            } else {
                ScrollView { LazyVStack(spacing: 0) {
                    ForEach(model.state.rows) { row in
                        KitConversationRow(row.title, preview: "", time: "", tag: "forward-" + row.id, action: { if let target = model.target(row.id) { onPick(target) } }) {
                            forwardAvatar(row)
                        }
                        .onAppear { if row.id == model.state.rows.last?.id { model.loadMore(locale: locale) } }
                    }
                    if model.state.loadingMore { ProgressView(FeatureConversationsStrings.text("conversations.loadingMore", locale: locale)).padding(theme.gap) }
                } }
            }
        } }
        .onAppear { model.appeared(locale: locale) }
        .onDisappear { model.disappeared() }
        .privacySensitive()
    }
    private func forwardAvatar(_ row: ConversationRecord) -> some View {
        let kind: KitAvatarKind = switch row.kind {
        case "agent": .agent
        case "channel": .channel
        default: .person
        }
        let label = kind == .person ? String(row.title.prefix(1)) : ""
        let imageData: Data? = if kind == .channel, let groupID = row.groupID {
            model.state.groupAvatars[groupID]
        } else if kind == .person {
            row.peer.flatMap { model.state.avatars[$0] }
        } else {
            nil
        }
        return KitAvatar(label, size: 44, kind: kind, icon: row.avatarIcon.isEmpty ? "orbit" : row.avatarIcon, imageData: imageData, tag: "forward-" + row.id + "-avatar")
    }
}
