// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics

/// Pure viewport geometry for the bottom-anchored chat timeline.
///
/// Handles short-conversation top-inset anchoring, keyboard/composer height-change offset
/// preservation (so shrinking the viewport keeps the newest visible message cleanly above the
/// composer instead of slicing across a row), and scroll-away detection.
struct TimelineViewportLayout: Equatable, Sendable {
    /// Breathing room between the newest message row and the top edge of the composer.
    static let bottomContentInset: CGFloat = 8
    /// Distance from the resting bottom edge within which a viewport shrink stays pinned to bottom.
    static let bottomPinTolerance: CGFloat = 44
    /// Distance from the bottom edge beyond which the floating scroll-to-bottom button appears.
    static let scrolledAwayThreshold: CGFloat = 120

    struct State: Equatable, Sendable {
        var boundsHeight: CGFloat
        var contentHeight: CGFloat
        var topInset: CGFloat
        var bottomInset: CGFloat
        var contentOffsetY: CGFloat
        var isEmpty: Bool

        var visibleContentHeight: CGFloat {
            max(0, boundsHeight - bottomInset)
        }
    }

    struct Result: Equatable, Sendable {
        var topInset: CGFloat
        var contentOffsetY: CGFloat
        var shouldUpdateOffset: Bool
    }

    /// Top inset that pushes short conversations down so their last row rests cleanly above the composer.
    static func topInset(boundsHeight: CGFloat, contentHeight: CGFloat, bottomInset: CGFloat) -> CGFloat {
        let visible = max(0, boundsHeight - bottomInset)
        return max(0, visible - contentHeight)
    }

    /// Minimum valid vertical scroll offset for the given top inset.
    static func minContentOffsetY(topInset: CGFloat) -> CGFloat {
        -topInset
    }

    /// Maximum valid vertical scroll offset (bottom-most resting position).
    static func maxContentOffsetY(boundsHeight: CGFloat, contentHeight: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGFloat {
        max(-topInset, contentHeight + bottomInset - boundsHeight)
    }

    /// True when the timeline is near enough to the bottom to hide the scroll-to-bottom button.
    static func isNearBottom(
        boundsHeight: CGFloat,
        contentHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        contentOffsetY: CGFloat,
        isEmpty: Bool,
        threshold: CGFloat = scrolledAwayThreshold
    ) -> Bool {
        guard !isEmpty else { return true }
        let minY = minContentOffsetY(topInset: topInset)
        let maxY = maxContentOffsetY(boundsHeight: boundsHeight, contentHeight: contentHeight, topInset: topInset, bottomInset: bottomInset)
        if maxY <= minY + 0.5 { return true }
        return contentOffsetY >= maxY - threshold
    }

    /// Computes the updated top inset and vertical scroll offset after a layout pass.
    ///
    /// - When the viewport height shrinks (keyboard opening, emoji/sticker tray opening, multiline
    ///   composer growing, reply bar or banner appearing), preserves the bottom visible edge by
    ///   advancing `contentOffsetY` by `previousBoundsHeight - boundsHeight` (or pinning directly
    ///   to `maxContentOffsetY` when already pinned to the bottom).
    /// - When the viewport height grows (keyboard dismissing, tray closing, composer shrinking),
    ///   pulls `contentOffsetY` back symmetrically and clamps to `[minY, maxY]` so short
    ///   conversations never retain a stale empty gap above the composer.
    /// - When `pinnedToBottom` is true and self-sizing cells expand `contentHeight` (or the
    ///   timeline receives its first non-zero bounds after mount), keeps the newest bottom row
    ///   cleanly visible above the composer without fighting the user once they scroll up.
    /// - While the user is actively dragging/tracking/decelerating (e.g. interactive keyboard
    ///   dismissal or scrolling up), never fights their gesture by rewriting `contentOffsetY`.
    static func adjustForLayout(
        current: State,
        previousBoundsHeight: CGFloat?,
        previousContentHeight: CGFloat? = nil,
        referenceOffsetY: CGFloat? = nil,
        widthChanged: Bool,
        isUserInteracting: Bool,
        forcePinToBottom: Bool = false,
        pinnedToBottom: Bool = false
    ) -> Result {
        let newTopInset = topInset(
            boundsHeight: current.boundsHeight,
            contentHeight: current.contentHeight,
            bottomInset: current.bottomInset
        )
        let newMinY = minContentOffsetY(topInset: newTopInset)
        let newMaxY = maxContentOffsetY(
            boundsHeight: current.boundsHeight,
            contentHeight: current.contentHeight,
            topInset: newTopInset,
            bottomInset: current.bottomInset
        )

        if isUserInteracting && !forcePinToBottom {
            return Result(topInset: newTopInset, contentOffsetY: current.contentOffsetY, shouldUpdateOffset: false)
        }

        if forcePinToBottom {
            return Result(
                topInset: newTopInset,
                contentOffsetY: newMaxY,
                shouldUpdateOffset: abs(newMaxY - current.contentOffsetY) > 0.5
            )
        }

        guard let previousBoundsHeight, previousBoundsHeight > 0 else {
            let targetY = (pinnedToBottom && !current.isEmpty)
                ? newMaxY
                : min(max(current.contentOffsetY, newMinY), newMaxY)
            return Result(
                topInset: newTopInset,
                contentOffsetY: targetY,
                shouldUpdateOffset: abs(targetY - current.contentOffsetY) > 0.5
            )
        }

        let effectiveOffsetY = referenceOffsetY ?? current.contentOffsetY
        let prevMinY = minContentOffsetY(topInset: current.topInset)
        let prevMaxY = maxContentOffsetY(
            boundsHeight: previousBoundsHeight,
            contentHeight: previousContentHeight ?? current.contentHeight,
            topInset: current.topInset,
            bottomInset: current.bottomInset
        )
        let wasPinnedToBottom = pinnedToBottom
            || current.isEmpty
            || prevMaxY <= prevMinY + 0.5
            || effectiveOffsetY >= prevMaxY - bottomPinTolerance

        let deltaHeight = previousBoundsHeight - current.boundsHeight
        let heightChanged = abs(deltaHeight) > 0.5
        let contentHeightChanged = previousContentHeight.map { abs($0 - current.contentHeight) > 0.5 } ?? false

        if heightChanged || widthChanged || (contentHeightChanged && pinnedToBottom && !current.isEmpty) {
            let targetY: CGFloat
            if wasPinnedToBottom {
                targetY = newMaxY
            } else if heightChanged {
                let shifted = effectiveOffsetY + deltaHeight
                targetY = min(max(shifted, newMinY), newMaxY)
            } else {
                targetY = min(max(effectiveOffsetY, newMinY), newMaxY)
            }
            return Result(
                topInset: newTopInset,
                contentOffsetY: targetY,
                shouldUpdateOffset: abs(targetY - current.contentOffsetY) > 0.5
            )
        }

        let clamped = min(max(current.contentOffsetY, newMinY), newMaxY)
        return Result(
            topInset: newTopInset,
            contentOffsetY: clamped,
            shouldUpdateOffset: abs(clamped - current.contentOffsetY) > 0.5
        )
    }
}

/// Pure bottom-pinning state machine shared by `TimelineController` and headless SwiftPM tests.
///
/// Keeps initial/reopened conversations anchored to the newest bottom row across zero-bounds first
/// frames, overlapping snapshot updates, async history arrivals, and tall self-sizing cells, while
/// yielding immediately as soon as the user scrolls away from the bottom.
struct TimelineAutoScrollState: Equatable, Sendable {
    var followsBottom = true
    var needsInitialBottomPin = true
    var pendingScrollToBottom = false
    var isApplyingSnapshot = false

    /// Records the start of a diffable snapshot update and returns whether its completion should
    /// pin to the bottom if the user does not scroll away while it applies.
    mutating func beginSnapshot(wasEmpty: Bool, isEmpty: Bool, isNearBottom: Bool) -> Bool {
        if isEmpty {
            followsBottom = true
            needsInitialBottomPin = true
            pendingScrollToBottom = false
            isApplyingSnapshot = true
            return true
        }
        let shouldPin = wasEmpty || pendingScrollToBottom || followsBottom || needsInitialBottomPin || isNearBottom
        if shouldPin {
            followsBottom = true
        }
        isApplyingSnapshot = true
        return shouldPin
    }

    /// Resolves whether a finished latest-revision snapshot should pin to the bottom now, defer
    /// pinning until the first non-zero bounds layout, or preserve the visible anchor row.
    mutating func completeSnapshot(shouldPinFromStart: Bool, isUserInteracting: Bool, boundsReady: Bool, hasItems: Bool) -> Bool {
        isApplyingSnapshot = false
        let explicitRequest = pendingScrollToBottom
        pendingScrollToBottom = false
        guard hasItems else {
            needsInitialBottomPin = true
            return false
        }
        if isUserInteracting && !explicitRequest {
            return false
        }
        let shouldPin = explicitRequest || followsBottom || needsInitialBottomPin || shouldPinFromStart
        guard shouldPin else { return false }
        if !boundsReady {
            needsInitialBottomPin = true
            return false
        }
        needsInitialBottomPin = false
        return true
    }

    /// True when `viewDidLayoutSubviews` should run the deferred initial bottom pin once non-zero
    /// bounds are available.
    mutating func consumeDeferredInitialPin(boundsReady: Bool, hasItems: Bool, isUserInteracting: Bool) -> Bool {
        guard needsInitialBottomPin, boundsReady, hasItems, !isApplyingSnapshot, !isUserInteracting, followsBottom else {
            return false
        }
        needsInitialBottomPin = false
        return true
    }

    /// Updates bottom-following strictly from genuine user scroll interaction.
    mutating func userScrolled(isNearBottom: Bool) {
        followsBottom = isNearBottom
        if !isNearBottom {
            needsInitialBottomPin = false
        }
    }

    /// Explicit user tap on scroll-to-bottom or sending a message. Returns true if the controller
    /// should scroll immediately, or false if deferred until the active/next snapshot lands.
    mutating func requestScrollToBottom(hasItems: Bool) -> Bool {
        followsBottom = true
        if isApplyingSnapshot || !hasItems {
            pendingScrollToBottom = true
            return false
        }
        needsInitialBottomPin = false
        return true
    }

    /// Explicit jump to a specific older row (e.g. undecryptable placeholder).
    mutating func didJumpToSpecificRow() {
        followsBottom = false
        needsInitialBottomPin = false
        pendingScrollToBottom = false
    }
}

/// Coordinates transitions between the system software keyboard and the inline Expression Tray
/// (stickers & emoji) so the two never stack simultaneously (double-height jump) and switching
/// back to the keyboard never drops the composer to the bottom before bouncing up.
struct ComposerInputModeState: Equatable, Sendable {
    enum Effect: Equatable, Sendable {
        case none
        case focusKeyboard
        case dismissKeyboard(scheduleTrayFallback: Bool)
    }

    var expressionTrayOpen = false
    var pendingExpressionTray = false
    var keyboardVisible = false
    var keyboardFocused = false

    /// Tapping the composer's emoji/keyboard button.
    mutating func toggleEmoji() -> Effect {
        if expressionTrayOpen {
            // Keep the tray mounted until focus / keyboardWillShow arrives so the composer
            // swaps smoothly from tray height to keyboard height without dropping to the bottom.
            pendingExpressionTray = false
            return .focusKeyboard
        }
        if keyboardVisible {
            // Defer tray insertion until keyboardWillHide so the tray and system keyboard never
            // stack on top of each other.
            pendingExpressionTray = true
            return .dismissKeyboard(scheduleTrayFallback: true)
        }
        pendingExpressionTray = false
        expressionTrayOpen = true
        return keyboardFocused ? .dismissKeyboard(scheduleTrayFallback: false) : .none
    }

    mutating func keyboardWillShow() {
        keyboardVisible = true
        pendingExpressionTray = false
        if expressionTrayOpen { expressionTrayOpen = false }
    }

    mutating func keyboardWillHide() {
        keyboardVisible = false
        if pendingExpressionTray {
            pendingExpressionTray = false
            expressionTrayOpen = true
        }
    }

    mutating func focusDidChange(_ focused: Bool) {
        keyboardFocused = focused
        if focused {
            pendingExpressionTray = false
            if expressionTrayOpen { expressionTrayOpen = false }
        }
    }

    /// Fallback fired if `keyboardWillHide` never arrives after requesting a tray swap
    /// (for example when a hardware keyboard disconnects mid-transition).
    mutating func consumePendingTrayFallback() {
        guard pendingExpressionTray else { return }
        pendingExpressionTray = false
        keyboardVisible = false
        expressionTrayOpen = true
    }

    /// Closes only the expression tray (e.g. when the user starts scrolling the timeline;
    /// the system keyboard is dismissed natively via `keyboardDismissMode = .interactive`).
    mutating func dismissTrayOnly() {
        expressionTrayOpen = false
        pendingExpressionTray = false
    }

    /// Dismisses both the expression tray and the keyboard (e.g. timeline tap, overlay/sheet open,
    /// or composer becoming locked).
    mutating func dismissAll() -> Effect {
        let shouldDismissKeyboard = keyboardVisible || keyboardFocused
        expressionTrayOpen = false
        pendingExpressionTray = false
        return shouldDismissKeyboard ? .dismissKeyboard(scheduleTrayFallback: false) : .none
    }
}
