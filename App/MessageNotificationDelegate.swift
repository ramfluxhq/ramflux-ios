// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import UserNotifications
import AppData
import Push

/// Receives taps on local and APNs/NSE message notifications. Notifications are not shown while the
/// app is active (the inbox is on screen); a tap hands either the in-memory local route token or
/// the remote wake's `rf.t` route tag to the composition, which brings the matching account and
/// conversations tab to the foreground through the shell's route policy.
final class MessageNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let open: @MainActor @Sendable (String) -> Void
    private let openRouteTag: @MainActor @Sendable (String) -> Void
    init(open: @escaping @MainActor @Sendable (String) -> Void,
         openRouteTag: @escaping @MainActor @Sendable (String) -> Void = { _ in }) {
        self.open = open
        self.openRouteTag = openRouteTag
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // Debug builds only: an alert push to the foreground app carrying `rf_debug` runs the wake path in-process.
        #if RAMFLUX_DEBUG_WAKE
        let info = notification.request.content.userInfo
        if info["rf_debug"] != nil { _ = await AppDelegate.remoteWake?(info) }
        #endif
        return []
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let userInfo = response.notification.request.content.userInfo
        if let token = userInfo[NativeMessageNotificationCenter.tokenKey] as? String {
            await open(token)
            return
        }
        let payload = WakePayload(userInfo: userInfo)
        if let routeTag = payload.routeTag {
            await openRouteTag(routeTag)
        }
    }
}
