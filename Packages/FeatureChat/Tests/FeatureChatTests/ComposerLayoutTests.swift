// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import CoreGraphics
import Testing
@testable import FeatureChat

@Suite
struct ComposerLayoutTests {
    private let bottomInset = TimelineViewportLayout.bottomContentInset

    // MARK: - TimelineViewportLayout (Keyboard & Composer Height Changes)

    @Test func keyboardOpenOnLongConversationKeepsBottomMessageAboveComposer() {
        // Conversation taller than viewport, pinned at bottom before tapping the composer.
        let contentHeight: CGFloat = 1_400
        let idleHeight: CGFloat = 680
        let keyboardHeight: CGFloat = 378 // 302 pt keyboard shrink
        let initialOffsetY = TimelineViewportLayout.maxContentOffsetY(
            boundsHeight: idleHeight,
            contentHeight: contentHeight,
            topInset: 0,
            bottomInset: bottomInset
        )
        #expect(initialOffsetY == 728)

        let shrunk = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: keyboardHeight,
                contentHeight: contentHeight,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: initialOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: idleHeight,
            referenceOffsetY: initialOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(shrunk.topInset == 0)
        #expect(shrunk.shouldUpdateOffset)
        #expect(shrunk.contentOffsetY == 1_030)
        // The visible bottom content edge sits cleanly at contentHeight + bottomInset (zero row overlap).
        #expect(shrunk.contentOffsetY + keyboardHeight == contentHeight + bottomInset)

        // Dismissing the keyboard restores the exact resting bottom position even if UIKit pre-clamps offset.
        let restored = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: idleHeight,
                contentHeight: contentHeight,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: 728, // simulated UIKit pre-clamp on bounds growth
                isEmpty: false
            ),
            previousBoundsHeight: keyboardHeight,
            referenceOffsetY: shrunk.contentOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(restored.topInset == 0)
        #expect(restored.contentOffsetY == 728)
        #expect(!restored.shouldUpdateOffset)
    }

    @Test func keyboardOpenAndCloseOnMediumConversationAvoidsOverlapAndStaleGap() {
        // Fits above the composer when idle (topInset > 0), overflows once keyboard opens (topInset == 0).
        let contentHeight: CGFloat = 500
        let idleHeight: CGFloat = 680
        let keyboardHeight: CGFloat = 378
        let idleTopInset = TimelineViewportLayout.topInset(
            boundsHeight: idleHeight,
            contentHeight: contentHeight,
            bottomInset: bottomInset
        )
        #expect(idleTopInset == 172)
        let idleOffsetY = -idleTopInset

        let opened = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: keyboardHeight,
                contentHeight: contentHeight,
                topInset: idleTopInset,
                bottomInset: bottomInset,
                contentOffsetY: idleOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: idleHeight,
            referenceOffsetY: idleOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(opened.topInset == 0)
        #expect(opened.shouldUpdateOffset)
        #expect(opened.contentOffsetY == 130)
        #expect(opened.contentOffsetY + keyboardHeight == contentHeight + bottomInset)

        // Closing the keyboard must restore contentOffsetY to -172 instead of leaving a 302 pt empty gap.
        let closed = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: idleHeight,
                contentHeight: contentHeight,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: opened.contentOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: keyboardHeight,
            referenceOffsetY: opened.contentOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(closed.topInset == 172)
        #expect(closed.shouldUpdateOffset)
        #expect(closed.contentOffsetY == -172)
    }

    @Test func shortConversationRemainsAnchoredOnKeyboardOpenAndClose() {
        let contentHeight: CGFloat = 180
        let idleHeight: CGFloat = 680
        let keyboardHeight: CGFloat = 378
        let idleTopInset = TimelineViewportLayout.topInset(
            boundsHeight: idleHeight,
            contentHeight: contentHeight,
            bottomInset: bottomInset
        )
        #expect(idleTopInset == 492)

        let opened = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: keyboardHeight,
                contentHeight: contentHeight,
                topInset: idleTopInset,
                bottomInset: bottomInset,
                contentOffsetY: -idleTopInset,
                isEmpty: false
            ),
            previousBoundsHeight: idleHeight,
            referenceOffsetY: -idleTopInset,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(opened.topInset == 190)
        #expect(opened.shouldUpdateOffset)
        #expect(opened.contentOffsetY == -190)

        let closed = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: idleHeight,
                contentHeight: contentHeight,
                topInset: opened.topInset,
                bottomInset: bottomInset,
                contentOffsetY: opened.contentOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: keyboardHeight,
            referenceOffsetY: opened.contentOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(closed.topInset == 492)
        #expect(closed.shouldUpdateOffset)
        #expect(closed.contentOffsetY == -492)
    }

    @Test func scrolledUpConversationPreservesBottomVisibleRowAcrossKeyboardToggle() {
        // User scrolled up reading older history; opening keyboard shifts offset by +deltaH so the
        // composer never covers the message at the bottom of the viewport, and closing restores it.
        let contentHeight: CGFloat = 2_000
        let idleHeight: CGFloat = 680
        let keyboardHeight: CGFloat = 378
        let initialOffsetY: CGFloat = 400 // viewing [400 .. 1072]

        let opened = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: keyboardHeight,
                contentHeight: contentHeight,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: initialOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: idleHeight,
            referenceOffsetY: initialOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(opened.shouldUpdateOffset)
        #expect(opened.contentOffsetY == 702)
        #expect(opened.contentOffsetY + keyboardHeight == initialOffsetY + idleHeight)

        let closed = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: idleHeight,
                contentHeight: contentHeight,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: opened.contentOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: keyboardHeight,
            referenceOffsetY: opened.contentOffsetY,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(closed.shouldUpdateOffset)
        #expect(closed.contentOffsetY == initialOffsetY)
    }

    @Test func incrementalComposerGrowthForReplyMultilineAndTrayStaysPinned() {
        // Simulates reply bar (+52 pt), multiline draft (+88 pt), and expression tray (+290 pt).
        let contentHeight: CGFloat = 1_200
        var boundsHeight: CGFloat = 680
        var offsetY = TimelineViewportLayout.maxContentOffsetY(
            boundsHeight: boundsHeight,
            contentHeight: contentHeight,
            topInset: 0,
            bottomInset: bottomInset
        )

        for shrink in [CGFloat(52), 22, 22, 22, 22, 290] {
            let previousHeight = boundsHeight
            boundsHeight -= shrink
            let result = TimelineViewportLayout.adjustForLayout(
                current: .init(
                    boundsHeight: boundsHeight,
                    contentHeight: contentHeight,
                    topInset: 0,
                    bottomInset: bottomInset,
                    contentOffsetY: offsetY,
                    isEmpty: false
                ),
                previousBoundsHeight: previousHeight,
                referenceOffsetY: offsetY,
                widthChanged: false,
                isUserInteracting: false
            )
            #expect(result.shouldUpdateOffset)
            offsetY = result.contentOffsetY
            #expect(offsetY + boundsHeight == contentHeight + bottomInset)
        }
    }

    @Test func interactiveDragDoesNotRewriteOffset() {
        let result = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: 500,
                contentHeight: 1_500,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: 900,
                isEmpty: false
            ),
            previousBoundsHeight: 378,
            referenceOffsetY: 900,
            widthChanged: false,
            isUserInteracting: true
        )

        #expect(!result.shouldUpdateOffset)
        #expect(result.contentOffsetY == 900)
    }

    @Test func contentShrinkClampsStaleOffsetToPreventBottomGap() {
        // Content shrank from 500 to 300 while viewport stayed 680; offset must clamp to new -topInset.
        let result = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: 680,
                contentHeight: 300,
                topInset: 172,
                bottomInset: bottomInset,
                contentOffsetY: -172,
                isEmpty: false
            ),
            previousBoundsHeight: 680,
            referenceOffsetY: -172,
            widthChanged: false,
            isUserInteracting: false
        )

        #expect(result.topInset == 372)
        #expect(result.shouldUpdateOffset)
        #expect(result.contentOffsetY == -372)
    }

    @Test func isNearBottomRespectsBottomInset() {
        // Content + bottomInset slightly exceeds boundsHeight, scrolled to top (0).
        let nearAtBottom = TimelineViewportLayout.isNearBottom(
            boundsHeight: 500,
            contentHeight: 900,
            topInset: 0,
            bottomInset: bottomInset,
            contentOffsetY: 408,
            isEmpty: false
        )
        #expect(nearAtBottom)

        let farAway = TimelineViewportLayout.isNearBottom(
            boundsHeight: 500,
            contentHeight: 900,
            topInset: 0,
            bottomInset: bottomInset,
            contentOffsetY: 200,
            isEmpty: false
        )
        #expect(!farAway)

        // Short conversation with topInset is always considered near bottom.
        let shortChat = TimelineViewportLayout.isNearBottom(
            boundsHeight: 680,
            contentHeight: 200,
            topInset: 472,
            bottomInset: bottomInset,
            contentOffsetY: -472,
            isEmpty: false
        )
        #expect(shortChat)
    }

    // MARK: - MLS / Chat Initial & Reopen Bottom Pinning (Positive + Negative Controls)

    @Test func initialZeroBoundsAndTallSelfSizingContentKeepNewestBottomPostVisible() {
        // Simulates reopening an MLS group with cached rows when frame 0 runs before UIKit assigns
        // non-zero bounds, followed by tall media/video/reply cells expanding contentSize.height.
        var autoScroll = TimelineAutoScrollState()

        // Frame 0: snapshot applies while tableView.bounds is still zero.
        let pinStart = autoScroll.beginSnapshot(wasEmpty: true, isEmpty: false, isNearBottom: true)
        #expect(pinStart)
        let pinNow = autoScroll.completeSnapshot(
            shouldPinFromStart: pinStart,
            isUserInteracting: false,
            boundsReady: false,
            hasItems: true
        )
        #expect(!pinNow, "Cannot pin before non-zero bounds exist")
        #expect(autoScroll.needsInitialBottomPin, "Initial bottom pin must stay armed until bounds are ready")
        #expect(autoScroll.followsBottom)

        // First real viewDidLayoutSubviews with non-zero bounds triggers deferred bottom pin AND
        // adjustForLayout pins directly to maxContentOffsetY instead of leaving offset at 0.
        let deferredPin = autoScroll.consumeDeferredInitialPin(boundsReady: true, hasItems: true, isUserInteracting: false)
        #expect(deferredPin)
        #expect(!autoScroll.needsInitialBottomPin)

        let boundsHeight: CGFloat = 700
        let firstLayout = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: boundsHeight,
                contentHeight: 1_600,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: 0,
                isEmpty: false
            ),
            previousBoundsHeight: nil,
            previousContentHeight: nil,
            referenceOffsetY: nil,
            widthChanged: false,
            isUserInteracting: false,
            pinnedToBottom: autoScroll.followsBottom
        )
        #expect(firstLayout.shouldUpdateOffset)
        #expect(firstLayout.contentOffsetY == 908) // 1600 + 8 - 700

        // Tall media/video tile and reply bubbles self-size asynchronously (+320 pt) with unchanged boundsHeight.
        // Because the user has not scrolled away (followsBottom == true), layout follows the new bottom so seq=79 is never clipped.
        let selfSized = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: boundsHeight,
                contentHeight: 1_920,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: firstLayout.contentOffsetY,
                isEmpty: false
            ),
            previousBoundsHeight: boundsHeight,
            previousContentHeight: 1_600,
            referenceOffsetY: firstLayout.contentOffsetY,
            widthChanged: false,
            isUserInteracting: false,
            pinnedToBottom: autoScroll.followsBottom
        )
        #expect(selfSized.shouldUpdateOffset)
        #expect(selfSized.contentOffsetY == 1_228) // 1920 + 8 - 700
        #expect(selfSized.contentOffsetY + boundsHeight == 1_920 + bottomInset)
    }

    @Test func overlappingSnapshotsDuringMlsReopenStillPinNewestArrivalToBottom() {
        // Reproduces reopening a cached MLS group where update #1 (cached seq=78) starts before
        // update #2 (fresh seq=79 from refresh/history) supersedes it while contentOffsetY is still 0.
        var autoScroll = TimelineAutoScrollState()

        let pin1 = autoScroll.beginSnapshot(wasEmpty: true, isEmpty: false, isNearBottom: true)
        #expect(pin1)
        // Update #2 arrives before snapshot #1 completes: previous is non-empty and offset is still at top (isNearBottom == false).
        let pin2 = autoScroll.beginSnapshot(wasEmpty: false, isEmpty: false, isNearBottom: false)
        #expect(pin2, "Overlapping reopen snapshot must keep pinning while user has not scrolled away")

        let shouldPin = autoScroll.completeSnapshot(
            shouldPinFromStart: pin2,
            isUserInteracting: false,
            boundsReady: true,
            hasItems: true
        )
        #expect(shouldPin, "Superseded reopen must scroll cleanly to the newest message seq=79")
    }

    @Test func manualUserScrollUpPreservesPositionAcrossSelfSizingAndNewMessages() {
        // Negative control: once the user manually scrolls up, neither self-sizing content growth nor
        // incoming messages may yank them back to the bottom; scrolling back or tapping jump re-pins.
        var autoScroll = TimelineAutoScrollState()
        let initialPin = autoScroll.beginSnapshot(wasEmpty: true, isEmpty: false, isNearBottom: true)
        let completedInitial = autoScroll.completeSnapshot(shouldPinFromStart: initialPin, isUserInteracting: false, boundsReady: true, hasItems: true)
        #expect(completedInitial)

        // User scrolls up away from the bottom.
        autoScroll.userScrolled(isNearBottom: false)
        #expect(!autoScroll.followsBottom)
        #expect(!autoScroll.needsInitialBottomPin)

        // Tall media cell self-sizes while scrolled up: must NOT jump to bottom.
        let whileScrolledUp = TimelineViewportLayout.adjustForLayout(
            current: .init(
                boundsHeight: 700,
                contentHeight: 2_100,
                topInset: 0,
                bottomInset: bottomInset,
                contentOffsetY: 320,
                isEmpty: false
            ),
            previousBoundsHeight: 700,
            previousContentHeight: 1_800,
            referenceOffsetY: 320,
            widthChanged: false,
            isUserInteracting: false,
            pinnedToBottom: autoScroll.followsBottom
        )
        #expect(!whileScrolledUp.shouldUpdateOffset)
        #expect(whileScrolledUp.contentOffsetY == 320)

        // New post seq=80 arrives while user is scrolled up: snapshot must NOT pin to bottom.
        let pinOnArrival = autoScroll.beginSnapshot(wasEmpty: false, isEmpty: false, isNearBottom: false)
        #expect(!pinOnArrival)
        let completedArrival = autoScroll.completeSnapshot(shouldPinFromStart: pinOnArrival, isUserInteracting: false, boundsReady: true, hasItems: true)
        #expect(!completedArrival)

        // Active user drag/deceleration must never be overridden even if followsBottom were true.
        autoScroll.userScrolled(isNearBottom: true)
        let pinWhileDragging = autoScroll.beginSnapshot(wasEmpty: false, isEmpty: false, isNearBottom: true)
        let completedWhileDragging = autoScroll.completeSnapshot(shouldPinFromStart: pinWhileDragging, isUserInteracting: true, boundsReady: true, hasItems: true)
        #expect(!completedWhileDragging)

        // Jumping to an undecryptable placeholder row unpins from bottom.
        autoScroll.didJumpToSpecificRow()
        #expect(!autoScroll.followsBottom)

        // Explicit scroll-to-bottom tap re-enables bottom pinning.
        let scrollNow = autoScroll.requestScrollToBottom(hasItems: true)
        #expect(scrollNow)
        #expect(autoScroll.followsBottom)
    }

    // MARK: - ComposerInputModeState (Keyboard <-> Expression Tray Coordination)

    @Test func switchingFromKeyboardToExpressionTrayWaitsForKeyboardHide() {
        var mode = ComposerInputModeState()
        mode.focusDidChange(true)
        mode.keyboardWillShow()

        // Tapping emoji while software keyboard is up must NOT open tray immediately (no double height).
        let effect = mode.toggleEmoji()
        #expect(effect == .dismissKeyboard(scheduleTrayFallback: true))
        #expect(!mode.expressionTrayOpen)
        #expect(mode.pendingExpressionTray)

        // Once keyboardWillHide arrives, tray opens cleanly in the same frame.
        mode.keyboardWillHide()
        #expect(mode.expressionTrayOpen)
        #expect(!mode.pendingExpressionTray)
        #expect(!mode.keyboardVisible)
    }

    @Test func switchingFromExpressionTrayToKeyboardKeepsTrayUntilFocusArrives() {
        var mode = ComposerInputModeState()
        #expect(mode.toggleEmoji() == .none)
        #expect(mode.expressionTrayOpen)

        // Tapping keyboard icon requests focus first so composer doesn't drop to bottom and bounce.
        #expect(mode.toggleEmoji() == .focusKeyboard)
        #expect(mode.expressionTrayOpen)

        // Focus / keyboardWillShow closes the tray cleanly.
        mode.focusDidChange(true)
        #expect(!mode.expressionTrayOpen)
        #expect(mode.keyboardFocused)
    }

    @Test func hardwareKeyboardModeOpensTrayImmediatelyWithoutHanging() {
        var mode = ComposerInputModeState()
        // Focus is active (hardware keyboard), but software keyboard never appeared.
        mode.focusDidChange(true)
        #expect(!mode.keyboardVisible)

        let effect = mode.toggleEmoji()
        #expect(effect == .dismissKeyboard(scheduleTrayFallback: false))
        #expect(mode.expressionTrayOpen)
        #expect(!mode.pendingExpressionTray)
    }

    @Test func trayFallbackOpensTrayIfKeyboardHideNeverArrives() {
        var mode = ComposerInputModeState()
        mode.focusDidChange(true)
        mode.keyboardWillShow()
        _ = mode.toggleEmoji()
        #expect(mode.pendingExpressionTray)

        mode.consumePendingTrayFallback()
        #expect(mode.expressionTrayOpen)
        #expect(!mode.pendingExpressionTray)
        #expect(!mode.keyboardVisible)
    }

    @Test func timelineScrollAndTapDismissTrayAndKeyboardCleanly() {
        var mode = ComposerInputModeState()
        _ = mode.toggleEmoji()
        #expect(mode.expressionTrayOpen)

        // Dragging timeline closes the expression tray.
        mode.dismissTrayOnly()
        #expect(!mode.expressionTrayOpen)

        // Tapping timeline dismisses keyboard when focused/visible.
        mode.focusDidChange(true)
        mode.keyboardWillShow()
        #expect(mode.dismissAll() == .dismissKeyboard(scheduleTrayFallback: false))
        #expect(!mode.expressionTrayOpen)
        #expect(!mode.pendingExpressionTray)

        // Tapping timeline when idle is a no-op.
        mode.focusDidChange(false)
        mode.keyboardWillHide()
        #expect(mode.dismissAll() == .none)
    }
}
