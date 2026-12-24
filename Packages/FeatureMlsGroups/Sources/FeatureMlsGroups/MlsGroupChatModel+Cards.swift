// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
import FeatureCards
import FeatureChat

/// One active non-deleted MLS group card post carrying an SDK-projected `surface_ref`.
struct MlsCardTarget: Equatable, Sendable {
    let postID: String
    let surfaceRef: String
    let authorAnchor: String?
}

/// Projected card surfaces in MLS group chats: every `.card(surfaceRef: ref?, _)` post is opened
/// strictly through the SDK's `surface.list` / `card.session.*` pipeline via `CardsRepository`
/// (never by parsing raw `card_json`), and read-only group action refusals are surfaced cleanly.
extension MlsGroupChatModel {
    static let cardPages = 5

    func handleCards(_ action: ChatAction) {
        switch action {
        case .cardEvent(let ref, let key, let event): sendCardEvent(ref, key: key, event: event)
        case .cardAnswer(let ref, let answer): sendCardAnswer(ref, answer)
        case .cardResync(let ref): resyncCard(ref)
        case .appearance(let dark, let locale): updateCardAppearance(dark: dark, locale: locale)
        default: break
        }
    }

    func currentCardTargets() -> [MlsCardTarget] {
        guard let entries = state.mls?.entries else { return [] }
        return entries.compactMap { entry in
            guard case .post(let row) = entry, !row.isDeleted,
                  case .card(let surfaceRef?, _) = row.post.body else { return nil }
            return MlsCardTarget(postID: row.post.postID, surfaceRef: surfaceRef, authorAnchor: row.post.author?.anchor)
        }
    }

    func syncCardStates() {
        let targets = currentCardTargets()
        let activeByPost = Dictionary(targets.map { ($0.postID, $0.surfaceRef) }, uniquingKeysWith: { _, latest in latest })
        if !state.cards.isEmpty {
            let pruned = state.cards.filter { activeByPost[$0.key] == $0.value.surface.surfaceRef }
            if pruned.count != state.cards.count {
                state.cards = pruned
            }
        }
        if targets.isEmpty {
            if !lastSyncedCardPosts.isEmpty {
                lastSyncedCardPosts = []
                let account = session.account
                Task { [cards] in await cards.retain(account: account, surfaceRefs: []) }
            }
            return
        }
        if targets != lastSyncedCardPosts {
            loadCards()
        }
    }

    func observeCards() {
        guard cardsObserver == nil else { return }
        let current = cardEpoch
        let account = session.account
        cardsObserver = Task { [weak self, cards] in
            let observation = await cards.observe(account: account)
            for await event in observation.stream {
                guard !Task.isCancelled, let self, self.cardEpoch == current else { break }
                if case .invalidated = event, !self.currentCardTargets().isEmpty {
                    self.loadCards()
                }
            }
            await observation.stop()
            if let self, self.cardEpoch == current { self.cardsObserver = nil }
        }
    }

    func loadCards() {
        guard cardsTask == nil else { cardsPending = true; return }
        let targets = currentCardTargets()
        let account = session.account
        let groupID = self.groupID
        if targets.isEmpty {
            if !state.cards.isEmpty {
                state.cards = [:]
                Task { [cards] in await cards.retain(account: account, surfaceRefs: []) }
            }
            lastSyncedCardPosts = []
            return
        }
        lastSyncedCardPosts = targets
        let current = cardEpoch
        let locale = cardLocale
        let dark = cardDark
        cardsTask = Task { [weak self, cards] in
            var listed: [CardSurface] = []
            var cursor: String?
            var listUnavailable = false
            for _ in 0..<Self.cardPages {
                switch await cards.surfaces(account: account, conversation: groupID, cursor: cursor) {
                case .success(let page):
                    listed += page.surfaces
                    cursor = page.nextCursor
                case .failure(let error):
                    if error == .unavailableResource("cards.unavailable") { listUnavailable = true }
                    cursor = nil
                }
                if listUnavailable || cursor == nil || Task.isCancelled { break }
            }
            guard let self, self.cardEpoch == current, !Task.isCancelled else { return }

            var listedByRef: [String: CardSurface] = [:]
            for surface in listed {
                if listedByRef[surface.surfaceRef] == nil { listedByRef[surface.surfaceRef] = surface }
            }

            var next: [String: CardMessageState] = [:]
            var refreshes: [String: (before: AppFailure?, error: AppFailure?)] = [:]
            var cardsUnavailable = false
            // Refresh newest card posts first, bounded by `CardSessionPool.maximumOpen`.
            for target in targets.reversed() {
                guard next[target.postID] == nil else { continue }
                let listedSurface = listedByRef[target.surfaceRef]
                let surface = CardSurface(
                    surfaceRef: target.surfaceRef,
                    conversationID: groupID,
                    messageID: target.postID,
                    authorPrincipalID: listedSurface?.authorPrincipalID ?? target.authorAnchor,
                    version: listedSurface?.version ?? 1,
                    closed: listedSurface?.closed ?? false,
                    outOfSync: listedSurface?.outOfSync ?? false
                )
                var card = CardMessageState(surface: surface, display: self.state.cards[target.postID]?.display)
                if next.count < CardSessionPool.maximumOpen {
                    let before = self.state.cards[target.postID]?.failure
                    switch await cards.refresh(account: account, surface: surface, locale: locale, dark: dark) {
                    case .success(let display):
                        card.display = display
                        refreshes[target.postID] = (before, nil)
                    case .failure(let error):
                        if error == .unavailableResource("cards.unavailable") {
                            cardsUnavailable = true
                            break
                        }
                        refreshes[target.postID] = (before, error)
                    }
                    if cardsUnavailable { break }
                } else if listUnavailable {
                    continue
                }
                next[target.postID] = card
            }
            guard self.cardEpoch == current, !Task.isCancelled else { return }
            self.cardsTask = nil

            if !cardsUnavailable {
                let liveTargets = self.currentCardTargets()
                let liveByPost = Dictionary(liveTargets.map { ($0.postID, $0.surfaceRef) }, uniquingKeysWith: { _, latest in latest })
                let retainedRefs = Set(next.values.filter { liveByPost[$0.surface.messageID ?? ""] == $0.surface.surfaceRef }.map(\.surface.surfaceRef))
                await cards.retain(account: account, surfaceRefs: retainedRefs)
                guard self.cardEpoch == current, !Task.isCancelled else { return }

                var settled: [String: CardMessageState] = [:]
                for (message, staleCard) in next where liveByPost[message] == staleCard.surface.surfaceRef {
                    var card = staleCard
                    let live = self.state.cards[message]
                    card.sending = live?.sending ?? false
                    card.pending = live?.pending
                    let liveDecided = live?.decided ?? []
                    if let activeRequests = card.display?.tree.map({ Set($0.hostSlots.compactMap(\.requestID)) }) {
                        card.decided = liveDecided.intersection(activeRequests)
                    } else {
                        card.decided = liveDecided
                    }
                    if refreshes[message] == nil { card.display = live?.display }
                    if let refresh = refreshes[message], live?.failure == refresh.before {
                        card.failure = refresh.error
                    } else {
                        card.failure = live?.failure
                    }
                    if case .openURL(_, let requestID, let slotID, let token)? = card.pending,
                       !(card.display?.tree?.hostSlots.contains { $0.id == slotID && $0.requestID == requestID } ?? false) {
                        card.pending = nil
                        Task { _ = await cards.answer(account: account, surfaceRef: card.surface.surfaceRef, token: token, slotID: slotID, requestID: requestID, outcome: .cancel) }
                    }
                    settled[message] = card
                }
                self.state.cards = settled
                if liveTargets != targets { self.cardsPending = true }
            }
            if self.cardsPending { self.cardsPending = false; self.loadCards() }
        }
    }

    func stopCards() {
        cardEpoch &+= 1
        cardsTask?.cancel(); cardsTask = nil
        cardsObserver?.cancel(); cardsObserver = nil
        cardsPending = false
        cardEventsInFlight = [:]
        cardsOpening = []
        lastSyncedCardPosts = []
        state.cards = [:]
    }

    private func cardKey(_ ref: String) -> String? {
        state.cards.first { $0.value.surface.surfaceRef == ref }?.key
    }

    private func updateCardAppearance(dark: Bool, locale: String) {
        guard dark != cardDark || locale != cardLocale else { return }
        cardDark = dark; cardLocale = locale
        let current = cardEpoch
        let account = session.account
        for (message, card) in state.cards where card.display?.resident == true {
            let ref = card.surface.surfaceRef
            Task { [weak self, cards] in
                let result = await cards.present(account: account, surfaceRef: ref, locale: locale, dark: dark)
                guard let self, self.cardEpoch == current else { return }
                switch result {
                case .success(let display): self.state.cards[message]?.display = display
                case .failure(let error): self.state.cards[message]?.failure = error
                }
            }
        }
    }

    private func endCardEvent(_ ref: String) {
        let left = (cardEventsInFlight[ref] ?? 0) - 1
        cardEventsInFlight[ref] = left > 0 ? left : nil
    }

    private func sendCardEvent(_ ref: String, key: String, event: CardHostEvent) {
        guard let message = cardKey(ref) else { return }
        if state.cards[message]?.display == nil, let surface = state.cards[message]?.surface {
            reopenCard(message, surface: surface)
            return
        }
        cardEventsInFlight[ref, default: 0] += 1
        state.cards[message]?.sending = true
        state.cards[message]?.failure = nil
        let current = cardEpoch
        let account = session.account
        Task { [weak self, cards] in
            let result = await cards.event(account: account, surfaceRef: ref, key: key, event: event)
            guard let self else { return }
            self.endCardEvent(ref)
            guard self.cardEpoch == current else { return }
            self.finishCardStep(message, ref: ref, result)
        }
    }

    private func reopenCard(_ message: String, surface: CardSurface) {
        guard cardsOpening.insert(message).inserted else { return }
        state.cards[message]?.failure = nil
        let current = cardEpoch, locale = cardLocale, dark = cardDark, account = session.account
        Task { [weak self, cards] in
            let result = await cards.open(account: account, surface: surface, locale: locale, dark: dark)
            guard let self else { return }
            self.cardsOpening.remove(message)
            guard self.cardEpoch == current else { return }
            switch result {
            case .success(let display): self.state.cards[message]?.display = display
            case .failure(let error): self.state.cards[message]?.failure = error
            }
        }
    }

    private func resyncCard(_ ref: String) {
        let current = cardEpoch, account = session.account
        Task { [weak self, cards] in
            _ = await cards.requestResync(account: account, surfaceRef: ref)
            guard let self, self.cardEpoch == current else { return }
            self.loadCards()
        }
    }

    private func sendCardAnswer(_ ref: String, _ answer: CardAnswer) {
        guard let message = cardKey(ref) else { return }
        state.cards[message]?.pending = nil
        cardEventsInFlight[ref, default: 0] += 1
        state.cards[message]?.sending = true
        state.cards[message]?.failure = nil
        let current = cardEpoch, account = session.account
        Task { [weak self, cards] in
            let result = await cards.answer(account: account, surfaceRef: ref, token: answer.token, slotID: answer.slotID, requestID: answer.requestID, outcome: answer.outcome)
            guard let self else { return }
            self.endCardEvent(ref)
            guard self.cardEpoch == current else { return }
            if case .success(let step) = result, step.slotResult == "opened", let link = answer.link { CardLinkOpener.open(link) }
            if case .success(let step) = result, step.slotResult == "approval_decision" {
                if case .approvalDecision(let outcome, let requestRef, _, let resolve?)? = step.hostRequest,
                   outcome == "confirm" || outcome == "deny" {
                    let slotRequestID = answer.requestID
                    self.state.cards[message]?.decided.insert(slotRequestID)
                    Task { [weak self, cards] in
                        let resolved = await cards.finishApproval(account: account, outcome: outcome, requestRef: requestRef, taskResolve: resolve)
                        guard let self, self.cardEpoch == current else { return }
                        if case .failure(let error) = resolved {
                            self.state.cards[message]?.decided.remove(slotRequestID)
                            self.state.cards[message]?.failure = error
                            self.loadCards()
                        }
                    }
                }
            }
            self.finishCardStep(message, ref: ref, result)
        }
    }

    private func finishCardStep(_ message: String, ref: String, _ result: RepositoryResult<CardStep>) {
        state.cards[message]?.sending = (cardEventsInFlight[ref] ?? 0) > 0
        switch result {
        case .success(let step):
            state.cards[message]?.display = step.display
            if case .openURL? = step.hostRequest { state.cards[message]?.pending = step.hostRequest }
        case .failure(let error):
            state.cards[message]?.failure = error
        }
    }
}
