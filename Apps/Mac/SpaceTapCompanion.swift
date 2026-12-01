import AppKit

@main
enum SpaceTapCompanion {
    static func main() {
        let app = NSApplication.shared
        let delegate = CompanionDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class CompanionDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var healthItem: NSMenuItem?
    private let health = SpacemanHealthPresentation(source: InstalledSpacemanHealthSource())
    private lazy var workspaceMap = WorkspaceMapWindowController(
        source: InstalledSpacemanSnapshotSource(),
        health: health
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "ipad", accessibilityDescription: "Space Tap")

        let menu = NSMenu()
        menu.addItem(withTitle: "No iPad connected", action: nil, keyEquivalent: "")
        let healthItem = menu.addItem(withTitle: health.status.label, action: nil, keyEquivalent: "")
        self.healthItem = healthItem
        menu.addItem(.separator())
        let showMap = menu.addItem(withTitle: "Show Workspace Map", action: #selector(showWorkspaceMap), keyEquivalent: "")
        showMap.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Space Tap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.delegate = self
        item.menu = menu
        statusItem = item
        health.statusDidChange = { [weak self] status in
            self?.healthItem?.title = status.label
            self?.workspaceMap.healthDidChange(status)
        }
    }

    @objc private func showWorkspaceMap() {
        workspaceMap.show()
    }

    func menuWillOpen(_ menu: NSMenu) {
        health.surfaceOpened(.menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        health.surfaceClosed(.menu)
    }
}
