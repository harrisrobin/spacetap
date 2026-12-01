import AppKit

@MainActor
final class WorkspaceMapWindowController: NSWindowController {
    private let source: WorkspaceMapSnapshotSource
    private let content = NSStackView()
    private let capturedLabel = NSTextField(labelWithString: "")

    init(source: WorkspaceMapSnapshotSource) {
        self.source = source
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
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        if !window!.isVisible { refresh() }
        window?.orderFront(nil)
        window?.center()
    }

    private func configureContent() {
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        let header = NSStackView(views: [capturedLabel, NSView(), refresh])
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

    @objc private func refresh() {
        do {
            render(try source.capture())
        } catch {
            renderError(error)
        }
    }

    private func render(_ snapshot: WorkspaceMapSnapshot) {
        clearMap()
        capturedLabel.stringValue = "Captured \(snapshot.capturedAt.formatted(date: .omitted, time: .standard))"
        for display in snapshot.displays {
            let title = NSTextField(labelWithString: display.name)
            title.font = .preferredFont(forTextStyle: .headline)
            content.addArrangedSubview(title)
            for workspace in display.workspaces {
                content.addArrangedSubview(WorkspaceCard(workspace: workspace))
            }
        }
    }

    private func renderError(_ error: Error) {
        clearMap()
        capturedLabel.stringValue = "Workspace map unavailable"
        let message = NSTextField(wrappingLabelWithString: error.localizedDescription)
        message.textColor = .secondaryLabelColor
        content.addArrangedSubview(message)
        let retry = NSButton(title: "Retry", target: self, action: #selector(refresh))
        content.addArrangedSubview(retry)
    }

    private func clearMap() {
        for view in content.arrangedSubviews.dropFirst() {
            content.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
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

        let label = NSTextField(labelWithString: "Workspace \(workspace.label)")
        label.font = .preferredFont(forTextStyle: .headline)
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 640),
            heightAnchor.constraint(equalToConstant: 190),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        ])
        for tile in workspace.tiles {
            let view = NSTextField(wrappingLabelWithString: tile.appName)
            view.alignment = .center
            view.drawsBackground = true
            view.backgroundColor = .controlBackgroundColor
            view.wantsLayer = true
            view.layer?.borderColor = NSColor.quaternaryLabelColor.cgColor
            view.layer?.borderWidth = 1
            view.toolTip = "\(tile.appName), slot \(tile.slotID)"
            let horizontal = tile.frame.x + tile.frame.width / 2 < 0.34 ? "left" :
                (tile.frame.x + tile.frame.width / 2 > 0.66 ? "right" : "center")
            let vertical = tile.frame.y + tile.frame.height / 2 < 0.34 ? "top" :
                (tile.frame.y + tile.frame.height / 2 > 0.66 ? "bottom" : "middle")
            view.setAccessibilityLabel("Workspace \(workspace.label), \(tile.appName), \(horizontal) \(vertical), slot \(tile.slotID)")
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + tile.frame.x * 616),
                view.topAnchor.constraint(equalTo: topAnchor, constant: 42 + tile.frame.y * 136),
                view.widthAnchor.constraint(equalToConstant: max(1, tile.frame.width * 616 - 4)),
                view.heightAnchor.constraint(equalToConstant: max(1, tile.frame.height * 136 - 4)),
            ])
        }
        if workspace.tiles.isEmpty {
            let detail = NSTextField(labelWithString: workspace.tileDetailsAvailable
                ? "No tiled windows"
                : "Tile details unavailable")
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
