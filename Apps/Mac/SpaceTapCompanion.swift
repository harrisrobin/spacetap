import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SpaceTapCommand
import SpaceTapCore

@main
enum SpaceTapCompanion {
    static func main() {
        let app = NSApplication.shared
        // Hosted tests create isolated listeners and Keychain records of their own.
        if ProcessInfo.processInfo.environment["SPACETAP_UNIT_TEST_HOST"] == "1" {
            app.run()
            return
        }
        let delegate = CompanionDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class CompanionDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var pairedDeviceItems: [NSMenuItem] = []
    private var healthItem: NSMenuItem?
    private var titlesItem: NSMenuItem?
    private var titlesNoteItem: NSMenuItem?
    private var lastLinesItem: NSMenuItem?
    private var answersItem: NSMenuItem?
    private let titleReader = AccessibilityWindowTitles()
    private static let signals = SignalAgentSource()
    private var commands: CommandSocketServer?
    private var pairing: MacPairingService?
    private var invitationWindow: (alert: NSAlert, encoded: String)?
    private let health = SpacemanHealthPresentation(
        source: InstalledSpacemanHealthSource(),
        mapReader: InstalledSpacemanMapReader(),
        session: CurrentMacSessionSource(),
        tapCommands: InstalledSpacemanTapDriver(),
        tapObserver: InstalledSpacemanTapDriver(),
        stateWatch: SpacemanFolderWatch.installed,
        agentSource: CombinedAgentSource(rex: RexAgentSource(), signals: CompanionDelegate.signals),
        signalSource: CompanionDelegate.signals,
        sessionChanges: MacSessionNotifications(),
        workspaceNames: WorkspaceNames(file: WorkspaceNames.installedFile),
        titleReader: AccessibilityWindowTitles()
    )
    private lazy var workspaceMap = WorkspaceMapWindowController(
        source: InstalledSpacemanSnapshotSource(),
        health: health
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            pairing = try MacPairingService { [health] requestID, observerID, heldMap, hold, agents in
                await health.remoteHealthRequested(
                    requestID: requestID, observerID: observerID, heldMap: heldMap, hold: hold, agents: agents
                )
            } iconProvider: { [health] iconKey in
                await health.appIconRequested(iconKey: iconKey)
            } tapProvider: { [health] tap, observerID in
                // Taps never bring the companion forward: only Spaceman moves focus.
                await health.remoteTapRequested(tap, observerID: observerID)
            } nameProvider: { [health] request, observerID in
                await health.remoteNameRequested(request, observerID: observerID)
            } linesProvider: { [health] request, observerID in
                await health.remoteLastLinesRequested(request, observerID: observerID)
            } answerProvider: { [health] request, observerID in
                await health.remoteAnswerRequested(request, observerID: observerID)
            } accessRevoked: { [health] observerID in
                health.remoteAccessRevoked(observerID: observerID)
            } moveProvider: { [health] move, observerID in
                // Like a tap, a move never brings the companion forward.
                await health.remoteMoveRequested(move, observerID: observerID)
            }
        } catch { pairing = nil }
        if let pairing {
            let macID = pairing.macID, macName = pairing.macName
            health.replyBound = { reply, outcome in
                MacPairingService.bounded(reply, macID: macID, macName: macName, outcome: outcome)
            }
            health.moveReplyBound = { reply, outcome, undo in
                MacPairingService.bounded(reply, macID: macID, macName: macName, move: outcome, undo: undo)
            }
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "ipad", accessibilityDescription: "Space Tap")

        let menu = NSMenu()
        let pair = menu.addItem(withTitle: "Pair an iPad", action: #selector(pairIPad), keyEquivalent: "")
        pair.target = self
        menu.addItem(.separator())
        let healthItem = menu.addItem(withTitle: health.statusLabel, action: nil, keyEquivalent: "")
        self.healthItem = healthItem
        menu.addItem(.separator())
        let showMap = menu.addItem(withTitle: "Show Workspace Map", action: #selector(showWorkspaceMap), keyEquivalent: "")
        showMap.target = self
        let link = menu.addItem(withTitle: "Link the spacetap Command…", action: #selector(linkCommand), keyEquivalent: "")
        link.target = self
        menu.addItem(.separator())
        let titles = menu.addItem(withTitle: "Show window titles on the iPad", action: #selector(toggleWindowTitles), keyEquivalent: "")
        titles.target = self
        titlesItem = titles
        let note = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        note.isEnabled = false
        titlesNoteItem = note
        updateTitlesItems()
        let lines = menu.addItem(withTitle: "Send agents’ last lines to the iPad", action: #selector(toggleLastLines), keyEquivalent: "")
        lines.target = self
        lastLinesItem = lines
        let answers = menu.addItem(withTitle: "Answer agents from the iPad", action: #selector(toggleAnswers), keyEquivalent: "")
        answers.target = self
        answersItem = answers
        updateConsoleItems()
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Space Tap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.delegate = self
        item.menu = menu
        statusItem = item
        if let pairing {
            Task { try? await pairing.start() }
        }
        // `spacetap` reaches the companion here whether or not an iPad watches.
        commands = CompanionCommands.start(path: CommandSocketServer.installedPath, health: health)
        health.statusDidChange = { [weak self] status in
            self?.healthItem?.title = self?.health.statusLabel ?? status.label
            self?.workspaceMap.healthDidChange(status)
        }
    }

    /// The setting's check mark, and a line saying why titles are not
    /// reaching the iPad. With titles off it asks macOS nothing.
    private func updateTitlesItems() {
        let availability = titleReader.availability
        titlesItem?.state = availability == .off ? .off : .on
        let note: String? = switch availability {
        case .off, .on: nil
        case .needsPermission: "Window titles need permission again"
        case .unavailable: "Window titles are unavailable on this Mac"
        }
        titlesNoteItem?.title = note ?? ""
        titlesNoteItem?.isHidden = note == nil
    }

    @objc private func toggleWindowTitles() {
        if WindowTitleSetting.isOn {
            WindowTitleSetting.set(false)
            health.windowTitleSettingChanged()
            updateTitlesItems()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Show window titles on the iPad?"
        alert.informativeText = """
        For apps with two or more windows on the map, each window's title goes to your paired iPads while they \
        watch and this Mac is unlocked. Titles are never stored or logged. Space Tap needs the Accessibility \
        permission to read them; macOS asks for it next.
        """
        alert.addButton(withTitle: "Show Titles")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        WindowTitleSetting.set(true)
        // Asks macOS to show its own permission prompt when the grant is missing
        // (the value of kAXTrustedCheckOptionPrompt, named by string for Swift 6).
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        health.windowTitleSettingChanged()
        updateTitlesItems()
    }

    /// Links the bundled `spacetap` into `~/.local/bin`, so a shell or a hook can run it.
    @objc private func linkCommand() {
        let alert = NSAlert()
        let link = CommandLink.defaultLink(home: FileManager.default.homeDirectoryForCurrentUser)
        let path = link.path(percentEncoded: false)
        if let command = CompanionCommands.bundledCommand,
           let outcome = try? CommandLink.link(link, to: command) {
            switch outcome {
            case .linked, .alreadyLinked:
                alert.messageText = "spacetap is linked"
                alert.informativeText = """
                Agents and hooks can run \(path). Add ~/.local/bin to your shell's PATH to type spacetap by name. \
                Run spacetap help to see what it does.
                """
            case .occupied:
                alert.messageText = "Couldn’t link spacetap"
                alert.informativeText = "Something other than Space Tap's command is already at \(path). It was left as it is."
            }
        } else {
            alert.messageText = "Couldn’t link spacetap"
            alert.informativeText = "Space Tap could not write \(path)."
        }
        alert.runModal()
    }

    private func updateConsoleItems() {
        lastLinesItem?.state = ConsoleSettings.current.lastLines ? .on : .off
        answersItem?.state = ConsoleSettings.current.answers ? .on : .off
    }

    /// Off by default. Turning it on shows the hook entries it adds to the
    /// agent's settings file, keeps a dated copy of the file, and adds only
    /// those entries. Turning it off stops asks at once and leaves the file:
    /// with answering off the hook returns at once and prints nothing.
    @objc private func toggleAnswers() {
        if ConsoleSettings.current.answers {
            ConsoleSettings.setAnswers(false)
            health.consoleSettingsChanged()
            updateConsoleItems()
            return
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let link = CommandLink.defaultLink(home: home)
        let settings = AgentSettingsFile.defaultURL(environment: ProcessInfo.processInfo.environment, home: home)
        let file = AgentSettingsFile(url: settings, commandPath: link.path(percentEncoded: false))
        let alert = NSAlert()
        alert.messageText = "Answer agents from the iPad?"
        alert.informativeText = """
        Space Tap adds these entries to \(settings.path(percentEncoded: false)) and changes nothing else in it. \
        It keeps a dated copy of the file first. When an agent asks for permission, the request shows on your \
        paired iPad while it watches at Ready and this Mac is unlocked, and the terminal's own prompt keeps \
        working. Allow approves that one request, never a rule. Requests are never stored or logged.

        The hooks run spacetap, so Space Tap also links it as \(link.path(percentEncoded: false)).

        For another agent profile, run: spacetap hooks install --settings PATH
        """
        let preview = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 220))
        preview.string = file.hooks.preview
        preview.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        preview.isEditable = false
        let scroll = NSScrollView(frame: preview.frame)
        scroll.documentView = preview
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Add Hooks and Turn On")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            guard let command = CompanionCommands.bundledCommand,
                  try CommandLink.link(link, to: command) != .occupied else { throw AgentHookSettings.Failure.unreadable }
            _ = try file.install()
        } catch {
            let failed = NSAlert()
            failed.messageText = "Couldn’t add the hooks"
            failed.informativeText = """
            \(settings.path(percentEncoded: false)) was left as it was. It may not be plain JSON, or \
            \(link.path(percentEncoded: false)) is taken. Answering stays off.
            """
            failed.runModal()
            return
        }
        ConsoleSettings.setAnswers(true)
        health.consoleSettingsChanged()
        updateConsoleItems()
    }

    /// Off by default. Turning it on says what leaves the Mac first.
    @objc private func toggleLastLines() {
        if ConsoleSettings.current.lastLines {
            ConsoleSettings.setLastLines(false)
        } else {
            let alert = NSAlert()
            alert.messageText = "Send agents’ last lines to the iPad?"
            alert.informativeText = """
            The last 12 lines of the agent you select on the iPad go to your paired iPads while they watch, the panel \
            is Ready and this Mac is unlocked. Lines are never stored or logged, and the iPad forgets them when the \
            panel leaves the screen.
            """
            alert.addButton(withTitle: "Send Last Lines")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            ConsoleSettings.setLastLines(true)
        }
        health.consoleSettingsChanged()
        updateConsoleItems()
    }

    @objc private func showWorkspaceMap() {
        workspaceMap.show()
    }

    @objc private func pairIPad() {
        guard let pairing else {
            let alert = NSAlert()
            alert.messageText = "Pairing is unavailable"
            alert.informativeText = "Space Tap could not access its Keychain identity. Unlock your login Keychain and relaunch the companion."
            alert.runModal()
            return
        }
        Task {
            do {
                let started = try await pairing.createInvitation()
                showInvitation(started.invitation)
                await refreshPairedDevices(in: statusItem?.menu)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t create a pairing invitation"
                alert.informativeText = "Check that this Mac is connected to Wi-Fi and try again."
                alert.runModal()
            }
        }
    }

    private func showInvitation(_ invitation: PairingInvitation) {
        guard let encoded = try? invitation.encoded() else { return }
        let alert = NSAlert()
        alert.messageText = "Pair an iPad"
        alert.informativeText = "On the iPad, choose Pair with Mac, then scan this code or paste the invitation. Both expire in 5 minutes."
        alert.accessoryView = invitationQRCode(encoded)
        let copy = alert.addButton(withTitle: "Copy Invitation")
        let replace = alert.addButton(withTitle: "Create New Invitation")
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.layout()
        copy.target = self
        copy.action = #selector(copyInvitation)
        replace.target = self
        replace.action = #selector(replaceInvitation)
        cancel.target = self
        cancel.action = #selector(dismissInvitation)
        cancel.keyEquivalent = "\u{1b}"

        // Scanning happens while this window is open. Leave the main run loop
        // available to answer the new iPad's authenticated health requests.
        dismissInvitation()
        invitationWindow = (alert, encoded)
        alert.window.center()
        alert.window.makeKeyAndOrderFront(nil)
    }

    @objc private func dismissInvitation() {
        invitationWindow?.alert.window.orderOut(nil)
        invitationWindow = nil
    }

    @objc private func copyInvitation() {
        guard let encoded = invitationWindow?.encoded else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(encoded, forType: .string)
        dismissInvitation()
    }

    @objc private func replaceInvitation() {
        dismissInvitation()
        pairIPad()
    }

    private func invitationQRCode(_ encoded: String) -> NSView? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(encoded.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: .init(scaleX: 7, y: 7))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let image = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: 224, height: 224))
        imageView.image = NSImage(cgImage: image, size: imageView.frame.size)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setAccessibilityLabel("Pairing invitation QR code")
        return imageView
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateTitlesItems()
        updateConsoleItems()
        health.surfaceOpened(.menu)
        Task { await refreshPairedDevices(in: menu) }
    }

    func menuDidClose(_ menu: NSMenu) {
        health.surfaceClosed(.menu)
    }


    private func refreshPairedDevices(in menu: NSMenu?) async {
        guard let menu, let pairing else { return }
        let devices = await pairing.pairedDevices()
        pairedDeviceItems.forEach(menu.removeItem)
        let insertionIndex = min(2, menu.items.count)
        let items = devices.isEmpty
            ? [NSMenuItem(title: "No paired iPads", action: nil, keyEquivalent: "")]
            : devices.map { device in
                let sameName = devices.filter { $0.name == device.name }.count > 1
                let title = sameName ? "\(device.name) · \(device.id.prefix(8))" : device.name
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                let revoke = submenu.addItem(
                    withTitle: "Revoke Access", action: #selector(revokePairedIPad(_:)), keyEquivalent: ""
                )
                revoke.target = self
                revoke.representedObject = device.id
                item.submenu = submenu
                return item
            }
        for (offset, item) in items.enumerated() { menu.insertItem(item, at: insertionIndex + offset) }
        pairedDeviceItems = items
    }

    @objc private func revokePairedIPad(_ sender: NSMenuItem) {
        guard let deviceID = sender.representedObject as? String, let pairing else { return }
        let menu = statusItem?.menu
        Task {
            try? await pairing.revoke(deviceID: deviceID)
            await refreshPairedDevices(in: menu)
        }
    }
}
