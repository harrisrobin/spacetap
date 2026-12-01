import AVFoundation
import UIKit

@MainActor
final class CameraInvitationScanner {
    private weak var previewHost: UIView?
    private let onInvitation: (String) -> Void
    private let onUnavailable: (String) -> Void
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var delegate: QRMetadataDelegate?
    private var stopped = false

    init(
        previewHost: UIView,
        onInvitation: @escaping (String) -> Void,
        onUnavailable: @escaping (String) -> Void
    ) {
        self.previewHost = previewHost
        self.onInvitation = onInvitation
        self.onUnavailable = onUnavailable
    }

    func start() {
        Task {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureAndStart()
            case .notDetermined:
                if await AVCaptureDevice.requestAccess(for: .video) {
                    configureAndStart()
                } else {
                    showCameraDenied()
                }
            case .denied, .restricted:
                showCameraDenied()
            @unknown default:
                showCameraDenied()
            }
        }
    }

    func stop() {
        stopped = true
        if session.isRunning { session.stopRunning() }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
    }

    private func configureAndStart() {
        guard !stopped else { return }
        guard let previewHost,
              let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            onUnavailable("Camera unavailable. Paste the invitation instead.")
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            onUnavailable("Camera unavailable. Paste the invitation instead.")
            return
        }
        session.addInput(input)
        session.addOutput(output)
        let delegate = QRMetadataDelegate { [weak self] encoded in
            self?.onInvitation(encoded)
        }
        self.delegate = delegate
        output.setMetadataObjectsDelegate(delegate, queue: .main)
        output.metadataObjectTypes = [.qr]

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = previewHost.bounds
        previewHost.layer.insertSublayer(layer, at: 0)
        previewLayer = layer
        session.startRunning()
    }

    private func showCameraDenied() {
        guard !stopped else { return }
        onUnavailable("Camera access is off. Paste the invitation below, or allow Camera access in Settings.")
    }
}

private final class QRMetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    private let onInvitation: @MainActor (String) -> Void

    init(onInvitation: @escaping @MainActor (String) -> Void) {
        self.onInvitation = onInvitation
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let encoded = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        Task { @MainActor in onInvitation(encoded) }
    }
}
