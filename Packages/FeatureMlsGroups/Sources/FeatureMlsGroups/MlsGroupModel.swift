// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import AppData

/// One group's info, invites and members as the screens show them. Reads session snapshots; every intent is one call.
@Observable @MainActor public final class MlsGroupModel {
    public let groupID: String
    public private(set) var info: MlsGroupInfo?
    public private(set) var invites = MlsInviteSnapshot()
    public private(set) var members = MlsMembersSnapshot()
    public private(set) var readOnly: MlsReadOnly?
    /// M3: the admin owner's view of this group (requests, the busy slot, push, warnings).
    public private(set) var admin = MlsAdminSnapshot()
    public private(set) var leaving = false
    public private(set) var leaveError: MlsGroupError?
    public private(set) var bans: [MlsBanRow] = []
    public private(set) var bansLoading = false
    public private(set) var bansError: MlsGroupError?
    public private(set) var unbanningAnchors: Set<String> = []
    public private(set) var avatarPath: String?
    public private(set) var avatarData: Data?
    public private(set) var avatarBusy = false
    public private(set) var avatarError: MlsGroupError?
    public private(set) var governanceBusy = false
    public private(set) var governanceError: MlsGroupError?
    public private(set) var pendingTransferAnchor: String?
    /// Active agent anchors owned/custodied by the signed-in account (loaded from `agent.list`).
    public private(set) var ownedAgentAnchors: Set<String> = []
    /// Active devices of the signed-in account (loaded from `device.list`), used to label sibling-device join requests.
    public private(set) var accountDevices: [DeviceRecord] = []
    @ObservationIgnored private var pendingTransferOpID: String?
    @ObservationIgnored private var pendingDissolveOpID: String?
    public var search = ""
    @ObservationIgnored private let session: MlsGroupSession
    @ObservationIgnored private let agents: (any AgentsRepository)?
    @ObservationIgnored private let settings: (any SettingsRepository)?
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var ownedAgentsTask: Task<Void, Never>?
    @ObservationIgnored private var accountDevicesTask: Task<Void, Never>?
    /// The screens that share this model each call `start()` and `stop()`. The observer lives while any of them is showing:
    /// a pushed screen starts before the screen below it disappears and stops it, so one `stop()` must not end the observer of
    /// the screen that is now on top.
    @ObservationIgnored private var holders = 0

    public init(session: MlsGroupSession, groupID: String, agents: (any AgentsRepository)? = nil, settings: (any SettingsRepository)? = nil) {
        self.session = session
        self.groupID = groupID
        self.agents = agents
        self.settings = settings
    }

    public func start() {
        holders += 1
        loadOwnedAgents()
        guard observer == nil else { Task { [weak self] in await self?.reload() }; return }
        observer = Task { [weak self] in
            guard let session = self?.session else { return }
            let changes = await session.changes()
            await self?.reload()
            for await _ in changes { await self?.reload() }
        }
        // The requests list loads once when group info opens for an admin of an approval group (a read, never an action).
        Task { [session, groupID] in _ = await session.refreshInfo(groupID); await session.prepareRequests(groupID) }
    }
    public func stop() {
        holders = max(0, holders - 1)
        guard holders == 0 else { return }
        observer?.cancel(); observer = nil
        ownedAgentsTask?.cancel(); ownedAgentsTask = nil
        accountDevicesTask?.cancel(); accountDevicesTask = nil
    }
    private func reload() async {
        info = await session.group(groupID)
        invites = await session.inviteSnapshot(groupID)
        members = await session.membersSnapshot(groupID)
        readOnly = await session.isReadOnly(groupID)
        admin = await session.adminSnapshot(groupID)
    }

    // Info
    public func refresh() { Task { [session, groupID] in _ = await session.refreshInfo(groupID); await session.refresh(groupID) } }
    public func leave() {
        guard !leaving else { return }
        leaving = true; leaveError = nil
        Task { [weak self, session, groupID] in
            let result = await session.leave(groupID)
            self?.leaving = false
            if case .failure(let error) = result { self?.leaveError = error }
        }
    }
    public func clearLeaveError() { leaveError = nil }

    // Invites
    public func loadInvites() { Task { [session, groupID] in await session.loadInvites(groupID) } }
    public func createInvite(maxUses: Int, ttlSeconds: Int) { Task { [session, groupID] in await session.createInvite(groupID, maxUses: maxUses, ttlSeconds: ttlSeconds) } }
    public func revoke(_ inviteID: String) { Task { [session, groupID] in await session.revokeInvite(groupID, inviteID: inviteID) } }

    // Members
    public func openMembers() {
        loadOwnedAgents()
        Task { [session, groupID] in await session.openMembers(groupID) }
    }

    /// Loads active agent anchors owned by the signed-in account so hosted-agent custodians can reset their agents via `/new`.
    public func loadOwnedAgents() {
        guard agents != nil else { return }
        ownedAgentsTask?.cancel()
        ownedAgentsTask = Task { [weak self] in
            await self?.refreshOwnedAgents()
        }
    }

    public func refreshOwnedAgents() async {
        guard let agents else { return }
        var collected: Set<String> = []
        var cursor: String?
        var seenCursors: Set<String> = []
        for _ in 0..<20 {
            guard !Task.isCancelled else { return }
            switch await agents.page(account: session.account, cursor: cursor, limit: 100) {
            case .failure:
                return
            case .success(let result):
                for record in result.page.rows {
                    let retired = record.lifecycle == "X" || record.lifecycle.caseInsensitiveCompare("retired") == .orderedSame
                    if !retired, !record.id.isEmpty {
                        collected.insert(record.id)
                    }
                }
                guard let next = result.page.nextCursor, !next.isEmpty, seenCursors.insert(next).inserted else {
                    if !Task.isCancelled { ownedAgentAnchors = collected }
                    return
                }
                cursor = next
            }
        }
        if !Task.isCancelled { ownedAgentAnchors = collected }
    }

    /// Loads the signed-in account's active device labels for sibling-device join request identification.
    public func loadAccountDevices() {
        guard settings != nil else { return }
        accountDevicesTask?.cancel()
        accountDevicesTask = Task { [weak self] in
            await self?.refreshAccountDevices()
        }
    }

    public func refreshAccountDevices() async {
        guard let settings else { return }
        guard !Task.isCancelled else { return }
        if case .success(let snapshot) = await settings.snapshot(account: session.account), !Task.isCancelled {
            accountDevices = snapshot.devices
        }
    }
    public func memberAppeared(_ anchor: String) {
        guard let index = members.rows.firstIndex(where: { $0.anchor == anchor }), index >= members.rows.count - 20, members.hasMore, members.phase == .done else { return }
        Task { [session, groupID] in await session.loadMoreMembers(groupID) }
    }
    public func retryMembers() { Task { [session, groupID] in await session.retryMembers(groupID) } }
    public func searchChanged() {
        guard !search.isEmpty, members.hasMore else { return }
        Task { [session, groupID] in await session.loadAllMembers(groupID) }
    }
    /// Rows that match the search among the loaded ones.
    public var filteredMembers: [MlsMemberRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return members.rows }
        return members.rows.filter { ($0.display ?? "").localizedCaseInsensitiveContains(query) }
    }
}

// MARK: M3 admin intents (every call is one tap through a confirmation, the name Save, the approval switch or the push picker)
extension MlsGroupModel {
    public var myRole: MlsRole { info?.myRole ?? .member }
    public var isOwner: Bool { myRole == .owner }
    public var isAdmin: Bool { myRole == .owner || myRole == .admin }
    public var canInvite: Bool { myRole.canInvite && readOnly == nil }
    /// The requests entry exists for the owner and admins of an approval group that is not read-only.
    public var showsRequests: Bool { isAdmin && info?.approval == true && readOnly == nil }
    /// The entry is hidden once the first page has loaded with no request and no next page; while loading or after a failed read it stays, so Try again is reachable.
    public var showsRequestsEntry: Bool {
        guard showsRequests else { return false }
        return !admin.requests.isConfirmedEmpty
    }
    public var showsSettings: Bool { isAdmin && readOnly == nil }
    /// Every commit entry is off while one is in flight or paced; the reason is shown, never retried.
    public func entriesBlocked(now: Date = Date()) -> Bool { admin.busy != nil || (admin.pacedUntil.map { $0 > Int64(now.timeIntervalSince1970 * 1000) } ?? false) }

    public func loadBans() {
        guard isAdmin, !bansLoading else { return }
        bansLoading = true; bansError = nil
        Task { [weak self, session, groupID] in
            let result = await session.bansList(groupID)
            self?.bansLoading = false
            switch result {
            case .success(let page): self?.bans = page.rows
            case .failure(let error): self?.bansError = error
            }
        }
    }
    public func unban(_ anchor: String) {
        guard !unbanningAnchors.contains(anchor) else { return }
        unbanningAnchors.insert(anchor)
        bansError = nil
        Task { [weak self, session, groupID] in
            let result = await session.unbanMember(groupID, anchor: anchor)
            guard let self else { return }
            self.unbanningAnchors.remove(anchor)
            switch result {
            case .success: self.bans.removeAll { $0.anchor == anchor }
            case .failure(let error): self.bansError = error
            }
        }
    }
    public func loadAvatar() {
        Task { [weak self, session, groupID] in
            guard case .success(let result) = await session.avatarGet(groupID) else { return }
            let path = result.path
            let data: Data?
            if let path, !path.isEmpty {
                data = await Task.detached(priority: .utility) {
                    try? Data(contentsOf: URL(fileURLWithPath: path))
                }.value
            } else {
                data = nil
            }
            guard let self else { return }
            self.avatarPath = path
            self.avatarData = (data?.isEmpty == false) ? data : nil
        }
    }
    public func clearAvatar() {
        guard isAdmin, !avatarBusy else { return }
        avatarBusy = true; avatarError = nil
        Task { [weak self, session, groupID] in
            let result = await session.avatarClear(groupID)
            guard let self else { return }
            self.avatarBusy = false
            switch result {
            case .success:
                self.avatarPath = nil
                self.avatarData = nil
                self.avatarError = nil
            case .failure(let error):
                self.avatarError = error
            }
        }
    }
    public func uploadAvatar(_ data: Data) {
        guard isAdmin, !avatarBusy else { return }
        avatarBusy = true; avatarError = nil
        Task { [weak self, session, groupID] in
            let result = await session.uploadAvatar(groupID, imageData: data)
            guard let self else { return }
            self.avatarBusy = false
            switch result {
            case .success:
                self.avatarError = nil
                self.loadAvatar()
            case .failure(let error):
                self.avatarError = error
            }
        }
    }
    public func dismissAvatarError() { avatarError = nil }
    public func transferOwner(to anchor: String) {
        guard isOwner, !governanceBusy else { return }
        if pendingTransferAnchor != anchor {
            pendingTransferAnchor = anchor
            pendingTransferOpID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
        let opID = pendingTransferOpID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        pendingTransferOpID = opID
        governanceBusy = true; governanceError = nil
        Task { [weak self, session, groupID] in
            let result = await session.transferOwner(groupID, toAnchor: anchor, operationID: opID)
            self?.governanceBusy = false
            switch result {
            case .success:
                self?.pendingTransferAnchor = nil; self?.pendingTransferOpID = nil
            case .failure(let error):
                self?.governanceError = error
                if error != .ownerDeviceUnavailable && error != .operationPending {
                    self?.pendingTransferOpID = nil
                }
            }
        }
    }
    public func dissolve() {
        guard isOwner, !governanceBusy else { return }
        let opID = pendingDissolveOpID ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        pendingDissolveOpID = opID
        governanceBusy = true; governanceError = nil
        Task { [weak self, session, groupID] in
            let result = await session.dissolve(groupID, operationID: opID)
            self?.governanceBusy = false
            switch result {
            case .success:
                self?.pendingDissolveOpID = nil
            case .failure(let error):
                self?.governanceError = error
                if error != .ownerDeviceUnavailable && error != .operationPending {
                    self?.pendingDissolveOpID = nil
                }
            }
        }
    }
    /// True when the viewer may trigger `/new` history reset on `member`: group owner, group admin, or the agent's custodian.
    public func canResetAgent(_ member: MlsMemberRow) -> Bool {
        guard member.aiFlag, readOnly == nil, info?.state != .dissolved else { return false }
        return isAdmin || ownedAgentAnchors.contains(member.anchor)
    }

    public func resetGroupAgent(_ anchor: String) {
        guard readOnly == nil, info?.state != .dissolved, isAdmin || ownedAgentAnchors.contains(anchor) else { return }
        Task { [session, groupID] in _ = await session.resetGroupAgent(groupID, agentAnchor: anchor) }
    }

    /// True when `request` originates from the signed-in user's own account (a sibling device joining this group).
    public func isOwnSiblingRequest(_ request: MlsJoinRequest) -> Bool {
        guard let me = members.rows.first(where: \.isMe) else { return false }
        return request.anchor == me.anchor
    }

    /// Resolves the requesting device label when available without guessing:
    /// 1. Explicit `device_label`/`device_name` supplied by Core on the join request;
    /// 2. Explicit `device_id` matched against `device.list`;
    /// 3. Unambiguous own-account sibling device (exactly one non-local active device not yet in `me.deviceIDs`,
    ///    and only one pending request for our own anchor).
    public func requestDeviceLabel(for request: MlsJoinRequest) -> String? {
        if let explicit = request.deviceLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let deviceID = request.deviceID,
           let matched = accountDevices.first(where: { $0.id == deviceID })?.cleanLabel {
            return matched
        }
        guard let me = members.rows.first(where: \.isMe), request.anchor == me.anchor else { return nil }
        let joinedDeviceIDs = Set(me.deviceIDs)
        let unjoined = accountDevices.filter { !$0.isLocal && !joinedDeviceIDs.contains($0.id) }
        let ownPendingCount = admin.requests.rows.filter { $0.request.anchor == me.anchor }.count
        guard unjoined.count == 1, ownPendingCount <= 1 else { return nil }
        return unjoined[0].cleanLabel
    }

    public func openRequests() {
        loadAccountDevices()
        if members.rows.isEmpty { openMembers() }
        Task { [session, groupID] in await session.openRequests(groupID) }
    }
    public func retryRequests() { Task { [session, groupID] in await session.retryRequests(groupID) } }
    /// Pages in when the row is within 20 rows of the end.
    public func requestRowAppeared(index: Int) {
        guard index >= admin.requests.rows.count - 20, admin.requests.more, admin.requests.phase == .loaded else { return }
        Task { [session, groupID] in await session.loadMoreRequests(groupID) }
    }
    public func clearNotice() { Task { [session, groupID] in await session.clearAdminNotice(groupID) } }

    /// The confirmation's primary button: the one place a confirmed admin action reaches the session.
    public func perform(_ confirmation: MlsAdminConfirmation) {
        Task { [session, groupID] in
            switch confirmation.kind {
            case .approve(let id): await session.approve(groupID, requestID: id)
            case .decline(let id): await session.decline(groupID, requestID: id)
            case .makeAdmin(let anchor): await session.setRole(groupID, anchor: anchor, role: .admin)
            case .makeMember(let anchor): await session.setRole(groupID, anchor: anchor, role: .member)
            case .remove(let anchor): await session.removeMember(groupID, anchor: anchor)
            case .ban(let anchor): await session.banMember(groupID, anchor: anchor)
            case .approvalOff: await session.setApproval(groupID, on: false)
            }
        }
    }
    /// The name form's Save: its own confirmation (one call with `{name}` only).
    public func saveName(_ name: String) { Task { [session, groupID] in await session.setName(groupID, name: name) } }
    /// The approval switch turned on needs no confirmation (turning it off goes through `perform`).
    public func turnApprovalOn() { Task { [session, groupID] in await session.setApproval(groupID, on: true) } }
    public func choosePush(_ push: MlsPush) { Task { [session, groupID] in await session.setPush(groupID, push) } }
}
