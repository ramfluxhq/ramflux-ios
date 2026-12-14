// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import AppData
@MainActor final class CallsSettingsRelay {
    var callback: (() -> Void)?
    var outgoing: ((CallRecord) -> Void)?
    var muteChanged: ((String, Bool) -> Void)?
    func handle(_ event: CallsEvent) {
        switch event {
        case .openSystemSettings: callback?()
        case .outgoingStarted(let row): outgoing?(row)
        case .muteChanged(let callID, let muted): muteChanged?(callID, muted)
        }
    }
}
