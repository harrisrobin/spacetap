import AVFoundation
import SpaceTapCore
import UIKit
import UniformTypeIdentifiers

final class WorkspaceViewController: UIViewController {
    private let pairingHeading = UILabel()
    /// Pairing and connection messages in the middle of the panel when no map shows.
    let messageLabel = UILabel()
    private let scanButton = UIButton(configuration: .filled())
    private let pasteControl: UIPasteControl = {
        var configuration = UIPasteControl.Configuration()
        configuration.displayMode = .labelOnly
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = PanelTheme.tile
        configuration.baseForegroundColor = PanelTheme.text
        return UIPasteControl(configuration: configuration)
    }()
    private var scanner: CameraInvitationScanner?
    private let pairingStore = KeychainSavedPairingStore(keychain: .init(service: "org.spacetap.panel.pairing"))
    private let identityStore = KeychainDeviceIdentityStore(keychain: .init(service: "org.spacetap.panel.device"))
    private let pairingRecovery = IPadPairingRecovery()
    private var remoteHealth: RemoteHealthController?
    private var panelIsActive = false
    private var sceneIsForegroundActive = false
    private var awaitingLocalNetworkPermission = false
    let liveMap = LiveMapView()
    let agentConsole = AgentConsoleView()
    /// The map runs to the panel's bottom, or ends 12 points above the console.
    private var mapToBottom: NSLayoutConstraint!
    private var mapToConsole: NSLayoutConstraint!
    private var consoleMargins: [NSLayoutConstraint] = []
    private var consoleBottom: NSLayoutConstraint!
    private var consoleHeight: NSLayoutConstraint!
    /// What the Mac last said about its agents.
    private var agentState: AgentConsoleState = .absent
    let statusControl = StatusControl()
    let previousWorkspace = PreviousWorkspaceButton()
    /// “Moved Safari to 4” with Undo, in the top bar, or under it at compact widths.
    let movedCapsule = MovedCapsule()
    private var capsuleInBar: [NSLayoutConstraint] = []
    private var capsuleUnderBar: [NSLayoutConstraint] = []
    private let topBar = UIView()
    private let centre = UIStackView()
    let lockedView = UIStackView()
    private let icons = AppIconCache()
    private var topBarMargins: [NSLayoutConstraint] = []
    private(set) var mapPresentation: LiveMapPresentation = .hidden
    /// Whether the health of a pairing is being followed, so the top bar shows.
    private var followsHealth = false
    /// Keeps the iPad awake while any panel scene asks. Tests give each panel their own.
    var stayAwake = StayAwake.shared
    /// This panel wants the iPad awake.
    private(set) var idleTimerDisabled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = PanelTheme.background
        messageLabel.text = "No Mac connected"
        messageLabel.font = PanelTheme.font(17, .regular, style: .body)
        messageLabel.textColor = PanelTheme.secondaryText
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true
        var scan = UIButton.Configuration.filled()
        scan.title = "Scan Invitation"
        scan.cornerStyle = .capsule
        scan.baseBackgroundColor = PanelTheme.tile
        scan.baseForegroundColor = PanelTheme.text
        scan.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        scan.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = PanelTheme.buttonFont()
            return attributes
        }
        scanButton.configuration = scan
        scanButton.addTarget(self, action: #selector(scanInvitation), for: .touchUpInside)
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier])
        pasteControl.target = self

        pairingHeading.text = "Pair with Mac"
        pairingHeading.font = PanelTheme.font(28, .bold, style: .title1)
        pairingHeading.textColor = PanelTheme.text
        pairingHeading.adjustsFontForContentSizeCategory = true
        pairingHeading.textAlignment = .center
        for view in [pairingHeading, messageLabel, scanButton, pasteControl] as [UIView] { centre.addArrangedSubview(view) }
        centre.axis = .vertical
        centre.alignment = .center
        centre.spacing = 20
        centre.setCustomSpacing(12, after: pairingHeading)
        centre.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(centre)

        buildLockedView()
        lockedView.isHidden = true

        previousWorkspace.isEnabled = false
        previousWorkspace.motion = liveMap.motion
        previousWorkspace.onPress = { [weak self] in self?.remoteHealth?.tap(.previousWorkspace) }
        statusControl.motion = liveMap.motion
        statusControl.translatesAutoresizingMaskIntoConstraints = false
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(statusControl)
        topBar.addSubview(previousWorkspace)
        topBar.isHidden = true
        view.addSubview(topBar)

        liveMap.translatesAutoresizingMaskIntoConstraints = false
        liveMap.isHidden = true
        liveMap.icon = { [icons] key in icons.image(for: key) }
        liveMap.onTap = { [weak self] target in self?.remoteHealth?.tap(target) }
        liveMap.onRefusedPress = { [weak self] in self?.statusControl.pulse() }
        liveMap.waitingDidChange = { [weak self] waiting in self?.previousWorkspace.isWaiting = waiting }
        liveMap.onRename = { [weak self] card in self?.rename(card) }
        view.addSubview(liveMap)
        agentConsole.translatesAutoresizingMaskIntoConstraints = false
        agentConsole.motion = liveMap.motion
        agentConsole.onTap = { [weak self] target in self?.remoteHealth?.tap(target) }
        agentConsole.onRefusedPress = { [weak self] in self?.statusControl.pulse() }
        agentConsole.presentSheet = { [weak self] sheet in self?.present(sheet, animated: true) }
        agentConsole.heightDidChange = { [weak self] in self?.view.setNeedsLayout() }
        agentConsole.now = { [weak self] in self?.remoteHealth?.clockNow ?? .zero }
        agentConsole.sleepFor = { [weak self] duration in try await self?.liveMap.sleepFor(duration) }
        agentConsole.followLines = { [weak self] agentID in self?.remoteHealth?.followLines(of: agentID) }
        agentConsole.onAnswer = { [weak self] id, answer in self?.remoteHealth?.answer(id, answer) }
        view.addSubview(agentConsole)
        liveMap.moves.onMove = { [weak self] tile, destination, app in self?.remoteHealth?.move(tile, to: destination, appName: app) }
        liveMap.moves.presentSheet = { [weak self] sheet in
            guard let self, self.presentedViewController == nil else { return }
            self.present(sheet, animated: true)
        }
        // Like any press that cannot work now, a refused Undo pulses the status.
        movedCapsule.onUndo = { [weak self] in
            guard let self, let remoteHealth = self.remoteHealth, !remoteHealth.undoMove() else { return }
            self.statusControl.pulse()
        }
        view.addSubview(movedCapsule)
        let safeArea = view.safeAreaLayoutGuide
        let capsuleCentre = movedCapsule.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor)
        capsuleCentre.priority = .defaultHigh
        NSLayoutConstraint.activate([
            capsuleCentre,
            movedCapsule.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 16),
            safeArea.trailingAnchor.constraint(greaterThanOrEqualTo: movedCapsule.trailingAnchor, constant: 16),
        ])
        capsuleInBar = [
            movedCapsule.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            movedCapsule.leadingAnchor.constraint(greaterThanOrEqualTo: statusControl.trailingAnchor, constant: 12),
            previousWorkspace.leadingAnchor.constraint(greaterThanOrEqualTo: movedCapsule.trailingAnchor, constant: 12),
        ]
        capsuleUnderBar = [movedCapsule.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8)]
        NSLayoutConstraint.activate(capsuleInBar)
        mapToBottom = liveMap.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        mapToConsole = liveMap.bottomAnchor.constraint(equalTo: agentConsole.topAnchor, constant: -AgentConsoleMetrics.mapGap)
        consoleMargins = [
            agentConsole.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 24),
            safeArea.trailingAnchor.constraint(equalTo: agentConsole.trailingAnchor, constant: 24),
        ]
        // Above the bottom edge, and never under the home indicator.
        consoleBottom = view.bottomAnchor.constraint(equalTo: agentConsole.bottomAnchor, constant: AgentConsoleMetrics.cardBottom)
        consoleBottom.priority = .init(999)
        consoleHeight = agentConsole.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate(consoleMargins + [
            consoleBottom, consoleHeight, mapToBottom,
            agentConsole.bottomAnchor.constraint(lessThanOrEqualTo: safeArea.bottomAnchor),
        ])
        topBarMargins = [
            topBar.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 24),
            safeArea.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: 24),
        ]
        NSLayoutConstraint.activate(topBarMargins + [
            topBar.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: 14),
            statusControl.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            statusControl.topAnchor.constraint(equalTo: topBar.topAnchor),
            statusControl.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            statusControl.trailingAnchor.constraint(lessThanOrEqualTo: previousWorkspace.leadingAnchor, constant: -12),
            previousWorkspace.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            previousWorkspace.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            liveMap.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            liveMap.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            liveMap.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 10),
            centre.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            centre.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor),
            centre.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            safeArea.trailingAnchor.constraint(greaterThanOrEqualTo: centre.trailingAnchor, constant: 24),
            lockedView.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            lockedView.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor, constant: -30),
            lockedView.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            safeArea.trailingAnchor.constraint(greaterThanOrEqualTo: lockedView.trailingAnchor, constant: 24),
        ])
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The panel's own width decides, never the size class, so Split View
        // and Slide Over get the same rule.
        let compact = view.safeAreaLayoutGuide.layoutFrame.width < 500
        let margin: CGFloat = compact ? 16 : 24
        if topBarMargins.first?.constant != margin { topBarMargins.forEach { $0.constant = margin } }
        statusControl.isCompact = compact
        previousWorkspace.isCompact = compact
        // Under 500 points the capsule sits 8 points below the top bar.
        if capsuleUnderBar.first?.isActive != compact {
            NSLayoutConstraint.deactivate(compact ? capsuleInBar : capsuleUnderBar)
            NSLayoutConstraint.activate(compact ? capsuleUnderBar : capsuleInBar)
        }
        layOutConsole()
    }

    /// A card at 900 points and wider, one bar otherwise and at accessibility
    /// text sizes. The map ends where the console begins.
    private func layOutConsole() {
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        let margin: CGFloat = width < 500 ? 16 : 24
        if consoleMargins.first?.constant != margin { consoleMargins.forEach { $0.constant = margin } }
        let card = AgentConsole.isCard(
            width: width, accessibilityText: traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        )
        agentConsole.setCard(card)
        let bottom = card ? AgentConsoleMetrics.cardBottom : AgentConsoleMetrics.barBottom
        if consoleBottom.constant != bottom { consoleBottom.constant = bottom }
        let height = agentConsole.preferredHeight
        if consoleHeight.constant != height { consoleHeight.constant = height }
        let shows = !agentConsole.isHidden
        if mapToConsole.isActive != shows {
            mapToBottom.isActive = !shows
            mapToConsole.isActive = shows
        }
    }

    /// The system alert that names a workspace: a field holding its name,
    /// Save, Cancel, and Remove Name when it has one.
    func rename(_ card: LiveMapCards.Card) {
        guard presentedViewController == nil else { return }
        present(renameAlert(for: card), animated: true)
    }

    func renameAlert(for card: LiveMapCards.Card) -> UIAlertController {
        let alert = UIAlertController(title: card.title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = card.name
            field.placeholder = "Name"
            field.autocapitalizationType = .words
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            // At most 24 characters, as the Mac keeps it.
            field.addAction(UIAction { action in
                guard let field = action.sender as? UITextField, let text = field.text, text.count > WorkspaceName.limit else { return }
                field.text = String(text.prefix(WorkspaceName.limit))
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if card.name != nil {
            alert.addAction(UIAlertAction(title: "Remove Name", style: .destructive) { [weak self] _ in
                self?.remoteHealth?.nameWorkspace(display: card.displayID, label: card.label, name: nil)
            })
        }
        let save = UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text
            self?.remoteHealth?.nameWorkspace(display: card.displayID, label: card.label, name: text)
        }
        alert.addAction(save)
        alert.preferredAction = save
        return alert
    }

    /// Shows the agents under the map, or takes the console away.
    func showAgents(_ state: AgentConsoleState) {
        agentState = state
        updateScreens()
    }

    private func buildLockedView() {
        let lock = UIImageView(image: UIImage(systemName: "lock"))
        lock.tintColor = PanelTheme.glyph
        lock.preferredSymbolConfiguration = .init(pointSize: 40, weight: .light)
        let title = UILabel()
        title.text = "Mac locked"
        title.font = PanelTheme.font(19, .semibold, style: .title3)
        title.textColor = PanelTheme.text
        let detail = UILabel()
        detail.text = "The map comes back when you unlock."
        detail.font = PanelTheme.font(14, .regular, style: .subheadline)
        detail.textColor = PanelTheme.tertiaryText
        detail.numberOfLines = 0
        detail.textAlignment = .center
        for label in [title, detail] { label.adjustsFontForContentSizeCategory = true }
        for view in [lock, title, detail] as [UIView] { lockedView.addArrangedSubview(view) }
        lockedView.axis = .vertical
        lockedView.alignment = .center
        lockedView.spacing = 10
        lockedView.setCustomSpacing(14, after: lock)
        lockedView.translatesAutoresizingMaskIntoConstraints = false
        lockedView.isAccessibilityElement = true
        lockedView.accessibilityLabel = "Mac locked. The map comes back when you unlock."
        view.addSubview(lockedView)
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
            messageLabel.text = "Connecting to Mac…"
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
            messageLabel.text = "Pairing accepted or interrupted. Reconnecting…"
            setPairingActionsHidden(true)
        case let .paired(pairing):
            messageLabel.text = "Paired with \(pairing.macName)"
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
        messageLabel.text = "Connecting to \(pairing.macName)…"
        setPairingActionsHidden(true)
        beginHealth(using: pairing)
    }

    func panelBecameActive() {
        panelIsActive = true
        sceneIsForegroundActive = true
        updateIdleTimer()
        if awaitingLocalNetworkPermission {
            awaitingLocalNetworkPermission = false
            setPairingEnabled(false)
            pairingRecovery.resume { [weak self] state in self?.apply(state) }
        }
        remoteHealth?.start()
    }

    /// The scene is no longer foreground-active: auto-lock works normally again.
    func panelWillResignActive() {
        sceneIsForegroundActive = false
        updateIdleTimer()
    }

    func panelEnteredBackground() {
        panelIsActive = false
        sceneIsForegroundActive = false
        updateIdleTimer()
        scanner?.stop()
        remoteHealth?.stop()
    }

    private func beginHealth(using pairing: SavedPairing?) {
        guard let pairing else { return }
        remoteHealth?.stop()
        showMap(.hidden)
        followsHealth = true
        remoteHealth = RemoteHealthController(pairing: pairing, icons: icons) { [weak self] status in
            self?.showStatus(status)
        } credentialWasRejected: { [weak self] in
            self?.pairingWasRevoked()
        } identityChanged: { [weak self] in
            self?.followsHealth = false
            self?.showPairingError("This Mac’s identity changed. Pair again with a new invitation.")
        }
        remoteHealth?.mapDidChange = { [weak self] map in self?.showMap(map) }
        remoteHealth?.iconsDidArrive = { [weak self] keys in self?.liveMap.iconsArrived(keys) }
        remoteHealth?.tapsDidChange = { [weak self] taps in self?.showTaps(taps) }
        remoteHealth?.movedDidChange = { [weak self] notice in self?.showMoved(notice) }
        remoteHealth?.agentsDidChange = { [weak self] agents in self?.showAgents(agents) }
        remoteHealth?.consoleDidChange = { [weak self] features in self?.agentConsole.showFeatures(features) }
        remoteHealth?.linesDidChange = { [weak self] lines in self?.agentConsole.showLines(lines) }
        remoteHealth?.answerDidChange = { [weak self] id in self?.agentConsole.showAnswering(id) }
        if panelIsActive { remoteHealth?.start() }
    }

    func showMap(_ presentation: LiveMapPresentation) {
        mapPresentation = presentation
        let cards: LiveMapCards? = switch presentation {
        case .hidden: nil
        case let .shown(map), let .dimmed(map): LiveMapCards(map: map)
        }
        liveMap.show(cards)
        liveMap.isDimmed = if case .dimmed = presentation { true } else { false }
        // A map means a pairing: the pairing actions give way to it.
        if cards != nil { setPairingActionsHidden(true) }
        liveMap.isHidden = cards == nil
        updateScreens()
        updateIdleTimer()
    }

    /// Shows the status in the top bar. VoiceOver reads its joined label.
    func showStatus(_ status: RemoteStatus) {
        // Only a followed pairing reports a status.
        followsHealth = true
        statusControl.show(status)
        messageLabel.text = status.label
        updateScreens()
    }

    /// The top bar while a pairing's health is followed; the lock while the
    /// Mac is locked; the pairing screen or a message when no map shows.
    private func updateScreens() {
        let mapShows = !liveMap.isHidden
        let locked = !mapShows && followsHealth && statusControl.status.words == "Mac locked"
        topBar.isHidden = !followsHealth
        previousWorkspace.isHidden = !mapShows
        lockedView.isHidden = !locked
        centre.isHidden = mapShows || locked
        // The console belongs to a map: no map, no console.
        agentConsole.show(mapShows ? agentState : .absent)
        movedCapsule.isHidden = movedCapsule.notice == nil || !mapShows
        view.setNeedsLayout()
    }

    /// The iPad does not auto-lock while the panel is the active scene and
    /// shows a trusted map. Anything else restores normal auto-lock at once.
    private func updateIdleTimer() {
        let disabled = sceneIsForegroundActive && { if case .shown = mapPresentation { true } else { false } }()
        idleTimerDisabled = disabled
        stayAwake.set(disabled, for: self)
    }

    /// “Moved Safari to 4” with Undo, or nothing.
    func showMoved(_ notice: MovedNotice?) {
        movedCapsule.show(notice)
        updateScreens()
    }

    func showTaps(_ taps: TapAvailability) {
        liveMap.showTaps(taps)
        agentConsole.showTaps(taps)
        previousWorkspace.show(taps)
    }

    private func pairingWasRevoked() {
        let persistence = KeychainPairingRecoveryPersistence(
            keychain: .init(service: "org.spacetap.panel.pairing")
        )
        try? persistence.removePending()
        try? persistence.removePairing()
        remoteHealth = nil
        followsHealth = false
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
        messageLabel.text = message
        setPairingActionsHidden(false)
        updateScreens()
    }

    private func setPairingActionsHidden(_ hidden: Bool) {
        pairingHeading.isHidden = hidden
        scanButton.isHidden = hidden
        pasteControl.isHidden = hidden
    }
}
