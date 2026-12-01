import AVFoundation
import UIKit

@MainActor
final class CameraInvitationScanner {
    private weak var previewHost: UIView?
    private let onInvitation: (String) -> Void
    private let onUnavailable: (String) -> Void
    private let capture = CameraCaptureSessionController()
    private var previewView: CameraPreviewView?
    private var stopped = false

    init(previewHost: UIView, onInvitation: @escaping (String) -> Void, onUnavailable: @escaping (String) -> Void) {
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
                    guard !Task.isCancelled else { return }
                    configureAndStart()
                } else { showCameraDenied() }
            case .denied, .restricted:
                showCameraDenied()
            @unknown default:
                showCameraDenied()
            }
        }
    }

    func stop() {
        stopped = true
        capture.stop()
        previewView?.removeFromSuperview()
        previewView = nil
    }

    private func configureAndStart() {
        guard !stopped else { return }
        capture.configure(onInvitation: { [weak self] encoded in self?.onInvitation(encoded) }) { [weak self] result in
            guard let self, !self.stopped else { return }
            switch result {
            case .success:
                self.installPreview()
                self.capture.start()
            case .failure:
                self.onUnavailable("Camera unavailable. Paste the invitation instead.")
            }
        }
    }

    private func installPreview() {
        guard let previewHost else { return }
        let preview = CameraPreviewView(previewLayer: capture.previewLayer)
        preview.translatesAutoresizingMaskIntoConstraints = false
        previewHost.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor),
            preview.topAnchor.constraint(equalTo: previewHost.topAnchor),
            preview.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor),
        ])
        previewHost.sendSubviewToBack(preview)
        previewView = preview
    }

    private func showCameraDenied() {
        guard !stopped else { return }
        onUnavailable("Camera access is off. Paste the invitation below, or allow Camera access in Settings.")
    }
}

@MainActor
final class CameraPreviewView: UIView {
    let previewLayer: AVCaptureVideoPreviewLayer

    init(previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        super.init(frame: .zero)
        previewLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
    }
}

private enum CameraCaptureError: Error { case unavailable }

private nonisolated final class CameraSessionBox: @unchecked Sendable {
    // The session stays on CameraSessionRunner's serial queue. Remove this wrapper
    // when AVFoundation exposes Sendable capture-session ownership.
    let session = AVCaptureSession()
}

nonisolated final class CameraSessionRunner: @unchecked Sendable {
    private let queue: DispatchQueue
    private let startRunning: @Sendable () -> Void
    private let stopRunning: @Sendable () -> Void
    private let lock = NSLock()
    private var stopRequested = false
    private var stopPerformed = false

    init(queue: DispatchQueue = .init(label: "org.spacetap.camera-capture"), startRunning: @escaping @Sendable () -> Void, stopRunning: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.startRunning = startRunning
        self.stopRunning = stopRunning
    }

    func perform(_ work: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            guard !isStopRequested else { return }
            work()
        }
    }

    func start() {
        queue.async { [self] in
            guard !isStopRequested else { return }
            startRunning()
            if isStopRequested { stopOnce() }
        }
    }

    func stop() {
        lock.withLock { stopRequested = true }
        queue.async { [self] in stopOnce() }
    }

    private var isStopRequested: Bool { lock.withLock { stopRequested } }

    private func stopOnce() {
        let shouldStop = lock.withLock {
            guard !stopPerformed else { return false }
            stopPerformed = true
            return true
        }
        if shouldStop { stopRunning() }
    }
}

@MainActor
private final class CameraCaptureSessionController {
    private let box: CameraSessionBox
    private let runner: CameraSessionRunner
    private var delegate: QRMetadataDelegate?
    let previewLayer: AVCaptureVideoPreviewLayer

    init() {
        let box = CameraSessionBox()
        self.box = box
        previewLayer = AVCaptureVideoPreviewLayer(session: box.session)
        runner = CameraSessionRunner(
            startRunning: { box.session.startRunning() },
            stopRunning: { if box.session.isRunning { box.session.stopRunning() } }
        )
    }

    func configure(onInvitation: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (Result<Void, CameraCaptureError>) -> Void) {
        let delegate = QRMetadataDelegate(onInvitation: onInvitation)
        self.delegate = delegate
        runner.perform { [box] in
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  box.session.canAddInput(input) else {
                Task { @MainActor in completion(.failure(.unavailable)) }
                return
            }
            let output = AVCaptureMetadataOutput()
            guard box.session.canAddOutput(output) else {
                Task { @MainActor in completion(.failure(.unavailable)) }
                return
            }
            box.session.addInput(input)
            box.session.addOutput(output)
            output.setMetadataObjectsDelegate(delegate, queue: .main)
            output.metadataObjectTypes = [.qr]
            Task { @MainActor in completion(.success(())) }
        }
    }

    func start() { runner.start() }
    func stop() { runner.stop() }
}

private nonisolated final class QRMetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let onInvitation: @MainActor (String) -> Void
    init(onInvitation: @escaping @MainActor (String) -> Void) { self.onInvitation = onInvitation }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let encoded = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        Task { @MainActor in onInvitation(encoded) }
    }
}
