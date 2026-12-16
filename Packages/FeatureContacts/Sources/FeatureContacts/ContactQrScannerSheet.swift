// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import RFDesign
import RFLocalization

#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import PhotosUI
import UIKit

/// Full-screen native camera + photo-library QR scanner for adding Ramflux contacts.
public struct ContactQrScannerSheet: View {
    public let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = QrScannerModel()
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var scanLineAtBottom = false

    private static let cutoutSize: CGFloat = 252
    private static let cutoutCornerRadius: CGFloat = 20

    public init(onScanned: @escaping (String) -> Void) {
        self.onScanned = onScanned
    }

    public var body: some View {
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
            model.activate { parsed in
                dismiss()
                onScanned(parsed)
            }
        }
        .onDisappear {
            model.tearDown()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshPermissionAndResume()
            } else {
                model.pauseForBackground()
            }
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            model.decodePickedPhoto(item)
        }
    }

    private var topBar: some View {
        HStack(spacing: KitMetrics.headerGap) {
            Button(action: {
                model.tearDown()
                dismiss()
            }) {
                KitIcon(name: "x", size: 20, tint: .white)
                    .frame(width: KitMetrics.iconButton, height: KitMetrics.iconButton)
                    .background(.ultraThinMaterial, in: Circle())
                    .background(Color.black.opacity(0.35), in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: KitMetrics.stroke)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(FeatureContactsStrings.text("contacts.qr.close", locale: locale)))
            .accessibilityIdentifier("contacts-qr-close")

            Spacer()

            Text(FeatureContactsStrings.text("contacts.qr.title", locale: locale))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.6), radius: 4, y: 1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("contacts-qr-title")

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
                .accessibilityLabel(Text(FeatureContactsStrings.text("contacts.qr.torch", locale: locale)))
                .accessibilityAddTraits(model.torchOn ? .isSelected : [])
                .accessibilityIdentifier("contacts-qr-torch")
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

            // Viewfinder frame, Titanium corner brackets, animated scan line, and caption.
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.cutoutCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: KitMetrics.stroke)

                    if !reduceMotion {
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

                Text(FeatureContactsStrings.text("contacts.qr.hint", locale: locale))
                    .rfFont(.caption, weight: .medium)
                    .foregroundStyle(Color.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .shadow(color: Color.black.opacity(0.7), radius: 4, y: 1)
                    .frame(maxWidth: 280)
                    .accessibilityIdentifier("contacts-qr-hint")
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
            Text(FeatureContactsStrings.text("contacts.qr.permissionTitle", locale: locale))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(RFDesign.dark.text)
                .multilineTextAlignment(.center)
            Text(FeatureContactsStrings.text("contacts.qr.permissionMessage", locale: locale))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button(action: { model.requestCameraAccess() }) {
                Text(FeatureContactsStrings.text("contacts.qr.allowCamera", locale: locale))
                    .rfFont(.body, weight: .semibold)
                    .foregroundStyle(RFDesign.dark.on_primary)
                    .padding(.horizontal, 24)
                    .frame(minHeight: KitMetrics.buttonCompact)
                    .background(RFDesign.dark.primary, in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_button))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("contacts-qr-allow-camera")
        }
        .padding(.horizontal, 28)
    }

    private var permissionDeniedContent: some View {
        VStack(spacing: 18) {
            permissionIconBadge("camera-off")
            Text(FeatureContactsStrings.text("contacts.qr.permissionTitle", locale: locale))
                .rfFont(.body, weight: .semibold)
                .foregroundStyle(RFDesign.dark.text)
                .multilineTextAlignment(.center)
            Text(FeatureContactsStrings.text("contacts.qr.deniedMessage", locale: locale))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button(action: { model.openSystemSettings() }) {
                Text(FeatureContactsStrings.text("contacts.qr.openSettings", locale: locale))
                    .rfFont(.body, weight: .semibold)
                    .foregroundStyle(RFDesign.dark.on_primary)
                    .padding(.horizontal, 24)
                    .frame(minHeight: KitMetrics.buttonCompact)
                    .background(RFDesign.dark.primary, in: RoundedRectangle(cornerRadius: RFDesign.dark.radius_button))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("contacts-qr-open-settings")
        }
        .padding(.horizontal, 28)
    }

    private var unavailableCameraContent: some View {
        VStack(spacing: 16) {
            permissionIconBadge("camera-off")
            Text(FeatureContactsStrings.text("contacts.qr.cameraUnavailable", locale: locale))
                .rfFont(.caption)
                .foregroundStyle(RFDesign.dark.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("contacts-qr-unavailable")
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
            if let errorKey = model.errorBannerKey {
                HStack(spacing: 8) {
                    KitIcon(name: "circle-alert", size: 16, tint: RFDesign.dark.danger)
                    Text(FeatureContactsStrings.text(errorKey, locale: locale))
                        .rfFont(.caption, weight: .medium)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .background(RFDesign.dark.danger_bg.opacity(0.85), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(RFDesign.dark.danger.opacity(0.45), lineWidth: KitMetrics.stroke)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("contacts-qr-error")
            }

            let isDecodingPhoto = model.decodingPhoto
            PhotosPicker(selection: $pickedPhoto, matching: .images) {
                QrPhotoPickerLabel(decoding: isDecodingPhoto)
            }
            .buttonStyle(.plain)
            .disabled(isDecodingPhoto)
            .accessibilityIdentifier("contacts-qr-photos")
        }
        .animation(reduceMotion ? .none : .spring(response: 0.28, dampingFraction: 0.85), value: model.errorBannerKey)
    }
}

/// Separate `View` type so `PhotosPicker`'s nonisolated label builder enters `@MainActor` cleanly under Swift 6.
private struct QrPhotoPickerLabel: View {
    let decoding: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            if decoding {
                KitSpinner(size: 18, tint: .white)
            } else {
                KitIcon(name: "images", size: 18, tint: .white)
            }
            Text(FeatureContactsStrings.text("contacts.qr.choosePhoto", locale: locale))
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
}

@Observable @MainActor
private final class QrScannerModel {
    var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    var torchAvailable = false
    var torchOn = false
    var cameraUnavailable = false
    var decodingPhoto = false
    var errorBannerKey: String?

    @ObservationIgnored let cameraController = KitQrCameraSessionController(queueLabel: "org.ramflux.contact-qr-scanner.session", stopOnValidCode: true)
    @ObservationIgnored private var onDelivered: ((String) -> Void)?
    @ObservationIgnored private var delivered = false
    @ObservationIgnored private var errorResetTask: Task<Void, Never>?
    @ObservationIgnored private var photoTask: Task<Void, Never>?
    @ObservationIgnored private var lastInvalidBannerAt: Date = .distantPast
    @ObservationIgnored private var lastInvalidHapticAt: Date = .distantPast

    func activate(onDelivered: @escaping (String) -> Void) {
        self.onDelivered = onDelivered
        delivered = false
        authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)

        cameraController.installCallbacks(
            parse: { ContactQrParser.parse($0) },
            onValidCode: { [weak self] parsed in
                Task { @MainActor [weak self] in
                    self?.deliverValidCode(parsed)
                }
            },
            onInvalidCode: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleInvalidCameraQr()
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

    func requestCameraAccess() {
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if granted && !delivered {
                cameraController.start()
            }
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func refreshPermissionAndResume() {
        guard !delivered else { return }
        authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
        if authorizationStatus == .authorized && !cameraUnavailable {
            cameraController.start()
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

    func decodePickedPhoto(_ item: PhotosPickerItem) {
        photoTask?.cancel()
        decodingPhoto = true
        photoTask = Task { [weak self] in
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            let result: ContactQrPhotoResult
            if let data {
                result = await Task.detached(priority: .userInitiated) {
                    ContactQrParser.decodeImageData(data)
                }.value
            } else {
                result = .noQrFound
            }
            guard !Task.isCancelled, let self else { return }
            self.decodingPhoto = false
            switch result {
            case .valid(let parsed):
                self.deliverValidCode(parsed)
            case .invalidQr:
                self.showErrorBanner("contacts.qr.invalid", haptic: true)
            case .noQrFound:
                self.showErrorBanner("contacts.qr.photoNoCode", haptic: true)
            }
        }
    }

    func tearDown() {
        errorResetTask?.cancel()
        errorResetTask = nil
        photoTask?.cancel()
        photoTask = nil
        torchOn = false
        cameraController.stop()
    }

    private func deliverValidCode(_ parsed: String) {
        guard !delivered else { return }
        delivered = true
        errorResetTask?.cancel()
        errorResetTask = nil
        errorBannerKey = nil
        torchOn = false
        cameraController.stop()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onDelivered?(parsed)
    }

    private func handleInvalidCameraQr() {
        guard !delivered else { return }
        let now = Date()
        let shouldHaptic = now.timeIntervalSince(lastInvalidHapticAt) >= 2.0
        if shouldHaptic {
            lastInvalidHapticAt = now
        }
        // Debounce repeated frame callbacks while keeping the banner steadily visible.
        if errorBannerKey == "contacts.qr.invalid" && now.timeIntervalSince(lastInvalidBannerAt) < 1.2 {
            return
        }
        lastInvalidBannerAt = now
        showErrorBanner("contacts.qr.invalid", haptic: shouldHaptic)
    }

    private func showErrorBanner(_ key: String, haptic: Bool) {
        if haptic {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        errorBannerKey = key
        errorResetTask?.cancel()
        errorResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, let self else { return }
            self.errorBannerKey = nil
        }
    }
}
#endif
