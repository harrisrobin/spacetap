import AVFoundation
import SpaceTapCore
import UIKit
import UniformTypeIdentifiers

final class WorkspaceViewController: UIViewController {
    private let pairingHeading = UILabel()
    let statusLabel = UILabel()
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
    private var remoteHealth: RemoteHealthController?
    private var panelIsActive = false
    private var awaitingLocalNetworkPermission = false
    let liveMap = LiveMapView()
    let previousWorkspace = PreviousWorkspaceButton()
    private let icons = AppIconCache()
    private var centeredLayout: [NSLayoutConstraint] = []
    private var mapLayout: [NSLayoutConstraint] = []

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

        pairingHeading.text = "Pair with Mac"
        pairingHeading.font = .preferredFont(forTextStyle: .largeTitle)
        pairingHeading.textAlignment = .center
        statusLabel.adjustsFontForContentSizeCategory = true
        previousWorkspace.isHidden = true
        previousWorkspace.isEnabled = false
        previousWorkspace.onPress = { [weak self] in self?.remoteHealth?.tap(.previousWorkspace) }
        let stack = UIStackView(arrangedSubviews: [pairingHeading, statusLabel, previousWorkspace, scanButton, pasteControl])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        liveMap.translatesAutoresizingMaskIntoConstraints = false
        liveMap.isHidden = true
        liveMap.icon = { [icons] key in icons.image(for: key) }
        liveMap.onTap = { [weak self] target in self?.remoteHealth?.tap(target) }
        view.addSubview(liveMap)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -24),
            liveMap.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            liveMap.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            liveMap.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        centeredLayout = [stack.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor)]
        // With a map below it, the status stays pinned above the scrolling rows.
        mapLayout = [
            stack.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: 16),
            liveMap.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
        ]
        NSLayoutConstraint.activate(centeredLayout)
        setPairingEnabled(false)
        pairingRecovery.resume { [weak self] state in
            guard let self else { return }
            if case .noPendingAttempt = state {
                setPairingEnabled(true)
                reconnectSavedPairing()
            } else {
                apply(state)
            }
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
        guard scanButton.isEnabled, !scanButton.isHidden else { return }
        setPairingEnabled(false)
        scanner?.stop()
        redeem(input)
    }

    private func redeem(_ input: PairingInvitationInput) {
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
            beginHealth(using: pairing)
        case .localNetworkDenied:
            awaitingLocalNetworkPermission = true
            showPairingError("Local Network access denied. Enable Space Tap in Settings, then try again.")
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
        setPairingActionsHidden(true)
        beginHealth(using: pairing)
    }

    func panelBecameActive() {
        panelIsActive = true
        if awaitingLocalNetworkPermission {
            awaitingLocalNetworkPermission = false
            setPairingEnabled(false)
            pairingRecovery.resume { [weak self] state in self?.apply(state) }
        }
        remoteHealth?.start()
    }

    func panelEnteredBackground() {
        panelIsActive = false
        scanner?.stop()
        remoteHealth?.stop()
    }

    private func beginHealth(using pairing: SavedPairing?) {
        guard let pairing else { return }
        remoteHealth?.stop()
        showMap(.hidden)
        remoteHealth = RemoteHealthController(pairing: pairing, icons: icons) { [weak self] label in
            self?.statusLabel.text = label
        } credentialWasRejected: { [weak self] in
            self?.pairingWasRevoked()
        } identityChanged: { [weak self] in
            self?.showPairingError("This Mac’s identity changed. Pair again with a new invitation.")
        }
        remoteHealth?.mapDidChange = { [weak self] map in self?.showMap(map) }
        remoteHealth?.iconsDidArrive = { [weak self] keys in self?.liveMap.iconsArrived(keys) }
        remoteHealth?.tapsDidChange = { [weak self] taps in self?.showTaps(taps) }
        if panelIsActive { remoteHealth?.start() }
    }

    func showMap(_ presentation: LiveMapPresentation) {
        let rows: LiveMapRows? = switch presentation {
        case .hidden: nil
        case let .shown(map), let .dimmed(map): LiveMapRows(map: map)
        }
        liveMap.show(rows)
        liveMap.isDimmed = if case .dimmed = presentation { true } else { false }
        let visible = rows != nil
        previousWorkspace.isHidden = !visible
        guard liveMap.isHidden == visible else { return }
        // A map means a pairing: the header keeps its room for the status and Previous Workspace.
        if visible { setPairingActionsHidden(true) }
        liveMap.isHidden = !visible
        NSLayoutConstraint.deactivate(visible ? centeredLayout : mapLayout)
        NSLayoutConstraint.activate(visible ? mapLayout : centeredLayout)
    }

    func showTaps(_ taps: TapAvailability) {
        liveMap.showTaps(taps)
        previousWorkspace.show(taps)
    }

    private func pairingWasRevoked() {
        let persistence = KeychainPairingRecoveryPersistence(
            keychain: .init(service: "org.spacetap.panel.pairing")
        )
        try? persistence.removePending()
        try? persistence.removePairing()
        remoteHealth = nil
        icons.removeAll()
        showMap(.hidden)
        showPairingError("Access was revoked. Create a new invitation on the Mac.")
    }

    private func setPairingEnabled(_ enabled: Bool) {
        scanButton.isEnabled = enabled
        pasteControl.isEnabled = enabled
    }

    private func showPairingError(_ message: String) {
        setPairingEnabled(true)
        statusLabel.text = message
        setPairingActionsHidden(false)
    }

    private func setPairingActionsHidden(_ hidden: Bool) {
        pairingHeading.isHidden = hidden
        scanButton.isHidden = hidden
        pasteControl.isHidden = hidden
    }
}
