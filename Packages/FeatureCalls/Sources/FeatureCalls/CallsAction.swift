// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData
public enum CallsAction: Equatable, Sendable {
    case appeared, disappeared, refresh, loadMore, filter(String), mode(CallsMode), start, startVideo, answer, answerVideo, retryCall, control(CallMediaControl)
    case signal(CallSignal, callID: String, sequence: UInt64), reconcile(String), openSettings, settingsResult(Bool)
    case permissionResolved(DevicePermission, granted: Bool), dismissPermission
}
