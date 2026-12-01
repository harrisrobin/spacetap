import SpaceTapCore
import UIKit

final class WorkspaceViewController: UIViewController {
    private let statusLabel = UILabel()
    private let pasteButton = UIButton(type: .system)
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
        pasteButton.setTitle("Paste Invitation", for: .normal)
        pasteButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        pasteButton.addTarget(self, action: #selector(pasteInvitation), for: .touchUpInside)

        let heading = UILabel()
        heading.text = "Pair with Mac"
        heading.font = .preferredFont(forTextStyle: .largeTitle)
        heading.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [heading, statusLabel, pasteButton])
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

    @objc private func pasteInvitation() {
        guard let encoded = UIPasteboard.general.string else {
            showPairingError("No invitation is on the clipboard.")
            return
        }
        Task { await redeem(encoded) }
    }

    private func redeem(_ encoded: String) async {
        pasteButton.isEnabled = false
        defer { pasteButton.isEnabled = true }
        do {
            let invitation = try PairingInvitation.decode(encoded)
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
            pasteButton.isHidden = true
        case let .paired(pairing):
            statusLabel.text = "Paired with \(pairing.macName)"
            pasteButton.isHidden = true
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
                pasteButton.isHidden = true
            } catch PairingTransportError.invalidPeerIdentity {
                showPairingError("This Mac’s identity changed. Pair again with a new invitation.")
            } catch {
                statusLabel.text = "Couldn’t reach \(pairing.macName). Check Wi-Fi and try again."
            }
        }
    }

    private func showPairingError(_ message: String) {
        statusLabel.text = message
        pasteButton.isHidden = false
    }
}
