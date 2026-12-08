// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if os(iOS)
import UIKit
import SwiftUI
import AppData
import RFDesign

public struct ChatTimeline: UIViewControllerRepresentable {
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    public let isGroup: Bool
    public let onAction: (ChatAction) -> Void
    public let messages: [MessageRecord]
    public let unreadAnchorID: String?
    public init(messages: [MessageRecord], isGroup: Bool = false, unreadAnchorID: String? = nil, onAction: @escaping (ChatAction) -> Void = { _ in }) { self.isGroup = isGroup; self.messages = messages; self.unreadAnchorID = unreadAnchorID; self.onAction = onAction }
    public func makeUIViewController(context: Context) -> TimelineController { TimelineController() }
    public func updateUIViewController(_ controller: TimelineController, context: Context) { controller.onAction = onAction; controller.update(messages, theme: theme, locale: locale, isGroup: isGroup, unreadAnchorID: unreadAnchorID) }
}
#endif
