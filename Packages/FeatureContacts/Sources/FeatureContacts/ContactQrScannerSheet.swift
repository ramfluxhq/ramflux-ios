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
            QrCameraPreviewView(session: model.cameraController.session)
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

                    QrCornerBracketsShape(cornerRadius: Self.cutoutCornerRadius, armLength: 28)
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

/// Four precision Titanium corner brackets aligned to the rounded-square viewfinder cutout.
private struct QrCornerBracketsShape: Shape {
    let cornerRadius: CGFloat
    let armLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(cornerRadius, min(rect.width, rect.height) / 4)
        let arm = max(armLength, r + 4)

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + r, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        // Top-right
        path.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + r),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - arm))

        return path
    }
}

/// UIKit preview host backed directly by `AVCaptureVideoPreviewLayer` for glitch-free rotation and resize.
private struct QrCameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> QrPreviewContainerView {
        let view = QrPreviewContainerView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session
        return view
    }

    func updateUIView(_ uiView: QrPreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.updateVideoRotation()
    }
}

private final class QrPreviewContainerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        guard let preview = layer as? AVCaptureVideoPreviewLayer else {
            fatalError("Expected AVCaptureVideoPreviewLayer")
        }
        return preview
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateVideoRotation()
    }

    func updateVideoRotation() {
        guard let connection = previewLayer.connection else { return }
        let angle: CGFloat
        switch window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: angle = 180
        case .landscapeRight: angle = 0
        case .portraitUpsideDown: angle = 270
        default: angle = 90
        }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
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

    @ObservationIgnored let cameraController = QrCameraSessionController()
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

/// Manages `AVCaptureSession` configuration, metadata scanning, and torch state strictly on a serial queue.
private final class QrCameraSessionController: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private static let sessionQueueName = "org.ramflux.contact-qr-scanner.session"

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: QrCameraSessionController.sessionQueueName, qos: .userInitiated)
    private var configured = false
    private var hasCameraInput = false
    private var activeDevice: AVCaptureDevice?
    private var didDeliverValidCode = false
    private var onValidCode: (@Sendable (String) -> Void)?
    private var onInvalidCode: (@Sendable () -> Void)?
    private var onTorchAvailability: (@Sendable (Bool) -> Void)?
    private var onCameraUnavailable: (@Sendable () -> Void)?

    func installCallbacks(
        onValidCode: @escaping @Sendable (String) -> Void,
        onInvalidCode: @escaping @Sendable () -> Void,
        onTorchAvailability: @escaping @Sendable (Bool) -> Void,
        onCameraUnavailable: @escaping @Sendable () -> Void
    ) {
        sessionQueue.async {
            self.onValidCode = onValidCode
            self.onInvalidCode = onInvalidCode
            self.onTorchAvailability = onTorchAvailability
            self.onCameraUnavailable = onCameraUnavailable
        }
    }

    func start() {
        sessionQueue.async {
            self.configureIfNeeded()
            self.didDeliverValidCode = false
            guard self.hasCameraInput else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        sessionQueue.async {
            self.setTorchLocked(false)
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func setTorch(_ enabled: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        sessionQueue.async {
            let actual = self.setTorchLocked(enabled)
            completion(actual)
        }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        else {
            hasCameraInput = false
            onCameraUnavailable?()
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                hasCameraInput = false
                onCameraUnavailable?()
                return
            }
            session.addInput(input)
            activeDevice = device
            hasCameraInput = true

            if (try? device.lockForConfiguration()) != nil {
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isAutoFocusRangeRestrictionSupported {
                    device.autoFocusRangeRestriction = .near
                }
                device.unlockForConfiguration()
            }

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                hasCameraInput = false
                onCameraUnavailable?()
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: sessionQueue)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }

            onTorchAvailability?(device.hasTorch && device.isTorchAvailable)
        } catch {
            hasCameraInput = false
            onCameraUnavailable?()
        }
    }

    @discardableResult
    private func setTorchLocked(_ enabled: Bool) -> Bool {
        guard let device = activeDevice, device.hasTorch, device.isTorchAvailable else { return false }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.torchMode = enabled ? .on : .off
            return device.torchMode == .on
        } catch {
            return false
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didDeliverValidCode else { return }
        var sawQr = false
        for object in metadataObjects {
            guard let readable = object as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let raw = readable.stringValue,
                  !raw.isEmpty
            else { continue }
            sawQr = true
            if let parsed = ContactQrParser.parse(raw) {
                didDeliverValidCode = true
                setTorchLocked(false)
                if session.isRunning {
                    session.stopRunning()
                }
                onValidCode?(parsed)
                return
            }
        }
        if sawQr {
            onInvalidCode?()
        }
    }
}
#endif
