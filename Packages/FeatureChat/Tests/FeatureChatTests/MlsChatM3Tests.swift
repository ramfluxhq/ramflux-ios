// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import AppData
import RFLocalization
@testable import FeatureChat

struct MlsChatM3Tests {
    private let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-CN")

    @Test func theSkipDialogBodyIsTheFixedSentenceInEnglishAndTheAgreedChinese() {
        #expect(FeatureChatStrings.text("group.skip.body", locale: en) == "Messages in the skipped range can never be read on this device.")
        #expect(FeatureChatStrings.text("group.skip.body", locale: zh) == "被跳过范围内的消息永远无法在本设备上阅读。")
        #expect(FeatureChatStrings.text("group.skip.cancel", locale: en) == "Keep catching up")
        #expect(FeatureChatStrings.text("group.skip.confirm", locale: en) == "Skip")
    }
    @Test func everyWarningCodeHasItsOwnTextAndAnUnknownCodeShowsTheGenericOne() {
        let codes: [MlsWarningCode] = [.forkAlarm(headN: 2), .rejoinNeeded(.pruned), .undecryptable(count: 12, fromLogSeq: 140), .admissionNeedsOnline, .hostUnusual(.lateRoll), .headCommitRejected(logSeq: 250), .membershipUnconfirmed]
        let texts = codes.map { MlsChatText.warning($0, locale: en) }
        #expect(Set(texts).count == codes.count && texts.allSatisfy { !$0.hasPrefix("group.") })
        #expect(MlsChatText.warning(.unknown("weird"), locale: en) == "This group reported a problem.")
        #expect(MlsChatText.warning(.membershipUnconfirmed, locale: en) != MlsChatText.warning(.unknown("weird"), locale: en))
        for code in ["en", "zh-CN", "zh-Hant", "ja", "ko", "es"] {
            let loc = Locale(identifier: code)
            let copy = MlsChatText.warning(.membershipUnconfirmed, locale: loc)
            #expect(!copy.isEmpty && !copy.hasPrefix("group."), "missing membershipUnconfirmed copy for \(code)")
            #expect(copy != MlsChatText.warning(.unknown("weird"), locale: loc))
        }
        #expect(MlsChatText.warning(.hostUnusual(.unknown("x")), locale: en) == MlsChatText.warning(.hostUnusual(.lateReply), locale: en))
        #expect(MlsChatText.warning(.undecryptable(count: 1, fromLogSeq: nil), locale: en) == "1 message can't be read on this device.")
        #expect(MlsChatText.warning(.undecryptable(count: 12, fromLogSeq: nil), locale: en) == "12 messages can't be read on this device.")
    }
    @Test func theRejoinTextFollowsTheReasonAndStateLostHasItsOwnWording() {
        let reasons: [MlsRejoinReason?] = [nil, .pruned, .gateRejected, .applyFailed, .welcomeExpired, .stateLost, .unknown("banana")]
        let texts = reasons.map { MlsChatText.rejoin($0, locale: en) }
        #expect(Set(texts).count == reasons.count)
        #expect(MlsChatText.rejoin(.stateLost, locale: en).hasPrefix("This device lost its keys"))
        #expect(MlsChatText.rejoin(.unknown("banana"), locale: en) == "This device needs to rejoin the group to read new messages.")
        #expect(MlsChatText.rejoin(.pruned, locale: zh) != MlsChatText.rejoin(.pruned, locale: en))
    }
    @Test func theCatchUpLineShowsTheNumbersOrTheIndeterminateTextWhenTheTotalIsZero() {
        #expect(MlsChatText.catchUp(.running(done: 40, total: 120, skipping: false, error: nil), locale: en) == "Catching up on messages… 40 of 120")
        #expect(MlsChatText.catchUp(.running(done: 0, total: 0, skipping: false, error: nil), locale: en) == "Catching up on messages…")
        #expect(MlsChatText.catchUp(.rejoining(reason: nil), locale: en).hasPrefix("Rejoining the group."))
    }
    @Test func rateLimitedCopyIsNeutralAcrossAllLocalesAndNeverMentionsDailyOrFirstDayLimits() {
        let locales = ["en", "zh-CN", "zh-Hant", "ja", "ko", "es"].map { Locale(identifier: $0) }
        let forbidden = [
            "daily", "first day", "limit",
            "今日上限", "第一天", "上限",
            "límite", "diario", "primer día",
            "1 日の上限", "初日",
            "일일 한도", "한도", "첫날",
        ]
        for locale in locales {
            let firstDayWithReset = MlsChatText.notSentDetail(.rateLimited(MlsQuota(limit: 20, remaining: 0, firstDay: true, resetsAt: 1_767_258_000_000)), locale: locale)
            let firstDayNoReset = MlsChatText.notSentDetail(.rateLimited(MlsQuota(limit: 20, remaining: 0, firstDay: true, resetsAt: nil)), locale: locale)
            let withReset = MlsChatText.notSentDetail(.rateLimited(MlsQuota(limit: 500, remaining: 0, firstDay: false, resetsAt: 1_767_258_000_000)), locale: locale)
            let noReset = MlsChatText.notSentDetail(.rateLimited(MlsQuota(limit: 0, remaining: 0, firstDay: false, resetsAt: nil)), locale: locale)
            let errorText = MlsChatText.error(.rateLimited, locale: locale)
            // First-day flag no longer branches to any special first-day limit message.
            #expect(firstDayWithReset == withReset)
            #expect(firstDayNoReset == noReset)
            for text in [firstDayWithReset, firstDayNoReset, withReset, noReset, errorText] {
                #expect(!text.isEmpty && !text.hasPrefix("group."))
                let lowered = text.lowercased()
                for banned in forbidden {
                    #expect(!lowered.contains(banned), "Unexpected quota/limit wording '\(banned)' in '\(text)' for \(locale.identifier)")
                }
            }
        }
        // Removed quota and first-day keys must not resolve to localized copy.
        for removedKey in ["group.quota.post", "group.quota.postFirstDay", "group.quota.commit", "group.quota.resets", "group.send.rateLimited.firstDay"] {
            #expect(FeatureChatStrings.text(removedKey, locale: en) == removedKey)
        }
    }
    @Test @MainActor func composerAreaRendersPrivacyEtaAndNeverRendersAQuotaLine() throws {
        // MlsChatState no longer holds any quota property.
        let labels = Mirror(reflecting: MlsChatState()).children.compactMap(\.label)
        #expect(!labels.contains { $0.localizedCaseInsensitiveContains("quota") })

        func render(_ mls: MlsChatState) throws -> (width: Int, height: Int, rgba: [UInt8]) {
            var state = ChatState(loading: false)
            state.mls = mls
            let view = MlsComposerArea(state: state, mls: mls, onAction: { _ in }) {
                Color.clear.frame(height: 1)
            }
            .frame(width: 390, alignment: .topLeading)
            .background(Color.white)
            .environment(\.locale, en)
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
            return (cg.width, cg.height, rgba)
        }

        let baseline = try render(MlsChatState())
        var withPrivacy = MlsChatState()
        withPrivacy.privacyEta = 1_767_258_000_000
        let privacy = try render(withPrivacy)

        // Positive control: adding privacyEta increases the rendered composer-area height and draws text ink.
        #expect(privacy.height > baseline.height)
        let privacyInk = stride(from: 0, to: privacy.rgba.count, by: 4).filter {
            privacy.rgba[$0] < 245 || privacy.rgba[$0 + 1] < 245 || privacy.rgba[$0 + 2] < 245
        }.count
        #expect(privacyInk > 20)

        // Negative control: without privacyEta or banners, MlsComposerArea renders zero quota ink above the composer.
        let baselineInk = stride(from: 0, to: baseline.rgba.count, by: 4).filter {
            baseline.rgba[$0] < 245 || baseline.rgba[$0 + 1] < 245 || baseline.rgba[$0 + 2] < 245
        }.count
        #expect(baselineInk == 0)
    }
    @Test func aSelfReferenceAfterAVerbIsLowerCase() {
        let ana = MlsActorName(display: "Ana", isMe: false), me = MlsActorName(display: nil, isMe: true)
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(MlsChatText.line(MlsServiceLine(id: "1", kind: .removed(by: ana, target: me)), locale: en).hasSuffix("removed you"))
        #expect(MlsChatText.line(MlsServiceLine(id: "2", kind: .removed(by: ana, target: me)), locale: zh) == RFBidi.isolate("Ana") + " 移除了你")
        #expect(MlsChatText.line(MlsServiceLine(id: "3", kind: .removed(by: me, target: ana)), locale: en).hasPrefix("You removed"))
        #expect(MlsChatText.line(MlsServiceLine(id: "4", kind: .roleAdmin(by: ana, target: me)), locale: en) == RFBidi.isolate("Ana") + " made you an admin")
    }
    @Test func aVoidLineNamesWhoUndidTheChangeAndTheUndecryptableLinePluralises() {
        let by = MlsActorName(display: "Ana", isMe: false)
        let line = MlsChatText.line(MlsServiceLine(id: "1", kind: .void(by: by)), locale: en)
        #expect(line.contains("Ana") && line.hasSuffix(" undid a change"))
        #expect(MlsChatText.line(MlsServiceLine(id: "2", kind: .void(by: nil)), locale: en) == "Change undone")
        #expect(MlsChatText.line(MlsServiceLine(id: "3", kind: .undecryptable(count: 2)), locale: en) == "2 messages can't be read on this device")
        #expect(MlsChatText.error(.notOwner, locale: en) == "Only the owner can do this.")
    }
    @Test func thePrivacyEtaShowsATimeAndTheInfoRowTextIsFixed() {
        #expect(MlsChatText.privacyEta(1_767_258_000_000, locale: en).hasPrefix("Messages you send now go out around "))
        #expect(MlsChatText.privacyInfo(locale: en) == "Messages are sent with a short random delay for privacy.")
        #expect(MlsChatText.hintMobile(locale: en) == "You can add an agent from your desktop to keep the group open for joins.")
    }
    @Test func aDirectChatCarriesNoMlsBlockAndTheNewActionsDoNothingThere() {
        #expect(ChatState(loading: false).mls == nil)
        let banners = MlsChatState()
        #expect(banners.banners.isEmpty && banners.catchUp == nil && !banners.skipDialog && banners.voidTarget == nil)
    }
}
