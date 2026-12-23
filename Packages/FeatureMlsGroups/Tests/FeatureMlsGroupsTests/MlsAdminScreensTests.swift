// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import AppData
@testable import FeatureMlsGroups

struct MlsAdminScreensTests {
    private func row(_ anchor: String, _ role: MlsRole, me: Bool = false) -> MlsMemberRow { MlsMemberRow(anchor: anchor, display: anchor, role: role, isMe: me) }

    @Test func theMemberMenuFollowsTheViewersRoleAndOffersLocalMuteToAllNonSelfMembers() {
        typealias A = MlsMemberActions
        #expect(A.entries(for: row("m", .member), viewer: .owner, readOnly: false) == [.makeAdmin, .remove, .ban, .muteLocal])
        #expect(A.entries(for: row("a", .admin), viewer: .owner, readOnly: false) == [.makeMember, .remove, .ban, .muteLocal])
        #expect(A.entries(for: row("o", .owner), viewer: .owner, readOnly: false) == [.muteLocal])
        #expect(A.entries(for: row("me", .member, me: true), viewer: .owner, readOnly: false).isEmpty)
        #expect(A.entries(for: row("m", .member), viewer: .admin, readOnly: false) == [.remove, .ban, .muteLocal])
        #expect(A.entries(for: row("a", .admin), viewer: .admin, readOnly: false) == [.muteLocal])
        #expect(A.entries(for: row("o", .owner), viewer: .admin, readOnly: false) == [.muteLocal])
        #expect(A.entries(for: row("m", .member), viewer: .member, readOnly: false) == [.muteLocal])
        #expect(A.entries(for: row("m", .member), viewer: .member, readOnly: false, isLocallyMuted: true) == [.unmuteLocal])
        #expect(A.entries(for: row("m", .member), viewer: .owner, readOnly: true) == [.muteLocal])
    }
    @Test func aConfirmationNamesTheMemberAndTheGroupAndNeverTheAnchor() {
        let en = Locale(identifier: "en")
        let named = MlsAdminConfirmation(kind: .remove(anchor: "anchor-secret"), display: "Dana", aiFlag: false, groupName: "Design")
        #expect(named.title(locale: en).contains("Dana") && named.title(locale: en).contains("Design"))
        #expect(!named.title(locale: en).contains("anchor-secret") && !String(describing: named).contains("anchor-secret"))
        let unnamed = MlsAdminConfirmation(kind: .approve(requestID: "rq-secret"), display: nil, aiFlag: true, groupName: "Design")
        #expect(unnamed.title(locale: en).contains("this member") && !unnamed.title(locale: en).contains("rq-secret"))
        #expect(unnamed.aiFlag && !String(describing: unnamed).contains("rq-secret"))
        #expect(FeatureMlsGroupsStrings.text("group.member.agentNote", locale: en) == "This member is an agent.")
    }
    @Test func removeBanAndApprovalOffAreTheDestructiveConfirmations() {
        func destructive(_ kind: MlsAdminConfirmation.Kind) -> Bool { MlsAdminConfirmation(kind: kind, groupName: "G").destructive }
        #expect(destructive(.remove(anchor: "a")) && destructive(.ban(anchor: "a")) && destructive(.approvalOff))
        #expect(!destructive(.approve(requestID: "r")) && !destructive(.decline(requestID: "r")) && !destructive(.makeAdmin(anchor: "a")) && !destructive(.makeMember(anchor: "a")))
    }
    @Test func theDeclineBodyNamesTheExpiryAndTheBanBodySaysTheyCannotRejoin() {
        let en = Locale(identifier: "en")
        #expect(MlsAdminConfirmation(kind: .decline(requestID: "r"), display: "Chen", groupName: "G", expiresAt: 1_767_258_000_000).body(locale: en).hasPrefix("They won't be notified."))
        #expect(MlsAdminConfirmation(kind: .ban(anchor: "a"), groupName: "G").body(locale: en) == "They're removed and can't join again, even with an invite.")
    }
    @Test func everyM3KeyOfThePackageResolvesInEnglishAndChinese() {
        let keys = ["group.requests.title", "group.requests.approveConfirm.title", "group.requests.declineConfirm.body", "group.requests.approvalOff", "group.member.action.makeAdmin", "group.member.banConfirm.body", "group.settings.approvalOffConfirm.body", "group.push.title", "group.push.failed", "group.join.pending.onlineNote", "group.member.menu"]
        for key in keys {
            let en = FeatureMlsGroupsStrings.text(key, locale: Locale(identifier: "en")), zh = FeatureMlsGroupsStrings.text(key, locale: Locale(identifier: "zh-CN"))
            #expect(en != key && zh != key && en != zh)
        }
        #expect(FeatureMlsGroupsStrings.format("group.requests.entry", 1, locale: Locale(identifier: "en")) == "1 join request")
        #expect(FeatureMlsGroupsStrings.format("group.requests.entry", 7, locale: Locale(identifier: "en")) == "7 join requests")
        #expect(FeatureMlsGroupsStrings.format("group.requests.entryMore", 200, locale: Locale(identifier: "en")) == "More than 200 join requests")
    }
    @Test func theInvitePanelHasItsOwnNoteForAGroupWithoutApproval() {
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-CN")
        #expect(FeatureMlsGroupsStrings.text("group.invite.secretNoteOpen", locale: en).contains("without approval"))
        #expect(FeatureMlsGroupsStrings.text("group.invite.secretNoteOpen", locale: zh) != FeatureMlsGroupsStrings.text("group.invite.secretNote", locale: zh))
    }
    @Test func theBanWordingFollowsTheGlossaryInChinese() {
        let zh = Locale(identifier: "zh-CN")
        #expect(FeatureMlsGroupsStrings.text("group.member.action.ban", locale: zh) == "封禁")
        #expect(!FeatureMlsGroupsStrings.text("group.push.title", locale: zh).contains("此设备"))
        #expect(FeatureMlsGroupsStrings.text("group.push.title", locale: zh).contains("本设备"))
    }
    @Test func aRowIdentifierIsTheIndexInProductionAndTheFixtureIdInTheGallery() {
        #if RAMFLUX_MLS_GALLERY
        #expect(mlsRowTag("mls-request-approve-", index: 2, fixtureID: "rq-ana") == "mls-request-approve-rq-ana")
        #else
        #expect(mlsRowTag("mls-request-approve-", index: 2, fixtureID: "rq-ana") == "mls-request-approve-2")
        #endif
    }
}

#if RAMFLUX_MLS_GALLERY
import FeatureChat
/// The chat model on the gallery fixture (Debug only): A3, the skip dialog is the only path to `skip: true`, and A1 for void.
struct MlsChatModelAdminTests {
    @MainActor private func wait(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }
    @Test @MainActor func skipIsSentOnlyByTheDialogsConfirmAndNeverByCancelOrWithoutTheDialog() async throws {
        let fixture = try #require(MlsGroupFixtures.admin.first { $0.id == "F3-12" })
        let repository = FixtureMlsGroupRepository(fixture)
        let session = MlsGroupSession(account: "gallery", repository: repository)
        let model = MlsGroupChatModel(session: session, groupID: "g-bookclub", title: "Book club", openInfo: {})
        model.send(.appeared)
        await wait { model.state.mls?.catchUp != nil }
        #expect(model.state.mls?.catchUp != nil)
        model.send(.mlsConfirmSkip)                                   // no dialog: nothing
        model.send(.mlsSkipCatchUp); #expect(model.state.mls?.skipDialog == true)
        model.send(.mlsCancelSkip); #expect(model.state.mls?.skipDialog == false)
        model.send(.mlsConfirmSkip)                                   // the dialog is closed again: nothing
        try? await Task.sleep(for: .milliseconds(200))
        #expect(repository.count("group.catch_up") == 0)
        model.send(.mlsSkipCatchUp); model.send(.mlsConfirmSkip)
        await wait { repository.count("group.catch_up") == 1 }
        #expect(repository.count("group.catch_up") == 1)
        model.send(.disappeared)
    }
    @Test @MainActor func groupInfoListsTheActiveWarningsWhileTheChatIsAway() async throws {
        let fixture = try #require(MlsGroupFixtures.admin.first { $0.id == "F3-8" })
        let repository = FixtureMlsGroupRepository(fixture)
        let session = MlsGroupSession(account: "gallery", repository: repository)
        await session.start()
        let chat = MlsGroupChatModel(session: session, groupID: "g-design", title: "Design", openInfo: {})
        chat.send(.appeared)
        await wait { !(chat.state.mls?.banners.isEmpty ?? true) }
        #expect(!(chat.state.mls?.banners.isEmpty ?? true))
        chat.send(.disappeared)
        let info = MlsGroupModel(session: session, groupID: "g-design")
        info.start()
        await wait { !info.admin.warningRows.isEmpty }
        #expect(!info.admin.warningRows.isEmpty)
        info.stop()
    }
    @Test @MainActor func aSecondScreenSharingTheModelKeepsItLiveAfterTheFirstOneStops() async throws {
        let fixture = try #require(MlsGroupFixtures.admin.first { $0.id == "F3-1" })
        let repository = FixtureMlsGroupRepository(fixture)
        let session = MlsGroupSession(account: "gallery", repository: repository)
        await session.start()
        await session.loadList()
        let model = MlsGroupModel(session: session, groupID: "g-design")
        model.start()                 // group info
        model.start()                 // the requests screen pushed on top of it
        model.stop()                  // group info disappears after the push
        await wait { model.info != nil }
        model.openRequests()
        await wait { !model.admin.requests.rows.isEmpty }
        let first = try #require(model.admin.requests.rows.first)
        await session.approve("g-design", requestID: first.id)
        await wait { model.admin.busy != nil }
        #expect(model.admin.busy != nil)                              // the open screen saw the in-flight state
        await wait { !model.admin.requests.rows.contains { $0.id == first.id } }
        #expect(!model.admin.requests.rows.contains { $0.id == first.id })   // and the result, without reopening
        model.stop()
    }
    @Test @MainActor func undoIsSentOnlyByItsConfirmation() async throws {
        let fixture = try #require(MlsGroupFixtures.admin.first { $0.id == "F3-10" })
        let repository = FixtureMlsGroupRepository(fixture)
        let session = MlsGroupSession(account: "gallery", repository: repository)
        let model = MlsGroupChatModel(session: session, groupID: "g-design", title: "Design", openInfo: {})
        model.send(.appeared)
        await wait { !(model.state.mls?.entries.isEmpty ?? true) }
        model.send(.mlsConfirmVoid)                                   // nothing is waiting for a confirmation
        model.send(.mlsVoid(250)); #expect(model.state.mls?.voidTarget == 250)
        model.send(.mlsCancelVoid)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(repository.count("group.void") == 0)
        model.send(.mlsVoid(250)); model.send(.mlsConfirmVoid)
        await wait { repository.count("group.void") == 1 }
        #expect(repository.count("group.void") == 1)
        model.send(.disappeared)
    }
    @Test @MainActor func chatModelAndGroupInfoNeverRenderPostOrCommitQuotaLinesEvenWithLegacyQuotaPayload() async throws {
        final class StaticQuotaTestRepository: MlsGroupRepository, @unchecked Sendable {
            let infoValue: MlsGroupInfo
            init(info: MlsGroupInfo) { self.infoValue = info }
            func list(account: String, cursor: String?, limit: Int) async -> Result<MlsGroupPage, MlsGroupError> { .success(MlsGroupPage(groups: [infoValue], cursor: nil)) }
            func info(account: String, groupID: String) async -> Result<MlsGroupInfo, MlsGroupError> { .success(infoValue) }
            func create(account: String, name: String, approval: Bool) async -> Result<MlsCreated, MlsGroupError> { .failure(.unavailable) }
            func inviteCreate(account: String, groupID: String, maxUses: Int, ttlSeconds: Int) async -> Result<MlsInvite, MlsGroupError> { .failure(.unavailable) }
            func inviteList(account: String, groupID: String) async -> Result<[MlsInvite], MlsGroupError> { .success([]) }
            func inviteRevoke(account: String, groupID: String, inviteID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
            func join(account: String, link: String) async -> Result<MlsJoinResult, MlsGroupError> { .failure(.unavailable) }
            func joinPending(account: String) async -> Result<[MlsPendingJoin], MlsGroupError> { .success([]) }
            func members(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsMemberPage, MlsGroupError> { .success(MlsMemberPage(rows: [], cursor: nil)) }
            func send(account: String, groupID: String, text: String, replyTo: String?, mentions: [String]) async -> Result<MlsSendReceipt, MlsGroupError> { .failure(.unavailable) }
            func history(account: String, groupID: String, afterLogSeq: Int64?, beforeLogSeq: Int64?, limit: Int) async -> Result<MlsHistoryPage, MlsGroupError> { .success(MlsHistoryPage(posts: [], floorLogSeq: 0, lastLogSeq: 0, more: false)) }
            func refresh(account: String, groupID: String?) async -> Result<[MlsRefreshRow], MlsGroupError> { .success([]) }
            func markRead(account: String, groupID: String, logSeq: Int64) async -> Result<MlsReadState, MlsGroupError> { .success(MlsReadState(readLogSeq: logSeq, unread: 0, unreadMentions: 0)) }
            func deleteMessage(account: String, groupID: String, postID: String) async -> Result<MlsDeleteOutcome, MlsGroupError> { .failure(.unavailable) }
            func leave(account: String, groupID: String) async -> Result<MlsCommit, MlsGroupError> { .failure(.unavailable) }
            func requests(account: String, groupID: String, cursor: String?, limit: Int) async -> Result<MlsRequestsPage, MlsGroupError> { .success(MlsRequestsPage(rows: [], cursor: nil)) }
            func approve(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func decline(account: String, groupID: String, requestID: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func setRole(account: String, groupID: String, anchor: String, role: MlsRole) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func removeMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func banMember(account: String, groupID: String, anchor: String) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func setSettings(account: String, groupID: String, name: String?, approval: Bool?) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func setPush(account: String, groupID: String, push: MlsPush) async -> Result<MlsPush, MlsGroupError> { .success(push) }
            func skipCatchUp(account: String, groupID: String) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
            func catchUp(account: String, groupID: String, skip: Bool) async -> Result<MlsCatchUpResult, MlsGroupError> { .failure(.unavailable) }
            func void(account: String, groupID: String, logSeq: Int64) async -> Result<MlsAdminOutcome, MlsGroupError> { .failure(.unavailable) }
            func avatarGet(account: String, groupID: String) async -> Result<MlsGroupAvatarResult, MlsGroupError> { .success(MlsGroupAvatarResult(avatar: nil, path: nil)) }
            func avatarSet(account: String, groupID: String, prepareID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
            func avatarClear(account: String, groupID: String) async -> Result<MlsAvatarMutationOutcome, MlsGroupError> { .failure(.unavailable) }
            func prepareGroupUpload(account: String, groupID: String, fileName: String, mime: String, data: Data, operationID: String?) async -> Result<String, MlsGroupError> { .failure(.unavailable) }
            func importGroupAttachment(account: String, groupID: String, postID: String, index: Int) async -> Result<Data, MlsGroupError> { .failure(.unavailable) }
            func agentGroupJoin(account: String, agentID: String, invite: String, operationID: String?) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
            func agentGroupLeave(account: String, agentID: String, groupID: String) async -> Result<Void, MlsGroupError> { .failure(.unavailable) }
            func events(account: String) -> AsyncStream<MlsGroupEvent> { AsyncStream { _ in } }
        }

        let fixedNow = Date(timeIntervalSince1970: 1_767_258_000)
        let futureEta: Int64 = 1_767_258_120_000

        let cleanInfo = MlsGroupInfo(groupID: "g-design", name: "Design", members: 8, leaves: 8, agents: 1, approval: true, myRole: .owner, privacyDelay: .none, postQuota: nil, commitQuota: nil)
        let legacyInfo = MlsGroupInfo(
            groupID: "g-design", name: "Design", members: 8, leaves: 8, agents: 1, approval: true, myRole: .owner,
            privacyDelay: .none,
            postQuota: MlsQuota(limit: 20, remaining: 3, firstDay: true, resetsAt: futureEta),
            commitQuota: MlsQuota(limit: 20, remaining: 2, firstDay: true, resetsAt: futureEta)
        )
        let privacyInfo = MlsGroupInfo(groupID: "g-design", name: "Design", members: 8, leaves: 8, agents: 1, approval: true, myRole: .owner, privacyDelay: .waiting(sendAfter: futureEta), postQuota: nil, commitQuota: nil)

        let cleanSession = MlsGroupSession(account: "acc", repository: StaticQuotaTestRepository(info: cleanInfo), now: { fixedNow })
        let legacySession = MlsGroupSession(account: "acc", repository: StaticQuotaTestRepository(info: legacyInfo), now: { fixedNow })
        let privacySession = MlsGroupSession(account: "acc", repository: StaticQuotaTestRepository(info: privacyInfo), now: { fixedNow })

        let cleanChat = MlsGroupChatModel(session: cleanSession, groupID: "g-design", title: "Design", openInfo: {}, now: { fixedNow })
        let legacyChat = MlsGroupChatModel(session: legacySession, groupID: "g-design", title: "Design", openInfo: {}, now: { fixedNow })
        let privacyChat = MlsGroupChatModel(session: privacySession, groupID: "g-design", title: "Design", openInfo: {}, now: { fixedNow })

        cleanChat.send(.appeared); legacyChat.send(.appeared); privacyChat.send(.appeared)
        defer { cleanChat.send(.disappeared); legacyChat.send(.disappeared); privacyChat.send(.disappeared) }
        await wait { !cleanChat.state.loading && !legacyChat.state.loading && privacyChat.state.mls?.privacyEta == futureEta }

        // Positive control: privacyDelay populates privacyEta on MlsGroupChatModel.
        #expect(privacyChat.state.mls?.privacyEta == futureEta)
        #expect(privacyChat.state != cleanChat.state)
        // Negative control: legacy postQuota (even firstDay: true, 3/20) produces the exact same ChatState as nil quota.
        #expect(legacyChat.state == cleanChat.state)

        // Group Info models: clean vs legacy (owner with canInvite == true and legacy commitQuota 2/20) vs privacyDelay.
        let cleanInfoModel = MlsGroupModel(session: cleanSession, groupID: "g-design")
        let legacyInfoModel = MlsGroupModel(session: legacySession, groupID: "g-design")
        let privacyInfoModel = MlsGroupModel(session: privacySession, groupID: "g-design")
        cleanInfoModel.start(); legacyInfoModel.start(); privacyInfoModel.start()
        defer { cleanInfoModel.stop(); legacyInfoModel.stop(); privacyInfoModel.stop() }
        await wait { cleanInfoModel.info != nil && legacyInfoModel.info?.commitQuota != nil && privacyInfoModel.info?.privacyDelay != MlsPrivacyDelay.none }
        #expect(legacyInfoModel.canInvite && legacyInfoModel.readOnly == nil && legacyInfoModel.info?.commitQuota?.remaining == 2)

        let enLocale = Locale(identifier: "en")
        #expect(MlsGroupInfoScreen.detailsFooter(for: cleanInfo, locale: enLocale) == nil)
        #expect(MlsGroupInfoScreen.detailsFooter(for: legacyInfo, locale: enLocale) == nil)
        #expect(MlsGroupInfoScreen.detailsFooter(for: privacyInfo, locale: enLocale) == MlsChatText.privacyInfo(locale: enLocale))

        // Render the full unclipped Group Info content stack (avoiding ScrollView viewport clipping on macOS 26
        // headless ImageRenderer where an owner's 7 rows push the details card footer past 760 pt).
        func renderInfo(_ model: MlsGroupModel) throws -> [UInt8] {
            let screen = MlsGroupInfoScreen(model: model, onMembers: {}, onInvites: {})
            let view = screen.contentStack
                .frame(width: 393, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.white)
                .environment(\.locale, enLocale)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            renderer.isOpaque = true
            let cg = try #require(renderer.cgImage)
            var rgba = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &rgba, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return rgba
        }

        let cleanPixels = try renderInfo(cleanInfoModel)
        let legacyPixels = try renderInfo(legacyInfoModel)
        let privacyPixels = try renderInfo(privacyInfoModel)

        // Positive control: renderer genuinely draws the full Group Info stack and reflects privacyDelay footer changes.
        #expect(privacyPixels.count > cleanPixels.count || privacyPixels != cleanPixels)
        // Negative control: legacy postQuota + commitQuota renders zero extra pixels in MlsGroupInfoScreen.
        #expect(legacyPixels == cleanPixels)
    }
}
#endif
