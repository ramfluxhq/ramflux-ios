// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import AppData
@testable import FeatureMlsGroups

private actor GroupAgentTestRepo: MlsGroupRepository {
    var groupInfo: MlsGroupInfo
    var memberRows: [MlsMemberRow]
    var requestRows: [MlsJoinRequest]
    private(set) var sentPosts: [(groupID: String, text: String, mentions: [String])] = []

    init(info: MlsGroupInfo, members: [MlsMemberRow], requests: [MlsJoinRequest] = []) {
        self.groupInfo = info
        self.memberRows = members
        self.requestRows = requests
    }

    func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> { .success(MlsGroupPage(groups: [groupInfo], cursor: nil)) }
    func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> { .success(groupInfo) }
    func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
    func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
    func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
    func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
    func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
    func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
    func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> { .success(MlsMemberPage(rows: memberRows, cursor: nil)) }
    func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> {
        sentPosts.append((groupID, text, mentions))
        return .success(MlsSendReceipt(postID: "p-\(sentPosts.count)", state: .sent(logSeq: Int64(sentPosts.count))))
    }
    func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> {
        .success(MlsHistoryPage(posts: [], floorLogSeq: 0, lastLogSeq: 0, more: false))
    }
    func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
    func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> {
        .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0))
    }
    func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
    func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
    func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> {
        .success(MlsRequestsPage(rows: requestRows, cursor: nil))
    }
    func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .success(push) }
    func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
    func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
    nonisolated func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { $0.finish() } }
}

private struct OwnedAgentsTestRepo: AgentsRepository {
    let pages: [String?: AgentPage]
    func page(account: String, cursor: String?, limit: Int) async -> RepositoryResult<AgentPage> {
        if let found = pages[cursor] { return .success(found) }
        return .success(AgentPage(page: RowPage(rows: [], nextCursor: nil), journalCursor: ""))
    }
    func record(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func changes(account: String, since journalCursor: String) async -> RepositoryResult<AgentPage> { .failure(.unsupported) }
    func editPersona(account: String, agent: String, persona: AgentPersona) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func delete(account: String, agent: String) async -> RepositoryResult<AgentRecord> { .failure(.unsupported) }
    func pendingCreation(account: String) async -> RepositoryResult<AgentCreationRequest?> { .success(nil) }
    func chatConversation(account: String, agent: String) async -> RepositoryResult<String> { .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
    func unavailable(_ capability: AgentUnavailable) -> AppFailure { .unsupported }
}

private struct DeviceListTestSettingsRepo: SettingsRepository {
    let devices: [DeviceRecord]
    func snapshot(account: String?) async -> RepositoryResult<SettingsSnapshot> {
        .success(SettingsSnapshot(accountID: account, devices: devices))
    }
    func pending(account: String?) async -> PendingSettingsMutation? { nil }
    func mutate(account: String?, change: SettingsMutation, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func revoke(account: String, device: DeviceRecord, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func lock(account: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func retention(account: String, seconds: Int64, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func setRequestPolicy(account: String, autoAccept: Bool, operationID: String) async -> RepositoryResult<Void> { .failure(.unsupported) }
    func changeCode(account: String, credentials: SensitiveSubmission, operationID: String) async -> RepositoryResult<Void> { credentials.erase(); return .failure(.unsupported) }
    func observe(account: String) async -> RepositoryObservation { RepositoryObservation(failure: .unsupported) }
    func unavailable(_ capability: SettingsUnavailable) -> AppFailure { .unsupported }
}

@Suite(.timeLimit(.minutes(1))) @MainActor
struct MlsAgentAndPolishTests {
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Hosted-agent owner (non-admin member) AND group admins may reset group agent history via `/new`;
    /// non-admin non-owners, retired agents, human rows, and read-only groups are denied.
    @Test func groupAgentResetAllowsBothAdminsAndHostedAgentOwnerWithNegativeControls() async {
        let ownedAgent = MlsMemberRow(anchor: "anchor-owned-bot", display: "MyBot", role: .member, aiFlag: true)
        let otherAgent = MlsMemberRow(anchor: "anchor-other-bot", display: "OtherBot", role: .member, aiFlag: true)
        let retiredAgent = MlsMemberRow(anchor: "anchor-retired-bot", display: "OldBot", role: .member, aiFlag: true)
        let humanMember = MlsMemberRow(anchor: "anchor-human", display: "Dana", role: .member, aiFlag: false)

        let access = AgentAccess(dm: "contacts", groupInviters: "owner", allowedHumans: [])
        let agentsRepo = OwnedAgentsTestRepo(pages: [
            nil: AgentPage(
                page: RowPage(
                    rows: [
                        AgentRecord(id: "anchor-retired-bot", persona: AgentPersona(name: "OldBot", avatar: "", responsibility: ""), lifecycle: "X", role: "named", access: access),
                    ],
                    nextCursor: "page-2"
                ),
                journalCursor: "j1"
            ),
            "page-2": AgentPage(
                page: RowPage(
                    rows: [
                        AgentRecord(id: "anchor-owned-bot", persona: AgentPersona(name: "MyBot", avatar: "", responsibility: ""), lifecycle: "U", role: "named", access: access),
                    ],
                    nextCursor: nil
                ),
                journalCursor: "j2"
            ),
        ])

        // 1. Plain member (non-admin) who owns `anchor-owned-bot` (on page 2 of agent.list).
        let memberInfo = MlsGroupInfo(groupID: "g1", name: "Team", myRole: .member)
        let memberRepo = GroupAgentTestRepo(info: memberInfo, members: [ownedAgent, otherAgent, retiredAgent, humanMember])
        let memberSession = MlsGroupSession(account: "acc-1", repository: memberRepo)
        let memberModel = MlsGroupModel(session: memberSession, groupID: "g1", agents: agentsRepo)
        memberModel.start()
        await wait { memberModel.info != nil }
        await memberModel.refreshOwnedAgents()

        #expect(!memberModel.isAdmin)
        #expect(memberModel.ownedAgentAnchors == ["anchor-owned-bot"])
        #expect(memberModel.canResetAgent(ownedAgent))
        // Negative controls for non-admin:
        #expect(!memberModel.canResetAgent(otherAgent))
        #expect(!memberModel.canResetAgent(retiredAgent))
        #expect(!memberModel.canResetAgent(humanMember))

        // Direct reset calls enforce the exact same gate.
        memberModel.resetGroupAgent("anchor-other-bot")
        memberModel.resetGroupAgent("anchor-retired-bot")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await memberRepo.sentPosts.isEmpty)

        memberModel.resetGroupAgent("anchor-owned-bot")
        for _ in 0..<50 where await memberRepo.sentPosts.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let posts = await memberRepo.sentPosts
        #expect(posts.count == 1)
        #expect(posts.first?.text == "/new")
        #expect(posts.first?.mentions == ["anchor-owned-bot"])
        memberModel.stop()

        // 2. Group admin can reset even an agent they do not own, but never a human member.
        let adminInfo = MlsGroupInfo(groupID: "g1", name: "Team", myRole: .admin)
        let adminRepo = GroupAgentTestRepo(info: adminInfo, members: [ownedAgent, otherAgent, humanMember])
        let adminSession = MlsGroupSession(account: "acc-admin", repository: adminRepo)
        let adminModel = MlsGroupModel(session: adminSession, groupID: "g1", agents: OwnedAgentsTestRepo(pages: [:]))
        adminModel.start()
        await wait { adminModel.info != nil }
        #expect(adminModel.canResetAgent(otherAgent))
        #expect(!adminModel.canResetAgent(humanMember))
        adminModel.stop()

        // 3. Negative control: dissolved/read-only group blocks reset for both admin and owner.
        let dissolvedInfo = MlsGroupInfo(groupID: "g1", name: "Team", myRole: .owner, state: .dissolved)
        let dissolvedRepo = GroupAgentTestRepo(info: dissolvedInfo, members: [ownedAgent])
        let dissolvedSession = MlsGroupSession(account: "acc-1", repository: dissolvedRepo)
        let dissolvedModel = MlsGroupModel(session: dissolvedSession, groupID: "g1", agents: agentsRepo)
        dissolvedModel.start()
        await wait { dissolvedModel.info != nil }
        await dissolvedModel.refreshOwnedAgents()
        #expect(!dissolvedModel.canResetAgent(ownedAgent))
        dissolvedModel.resetGroupAgent("anchor-owned-bot")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await dissolvedRepo.sentPosts.isEmpty)
        dissolvedModel.stop()
    }

    /// Group Info approval row must never repeat its own title as its value in any shipped locale.
    @Test func groupInfoApprovalRowNeverDuplicatesTitleAcrossAllBetaLocales() {
        let locales = ["en", "es", "ja", "ko", "zh-CN", "zh-Hant"]
        for id in locales {
            let locale = Locale(identifier: id)
            let on = MlsGroupInfoScreen.approvalRowTexts(approval: true, locale: locale)
            let off = MlsGroupInfoScreen.approvalRowTexts(approval: false, locale: locale)
            #expect(!on.title.isEmpty && !on.value.isEmpty, "Empty approval-on text in \(id)")
            #expect(on.title != on.value, "Approval-on row duplicated title in \(id): \(on.title)")
            #expect(!off.value.isEmpty && off.title != off.value, "Approval-off row duplicated title in \(id)")
            // Negative control: on and off states must produce distinct values.
            #expect(on.value != off.value, "Approval on/off collapsed to identical value in \(id)")
        }
        let enOn = MlsGroupInfoScreen.approvalRowTexts(approval: true, locale: Locale(identifier: "en"))
        #expect(enOn.title == "New members need approval")
        #expect(enOn.value == "On")
    }

    /// Join requests include the requesting device label when supplied directly, matched by `device_id`,
    /// or unambiguously resolved for a sibling device — without ever guessing or leaking onto external users.
    @Test func joinRequestDeviceLabelResolvesAccuratelyAndNeverGuesses() async {
        let me = MlsMemberRow(anchor: "anchor-me", display: "Alice", role: .owner, devices: 1, deviceIDs: ["dev-ios"], isMe: true)
        let desktop = DeviceRecord(id: "dev-desktop", isLocal: false, capabilities: [], label: "Workstation", platform: "macos")
        let phone = DeviceRecord(id: "dev-ios", isLocal: true, capabilities: [], label: "Alice Phone", platform: "ios")
        let tablet = DeviceRecord(id: "dev-tablet", isLocal: false, capabilities: [], label: "Travel Phone", platform: "android")

        let siblingImplicit = MlsJoinRequest(requestID: "req-1", anchor: "anchor-me", display: "Alice")
        let explicitLabelReq = MlsJoinRequest(requestID: "req-2", anchor: "anchor-other", display: "Carol", deviceLabel: "Carol Mac")
        let explicitIDReq = MlsJoinRequest(requestID: "req-3", anchor: "anchor-me", display: "Alice", deviceID: "dev-tablet")
        let externalReq = MlsJoinRequest(requestID: "req-4", anchor: "anchor-external", display: "Bob")

        // Case 1: Single unjoined sibling device (`Workstation`) -> resolves unambiguously.
        let info = MlsGroupInfo(groupID: "g1", name: "Studio", approval: true, myRole: .owner)
        let repo = GroupAgentTestRepo(info: info, members: [me], requests: [siblingImplicit])
        let session = MlsGroupSession(account: "acc-1", repository: repo)
        let settings = DeviceListTestSettingsRepo(devices: [phone, desktop])
        let model = MlsGroupModel(session: session, groupID: "g1", settings: settings)
        model.start()
        model.openMembers()
        model.openRequests()
        await wait { !model.members.rows.isEmpty && !model.admin.requests.rows.isEmpty }
        await model.refreshAccountDevices()

        #expect(model.requestDeviceLabel(for: siblingImplicit) == "Workstation")
        #expect(model.isOwnSiblingRequest(siblingImplicit))
        let formatted = MlsRequestsScreen.requestTitle(display: siblingImplicit.display, deviceLabel: model.requestDeviceLabel(for: siblingImplicit), locale: Locale(identifier: "en"))
        #expect(formatted?.contains("Alice") == true)
        #expect(formatted?.contains("Workstation") == true)

        // Explicit device_label from Core always wins.
        #expect(model.requestDeviceLabel(for: explicitLabelReq) == "Carol Mac")
        // Negative control: external user without device_label/device_id never gets our own device label.
        #expect(model.requestDeviceLabel(for: externalReq) == nil)
        #expect(!model.isOwnSiblingRequest(externalReq))
        model.stop()

        // Case 2: Negative control — two unjoined sibling devices (`Workstation` and `Travel Phone`) without `device_id`:
        // must NOT guess between them, while explicit `device_id` still resolves accurately.
        let multiSettings = DeviceListTestSettingsRepo(devices: [phone, desktop, tablet])
        let multiModel = MlsGroupModel(session: session, groupID: "g1", settings: multiSettings)
        multiModel.start()
        multiModel.openMembers()
        multiModel.openRequests()
        await wait { !multiModel.members.rows.isEmpty }
        await multiModel.refreshAccountDevices()

        #expect(multiModel.requestDeviceLabel(for: siblingImplicit) == nil)
        #expect(multiModel.isOwnSiblingRequest(siblingImplicit))
        #expect(multiModel.requestDeviceLabel(for: explicitIDReq) == "Travel Phone")
        multiModel.stop()

        // Case 3: Once `dev-desktop` has joined (`me.deviceIDs = ["dev-ios", "dev-desktop"]`),
        // `Travel Phone` is the sole remaining unjoined sibling device -> resolves `"Travel Phone"`,
        // and session snapshot preserves explicit `deviceLabel`/`deviceID` on queued requests too.
        let meWithDesktop = MlsMemberRow(anchor: "anchor-me", display: "Alice", role: .owner, devices: 2, deviceIDs: ["dev-ios", "dev-desktop"], isMe: true)
        let repo3 = GroupAgentTestRepo(info: info, members: [meWithDesktop], requests: [siblingImplicit, explicitLabelReq])
        let session3 = MlsGroupSession(account: "acc-1", repository: repo3)
        let model3 = MlsGroupModel(session: session3, groupID: "g1", settings: multiSettings)
        model3.start()
        model3.openMembers()
        model3.openRequests()
        await wait { !model3.members.rows.isEmpty && model3.admin.requests.rows.count == 2 }
        await model3.refreshAccountDevices()

        #expect(model3.requestDeviceLabel(for: siblingImplicit) == "Travel Phone")
        let snapExplicit = model3.admin.requests.rows.first(where: { $0.id == explicitLabelReq.requestID })?.request
        #expect(snapExplicit?.deviceLabel == "Carol Mac")
        model3.stop()
    }
}
