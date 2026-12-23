// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import AppData
import RFDesign
import RFLocalization
import RFMedia
import AVFoundation
import AVKit
import Observation
import Synchronization
#if os(iOS)
import PhotosUI
import QuickLook
import UIKit
#endif

/// One attachment in the timeline: an image box sized only from data in the message (so the row
/// never changes height when the download completes), or the Kit file card with its state.
struct MediaAttachmentView: View {
    let attachment: AttachmentRecord
    let state: MediaTransferState
    let revealed: Bool
    let isOwn: Bool
    let time: String?
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        if attachment.kind != .file {
            imageBox
        } else {
            fileCard
        }
    }
    /// The file card with its state: a download glyph and the size before the download, a spinner
    /// and a visible Cancel while it downloads, a "file with a check" glyph and Open once it is on the
    /// phone, and Retry after a failure. The whole card opens, downloads or retries on tap; the
    /// buttons repeat that for people who look for a control.
    private var fileCard: some View {
        KitBubble("", kind: .file, time: time, fileName: attachment.name, fileMeta: ChatMediaText.fileMeta(attachment, state: state, locale: locale), fileIcon: Self.fileGlyph(state),
                  fileLeading: state == .downloading ? AnyView(ProgressView().controlSize(.small)) : nil, fileActions: fileActions, tag: attachment.id)
            .contentShape(Rectangle())
            .onTapGesture { onAction(.mediaTapped(attachment.id)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(ChatMediaText.accessibility(attachment, state: state, locale: locale)))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onAction(.mediaTapped(attachment.id)) }
            .accessibilityActions {
                if state == .downloading { Button(FeatureChatStrings.text("chat.media.cancelDownload", locale: locale)) { onAction(.cancelMedia(attachment.id)) } }
            }
    }
    /// The glyph of the file tile: download before the transfer, retry after a failure, a checked
    /// file once it is on the phone, the plain file otherwise.
    static func fileGlyph(_ state: MediaTransferState) -> String {
        switch state {
        case .idle: "download"
        case .failed: "refresh-cw"
        case .ready: "file-check"
        default: "file-text"
        }
    }
    /// The label and action of the file card's visible button for a state, nil when there is none.
    static func fileAction(_ state: MediaTransferState) -> (labelKey: String, cancels: Bool)? {
        switch state {
        case .idle, .blockedByPolicy: ("chat.media.download", false)
        case .downloading: ("chat.outbox.cancel", true)
        case .failed(_, let retryable): retryable ? ("chat.outbox.retry", false) : nil
        case .ready: ("chat.media.openFile", false)
        case .expired, .removed, .notAvailable: nil
        }
    }
    private var fileActions: AnyView? {
        guard let action = Self.fileAction(state) else { return nil }
        return AnyView(
            Button(FeatureChatStrings.text(action.labelKey, locale: locale)) { onAction(action.cancels ? .cancelMedia(attachment.id) : .mediaTapped(attachment.id)) }
                .rfFont(.caption).foregroundStyle(theme.primary).buttonStyle(.plain)
                .padding(.vertical, theme.gap / 2)
                .accessibilityIdentifier("file-action-" + attachment.id)
        )
    }
    private var imageBox: some View {
        MediaTile(attachment: attachment, state: state, revealed: revealed, compact: false, onAction: onAction)
            .aspectRatio(attachment.aspectRatio ?? 4.0 / 3.0, contentMode: .fit)
            .frame(maxWidth: ChatMediaText.boxWidth)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius_bubble))
    }
}

/// One visual attachment filling the space its parent gives it (a single bubble box or an album
/// cell), with its transfer state on top. Compact tiles show state as an icon only; the full
/// sentence is in the accessibility label.
struct MediaTile: View {
    let attachment: AttachmentRecord
    let state: MediaTransferState
    let revealed: Bool
    let compact: Bool
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    var body: some View {
        Color.clear
            .overlay { content.background(theme.surface) }
            .overlay { status }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { onAction(.mediaTapped(attachment.id)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(ChatMediaText.accessibility(attachment, state: state, locale: locale)))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onAction(.mediaTapped(attachment.id)) }
            // The spinner's tap cancels a download; assistive technology reaches it as a named action.
            .accessibilityActions {
                if state == .downloading { Button(FeatureChatStrings.text("chat.media.cancelDownload", locale: locale)) { onAction(.cancelMedia(attachment.id)) } }
            }
    }
    @ViewBuilder private var content: some View {
        if case .ready(let url) = state {
            switch attachment.kind {
            case .video: VideoPoster(file: url, declared: attachment.duration, mime: attachment.mime, fileName: attachment.name)
            case .animated: TimelineAnimation(id: attachment.id, file: url)
            default: PipelineImage(source: .file(url), maxPixel: compact ? ChatMediaText.bubblePixels / 2 : ChatMediaText.bubblePixels)
            }
        } else if let thumbnail = attachment.thumbnail, state != .blockedByPolicy || revealed, state != .removed {
            PipelineImage(source: .data(thumbnail.data, attachment.id), maxPixel: ChatMediaText.bubblePixels).blur(radius: 6)
        } else {
            theme.surface
        }
    }
    @ViewBuilder private var status: some View {
        // Before the download a video shows the duration the sender declared (bottom trailing).
        if attachment.kind == .video, !compact, let duration = attachment.duration, !state.isReady, state != .blockedByPolicy || revealed, state != .removed {
            DurationChip(seconds: duration).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        switch state {
        case .ready: if attachment.kind == .video { KitIcon(name: "play", size: KitMetrics.iconInfo, tint: theme.text).padding(theme.gap).background(theme.overlay, in: Circle()) }
        case .downloading:
            // Indeterminate: the SDK reports no download bytes, so no percentage is shown.
            ProgressView().padding(theme.gap).background(theme.scrim, in: Circle())
                .onTapGesture { onAction(.cancelMedia(attachment.id)) }
        case .idle, .failed:
            if compact {
                KitIcon(name: state == .idle ? "download" : "refresh-cw", size: KitMetrics.iconInfo, tint: theme.text).padding(theme.gap / 2).background(theme.overlay, in: Circle())
            } else {
                VStack(spacing: theme.gap / 2) {
                    KitIcon(name: state == .idle ? "download" : "refresh-cw", size: KitMetrics.iconInfo, tint: theme.text)
                    Text(ChatMediaText.stateLine(attachment, state: state, locale: locale)).rfFont(.caption).multilineTextAlignment(.center)
                }.padding(theme.gap).background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
            }
        case .blockedByPolicy:
            if compact {
                KitIcon(name: "eye", size: KitMetrics.iconInfo, tint: theme.text).padding(theme.gap / 2).background(theme.overlay, in: Circle())
            } else {
                VStack(spacing: theme.gap / 2) {
                    Text(FeatureChatStrings.text("chat.media.untrusted", locale: locale)).rfFont(.caption).multilineTextAlignment(.center)
                    HStack(spacing: theme.gap) {
                        if attachment.thumbnail != nil && !revealed { Button(FeatureChatStrings.text("chat.media.show", locale: locale)) { onAction(.revealMedia(attachment.id)) } }
                        Button(FeatureChatStrings.text("chat.media.download", locale: locale)) { onAction(.mediaTapped(attachment.id)) }
                    }.rfFont(.caption)
                }.padding(theme.gap).background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
            }
        case .expired, .removed, .notAvailable:
            if compact {
                KitIcon(name: "ban", size: KitMetrics.iconInfo, tint: theme.secondary).padding(theme.gap / 2).background(theme.overlay, in: Circle())
            } else {
                Text(ChatMediaText.stateLine(attachment, state: state, locale: locale)).rfFont(.caption).multilineTextAlignment(.center)
                    .padding(theme.gap).background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
            }
        }
    }
}

/// A received animated image in the timeline: plays only with an autoplay slot (visible rows,
/// at most two) and when the policy allows it; otherwise the first frame with a play badge.
struct TimelineAnimation: View {
    let id: String
    let file: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rfTheme) private var theme
    @State private var playing = false
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if playing { AnimatedFrames(file: file).scaledToFill() } else { PipelineImage(source: .file(file), maxPixel: ChatMediaText.bubblePixels) }
            if !playing { KitIcon(name: "play", size: KitMetrics.iconInfo, tint: theme.text).padding(theme.gap / 2).background(theme.overlay, in: Circle()).padding(theme.gap / 2) }
        }
        .task(id: TaskKey(file: file, reduceMotion: reduceMotion)) {
            let motion = reduceMotion, constrained = ChatNetwork.shared.current == .constrained
            let allowed = await Task.detached { AutoplaySlots.allowed(file: file, reduceMotion: motion, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, constrained: constrained) }.value
            guard !Task.isCancelled else { return }
            playing = allowed && AutoplaySlots.timeline.acquire(id)
        }
        .onDisappear { playing = false; AutoplaySlots.timeline.release(id) }
    }
    private struct TaskKey: Equatable { let file: URL; let reduceMotion: Bool }
}

/// Chromeless transparent sticker tile (`STICKER-MEDIA-SPEC-01` §§3–4): 160 × 160 pt, `.scaledToFit()`,
/// transparent background with no bubble box or corner clip, while preserving `MediaPolicy` untrusted-sender
/// safety gates and transfer controls.
struct StickerAttachmentView: View {
    static let displaySide: CGFloat = 160
    static let decodePixels = 512

    let attachment: AttachmentRecord
    let state: MediaTransferState
    let revealed: Bool
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme

    var body: some View {
        ZStack {
            content
            statusOverlay
        }
        .frame(width: Self.displaySide, height: Self.displaySide)
        .contentShape(Rectangle())
        .onTapGesture { onAction(.mediaTapped(attachment.id)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(ChatMediaText.stickerAccessibility(attachment, state: state, locale: locale)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onAction(.mediaTapped(attachment.id)) }
        .accessibilityActions {
            if state == .downloading {
                Button(FeatureChatStrings.text("chat.media.cancelDownload", locale: locale)) { onAction(.cancelMedia(attachment.id)) }
            }
        }
        .accessibilityIdentifier("sticker-attachment-" + attachment.id)
    }

    @ViewBuilder private var content: some View {
        if case .ready(let url) = state {
            PipelineImage(source: .file(url), maxPixel: Self.decodePixels, contentMode: .fit)
                .frame(width: Self.displaySide, height: Self.displaySide)
        } else if let thumbnail = attachment.thumbnail, state != .blockedByPolicy || revealed, state != .removed {
            PipelineImage(source: .data(thumbnail.data, attachment.id), maxPixel: Self.decodePixels, contentMode: .fit)
                .frame(width: Self.displaySide, height: Self.displaySide)
        } else {
            Color.clear
        }
    }

    @ViewBuilder private var statusOverlay: some View {
        switch state {
        case .ready:
            EmptyView()
        case .downloading:
            ProgressView()
                .padding(theme.gap)
                .background(theme.overlay, in: Circle())
                .onTapGesture { onAction(.cancelMedia(attachment.id)) }
        case .idle, .failed:
            if attachment.thumbnail == nil {
                VStack(spacing: theme.gap / 2) {
                    KitIcon(name: state == .idle ? "download" : "refresh-cw", size: KitMetrics.iconInfo, tint: theme.text)
                    Text(ChatMediaText.stateLine(attachment, state: state, locale: locale))
                        .rfFont(.caption)
                        .multilineTextAlignment(.center)
                }
                .padding(theme.gap)
                .background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
            } else if case .failed = state {
                KitIcon(name: "refresh-cw", size: KitMetrics.iconInfo, tint: theme.text)
                    .padding(theme.gap / 2)
                    .background(theme.overlay, in: Circle())
            }
        case .blockedByPolicy:
            VStack(spacing: theme.gap / 2) {
                Text(FeatureChatStrings.text("chat.media.untrusted", locale: locale))
                    .rfFont(.caption)
                    .multilineTextAlignment(.center)
                HStack(spacing: theme.gap) {
                    if attachment.thumbnail != nil && !revealed {
                        Button(FeatureChatStrings.text("chat.media.show", locale: locale)) { onAction(.revealMedia(attachment.id)) }
                    }
                    Button(FeatureChatStrings.text("chat.media.download", locale: locale)) { onAction(.mediaTapped(attachment.id)) }
                }
                .rfFont(.caption)
            }
            .padding(theme.gap)
            .background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
        case .expired, .removed, .notAvailable:
            Text(ChatMediaText.stateLine(attachment, state: state, locale: locale))
                .rfFont(.caption)
                .multilineTextAlignment(.center)
                .padding(theme.gap)
                .background(theme.overlay, in: RoundedRectangle(cornerRadius: theme.radius_md))
        }
    }
}

/// An image decoded by the shared pipeline: downsampled off the main thread, cancelled when the
/// view goes away.
struct PipelineImage: View {
    enum Source: Equatable { case file(URL), data(Data, String) }
    let source: Source
    let maxPixel: Int
    var contentMode: ContentMode = .fill
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode) } else { Color.clear }
        }
        .task(id: source) {
            switch source {
            case .file(let url): image = await ImagePipeline.shared.image(file: url, maxPixel: maxPixel)
            case .data(let data, let id): image = await ImagePipeline.shared.image(data: data, id: id, maxPixel: maxPixel)
            }
        }
    }
}

/// Thread-safe lease owning a temporary video playback link/file so it is always deleted on teardown or deallocation.
final class VideoPlaybackLease: Sendable {
    private let file = Mutex<VideoPlaybackFile?>(nil)
    func replace(with playback: VideoPlaybackFile?) {
        let previous = file.withLock { current -> VideoPlaybackFile? in
            let old = current
            current = playback
            return old
        }
        previous?.cleanup()
    }
    func release() { replace(with: nil) }
    deinit { release() }
}

/// Manages one video playback lifecycle inside `MediaViewer`: materializes an extension-bearing local
/// playback file for `AVPlayer`, activates `.playback` audio session on iOS, auto-plays when ready,
/// tracks loading/ready/failed status so failures never render a silent black screen, and cleans up
/// temporary playback links on dismiss/teardown.
@Observable @MainActor final class VideoViewerSession {
    enum Phase: Equatable { case idle, loading, ready, failed }
    private(set) var player: AVPlayer?
    private(set) var phase: Phase = .idle
    @ObservationIgnored private let lease = VideoPlaybackLease()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var audioActivated = false

    func load(file: URL, mime: String?, fileName: String?) {
        teardown()
        generation &+= 1
        let current = generation
        phase = .loading
        loadTask = Task { [weak self] in
            let prepared: VideoPlaybackFile? = await Task.detached(priority: .userInitiated) {
                try? VideoPlaybackFile.prepare(source: file, declaredMime: mime, declaredFileName: fileName)
            }.value
            guard let self, self.generation == current, !Task.isCancelled else {
                prepared?.cleanup()
                return
            }
            guard let prepared else {
                self.phase = .failed
                return
            }
            self.lease.replace(with: prepared)
            self.activateAudioSession()
            let item = AVPlayerItem(url: prepared.url)
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            self.player = player
            self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
                let status = observed.status
                Task { @MainActor [weak self] in
                    self?.handleItemStatus(status, generation: current)
                }
            }
            self.failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handlePlaybackFailure(generation: current)
                }
            }
            player.play()
        }
    }

    func teardown() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
            self.failureObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        lease.release()
        deactivateAudioSession()
        phase = .idle
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status, generation: UInt64) {
        guard self.generation == generation else { return }
        switch status {
        case .unknown:
            phase = .loading
        case .readyToPlay:
            phase = .ready
            player?.play()
        case .failed:
            phase = .failed
            player?.pause()
        @unknown default:
            phase = .loading
        }
    }

    private func handlePlaybackFailure(generation: UInt64) {
        guard self.generation == generation else { return }
        phase = .failed
        player?.pause()
    }

    private func activateAudioSession() {
        #if os(iOS)
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback, options: [])
            try audio.setActive(true)
            audioActivated = true
        } catch {
            audioActivated = false
        }
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        guard audioActivated else { return }
        audioActivated = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }
}

/// Full-screen viewer: pinch and double-tap zoom, drag down to dismiss, close, share and save.
struct MediaViewer: View {
    let preview: MediaPreview
    let saved: Bool?
    /// The temporary share copy while the share sheet is open over the viewer.
    let shareFile: URL?
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var drag: CGSize = .zero
    /// One player session per viewer; playback stops and temp link cleans up on dismiss.
    @State private var videoSession = VideoViewerSession()
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch preview.kind {
            case .video:
                VStack(spacing: 0) {
                    topChrome
                    videoStage
                    if let saved {
                        savedBanner(saved)
                    }
                }
            default:
                zoomable
                chrome
            }
        }
        .task(id: preview.file) {
            if preview.kind == .video {
                videoSession.load(file: preview.file, mime: preview.mime, fileName: preview.fileName)
            } else {
                videoSession.teardown()
            }
        }
        .onDisappear { videoSession.teardown() }
        .sheet(isPresented: Binding(get: { shareFile != nil }, set: { if !$0 { onAction(.shareFinished) } })) {
            if let shareFile { ShareSheet(file: shareFile) { onAction(.shareFinished) }.ignoresSafeArea() }
        }
    }

    private var videoStage: some View {
        ZStack {
            if videoSession.phase == .failed {
                VStack(spacing: theme.gap) {
                    KitIcon(name: "circle-alert", size: 36, tint: .white)
                        .accessibilityHidden(true)
                    Text(FeatureChatStrings.text("chat.media.videoPlaybackFailed", locale: locale))
                        .rfFont(.body, weight: .medium)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("media-viewer-video-error")
                    Button { onAction(.shareMedia(preview.attachmentID)) } label: {
                        HStack(spacing: theme.gap / 2) {
                            Image(systemName: "square.and.arrow.up")
                            Text(FeatureChatStrings.text("chat.media.share", locale: locale))
                        }
                        .rfFont(.body, weight: .semibold)
                        .foregroundStyle(.black)
                        .padding(.horizontal, KitMetrics.buttonPadH)
                        .frame(minHeight: KitMetrics.buttonCompact)
                        .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("media-viewer-video-share-fallback")
                }
                .padding(KitMetrics.gutter)
            } else {
                VideoPlayer(player: videoSession.player)
                    .accessibilityLabel(Text(FeatureChatStrings.text("chat.media.video", locale: locale)))
                if videoSession.phase == .loading || videoSession.player == nil {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.large)
                        .padding(theme.gap)
                        .background(Color.black.opacity(0.45), in: Circle())
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("media-viewer-video-loading")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: max(0, drag.height))
        .simultaneousGesture(
            DragGesture(minimumDistance: 16).onChanged { value in
                if value.translation.height > 16, value.translation.height > abs(value.translation.width) * 1.5 {
                    drag = CGSize(width: 0, height: value.translation.height)
                }
            }.onEnded { value in
                let shouldDismiss = value.translation.height > 120 || value.predictedEndTranslation.height > 200
                if value.translation.height > abs(value.translation.width) * 1.2, shouldDismiss {
                    onAction(.closePreview)
                } else {
                    withAnimation(reduceMotion ? nil : .default) { drag = .zero }
                }
            }
        )
    }

    @ViewBuilder private var zoomable: some View {
        Group {
            if preview.kind == .animated, AnimatedImage.shouldAnimate(file: preview.file, reduceMotion: reduceMotion, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) {
                AnimatedFrames(file: preview.file)
            } else {
                PipelineImage(source: .file(preview.file), maxPixel: ChatMediaText.viewerPixels)
            }
        }
                .scaledToFit()
                .scaleEffect(scale)
                .offset(y: drag.height)
                .gesture(MagnifyGesture().onChanged { scale = max(1, min(5, settled * $0.magnification)) }.onEnded { _ in settled = scale })
                .simultaneousGesture(DragGesture().onChanged { if scale <= 1 { drag = $0.translation } }.onEnded { value in
                    if scale <= 1, value.translation.height > 120 { onAction(.closePreview) } else { withAnimation(reduceMotion ? nil : .default) { drag = .zero } }
                })
                .onTapGesture(count: 2) { withAnimation(reduceMotion ? nil : .default) { scale = scale > 1 ? 1 : 2.5; settled = scale } }
                .accessibilityLabel(Text(FeatureChatStrings.text("chat.media.photo", locale: locale)))
    }
    private var topChrome: some View {
        HStack(spacing: theme.gap) {
            Button(FeatureChatStrings.text("chat.details.close", locale: locale)) { onAction(.closePreview) }
                .frame(minHeight: KitMetrics.hit)
                .accessibilityIdentifier("media-viewer-close")
            Spacer()
            Button { onAction(.shareMedia(preview.attachmentID)) } label: {
                Label(FeatureChatStrings.text("chat.media.share", locale: locale), systemImage: "square.and.arrow.up")
                    .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
            }
            .accessibilityIdentifier("media-viewer-share")
            Button { onAction(.saveToPhotos(preview.attachmentID)) } label: {
                Label(FeatureChatStrings.text("chat.media.save", locale: locale), systemImage: "square.and.arrow.down")
                    .frame(minWidth: KitMetrics.hit, minHeight: KitMetrics.hit)
            }
            .accessibilityIdentifier("media-viewer-save")
        }
        .labelStyle(.iconOnly).foregroundStyle(.white).padding(.horizontal, KitMetrics.gutter).padding(.vertical, theme.gap / 2)
    }
    private func savedBanner(_ saved: Bool) -> some View {
        Text(FeatureChatStrings.text(saved ? "chat.media.saved" : "chat.media.saveFailed", locale: locale))
            .rfFont(.caption).foregroundStyle(.white).padding(KitMetrics.gutter)
    }
    private var chrome: some View {
            VStack {
                topChrome
                Spacer()
                if let saved {
                    savedBanner(saved)
                }
            }
    }
}

/// A downloaded video's first frame, derived on this device, with its duration: the one the
/// sender declared when the message carries it, else the stored file's.
struct VideoPoster: View {
    let file: URL
    var declared: Double?
    var mime: String? = nil
    var fileName: String? = nil
    @Environment(\.rfTheme) private var theme
    @State private var poster: (image: CGImage, duration: Double)?
    var body: some View {
        theme.surface
            .overlay {
                if let poster {
                    Image(decorative: poster.image, scale: 1).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if let duration = declared ?? poster?.duration { DurationChip(seconds: duration) }
            }
            .task(id: file) { poster = await VideoMedia.poster(file: file, maxPixel: ChatMediaText.bubblePixels, declaredMime: mime, declaredFileName: fileName) }
    }
}

/// A video duration on a poster. Media time is not text: Western digits, left to right, in every
/// language.
struct DurationChip: View {
    let seconds: Double
    @Environment(\.rfTheme) private var theme
    var body: some View {
        Text(Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
            .environment(\.locale, Locale(identifier: "en_US_POSIX")).environment(\.layoutDirection, .leftToRight)
            .rfFont(.caption).padding(.horizontal, theme.gap / 2).background(theme.overlay, in: Capsule()).padding(theme.gap / 2)
            .accessibilityHidden(true)
    }
}

/// Plays an animated image's frames with ImageIO's own timing; stops when the view goes away.
struct AnimatedFrames: View {
    let file: URL
    @State private var frame: CGImage?
    var body: some View {
        Group { if let frame { Image(decorative: frame, scale: 1).resizable() } else { Color.clear } }
            .task(id: file) {
                let frames = AsyncStream<CGImage> { continuation in
                    let stop = AnimationStop()
                    continuation.onTermination = { _ in stop.flag.withLock { $0 = true } }
                    CGAnimateImageAtURLWithBlock(file as CFURL, nil) { _, image, halt in
                        continuation.yield(image)
                        if stop.flag.withLock({ $0 }) { halt.pointee = true; continuation.finish() }
                    }
                }
                for await image in frames { frame = image }
            }
    }
}
final class AnimationStop: Sendable { let flag = Mutex(false) }

/// The attachment sheet (MOB-B17 is not designed yet): the system photo picker (no library
/// permission), the system file picker and the camera (through the shared permission flow).
struct AttachSheet: View {
    let onAction: (ChatAction) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme
    @State private var importing = false
    #if os(iOS)
    @State private var selection: [PhotosPickerItem] = []
    #endif
    var body: some View {
        RFPage {
            VStack(alignment: .leading, spacing: theme.gap) {
                Text(FeatureChatStrings.text("chat.attach.title", locale: locale)).rfFont(.page)
                VStack(spacing: 0) {
                    #if os(iOS)
                    PhotosPicker(selection: $selection, maxSelectionCount: 16, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        KitRow(FeatureChatStrings.text("chat.attach.photos", locale: locale), icon: "images", trailing: .none)
                            .allowsHitTesting(false)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chat-attach-photos")
                    .onChange(of: selection) { _, items in
                        guard !items.isEmpty else { return }
                        Task { @MainActor in
                            var picked: [PickedMedia] = []
                            for item in items {
                                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                                    if let file = try? await item.loadTransferable(type: PickedMovie.self) { picked.append(PickedMedia(url: file.url, kind: .video, name: "")) }
                                } else if let file = try? await item.loadTransferable(type: PickedFile.self) { picked.append(PickedMedia(url: file.url, kind: .photo, name: "")) }
                            }
                            selection = []
                            onAction(.attachPicked(picked))
                        }
                    }
                    KitRow(FeatureChatStrings.text("chat.attach.camera", locale: locale), action: { onAction(.cameraRequested) }, icon: "camera", trailing: .none, tag: "chat-attach-camera")
                    #endif
                    KitRow(FeatureChatStrings.text("chat.attach.file", locale: locale), action: { importing = true }, icon: "paperclip", trailing: .none, tag: "chat-attach-file")
                }
                .background(theme.surface_white)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius_card))
                .overlay {
                    RoundedRectangle(cornerRadius: theme.radius_card)
                        .strokeBorder(theme.line, lineWidth: KitMetrics.hairline)
                }
                KitButton(FeatureChatStrings.text("chat.composer.cancel", locale: locale), action: { onAction(.closeAttach) }, kind: .secondary, tag: "chat-attach-cancel")
            }
            .padding(theme.gap)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            onAction(.attachPicked(urls.prefix(16).compactMap(PickedFile.copy)))
        }
    }
}

/// A picked item copied at once into the app's temporary directory: picker and security-scoped
/// URLs are not durable. The chat moves it into the protected outbox and deletes this copy.
struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedFile(url: target)
        }
    }
    static func copy(_ url: URL) -> PickedMedia? {
        PickedFile.copyFile(url)
    }
    private static func copyFile(_ url: URL) -> PickedMedia? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // Checked before the copy, so a file over the limit never fills the device.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) > ChatMediaLimits.fileBytes {
            return PickedMedia(url: target, kind: .file, name: url.lastPathComponent, tooLarge: true)
        }
        guard (try? FileManager.default.copyItem(at: url, to: target)) != nil else { try? FileManager.default.removeItem(at: target); return nil }
        return PickedMedia(url: target, kind: .file, name: url.lastPathComponent)
    }
}

/// A picked video, copied into the temporary directory preserving its extension so `AVURLAsset`
/// recognizes its container during transcoding.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension
            var target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            if !ext.isEmpty { target = target.appendingPathExtension(ext) }
            try FileManager.default.copyItem(at: received.file, to: target)
            return PickedMovie(url: target)
        }
    }
}

/// Manages a `MediaPreviewLease` for `QuickLookPreview` so extensionless `<sha256>-0` cache files
/// receive a validated safe extension before handoff to `QLPreviewController`, identical updates
/// reuse the live URL without deleting an open preview, and teardown cleans up the temporary link.
final class QuickLookPreparedItem {
    struct Key: Equatable {
        let file: URL
        let mime: String?
        let fileName: String?
    }
    private let lease = MediaPreviewLease()
    private var key: Key?
    private let previewRoot: URL?

    init(previewRoot: URL? = nil) {
        self.previewRoot = previewRoot
    }

    /// Returns a safe, readable URL for Quick Look, preparing or reusing the active lease as needed.
    func url(for file: URL, mime: String?, fileName: String?) -> URL {
        let nextKey = Key(file: file, mime: mime, fileName: fileName)
        if key == nextKey, let existing = lease.url, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        key = nextKey
        if let prepared = try? MediaPreviewFile.prepare(source: file, declaredMime: mime, declaredFileName: fileName, previewRoot: previewRoot) {
            lease.replace(with: prepared)
            return prepared.url
        }
        lease.release()
        return file
    }

    var currentTemporaryDirectory: URL? { lease.file?.temporaryDirectory }

    func release() {
        key = nil
        lease.release()
    }

    deinit { release() }
}

/// File/PDF preview sheet wrapping Quick Look beneath a persistent themed header with a Done/Close
/// button so the user is never trapped by Quick Look's internal scroll view or missing navigation bar.
struct QuickLookSheet: View {
    let file: URL
    let title: String
    let mime: String?
    let fileName: String?
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme

    init(file: URL, title: String? = nil, mime: String? = nil, fileName: String? = nil, onClose: @escaping () -> Void) {
        self.file = file
        self.mime = mime
        self.fileName = fileName ?? title
        self.title = Self.displayTitle(for: file, preferred: title)
        self.onClose = onClose
    }

    static func displayTitle(for file: URL, preferred: String? = nil) -> String {
        let candidate = preferred?.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = (candidate?.isEmpty == false) ? candidate! : file.lastPathComponent
        return RFUntrustedText.clean(raw)
    }

    var body: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(
                    title,
                    actionLabel: FeatureChatStrings.text("chat.details.close", locale: locale),
                    onAction: onClose,
                    tag: "quicklook-header"
                )
                .zIndex(1)
                #if os(iOS)
                QuickLookPreview(file: file, title: title, mime: mime, fileName: fileName)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .ignoresSafeArea(edges: .bottom)
                #else
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            }
        }
        .presentationBackground(theme.bg)
    }
}

#if os(iOS)
private final class QuickLookPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?
    init(url: URL, title: String?) {
        self.previewItemURL = url
        self.previewItemTitle = title
    }
}

/// Quick Look for a stored file, inside the app.
struct QuickLookPreview: UIViewControllerRepresentable {
    let file: URL
    var title: String? = nil
    var mime: String? = nil
    var fileName: String? = nil
    @Environment(\.rfTheme) private var theme
    func makeCoordinator() -> Source { Source(file: file, title: title, mime: mime, fileName: fileName) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.view.backgroundColor = UIColor(theme.bg)
        controller.view.clipsToBounds = true
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        controller.view.backgroundColor = UIColor(theme.bg)
        if context.coordinator.file != file || context.coordinator.title != title || context.coordinator.mime != mime || context.coordinator.fileName != fileName {
            context.coordinator.file = file
            context.coordinator.title = title
            context.coordinator.mime = mime
            context.coordinator.fileName = fileName
            controller.reloadData()
            controller.refreshCurrentPreviewItem()
        }
    }
    static func dismantleUIViewController(_ uiViewController: QLPreviewController, coordinator: Source) {
        uiViewController.dataSource = nil
        coordinator.release()
    }
    final class Source: NSObject, QLPreviewControllerDataSource {
        var file: URL
        var title: String?
        var mime: String?
        var fileName: String?
        private let prepared = QuickLookPreparedItem()
        init(file: URL, title: String? = nil, mime: String? = nil, fileName: String? = nil) {
            self.file = file
            self.title = title
            self.mime = mime
            self.fileName = fileName
        }
        func release() { prepared.release() }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            let resolvedURL = prepared.url(for: file, mime: mime, fileName: fileName)
            return QuickLookPreviewItem(url: resolvedURL, title: title)
        }
        deinit { release() }
    }
}

/// The system camera, shown only after the shared camera permission flow granted access.
struct CameraCapture: UIViewControllerRepresentable {
    let onAction: (ChatAction) -> Void
    func makeCoordinator() -> Delegate { Delegate(onAction: onAction) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) { picker.sourceType = .camera }
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Delegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onAction: (ChatAction) -> Void
        init(onAction: @escaping (ChatAction) -> Void) { self.onAction = onAction }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 1), (try? data.write(to: target)) != nil {
                onAction(.attachPicked([PickedMedia(url: target, kind: .photo, name: "")]))
            } else { onAction(.attachPicked([])) }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onAction(.permissionResolved(.camera, granted: false)) }
    }
}
#endif

extension MediaTransferState {
    var isReady: Bool { if case .ready = self { true } else { false } }
}

/// The other person's display name in a direct chat, for sentences that name them; nil in groups.
struct ChatPeerNameKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var chatPeerName: String? {
        get { self[ChatPeerNameKey.self] }
        set { self[ChatPeerNameKey.self] = newValue }
    }
}

/// Display text for media states, sizes and accessibility.
enum ChatMediaText {
    static let boxWidth: CGFloat = 240
    /// Side of a staged item tile in an unsent media row.
    static let tileSide: CGFloat = 64
    static let tilePixels = 192
    /// Minimum cell side in the album and send-preview grids.
    static let albumCell: CGFloat = 96
    static let bubblePixels = 720
    static let viewerPixels = 2_560
    /// A whole percentage, rounded down: 99.9 % reads 99 %.
    static func percent(_ fraction: Double, locale: Locale) -> String {
        (floor(min(1, max(0, fraction)) * 100) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
    static func size(_ attachment: AttachmentRecord, locale: Locale) -> String? {
        attachment.size.map { $0.formatted(.byteCount(style: .file).locale(locale)) }
    }
    static func stateLine(_ attachment: AttachmentRecord, state: MediaTransferState, locale: Locale) -> String {
        switch state {
        case .idle: size(attachment, locale: locale).map { RFSentence.compose(FeatureChatStrings.text("chat.media.tapToDownload", locale: locale), [.localized($0)], locale: locale) } ?? FeatureChatStrings.text("chat.media.download", locale: locale)
        case .downloading: FeatureChatStrings.text("chat.media.downloading", locale: locale)
        case .failed(.typedRefusal("integrity_failed"), _): FeatureChatStrings.text("chat.media.integrityFailed", locale: locale)
        case .failed(.typedRefusal("disk_full"), _): FeatureChatStrings.text("chat.media.deviceFull", locale: locale)
        case .failed(.typedRefusal("large_attachments"), _): FeatureChatStrings.text("chat.media.notEnabled", locale: locale)
        case .failed: FeatureChatStrings.text("chat.media.failed", locale: locale)
        case .expired: FeatureChatStrings.text("chat.media.expired", locale: locale)
        case .removed: FeatureChatStrings.text("chat.media.removed", locale: locale)
        case .notAvailable: FeatureChatStrings.text("chat.media.notAvailable", locale: locale)
        case .blockedByPolicy: FeatureChatStrings.text("chat.media.untrusted", locale: locale)
        case .ready: FeatureChatStrings.text("chat.media.open", locale: locale)
        }
    }
    static func fileMeta(_ attachment: AttachmentRecord, state: MediaTransferState, locale: Locale) -> String {
        switch state {
        // Type and size only; the Download word belongs to the action button.
        case .idle, .ready: ChatAttachmentText.meta(attachment, locale: locale)
        default: RFSentence.compose(FeatureChatStrings.text("chat.attachment.typeSize", locale: locale), [.identifier(ChatAttachmentText.typeLabel(attachment)), .localized(stateLine(attachment, state: state, locale: locale))], locale: locale)
        }
    }
    static func accessibility(_ attachment: AttachmentRecord, state: MediaTransferState, locale: Locale) -> String {
        let kind = attachment.kind == .file ? RFUntrustedText.clean(attachment.name) : FeatureChatStrings.text(attachment.kind == .video ? "chat.media.video" : "chat.media.photo", locale: locale)
        return RFSentence.compose(FeatureChatStrings.text("chat.media.accessibility", locale: locale), [.localized(kind), .localized(stateLine(attachment, state: state, locale: locale))], locale: locale)
    }
    static func stickerAccessibility(_ attachment: AttachmentRecord, state: MediaTransferState, locale: Locale) -> String {
        let kind = FeatureChatStrings.text("chat.media.sticker", locale: locale)
        return RFSentence.compose(FeatureChatStrings.text("chat.media.accessibility", locale: locale), [.localized(kind), .localized(stateLine(attachment, state: state, locale: locale))], locale: locale)
    }
    /// Recipient devices per attachment until the node publishes its own limit.
    static let maxDevices = 64
    /// The "Not sent" line of a media send. `peer` is the other person's name in a
    /// direct chat; without it the sentence names no one.
    static func sendFailure(_ failure: AppFailure, peer: String? = nil, locale: Locale) -> String {
        switch failure {
        case .typedRefusal("peer_upgrade_required"):
            if let peer, !peer.isEmpty { RFSentence.compose(FeatureChatStrings.text("chat.media.peerUpgradeNamed", locale: locale), [.untrusted(peer)], locale: locale) }
            else { FeatureChatStrings.text("chat.media.peerUpgrade", locale: locale) }
        case .typedRefusal("recipient_limit"): RFSentence.compose(FeatureChatStrings.text("chat.media.recipientLimit", locale: locale), [.count(maxDevices)], locale: locale)
        case .typedRefusal("file_too_large"): FeatureChatStrings.text("chat.media.tooLarge", locale: locale)
        case .typedRefusal("manifest_too_large"): FeatureChatStrings.text("chat.media.tooManyItems", locale: locale)
        case .typedRefusal("quota_exceeded"): FeatureChatStrings.text("chat.media.serverFull", locale: locale)
        case .typedRefusal("disk_full"): FeatureChatStrings.text("chat.media.deviceFull", locale: locale)
        case .typedRefusal("expired"): FeatureChatStrings.text("chat.media.expired", locale: locale)
        case .typedRefusal("large_attachments"): FeatureChatStrings.text("chat.media.notEnabled", locale: locale)
        case .typedRefusal("home_unpinned"): failure.message(locale: locale)
        case .typedRefusal(OutboxEntry.deleteFailed): FeatureChatStrings.text("chat.media.deleteNotDone", locale: locale)
        case .typedRefusal(OutboxEntry.sendStopped): FeatureChatStrings.text("chat.media.sendStopped", locale: locale)
        case .offline: FeatureChatStrings.text("chat.offline.banner", locale: locale)
        case .localStorage: failure.message(locale: locale)
        default: FeatureChatStrings.text("chat.media.sendFailed", locale: locale)
        }
    }
}

#if os(iOS)
/// The system share sheet for one temporary file; `onFinish` runs when the sheet completes or is
/// dismissed so the copy is removed.
struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    let onFinish: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#else
struct ShareSheet: View {
    let file: URL
    let onFinish: () -> Void
    var body: some View { ShareLink(item: file).onDisappear(perform: onFinish) }
}
#endif
