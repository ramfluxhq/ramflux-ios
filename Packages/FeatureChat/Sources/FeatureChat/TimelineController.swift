// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
#if os(iOS)
import UIKit
import SwiftUI
import AppData
import FeatureCards
import RFDesign

/// The chat timeline: a UIKit table keyed by stable row ids, anchored to the bottom.
///
/// - Short conversations sit at the bottom edge above the composer (top inset fills the gap).
/// - New rows keep the view pinned to the bottom when it was at the bottom; otherwise the first
///   visible row keeps its screen position, so prepending an older page never jumps.
/// - Measured row heights are cached per id, width and text size and used as estimates, which
///   keeps prepends and self-sizing stable.
/// - Reaching the top asks for the next older page; displaying an incoming row reports it so the
///   view model can mark the conversation read.
@MainActor public final class TimelineController: UITableViewController, UIGestureRecognizerDelegate {
    public var onAction: (ChatAction) -> Void = { _ in }
    public var onScrolledAwayChanged: ((Bool) -> Void)?
    public var onBeginUserScroll: (() -> Void)?
    public var onDismissInput: (() -> Void)?
    public var cardImageProvider: CardImageProvider = .unavailable
    private var theme: RFTheme = .light
    private var locale: Locale = .current
    private var isGroup = false
    private var olderAvailable = false
    private var entries: [String: TimelineItem] = [:]
    private var previous: [TimelineItem] = []
    private var source: UITableViewDiffableDataSource<Int, String>?
    private var revision: UInt64 = 0
    private var heights: [String: CGFloat] = [:]
    private var heightContext: String = ""
    private var requestedOlderAt: Int?
    private var isScrolledAway = false
    private var scrollToBottomSerial = 0
    private var autoScroll = TimelineAutoScrollState()
    private var lastViewportHeight: CGFloat?
    private var lastViewportWidth: CGFloat?
    private var lastContentHeight: CGFloat?
    private var lastObservedOffsetY: CGFloat?
    private var adjustingLayout = false
    var presentationRevision: UInt64 { revision }
    public override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 80
        tableView.keyboardDismissMode = .interactive
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: TimelineViewportLayout.bottomContentInset, right: 0)
        tableView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: TimelineViewportLayout.bottomContentInset, right: 0)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTimelineTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tableView.addGestureRecognizer(tap)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        source = UITableViewDiffableDataSource(tableView: tableView) { [weak self] table, path, id in
            let cell = table.dequeueReusableCell(withIdentifier: "row", for: path)
            cell.backgroundColor = .clear; cell.selectionStyle = .none
            if let self, let item = self.entries[id] {
                let isGroup = self.isGroup, theme = self.theme, locale = self.locale, cardImageProvider = self.cardImageProvider
                cell.contentConfiguration = UIHostingConfiguration { [weak self] in
                    TimelineRow(item: item, isGroup: isGroup, onAction: { action in self?.onAction(action) })
                        .environment(\.rfTheme, theme)
                        .environment(\.locale, locale)
                        .environment(\.cardImageProvider, cardImageProvider)
                }.margins(.all, 0)
            }
            return cell
        }
    }
    @objc private func handleTimelineTap() {
        onDismissInput?()
    }
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        return true
    }
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let boundsReady = tableView.bounds.height > 0 && tableView.bounds.width > 0
        if autoScroll.consumeDeferredInitialPin(boundsReady: boundsReady, hasItems: !previous.isEmpty, isUserInteracting: isUserInteracting), let source {
            pinToBottom(using: source)
            return
        }
        reconcileViewportLayout(forcePinToBottom: false)
    }
    private var isUserInteracting: Bool {
        tableView.isDragging || tableView.isTracking || tableView.isDecelerating
    }
    /// Scrolls to the newest bottom row and runs up to 3 bounded layout passes so tall self-sizing
    /// cells (media/video tiles, reply quotes) never leave the newest row clipped below the viewport.
    private func pinToBottom(using source: UITableViewDiffableDataSource<Int, String>) {
        guard tableView.bounds.height > 0, tableView.bounds.width > 0 else {
            autoScroll.needsInitialBottomPin = true
            return
        }
        guard let last = previous.last, let path = source.indexPath(for: last.id) else {
            reconcileViewportLayout(forcePinToBottom: true)
            return
        }
        for _ in 0..<3 {
            let beforeHeight = tableView.contentSize.height
            tableView.scrollToRow(at: path, at: .bottom, animated: false)
            tableView.layoutIfNeeded()
            reconcileViewportLayout(forcePinToBottom: true)
            let lastRect = tableView.rectForRow(at: path)
            let visibleBottom = tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
            let heightSettled = abs(tableView.contentSize.height - beforeHeight) <= 0.5
            if heightSettled && lastRect.maxY <= visibleBottom + 1.0 {
                break
            }
        }
    }
    /// Adjusts top inset (for short conversations) and vertical scroll offset whenever the
    /// timeline's viewport height or self-sizing content height changes (keyboard open/close,
    /// expression tray, multiline composer, reply bar, typing bar, MLS banners, or tall media/reply
    /// cells) so the composer never covers a message row and closing the keyboard never leaves a
    /// stale blank gap.
    private func reconcileViewportLayout(forcePinToBottom: Bool) {
        guard !adjustingLayout else { return }
        let boundsHeight = tableView.bounds.height
        let boundsWidth = tableView.bounds.width
        guard boundsHeight > 0, boundsWidth > 0 else { return }
        adjustingLayout = true
        defer { adjustingLayout = false }

        let widthChanged = lastViewportWidth.map { abs($0 - boundsWidth) > 0.5 } ?? false
        if widthChanged { heights.removeAll() }
        let userInteracting = isUserInteracting
        let current = TimelineViewportLayout.State(
            boundsHeight: boundsHeight,
            contentHeight: tableView.contentSize.height,
            topInset: tableView.contentInset.top,
            bottomInset: tableView.adjustedContentInset.bottom,
            contentOffsetY: tableView.contentOffset.y,
            isEmpty: previous.isEmpty
        )
        let result = TimelineViewportLayout.adjustForLayout(
            current: current,
            previousBoundsHeight: lastViewportHeight,
            previousContentHeight: lastContentHeight,
            referenceOffsetY: lastObservedOffsetY,
            widthChanged: widthChanged,
            isUserInteracting: userInteracting,
            forcePinToBottom: forcePinToBottom,
            pinnedToBottom: autoScroll.followsBottom
        )

        lastViewportHeight = boundsHeight
        lastViewportWidth = boundsWidth
        lastContentHeight = tableView.contentSize.height

        if abs(tableView.contentInset.top - result.topInset) > 0.5 {
            tableView.contentInset.top = result.topInset
        }
        if result.shouldUpdateOffset && abs(tableView.contentOffset.y - result.contentOffsetY) > 0.5 {
            tableView.contentOffset = CGPoint(x: tableView.contentOffset.x, y: result.contentOffsetY)
        }
        if !userInteracting {
            lastObservedOffsetY = tableView.contentOffset.y
        }
        reportScrolledAway()
    }
    public func update(_ messages: [MessageRecord], outbox: [OutboxEntry] = [], theme: RFTheme = .light, locale: Locale = .current, isGroup: Bool = false, unreadAnchorID: String? = nil, olderAvailable: Bool = false, loadingOlder: Bool = false, media: [String: MediaTransferState] = [:], revealed: Set<String> = [], cards: [String: CardMessageState] = [:], agentAuthors: Set<String> = [], service: [ServiceLine] = [], mls: [MlsTimelineEntry]? = nil) {
        let items = TimelineProjection.items(messages, outbox: outbox, calendar: .current, unreadAnchorID: unreadAnchorID, loadingOlder: loadingOlder, media: media, revealed: revealed, cards: cards, agentAuthors: agentAuthors, service: service, mls: mls, locale: locale)
        updatePullToRefresh(enabled: mls != nil)
        loadViewIfNeeded()
        self.olderAvailable = olderAvailable
        if !loadingOlder { requestedOlderAt = nil }
        guard previous != items || self.theme != theme || self.locale != locale || self.isGroup != isGroup, let source else { return }
        let presentationChanged = self.theme != theme || self.locale != locale || self.isGroup != isGroup
        self.theme = theme; self.locale = locale; self.isGroup = isGroup
        let wasEmpty = previous.isEmpty
        let currentlyNearBottom = TimelineViewportLayout.isNearBottom(
            boundsHeight: tableView.bounds.height,
            contentHeight: tableView.contentSize.height,
            topInset: tableView.contentInset.top,
            bottomInset: tableView.adjustedContentInset.bottom,
            contentOffsetY: tableView.contentOffset.y,
            isEmpty: wasEmpty,
            threshold: 60
        )
        let shouldPinFromStart = autoScroll.beginSnapshot(wasEmpty: wasEmpty, isEmpty: items.isEmpty, isNearBottom: currentlyNearBottom)
        let anchor = tableView.indexPathsForVisibleRows?.sorted().first { source.itemIdentifier(for: $0) != TimelineItem.history.id }
        let anchorID = anchor.flatMap { source.itemIdentifier(for: $0) }
        let anchorY = anchor.map { tableView.rectForRow(at: $0).minY - tableView.contentOffset.y }
        let old = entries
        entries = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        previous = items
        if presentationChanged { heights.removeAll() }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0]); snapshot.appendItems(items.map(\.id), toSection: 0)
        let changed = items.filter { old[$0.id] != nil && (presentationChanged || old[$0.id] != $0) }.map(\.id)
        for id in changed { heights[id] = nil }
        EventDiagnostics.note("timeline update items=\(items.count) reconfigured=\(changed.count)")
        snapshot.reconfigureItems(changed)
        revision &+= 1; let current = revision
        source.apply(snapshot, animatingDifferences: false) { [weak self] in
            guard let self, self.revision == current else { return }
            let boundsReady = self.tableView.bounds.height > 0 && self.tableView.bounds.width > 0
            let shouldPin = self.autoScroll.completeSnapshot(
                shouldPinFromStart: shouldPinFromStart,
                isUserInteracting: self.isUserInteracting,
                boundsReady: boundsReady,
                hasItems: !items.isEmpty
            )
            self.tableView.layoutIfNeeded()
            if shouldPin {
                self.pinToBottom(using: source)
            } else if !self.autoScroll.needsInitialBottomPin, let anchorID, let path = source.indexPath(for: anchorID), let anchorY {
                self.reconcileViewportLayout(forcePinToBottom: false)
                self.tableView.contentOffset.y = self.tableView.rectForRow(at: path).minY - anchorY
                self.lastObservedOffsetY = self.tableView.contentOffset.y
                self.reportScrolledAway()
            } else {
                self.reconcileViewportLayout(forcePinToBottom: false)
            }
        }
    }
    private var scrolledSerial = 0
    /// Scrolls to a row once per serial (a request from the UI, never from an event).
    func scroll(toSerial serial: Int, id: String) {
        guard serial > scrolledSerial else { return }
        scrolledSerial = serial
        guard let source, let path = source.indexPath(for: id) else { return }
        autoScroll.didJumpToSpecificRow()
        tableView.scrollToRow(at: path, at: .middle, animated: true)
    }
    /// Smoothly scrolls to the newest timeline row once per serial.
    func scrollToBottom(serial: Int) {
        guard serial > scrollToBottomSerial else { return }
        scrollToBottomSerial = serial
        guard autoScroll.requestScrollToBottom(hasItems: !previous.isEmpty) else { return }
        guard let source, let last = previous.last, let path = source.indexPath(for: last.id) else { return }
        tableView.scrollToRow(at: path, at: .bottom, animated: true)
        if isScrolledAway {
            isScrolledAway = false
            let callback = onScrolledAwayChanged
            Task { @MainActor in callback?(false) }
        }
    }
    private var isNearBottom: Bool {
        TimelineViewportLayout.isNearBottom(
            boundsHeight: tableView.bounds.height,
            contentHeight: tableView.contentSize.height,
            topInset: tableView.contentInset.top,
            bottomInset: tableView.adjustedContentInset.bottom,
            contentOffsetY: tableView.contentOffset.y,
            isEmpty: previous.isEmpty
        )
    }
    private var isNearBottomForPinning: Bool {
        TimelineViewportLayout.isNearBottom(
            boundsHeight: tableView.bounds.height,
            contentHeight: tableView.contentSize.height,
            topInset: tableView.contentInset.top,
            bottomInset: tableView.adjustedContentInset.bottom,
            contentOffsetY: tableView.contentOffset.y,
            isEmpty: previous.isEmpty,
            threshold: TimelineViewportLayout.bottomPinTolerance
        )
    }
    private func reportScrolledAway() {
        let away = !isNearBottom
        guard away != isScrolledAway else { return }
        isScrolledAway = away
        let callback = onScrolledAwayChanged
        Task { @MainActor in callback?(away) }
    }
    public override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onBeginUserScroll?()
    }
    public override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking else { return }
        lastObservedOffsetY = scrollView.contentOffset.y
        autoScroll.userScrolled(isNearBottom: isNearBottomForPinning)
        reportScrolledAway()
    }
    public override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            lastObservedOffsetY = scrollView.contentOffset.y
            autoScroll.userScrolled(isNearBottom: isNearBottomForPinning)
            reconcileViewportLayout(forcePinToBottom: false)
        }
    }
    public override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        lastObservedOffsetY = scrollView.contentOffset.y
        autoScroll.userScrolled(isNearBottom: isNearBottomForPinning)
        reconcileViewportLayout(forcePinToBottom: false)
    }
    public override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        lastObservedOffsetY = scrollView.contentOffset.y
        if autoScroll.followsBottom, let source {
            pinToBottom(using: source)
        } else {
            reportScrolledAway()
        }
    }
    public override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        lastObservedOffsetY = scrollView.contentOffset.y
        autoScroll.userScrolled(isNearBottom: isNearBottomForPinning)
        reportScrolledAway()
    }
    /// A group timeline can be pulled to refresh (`group.refresh` through the session's coalescing).
    private func updatePullToRefresh(enabled: Bool) {
        if enabled, refreshControl == nil {
            let control = UIRefreshControl()
            control.addAction(UIAction { [weak self, weak control] _ in self?.onAction(.refresh); control?.endRefreshing() }, for: .valueChanged)
            refreshControl = control
        } else if !enabled, refreshControl != nil { refreshControl = nil }
    }
    private var context: String { "\(Int(tableView.bounds.width))|\(traitCollection.preferredContentSizeCategory.rawValue)" }
    public override func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        if heightContext != context { heights.removeAll(); heightContext = context }
        guard let id = source?.itemIdentifier(for: indexPath) else { return 80 }
        return heights[id] ?? 80
    }
    public override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard let id = source?.itemIdentifier(for: indexPath) else { return }
        if heightContext != context { heights.removeAll(); heightContext = context }
        heights[id] = cell.bounds.height
        if case .message(let record, _)? = entries[id], record.isOwn != true { onAction(.displayed(record.id)) }
        if olderAvailable, indexPath.row < 8, requestedOlderAt == nil, !previous.isEmpty {
            requestedOlderAt = indexPath.row
            onAction(.loadOlder)
        }
    }
}
#endif
