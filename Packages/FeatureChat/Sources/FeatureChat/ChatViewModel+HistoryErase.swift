// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// The PRX agent history erase that follows a delete for everyone (`prx.history.erase.changed`): "Erasing…" while any
/// target runs, "Erased" with a local notification once every target completed, and a failure with Retry when a target
/// stopped for good. Retry issues the conversation's last delete for everyone again.
extension ChatViewModel {
    func followHistoryErase() {
        guard eraseTask == nil else { return }
        let current = epoch
        eraseTask = Task { [weak self, repository, account, conversation] in
            let stream = await repository.historyErasures(account: account, conversation: conversation)
            for await update in stream {
                guard let self, self.epoch == current, !Task.isCancelled else { break }
                self.apply(update)
            }
        }
    }

    func stopHistoryErase() {
        eraseTask?.cancel(); eraseTask = nil; eraseTargets = [:]; state.historyErase = nil
    }

    func retryHistoryErase() {
        guard state.historyErase == .failed else { return }
        // The retry starts a new cycle; its events replace these states.
        eraseTargets = eraseTargets.mapValues { $0 == .failedFinal ? .inProgress : $0 }; state.historyErase = .erasing
        let current = epoch
        sideTasks.append(Task { [weak self, repository, account, conversation] in
            let result = await repository.retryHistoryErase(account: account, conversation: conversation)
            guard let self, self.epoch == current, !Task.isCancelled, case .failure(let failure) = result else { return }
            self.eraseTargets = self.eraseTargets.mapValues { $0 == .inProgress ? .failedFinal : $0 }
            self.state.historyErase = .failed; self.state.failure = failure
        })
    }

    private func apply(_ update: HistoryEraseUpdate) {
        let before = state.historyErase
        eraseTargets[update.agentID ?? ""] = update.state
        let status = HistoryEraseStatus.aggregate(eraseTargets.values)
        state.historyErase = status
        if status == .erased, before != .erased { sideTasks.append(Task { [repository] in await repository.notifyHistoryErased() }) }
    }
}
