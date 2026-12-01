import AVFoundation
import SpaceTapCore
import UIKit
import UniformTypeIdentifiers

final class WorkspaceViewController: UIViewController {
    private let statusLabel = UILabel()
    private let scanButton = UIButton(type: .system)
    private let pasteControl: UIPasteControl = {
        var configuration = UIPasteControl.Configuration()
        configuration.displayMode = .labelOnly
        configuration.cornerStyle = .capsule
        return UIPasteControl(configuration: configuration)
    }()
    private var scanner: CameraInvitationScanner?
    private let pairingStore = KeychainSavedPairingStore(keychain: .init(service: "org.spacetap.panel.pairing"))
    private let identityStore = KeychainDeviceIdentityStore(keychain: .init(service: "org.spacetap.panel.device"))
    private let pairingRecovery = IPadPairingRecovery()
    private let connection = PairingConnectionFlow(
        discovery: BonjourPairingDiscovery(),
        sender: PairingTLSClient()
    )

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Workspaces"
        view.backgroundColor = .systemBackground
        statusLabel.text = "No Mac connected"
        statusLabel.font = .preferredFont(forTextStyle: .title2)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        scanButton.setTitle("Scan Invitation", for: .normal)
        scanButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        scanButton.addTarget(self, action: #selector(scanInvitation), for: .touchUpInside)
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier])
        pasteControl.target = self

        let heading = UILabel()
        heading.text = "Pair with Mac"
        heading.font = .preferredFont(forTextStyle: .largeTitle)
        heading.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [heading, statusLabel, scanButton, pasteControl])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
        ])
        pairingRecovery.resume { [weak self] state in
            guard let self else { return }
            if case .noPendingAttempt = state { reconnectSavedPairing() }
            else { apply(state) }
        }
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            showPairingError("The clipboard does not contain a pairing invitation.")
            return
        }
        provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
            guard let encoded = value as? String else { return }
            Task { @MainActor in self?.receive(.pasted(encoded)) }
        }
    }

    @objc private func scanInvitation() {
        scanner?.stop()
        let scanner = CameraInvitationScanner(
            previewHost: view,
            onInvitation: { [weak self] encoded in self?.receive(.scanned(encoded)) },
            onUnavailable: { [weak self] message in self?.showPairingError(message) }
        )
        self.scanner = scanner
        scanner.start()
    }

    private func receive(_ input: PairingInvitationInput) {
        scanner?.stop()
        Task { await redeem(input) }
    }

    private func redeem(_ input: PairingInvitationInput) async {
        scanButton.isEnabled = false
        pasteControl.isEnabled = false
        defer {
            scanButton.isEnabled = true
            pasteControl.isEnabled = true
        }
        do {
            let invitation = try input.decode()
            statusLabel.text = "Connecting to Mac…"
            let deviceID = try identityStore.loadOrCreate()
            pairingRecovery.begin(
                invitation: invitation,
                device: .init(id: deviceID, name: UIDevice.current.name)
            ) { [weak self] state in
                self?.apply(state)
            }
        } catch PairingTransportError.invalidPeerIdentity {
            showPairingError("This Mac’s identity does not match the invitation. Pair again with a new invitation.")
        } catch {
            showPairingError("The invitation could not be used. Create a new invitation on the Mac and try again.")
        }
    }

    private func apply(_ state: IPadPairingRecovery.State) {
        switch state {
        case .recovering:
            statusLabel.text = "Pairing accepted or interrupted. Reconnecting…"
            setPairingActionsHidden(true)
        case let .paired(pairing):
            statusLabel.text = "Paired with \(pairing.macName)"
            setPairingActionsHidden(true)
        case .identityChanged:
            showPairingError("This Mac’s identity changed. Pair again with a new invitation.")
        case .rejected:
            showPairingError("The invitation was rejected. Create a new invitation on the Mac and try again.")
        case .unavailable:
            showPairingError("The invitation could not be used. Create a new invitation on the Mac and try again.")
        case .noPendingAttempt:
            break
        }
    }

    private func reconnectSavedPairing() {
        guard let pairing = try? pairingStore.loadLast() else { return }
        statusLabel.text = "Connecting to \(pairing.macName)…"
        Task {
            do {
                let response = try await connection.request(
                    .authenticate(deviceID: pairing.deviceID, credential: pairing.credential),
                    fallback: .hostPort(host: pairing.host, port: pairing.port),
                    pinnedFingerprint: pairing.fingerprint
                )
                guard case .authenticated = response else { throw PairingTransportError.connectionFailed }
                statusLabel.text = "Paired with \(pairing.macName)"
                setPairingActionsHidden(true)
            } catch PairingTransportError.invalidPeerIdentity {
                showPairingError("This Mac’s identity changed. Pair again with a new invitation.")
            } catch {
                statusLabel.text = "Couldn’t reach \(pairing.macName). Check Wi-Fi and try again."
                setPairingActionsHidden(false)
            }
        }
    }

    private func showPairingError(_ message: String) {
        statusLabel.text = message
        setPairingActionsHidden(false)
    }

    private func setPairingActionsHidden(_ hidden: Bool) {
        scanButton.isHidden = hidden
        pasteControl.isHidden = hidden
    }
}
