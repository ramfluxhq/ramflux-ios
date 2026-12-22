// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import Observation
import AppData
import FeatureCards
import FeatureChat
import RFDesign

/// The group chat: the shared chat screen driven by `MlsGroupChatModel`.
public struct MlsGroupChatHost: View {
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    let model: MlsGroupChatModel
    public init(model: MlsGroupChatModel) { self.model = model }
    public var body: some View {
        ChatScreen(state: model.timelineState, draft: model.composerDraft, onAction: model.send)
            .id(ObjectIdentifier(model))
            .environment(\.cardImageProvider, model.cardImages)
            .onAppear { sendAppearance(); model.send(.appeared) }
            .onDisappear { model.send(.disappeared) }
            .onChange(of: colorScheme) { _, _ in sendAppearance() }
            .onChange(of: locale) { _, _ in sendAppearance() }
    }
    private func sendAppearance() {
        model.send(.appearance(dark: colorScheme == .dark, locale: locale.identifier(.bcp47)))
    }
}

/// Sheet presentation state for `MlsGroupShellHost`, owned as a stable reference so the chat model's
/// `openInfo` / `openInvite` closures never capture stale struct state or trigger model recreation.
@Observable @MainActor
final class MlsShellSheetState {
    var infoOpen = false
    var inviteOpen = false
    var infoPath: [MlsRoute] = []
}

/// Group chat entry pushed from the shell's main NavigationStack (e.g. merged Conversations list):
/// hosts info, members, requests, settings and invite sheet locally so every action works outside the Groups tab.
public struct MlsGroupShellHost: View {
    let coordinator: MlsGroupsCoordinator
    let groupID: String
    @State private var presentation: MlsShellSheetState
    @State private var chatModel: MlsGroupChatModel

    public init(coordinator: MlsGroupsCoordinator, groupID: String) {
        self.coordinator = coordinator
        self.groupID = groupID
        let sheets = MlsShellSheetState()
        let initialTitle = coordinator.list.rows.first { $0.groupID == groupID }?.name ?? ""
        self._presentation = State(initialValue: sheets)
        self._chatModel = State(initialValue: MlsGroupChatModel(
            session: coordinator.session,
            groupID: groupID,
            title: initialTitle,
            cards: coordinator.cards,
            openInfo: {
                if let push = coordinator.onOpenRoute { push(.groupInfo(groupID)) }
                else { sheets.infoOpen = true }
            },
            openInvite: {
                if let push = coordinator.onOpenRoute { push(.groupInvites(groupID)) }
                else { sheets.inviteOpen = true }
            },
            requestPermission: { permission, resolved in
                if let handler = coordinator.onRequestPermission { handler(permission, resolved) } else { resolved(false) }
            }
        ))
    }

    public var body: some View {
        @Bindable var sheets = presentation
        MlsGroupChatHost(model: chatModel)
            .sheet(isPresented: $sheets.infoOpen) {
                NavigationStack(path: $sheets.infoPath) {
                    MlsGroupInfoScreen(
                        model: coordinator.detail(groupID),
                        onMembers: { sheets.infoPath.append(.members(groupID)) },
                        onInvites: { sheets.infoOpen = false; sheets.inviteOpen = true },
                        onRequests: { sheets.infoPath.append(.requests(groupID)) },
                        onSettings: { sheets.infoPath.append(.settings(groupID)) },
                        onBans: { sheets.infoPath.append(.bans(groupID)) },
                        onTransferOwner: { sheets.infoPath.append(.transferOwner(groupID)) }
                    )
                    .navigationDestination(for: MlsRoute.self) { route in
                        switch route {
                        case .members(let group): MlsMembersScreen(model: coordinator.detail(group))
                        case .requests(let group): MlsRequestsScreen(model: coordinator.detail(group))
                        case .settings(let group): MlsSettingsScreen(model: coordinator.detail(group))
                        case .bans(let group): MlsBansScreen(model: coordinator.detail(group))
                        case .transferOwner(let group): MlsOwnerTransferScreen(model: coordinator.detail(group))
                        default: EmptyView()
                        }
                    }
                }
            }
            .sheet(isPresented: $sheets.inviteOpen) {
                MlsInvitePanel(model: coordinator.detail(groupID), coordinator: coordinator) { sheets.inviteOpen = false }
            }
    }
}

/// The MLS groups module: the list with its sheets, and the chat, info and members screens it opens. It owns no call; the
/// account's `MlsGroupSession` does.
public struct MlsGroupsHost: View {
    @Bindable var model: MlsGroupsCoordinator
    let embedded: Bool
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public init(model: MlsGroupsCoordinator, embedded: Bool = false) { self.model = model; self.embedded = embedded }
    public var body: some View {
        Group {
            if embedded {
                MlsGroupsScreen(model: model)
            } else {
                NavigationStack(path: $model.path) {
                    MlsGroupsScreen(model: model)
                        .navigationDestination(for: MlsRoute.self) { route in
                            switch route {
                            case .chat(let group): MlsGroupChatHost(model: model.chat(group))
                            case .info(let group): MlsGroupInfoScreen(model: model.detail(group), onMembers: { model.path.append(.members(group)) }, onInvites: { model.sheet = .invite(group: group, fromCreate: false) }, onRequests: { model.path.append(.requests(group)) }, onSettings: { model.path.append(.settings(group)) }, onBans: { model.path.append(.bans(group)) }, onTransferOwner: { model.path.append(.transferOwner(group)) })
                            case .members(let group): MlsMembersScreen(model: model.detail(group))
                            case .requests(let group): MlsRequestsScreen(model: model.detail(group))
                            case .settings(let group): MlsSettingsScreen(model: model.detail(group))
                            case .bans(let group): MlsBansScreen(model: model.detail(group))
                            case .transferOwner(let group): MlsOwnerTransferScreen(model: model.detail(group))
                            }
                        }
                }
            }
        }
        .task { model.start() }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .create: MlsCreateSheet(model: model)
            case .join: MlsJoinSheet(model: model)
            case .joinPrefilled(let link): MlsJoinSheet(model: model, initialLink: link)
            case .invite(let group, let fromCreate): MlsInvitePanel(model: model.detail(group), coordinator: model) { model.inviteClosed(group: group, fromCreate: fromCreate) }
            case .hostNotice(let host): HostNotice(host: host) { model.sheet = nil }
            }
        }
    }
}

/// The one-time notice after a create: the group's server can see the network address.
struct HostNotice: View {
    let host: String
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(
                    FeatureMlsGroupsStrings.text("group.notice.hostIp.title", locale: locale),
                    actionLabel: FeatureMlsGroupsStrings.text("group.notice.hostIp.ok", locale: locale),
                    onAction: onClose,
                    tag: "mls-host-notice-header"
                )
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.gap) {
                        KitSectionCard {
                            Text(FeatureMlsGroupsStrings.sentence("group.notice.hostIp.body", [.untrusted(host)], locale: locale))
                                .rfFont(.body)
                                .padding(theme.gap)
                        }
                        KitButton(FeatureMlsGroupsStrings.text("group.notice.hostIp.ok", locale: locale), action: onClose, tag: "mls-host-notice-ok")
                    }.padding(theme.gap)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
