import SpaceTapCore
import UIKit

final class WorkspaceViewController: UIViewController {
    private let statusLabel = UILabel()
    private let pasteButton = UIButton(type: .system)
    private let pairingStore = KeychainSavedPairingStore(keychain: .init(service: "org.spacetap.panel.pairing"))
    private let identityStore = KeychainDeviceIdentityStore(keychain: .init(service: "org.spacetap.panel.device"))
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
        reconnectSavedPairing()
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
            let response = try await connection.request(
                .redeem(device: .init(id: deviceID, name: UIDevice.current.name), invitationSecret: invitation.secret),
                fallback: .hostPort(host: invitation.host, port: invitation.port),
                pinnedFingerprint: invitation.fingerprint
            )
            guard case let .paired(macID, macName, credential) = response else {
                if case let .rejected(reason) = response { throw PairingTransportError.rejected(reason) }
                throw PairingTransportError.invalidMessage
            }
            try pairingStore.save(.init(
                macID: macID, macName: macName, host: invitation.host, port: invitation.port,
                fingerprint: invitation.fingerprint, deviceID: deviceID, credential: credential
            ))
            statusLabel.text = "Paired with \(macName)"
            pasteButton.isHidden = true
        } catch PairingTransportError.invalidPeerIdentity {
            showPairingError("This Mac’s identity does not match the invitation. Pair again with a new invitation.")
        } catch {
            showPairingError("The invitation could not be used. Create a new invitation on the Mac and try again.")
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
