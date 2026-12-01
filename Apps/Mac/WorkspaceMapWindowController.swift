import AppKit

@MainActor
final class WorkspaceMapWindowController: NSWindowController {
    private let refreshModel: WorkspaceMapRefresh
    private let health: SpacemanHealthPresentation
    private let content = NSStackView()
    private let capturedLabel = NSTextField(labelWithString: "")
    private let healthLabel = NSTextField(labelWithString: "Checking Spaceman…")
    private var observers: [NSObjectProtocol] = []
    var mapDidRender: (() -> Void)?

    init(
        source: any WorkspaceMapSnapshotSource,
        health: SpacemanHealthPresentation,
        session: any WorkspaceMapSessionSource = CurrentMacSessionSource()
    ) {
        refreshModel = WorkspaceMapRefresh(source: source, session: session)
        self.health = health
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.title = "Workspace Map"
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
        super.init(window: window)
        window.delegate = self
        configureContent()
        healthLabel.stringValue = health.status.label
        refreshModel.stateDidChange = { [weak self] state in self?.render(state) }
        observeSessionChanges()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        if window?.isVisible != true {
            health.surfaceOpened(.workspaceMap)
        }
        refresh()
        window?.orderFront(nil)
        window?.center()
    }

    private func configureContent() {
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        let labels = NSStackView(views: [capturedLabel, healthLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        let header = NSStackView(views: [labels, NSView(), refresh])
        header.orientation = .horizontal
        header.alignment = .centerY
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 16
        content.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentView.documentView = content
        window?.contentView = scroll
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor, constant: 20),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -40),
        ])
    }

    func healthDidChange(_ status: SpacemanHealthStatus) {
        healthLabel.stringValue = status.label
    }

    @objc private func refresh() {
        Task { await refreshModel.capture() }
    }

    private func observeSessionChanges() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshModel.sessionBecameUnavailable() }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.verifySessionIfVisible() }
        })
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(sessionLocked),
            name: .init("com.apple.screenIsLocked"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(verifySessionIfVisible),
            name: .init("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    @objc private func sessionLocked() {
        refreshModel.sessionBecameUnavailable()
    }

    @objc private func verifySessionIfVisible() {
        if window?.isVisible == true { refresh() }
    }

    private func render(_ state: WorkspaceMapRefreshState) {
        switch state {
        case .unavailable:
            renderUnavailable()
        case let .snapshot(snapshot, refreshFailed):
            render(snapshot, refreshFailed: refreshFailed)
        case .masked:
            renderMasked()
        }
        mapDidRender?()
    }

    private func render(_ snapshot: WorkspaceMapSnapshot, refreshFailed: Bool) {
        clearMap()
        capturedLabel.stringValue = WorkspaceMapPresentation.header(snapshot, refreshFailed: refreshFailed)
        for display in snapshot.displays {
            let title = NSTextField(labelWithString: display.name)
            title.font = .preferredFont(forTextStyle: .headline)
            content.addArrangedSubview(title)
            for workspace in display.workspaces {
                content.addArrangedSubview(WorkspaceCard(workspace: workspace))
            }
        }
    }

    private func renderUnavailable() {
        clearMap()
        capturedLabel.stringValue = WorkspaceMapPresentation.unavailableTitle
        let retry = NSButton(title: WorkspaceMapPresentation.retryTitle, target: self, action: #selector(refresh))
        content.addArrangedSubview(retry)
    }

    private func renderMasked() {
        clearMap()
        capturedLabel.stringValue = "Workspace map hidden while this Mac is locked or another user is active"
        let retry = NSButton(title: "Verify Session", target: self, action: #selector(refresh))
        content.addArrangedSubview(retry)
    }

    private func clearMap() {
        for view in content.arrangedSubviews.dropFirst() {
            content.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

extension WorkspaceMapWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        health.surfaceClosed(.workspaceMap)
    }
}

private final class WorkspaceCard: NSView {
    init(workspace: WorkspaceMapWorkspace) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Workspace \(workspace.label)")
        wantsLayer = true
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 8

        let state = workspace.isOnScreen ? " · On screen" : ""
        let layout = workspace.isFullscreenLayout ? " · Fullscreen Layout" : ""
        let label = NSTextField(labelWithString: "Workspace \(workspace.label)\(state)\(layout)")
        label.font = .preferredFont(forTextStyle: .headline)
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 640),
            heightAnchor.constraint(equalToConstant: workspace.isFullscreenLayout
                ? max(190, 54 + Double(workspace.tiles.count) * 28)
                : 190),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        ])
        for (index, tile) in workspace.tiles.enumerated() {
            let view = NSTextField(wrappingLabelWithString: workspace.isFullscreenLayout
                ? WorkspaceMapPresentation.fullscreenTileLabel(tile)
                : tile.appName)
            view.alignment = .center
            view.drawsBackground = true
            view.backgroundColor = .controlBackgroundColor
            view.wantsLayer = true
            view.layer?.borderColor = (tile.isFocused ? NSColor.keyboardFocusIndicatorColor : NSColor.quaternaryLabelColor).cgColor
            view.layer?.borderWidth = tile.isFocused ? 3 : 1
            let slot = tile.slotID.map { ", slot \($0)" } ?? ""
            view.toolTip = "\(tile.appName)\(slot)\(tile.isFocused ? ", focused" : "")"
            let horizontal = tile.frame.x + tile.frame.width / 2 < 0.34 ? "left" :
                (tile.frame.x + tile.frame.width / 2 > 0.66 ? "right" : "center")
            let vertical = tile.frame.y + tile.frame.height / 2 < 0.34 ? "top" :
                (tile.frame.y + tile.frame.height / 2 > 0.66 ? "bottom" : "middle")
            let focus = tile.isFocused ? ", focused" : ""
            view.setAccessibilityLabel("Workspace \(workspace.label), \(tile.appName), \(horizontal) \(vertical)\(slot)\(focus)")
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            if workspace.isFullscreenLayout {
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                    view.topAnchor.constraint(equalTo: topAnchor, constant: 42 + Double(index) * 28),
                    view.widthAnchor.constraint(equalToConstant: 616),
                    view.heightAnchor.constraint(equalToConstant: 24),
                ])
            } else {
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + tile.frame.x * 616),
                    view.topAnchor.constraint(equalTo: topAnchor, constant: 42 + tile.frame.y * 136),
                    view.widthAnchor.constraint(equalToConstant: max(1, tile.frame.width * 616 - 4)),
                    view.heightAnchor.constraint(equalToConstant: max(1, tile.frame.height * 136 - 4)),
                ])
            }
        }
        if workspace.tiles.isEmpty {
            let detail = NSTextField(labelWithString: WorkspaceMapPresentation.emptyDetail(workspace))
            detail.textColor = .secondaryLabelColor
            addSubview(detail)
            detail.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                detail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                detail.topAnchor.constraint(equalTo: topAnchor, constant: 48),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

nonisolated enum WorkspaceMapPresentation {
    static let unavailableTitle = "Workspace map unavailable"
    static let retryTitle = "Retry"

    static func header(_ snapshot: WorkspaceMapSnapshot, refreshFailed: Bool) -> String {
        let time = snapshot.capturedAt.formatted(date: .omitted, time: .standard)
        return refreshFailed ? "Refresh failed · showing capture from \(time)" : "Captured \(time)"
    }

    static func emptyDetail(_ workspace: WorkspaceMapWorkspace) -> String {
        workspace.tileDetailsAvailable ? "No tiled windows" : "Tile details unavailable"
    }

    static func fullscreenTileLabel(_ tile: WorkspaceMapTile) -> String {
        tile.slotID.map { "\(tile.appName) · Slot \($0)" } ?? tile.appName
    }
}
