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

private final class CompanionDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let workspaceMap = WorkspaceMapWindowController(source: InstalledSpacemanSnapshotSource())

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "ipad", accessibilityDescription: "Space Tap")

        let menu = NSMenu()
        menu.addItem(withTitle: "No iPad connected", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let showMap = menu.addItem(withTitle: "Show Workspace Map", action: #selector(showWorkspaceMap), keyEquivalent: "")
        showMap.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Space Tap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu
        statusItem = item
    }

    @objc private func showWorkspaceMap() {
        workspaceMap.show()
    }
}
