// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import AppData
import RFDesign
import RFLocalization

#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import CryptoKit
import UIKit

/// Primary device-linking view: scans the desktop/joiner `ramflux-pair-qr-v2:` QR code with the camera,
/// handles permissions and inline retryable errors, and offers "Show QR code instead" as a fallback.
struct PairingQrScannerView: View {
    let state: PairingState
    let onAction: (PairingAction) -> Void
    let onBack: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = PairingQrScannerModel()
    @State private var scanLineAtBottom = false

    private static let cutoutSize: CGFloat = 252
    private static let cutoutCornerRadius: CGFloat = 20

    var body: some View {
        ZStack {
            RFDesign.dark.bg.ignoresSafeArea()

            switch model.authorizationStatus {
            case .authorized:
                if model.cameraUnavailable {
                    unavailableCameraContent
                } else {
                    liveCameraContent
                }
            case .notDetermined:
                permissionPromptContent
            case .denied, .restricted:
                permissionDeniedContent
            @unknown default:
                permissionDeniedContent
            }

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomOverlay
            }
            .padding(.horizontal, KitMetrics.gutter)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.activate(
                onValidQR: { payload in
                    onAction(.scannedQR(payload))
                },
                onInvalidQR: {
                    onAction(.scannedQR(""))
                }
            )
            model.syncBusy(state.busy)
        }
        .onDisappear {
            model.tearDown()
        }
        .onChange(of: state.busy) { _, isBusy in
            model.syncBusy(isBusy)
        }
        .onChange(of: state.failure) { oldFailure, newFailure in
            if newFailure != nil && newFailure != oldFailure {
                model.noteFailureFeedback()
            }
            if newFailure == nil {
                model.clearSuppressedPayload()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshPermissionAndResume(isBusy: state.busy)
            } else {
                model.pauseForBackground()
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: KitMetrics.headerGap) {
            Button(action: {
                model.tearDown()
                onBack()
            }) {
                KitIcon(name: "chevron-left", size: 20, tint: .white)
                    .frame(width: KitMetrics.iconButton, height: KitMetrics.iconButton)
                    .background(.ultraThinMaterial, in: Circle())
                    .background(Color.black.opacity(0.35), in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: KitMetrics.stroke)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(copy("pairing.scan.back")))
            .accessibilityIdentifier("pairing-scan-back")

            Spacer()

            Text(copy("pairing.title"))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.6), radius: 4, y: 1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pairing-scan-title")

            Spacer()

            if model.authorizationStatus == .authorized && !model.cameraUnavailable && model.torchAvailable {
                Button(action: { model.toggleTorch() }) {
                    Image(systemName: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(model.torchOn ? RFDesign.dark.on_primary : .white)
                        .frame(width: KitMetrics.iconButton, height: KitMetrics.iconButton)
                        .background {
                            if model.torchOn {
                                Circle().fill(RFDesign.dark.primary)
                            } else {
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Circle().fill(Color.black.opacity(0.35)))
                            }
                        }
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(model.torchOn ? 0.5 : 0.18), lineWidth: KitMetrics.stroke)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copy("pairing.scan.torch")))
                .accessibilityAddTraits(model.torchOn ? .isSelected : [])
                .accessibilityIdentifier("pairing-scan-torch")
            } else {
                Color.clear
                    .frame(width: KitMetrics.iconButton, height: KitMetrics.iconButton)
                    .accessibilityHidden(true)
            }
        }
    }

    private var liveCameraContent: some View {
        ZStack {
            KitQrCameraPreviewView(session: model.cameraController.session)
                .ignoresSafeArea()

            // Dark smoked scrim with crisp rounded-square cutout.
            ZStack {
                Color.black.opacity(0.58)
                RoundedRectangle(cornerRadius: Self.cutoutCornerRadius, style: .continuous)
                    .frame(width: Self.cutoutSize, height: Self.cutoutSize)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
            .ignoresSafeArea()
            .allowsHitTesting(false)

            // Viewfinder frame, Titanium corner brackets, animated scan line / progress state, and prompt.
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.cutoutCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: KitMetrics.stroke)

                    if state.busy {
                        RoundedRectangle(cornerRadius: Self.cutoutCornerRadius, style: .continuous)
                            .fill(Color.black.opacity(0.56))
                        VStack(spacing: 12) {
                            KitSpinner(size: 28, tint: RFDesign.dark.primary)
                            Text(copy("pairing.scan.connecting"))
                                .rfFont(.caption, weight: .medium)
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                        }
                        .accessibilityIdentifier("pairing-scan-connecting")
                    } else if !reduceMotion {
                        scanBeam
                            .clipShape(RoundedRectangle(cornerRadius: Self.cutoutCornerRadius - 4, style: .continuous))
                            .padding(8)
                    }

                    KitQrCornerBracketsShape(cornerRadius: Self.cutoutCornerRadius, armLength: 28)
                        .stroke(
                            RFDesign.dark.primary,
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                        )
                }
                .frame(width: Self.cutoutSize, height: Self.cutoutSize)

                Text(copy("pairing.scan.prompt"))
                    .rfFont(.body, weight: .medium)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .shadow(color: Color.black.opacity(0.7), radius: 4, y: 1)
                    .frame(maxWidth: 300)
                    .accessibilityIdentifier("pairing-scan-prompt")
            }
            .allowsHitTesting(false)
            .onAppear {
                guard !reduceMotion else { return }
                scanLineAtBottom = false
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                    scanLineAtBottom = true
                }
            }
        }
    }

    private var scanBeam: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [
                    .clear,
                    RFDesign.dark.primary.opacity(0.85),
                    .clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 2)
            .shadow(color: RFDesign.dark.primary.opacity(0.65), radius: 6, y: 0)
            .offset(y: scanLineAtBottom ? proxy.size.height - 6 : 4)
        }
    }

    private var permissionPromptContent: some View {
        VStack(spacing: 18) {
            permissionIconBadge("camera")
            Text(copy("pairing.scan.permissionTitle"))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(RFDesign.dark.text)
                .multilineTextAlignment(.center)
            Text(copy("pairing.scan.permissionMessage"))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button(action: { model.requestCameraAccess() }) {
                Text(copy("pairing.scan.allowCamera"))
                    .rfFont(.body, weight: .semibold)
                    .foregroundStyle(RFDesign.dark.on_primary)
                    .padding(.horizontal, 24)
                    .frame(minHeight: KitMetrics.buttonCompact)
                    .background(RFDesign.dark.primary, in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_button))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("pairing-scan-allow-camera")
        }
        .padding(.horizontal, 28)
    }

    private var permissionDeniedContent: some View {
        VStack(spacing: 18) {
            permissionIconBadge("camera-off")
            Text(copy("pairing.scan.permissionTitle"))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(RFDesign.dark.text)
                .multilineTextAlignment(.center)
            Text(copy("pairing.scan.deniedMessage"))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button(action: { model.openSystemSettings() }) {
                Text(copy("pairing.scan.openSettings"))
                    .rfFont(.body, weight: .semibold)
                    .foregroundStyle(RFDesign.dark.on_primary)
                    .padding(.horizontal, 24)
                    .frame(minHeight: KitMetrics.buttonCompact)
                    .background(RFDesign.dark.primary, in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_button))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("pairing-scan-open-settings")
        }
        .padding(.horizontal, 28)
    }

    private var unavailableCameraContent: some View {
        VStack(spacing: 16) {
            permissionIconBadge("camera-off")
            Text(copy("pairing.scan.prompt"))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(RFDesign.dark.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Text(copy("pairing.scan.cameraUnavailable"))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("pairing-scan-unavailable")
        }
        .padding(.horizontal, 28)
    }

    private func permissionIconBadge(_ icon: String) -> some View {
        KitIcon(name: icon, size: 30, tint: RFDesign.dark.primary)
            .frame(width: 72, height: 72)
            .background(RFDesign.dark.surface, in: Circle())
            .overlay {
                Circle().strokeBorder(RFDesign.dark.line_strong, lineWidth: KitMetrics.stroke)
            }
    }

    private var bottomOverlay: some View {
        VStack(spacing: 14) {
            if let failure = state.failure {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        KitIcon(name: "circle-alert", size: 18, tint: RFDesign.dark.danger)
                            .padding(.top, 1)
                        Text(failure.message(locale: locale))
                            .rfFont(.caption, weight: .medium)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button(action: {
                            model.clearSuppressedPayload()
                            onAction(.clearScanFailure)
                        }) {
                            Text(copy("pairing.scan.tryAgain"))
                                .rfFont(.caption, weight: .semibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pairing-scan-try-again")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 360, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_md, style: .continuous))
                .background(RFDesign.dark.danger_bg.opacity(0.88), in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_md, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: RFDesign.dark.radius_md, style: .continuous)
                        .strokeBorder(RFDesign.dark.danger.opacity(0.5), lineWidth: KitMetrics.stroke)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("pairing-scan-error")
            }

            Button(action: {
                model.tearDown()
                onAction(.showSponsorQR)
            }) {
                HStack(spacing: 8) {
                    KitIcon(name: "qr-code", size: 18, tint: .white)
                    Text(copy("pairing.scan.showQrInstead"))
                        .rfFont(.body, weight: .medium)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 22)
                .frame(minHeight: 48)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.38), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: KitMetrics.stroke)
                }
            }
            .buttonStyle(.plain)
            .disabled(state.busy)
            .opacity(state.busy ? 0.5 : 1)
            .accessibilityIdentifier("pairing-show-qr-instead")
        }
        .animation(reduceMotion ? .none : .spring(response: 0.28, dampingFraction: 0.85), value: state.failure)
    }

    private func copy(_ key: String) -> String { FeatureSettingsStrings.text(key, locale: locale) }
}

@Observable @MainActor
private final class PairingQrScannerModel {
    var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    var torchAvailable = false
    var torchOn = false
    var cameraUnavailable = false

    @ObservationIgnored let cameraController = KitQrCameraSessionController(
        queueLabel: "org.ramflux.pairing-qr-scanner.session",
        stopOnValidCode: false
    )
    @ObservationIgnored private var onValidQR: ((String) -> Void)?
    @ObservationIgnored private var onInvalidQR: (() -> Void)?
    @ObservationIgnored private var isBusy = false
    /// SHA-256 digest of the last submitted QR payload so pointing at a failed/expired QR does not re-trigger in a loop.
    @ObservationIgnored private var suppressedDigest: Data?
    @ObservationIgnored private var lastInvalidAt: Date = .distantPast
    @ObservationIgnored private var lastInvalidHapticAt: Date = .distantPast

    func activate(onValidQR: @escaping (String) -> Void, onInvalidQR: @escaping () -> Void) {
        self.onValidQR = onValidQR
        self.onInvalidQR = onInvalidQR
        authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)

        cameraController.installCallbacks(
            parse: { PairingRendezvousQR.parse($0)?.rawPayload },
            onValidCode: { [weak self] payload in
                Task { @MainActor [weak self] in
                    self?.handleValidCameraQR(payload)
                }
            },
            onInvalidCode: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleInvalidCameraQR()
                }
            },
            onTorchAvailability: { [weak self] available in
                Task { @MainActor [weak self] in
                    self?.torchAvailable = available
                    if !available { self?.torchOn = false }
                }
            },
            onCameraUnavailable: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.cameraUnavailable = true
                    self?.torchAvailable = false
                    self?.torchOn = false
                }
            }
        )

        if authorizationStatus == .authorized {
            cameraController.start()
        }
    }

    func syncBusy(_ busy: Bool) {
        isBusy = busy
        cameraController.setDeliveryPaused(busy)
    }

    func clearSuppressedPayload() {
        suppressedDigest = nil
        if !isBusy {
            cameraController.setDeliveryPaused(false)
        }
    }

    func noteFailureFeedback() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    func requestCameraAccess() {
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if granted {
                cameraController.start()
                cameraController.setDeliveryPaused(isBusy)
            }
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func refreshPermissionAndResume(isBusy: Bool) {
        self.isBusy = isBusy
        authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
        if authorizationStatus == .authorized && !cameraUnavailable {
            cameraController.start()
            cameraController.setDeliveryPaused(isBusy)
        }
    }

    func pauseForBackground() {
        torchOn = false
        cameraController.stop()
    }

    func toggleTorch() {
        let next = !torchOn
        cameraController.setTorch(next) { [weak self] actual in
            Task { @MainActor [weak self] in
                self?.torchOn = actual
            }
        }
    }

    func tearDown() {
        torchOn = false
        suppressedDigest = nil
        cameraController.stop()
    }

    private func handleValidCameraQR(_ payload: String) {
        guard !isBusy else { return }
        let digest = Data(SHA256.hash(data: Data(payload.utf8)))
        if digest == suppressedDigest {
            // Same QR code that just failed is still in frame; resume scanning for a different QR without looping.
            cameraController.setDeliveryPaused(false)
            return
        }
        suppressedDigest = digest
        isBusy = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onValidQR?(payload)
    }

    private func handleInvalidCameraQR() {
        guard !isBusy else { return }
        let now = Date()
        let shouldHaptic = now.timeIntervalSince(lastInvalidHapticAt) >= 2.0
        if shouldHaptic {
            lastInvalidHapticAt = now
        }
        if now.timeIntervalSince(lastInvalidAt) < 1.2 {
            return
        }
        lastInvalidAt = now
        if shouldHaptic {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        onInvalidQR?()
    }
}
#else
struct PairingQrScannerView: View {
    let state: PairingState
    let onAction: (PairingAction) -> Void
    let onBack: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.rfTheme) private var theme

    var body: some View {
        RFPage {
            VStack(spacing: 0) {
                KitPageHeader(copy("pairing.title"), onBack: onBack, tag: "pairing-header")
                ScrollView {
                    VStack(spacing: theme.gap) {
                        KitStatusHero(icon: "camera-off", tag: "pairing-scan-unavailable")
                        Text(copy("pairing.scan.prompt"))
                            .rfFont(.body, weight: .semibold)
                            .multilineTextAlignment(.center)
                        Text(copy("pairing.scan.cameraUnavailable"))
                            .foregroundStyle(theme.secondary)
                            .multilineTextAlignment(.center)
                        if let failure = state.failure {
                            RFFailureView(title: failure.title(locale: locale), message: failure.message(locale: locale))
                        }
                    }
                    .padding(theme.gap)
                    .frame(maxWidth: theme.column_max)
                    .frame(maxWidth: .infinity)
                }
                KitButton(copy("pairing.scan.showQrInstead"), action: { onAction(.showSponsorQR) }, kind: .secondary, enabled: !state.busy, tag: "pairing-show-qr-instead")
                    .padding(theme.gap)
                    .frame(maxWidth: theme.column_max)
            }
        }
    }

    private func copy(_ key: String) -> String { FeatureSettingsStrings.text(key, locale: locale) }
}
#endif
