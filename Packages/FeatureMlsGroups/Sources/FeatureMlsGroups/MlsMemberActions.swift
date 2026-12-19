// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import SwiftUI
import AppData
import FeatureChat
import RFDesign

/// Per-group local mute/block store (UGC safety control for all members, including non-admins).
/// Stores only opaque group-member mute markers locally on this device so abusive messages from muted
/// members are hidden immediately without requiring group admin permissions.
@Observable @MainActor public final class MlsLocalMemberMuteStore {
    public static let shared = MlsLocalMemberMuteStore()
    private static let key = "org.ramflux.mls.localMutedMembers.v1"
    private let defaults: UserDefaults
    private var table: [String: Set<String>]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        self.table = raw.mapValues(Set.init)
    }

    public func isMuted(groupID: String, anchor: String) -> Bool {
        table[groupID]?.contains(anchor) ?? false
    }

    public func mutedAnchors(for groupID: String) -> Set<String> {
        table[groupID] ?? []
    }

    public func setMuted(_ muted: Bool, groupID: String, anchor: String) {
        var set = table[groupID] ?? []
        if muted { set.insert(anchor) } else { set.remove(anchor) }
        if set.isEmpty { table.removeValue(forKey: groupID) } else { table[groupID] = set }
        persist()
    }

    public func clearAll() {
        table = [:]
        defaults.removeObject(forKey: Self.key)
    }

    private func persist() {
        defaults.set(table.mapValues { Array($0).sorted() }, forKey: Self.key)
    }
}

/// The member row menu of common 3.3, by the viewer's role:
/// - the owner: Make admin (a member row), Make member (an admin row), Remove, Ban, on every row but the owner and the own row;
/// - an admin: Remove and Ban on plain member rows only;
/// - all members (including non-admins): local Block / Mute member (or Unmute) on any non-self member row.
/// Choosing an entry opens the confirmation; nothing is sent by the menu itself.
enum MlsMemberActions {
    enum Entry: String, CaseIterable { case makeAdmin, makeMember, remove, ban, muteLocal, unmuteLocal }

    static func entries(for member: MlsMemberRow, viewer: MlsRole, readOnly: Bool, isLocallyMuted: Bool = false) -> [Entry] {
        guard !member.isMe else { return [] }
        var result: [Entry] = []
        if !readOnly, member.role != .owner {
            switch viewer {
            case .owner: result = member.role == .admin ? [.makeMember, .remove, .ban] : [.makeAdmin, .remove, .ban]
            case .admin: result = member.role == .member ? [.remove, .ban] : []
            default: break
            }
        }
        result.append(isLocallyMuted ? .unmuteLocal : .muteLocal)
        return result
    }
    static func label(_ entry: Entry, locale: Locale) -> String {
        switch entry {
        case .makeAdmin: FeatureMlsGroupsStrings.text("group.member.action.makeAdmin", locale: locale)
        case .makeMember: FeatureMlsGroupsStrings.text("group.member.action.makeMember", locale: locale)
        case .remove: FeatureMlsGroupsStrings.text("group.member.action.remove", locale: locale)
        case .ban: FeatureMlsGroupsStrings.text("group.member.action.ban", locale: locale)
        case .muteLocal: FeatureMlsGroupsStrings.text("group.member.action.muteLocal", locale: locale)
        case .unmuteLocal: FeatureMlsGroupsStrings.text("group.member.action.unmuteLocal", locale: locale)
        }
    }
    static func confirmation(_ entry: Entry, member: MlsMemberRow, groupName: String) -> MlsAdminConfirmation? {
        let kind: MlsAdminConfirmation.Kind
        switch entry {
        case .makeAdmin: kind = .makeAdmin(anchor: member.anchor)
        case .makeMember: kind = .makeMember(anchor: member.anchor)
        case .remove: kind = .remove(anchor: member.anchor)
        case .ban: kind = .ban(anchor: member.anchor)
        case .muteLocal, .unmuteLocal: return nil
        }
        return MlsAdminConfirmation(kind: kind, display: member.display, aiFlag: member.aiFlag, groupName: groupName)
    }
}

/// The trailing control of a member row: "Updating…" while its action runs, else the menu.
struct MlsMemberMenu: View {
    let member: MlsMemberRow
    let index: Int
    let model: MlsGroupModel
    let muteStore: MlsLocalMemberMuteStore
    let onPick: (MlsAdminConfirmation) -> Void
    let onToggleLocalMute: (MlsMemberRow, Bool) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    private var updating: Bool {
        if let busy = model.admin.busy, case .member(let anchor) = busy.target { anchor == member.anchor } else { false }
    }
    var body: some View {
        let muted = muteStore.isMuted(groupID: model.groupID, anchor: member.anchor)
        let entries = MlsMemberActions.entries(for: member, viewer: model.myRole, readOnly: model.readOnly != nil, isLocallyMuted: muted)
        if updating {
            Text(FeatureMlsGroupsStrings.text("group.member.action.updating", locale: locale)).rfFont(.caption).foregroundStyle(theme.secondary).accessibilityIdentifier("mls-member-updating-\(index)")
        } else if !entries.isEmpty {
            let blocked = model.entriesBlocked()
            Menu {
                ForEach(MlsMemberActions.Entry.allCases.filter(entries.contains), id: \.rawValue) { entry in
                    let isLocalAction = entry == .muteLocal || entry == .unmuteLocal
                    Button(role: entry == .remove || entry == .ban || entry == .muteLocal ? .destructive : nil) {
                        if entry == .muteLocal {
                            onToggleLocalMute(member, true)
                        } else if entry == .unmuteLocal {
                            onToggleLocalMute(member, false)
                        } else if let confirm = MlsMemberActions.confirmation(entry, member: member, groupName: model.info?.name ?? "") {
                            onPick(confirm)
                        }
                    } label: {
                        Text(MlsMemberActions.label(entry, locale: locale))
                    }
                    .disabled(!isLocalAction && blocked)
                    .accessibilityIdentifier("mls-member-action-" + entry.rawValue)
                }
            } label: {
                KitIcon(name: "ellipsis", size: KitMetrics.iconAction, tint: theme.secondary)
                    .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
                    .contentShape(Rectangle())
            }
                .accessibilityIdentifier("mls-member-menu-\(index)")
                .accessibilityLabel(Text(FeatureMlsGroupsStrings.text("group.member.menu", locale: locale)))
        }
    }
}
