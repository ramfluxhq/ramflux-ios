// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// Peers' typing indicator from `message.transient`: shown while at least one peer device has an
/// unexpired start; a stop, the expiry or leaving the chat hides it. Own devices are ignored.
extension ChatViewModel {
    func followTyping() {
        guard typingTask == nil else { return }
        let current = epoch
        typingTask = Task { [weak self, repository, account, conversation] in
            let stream = await repository.typing(account: account, conversation: conversation)
            for await event in stream {
                guard let self, self.epoch == current, !Task.isCancelled else { break }
                self.apply(event)
            }
        }
    }

    func stopTyping() {
        typingTask?.cancel(); typingTask = nil; typingExpiry?.cancel(); typingExpiry = nil
        typingPeers = [:]
        if typingIndicator.peerTyping { typingIndicator.peerTyping = false }
        if typingIndicator.activeAgentTurn != nil { typingIndicator.activeAgentTurn = nil }
        if typingIndicator.stoppingAgentTurn { typingIndicator.stoppingAgentTurn = false }
    }

    func stopActiveAgentTurn() {
        guard let agentID = typingIndicator.activeAgentTurn, !typingIndicator.stoppingAgentTurn else { return }
        typingIndicator.stoppingAgentTurn = true
        let current = epoch
        let task = Task { [weak self, agents, account, conversation] in
            let result = await agents.stopTurn(account: account, agentAccountID: agentID, conversation: conversation, turnID: nil)
            guard let self, self.epoch == current, !Task.isCancelled else { return }
            self.typingIndicator.stoppingAgentTurn = false
            switch result {
            case .success:
                self.typingPeers[agentID] = nil
                self.refreshTyping()
            case .failure(let failure):
                self.timelineState.failure = failure
            }
        }
        sideTasks.append(task)
    }

    private func apply(_ event: TypingEvent) {
        let own = Set(timelineState.messages.lazy.filter { $0.isOwn == true }.compactMap(\.authorAnchor))
        guard !own.contains(event.author) else { return }
        let nowSeconds = Int64(now().timeIntervalSince1970)
        if event.active && event.expiresAt > nowSeconds { typingPeers[event.author] = min(event.expiresAt, nowSeconds + Self.typingCap) } else { typingPeers[event.author] = nil }
        refreshTyping()
    }

    /// Drops expired peers and schedules the next expiry.
    private func refreshTyping() {
        let nowSeconds = Int64(now().timeIntervalSince1970)
        typingPeers = typingPeers.filter { $0.value > nowSeconds }
        let nextPeerTyping = !typingPeers.isEmpty
        if typingIndicator.peerTyping != nextPeerTyping { typingIndicator.peerTyping = nextPeerTyping }
        let nextAgentTurn: String?
        if let typingAgent = typingPeers.keys.sorted().first(where: { timelineState.agentAuthors.contains($0) }) {
            nextAgentTurn = typingAgent
        } else if timelineState.peerIsAgent && !typingPeers.isEmpty {
            nextAgentTurn = typingPeers.keys.sorted().first ?? peerContact
        } else {
            nextAgentTurn = nil
        }
        if typingIndicator.activeAgentTurn != nextAgentTurn { typingIndicator.activeAgentTurn = nextAgentTurn }
        if nextAgentTurn == nil && typingIndicator.stoppingAgentTurn { typingIndicator.stoppingAgentTurn = false }
        typingExpiry?.cancel(); typingExpiry = nil
        guard let next = typingPeers.values.min() else { return }
        let current = epoch
        typingExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, next - nowSeconds)))
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.refreshTyping()
        }
    }
    /// A start is honoured for at most this many seconds without a renewal.
    static let typingCap: Int64 = 15
}
