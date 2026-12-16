// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI

/// Four precision Titanium corner brackets aligned to a rounded-square QR viewfinder cutout.
public struct KitQrCornerBracketsShape: Shape {
    public let cornerRadius: CGFloat
    public let armLength: CGFloat

    public init(cornerRadius: CGFloat, armLength: CGFloat) {
        self.cornerRadius = cornerRadius
        self.armLength = armLength
    }

    public func path(in rect: CGRect) -> Path {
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

#if canImport(UIKit) && canImport(AVFoundation)
import AVFoundation
import UIKit

/// UIKit preview host backed directly by `AVCaptureVideoPreviewLayer` for glitch-free rotation and resize.
public struct KitQrCameraPreviewView: UIViewRepresentable {
    public let session: AVCaptureSession

    public init(session: AVCaptureSession) {
        self.session = session
    }

    public func makeUIView(context: Context) -> KitQrPreviewContainerView {
        let view = KitQrPreviewContainerView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session
        return view
    }

    public func updateUIView(_ uiView: KitQrPreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.updateVideoRotation()
    }
}

public final class KitQrPreviewContainerView: UIView {
    public override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    public var previewLayer: AVCaptureVideoPreviewLayer {
        guard let preview = layer as? AVCaptureVideoPreviewLayer else {
            fatalError("Expected AVCaptureVideoPreviewLayer")
        }
        return preview
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateVideoRotation()
    }

    public func updateVideoRotation() {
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

/// Manages `AVCaptureSession` configuration, QR metadata scanning, and torch state strictly on a serial queue.
public final class KitQrCameraSessionController: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    public let session = AVCaptureSession()
    private let sessionQueue: DispatchQueue
    private let stopOnValidCode: Bool
    private var configured = false
    private var hasCameraInput = false
    private var activeDevice: AVCaptureDevice?
    private var deliveryPaused = false
    private var parseCode: (@Sendable (String) -> String?)?
    private var onValidCode: (@Sendable (String) -> Void)?
    private var onInvalidCode: (@Sendable () -> Void)?
    private var onTorchAvailability: (@Sendable (Bool) -> Void)?
    private var onCameraUnavailable: (@Sendable () -> Void)?

    public init(queueLabel: String = "org.ramflux.qr-scanner.session", stopOnValidCode: Bool = true) {
        self.sessionQueue = DispatchQueue(label: queueLabel, qos: .userInitiated)
        self.stopOnValidCode = stopOnValidCode
        super.init()
    }

    public func installCallbacks(
        parse: @escaping @Sendable (String) -> String?,
        onValidCode: @escaping @Sendable (String) -> Void,
        onInvalidCode: @escaping @Sendable () -> Void,
        onTorchAvailability: @escaping @Sendable (Bool) -> Void,
        onCameraUnavailable: @escaping @Sendable () -> Void
    ) {
        sessionQueue.async {
            self.parseCode = parse
            self.onValidCode = onValidCode
            self.onInvalidCode = onInvalidCode
            self.onTorchAvailability = onTorchAvailability
            self.onCameraUnavailable = onCameraUnavailable
        }
    }

    public func start() {
        sessionQueue.async {
            self.configureIfNeeded()
            self.deliveryPaused = false
            guard self.hasCameraInput else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    public func setDeliveryPaused(_ paused: Bool) {
        sessionQueue.async {
            self.deliveryPaused = paused
        }
    }

    public func stop() {
        sessionQueue.async {
            self.setTorchLocked(false)
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    public func setTorch(_ enabled: Bool, completion: @escaping @Sendable (Bool) -> Void) {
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

    public func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !deliveryPaused else { return }
        var sawQr = false
        for object in metadataObjects {
            guard let readable = object as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let raw = readable.stringValue,
                  !raw.isEmpty
            else { continue }
            sawQr = true
            if let parsed = parseCode?(raw) {
                deliveryPaused = true
                if stopOnValidCode {
                    setTorchLocked(false)
                    if session.isRunning {
                        session.stopRunning()
                    }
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
