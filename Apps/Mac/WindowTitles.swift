import ApplicationServices
import Darwin
import Foundation
import SpaceTapCore

/// Whether the companion may read **window titles**, and why not.
nonisolated enum WindowTitleAvailability: Equatable, Sendable {
    /// The owner has not turned titles on. No Accessibility call is made.
    case off
    /// On, without the Accessibility permission: no title is read.
    case needsPermission
    /// On, but this macOS lacks the window-number call: titles stay off.
    case unavailable
    case on
}

/// Reads the titles of particular windows. Titles live in memory only:
/// they are never stored or logged.
nonisolated protocol WindowTitleReading: Sendable {
    var availability: WindowTitleAvailability { get }
    /// Each window's title, by its identity; empty when titles are not on.
    func titles(of windows: Set<PhysicalWindowIdentity>) async -> [PhysicalWindowIdentity: String]
}

/// The owner's choice, “Show window titles on the iPad”, off by default.
nonisolated enum WindowTitleSetting {
    static let key = "showWindowTitles"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }
}

/// Reads titles through Accessibility, as decision record 0005 says: only
/// when the owner turned them on and granted the permission, and linking each
/// title to its window with the same private window-number call Spaceman uses,
/// looked up at run time.
nonisolated struct AccessibilityWindowTitles: WindowTitleReading {
    typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// `_AXUIElementGetWindow`, or nil on a macOS without it.
    static let windowNumber: WindowNumber? = {
        // RTLD_DEFAULT: search every image the process loaded.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowNumber.self)
    }()

    /// The owner's setting. Checked first, so with titles off nothing else runs.
    var isOn: @Sendable () -> Bool = { WindowTitleSetting.isOn }
    var isTrusted: @Sendable () -> Bool = { AXIsProcessTrusted() }
    var hasWindowNumber: @Sendable () -> Bool = { AccessibilityWindowTitles.windowNumber != nil }
    /// Each window number's title in one app. Runs off the main actor.
    var read: @Sendable (_ pid: Int, _ windows: Set<UInt32>) -> [UInt32: String] = { pid, windows in
        AccessibilityWindowTitles.readTitles(pid: pid, windows: windows)
    }

    var availability: WindowTitleAvailability {
        guard isOn() else { return .off }
        guard hasWindowNumber() else { return .unavailable }
        return isTrusted() ? .on : .needsPermission
    }

    @concurrent
    func titles(of windows: Set<PhysicalWindowIdentity>) async -> [PhysicalWindowIdentity: String] {
        guard availability == .on else { return [:] }
        var result: [PhysicalWindowIdentity: String] = [:]
        for (app, appWindows) in Dictionary(grouping: windows, by: \.app) {
            let titles = read(app.pid, Set(appWindows.map(\.windowID)))
            for window in appWindows { if let title = titles[window.windowID] { result[window] = title } }
        }
        return result
    }

    /// One app's window titles, with a short messaging timeout so a busy app
    /// cannot hold up the next map.
    static func readTitles(pid: Int, windows: Set<UInt32>) -> [UInt32: String] {
        guard let windowNumber, pid > 0, pid <= Int(Int32.max) else { return [:] }
        let app = AXUIElementCreateApplication(pid_t(pid))
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return [:] }
        var titles: [UInt32: String] = [:]
        for element in elements {
            // Each element keeps its own timeout, so a busy window cannot hold the read for seconds.
            AXUIElementSetMessagingTimeout(element, 0.25)
            var number: CGWindowID = 0
            guard windowNumber(element, &number) == .success, windows.contains(number) else { continue }
            var title: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title) == .success, let text = title as? String {
                titles[number] = text
            }
        }
        return titles
    }
}

extension SpacemanHealthPresentation {
    /// The windows whose titles the map may carry: every window of an app
    /// with two or more windows on it, and no other.
    var windowsWantingTitles: Set<PhysicalWindowIdentity> {
        let windows = Set(currentEvidence.windows.values)
        let byApp = Dictionary(grouping: windows, by: \.app)
        return Set(byApp.values.filter { $0.count >= 2 }.joined())
    }

    /// Reads titles after a map read, off the main actor. A map reply never
    /// waits for them: a title that arrives late goes out with the next map.
    func readWindowTitles() {
        guard let titleReader else { return }
        guard titleReadTask == nil else {
            titleReadQueued = true
            return
        }
        let wanted = windowsWantingTitles
        let lockGeneration = mapLockGeneration
        let generation = titleGeneration
        titleReadTask = Task { [weak self, clock] in
            let titles = wanted.isEmpty ? [:] : await titleReader.titles(of: wanted)
            let now = await clock.now()
            guard let self else { return }
            self.titleReadTask = nil
            if lockGeneration == self.mapLockGeneration, !self.macLocked, generation == self.titleGeneration {
                self.windowTitles = titles
                self.publishMap(at: now)
                self.heldReplyStateChanged()
            }
            if self.titleReadQueued {
                self.titleReadQueued = false
                self.readWindowTitles()
            }
        }
    }

    /// Titles were turned on or off: forget what was read and read again.
    func windowTitleSettingChanged() {
        titleGeneration += 1
        windowTitles = [:]
        titleSettingPublish = Task { [weak self, clock] in
            let now = await clock.now()
            guard let self else { return }
            self.publishMap(at: now)
            self.heldReplyStateChanged()
        }
        // A read in flight is left to finish and dropped; the queued one reads afresh.
        if titleReadTask != nil { titleReadQueued = true } else { readWindowTitles() }
    }

    /// The tile's title as the map carries it: only for a window whose app
    /// has two or more windows on the map, cleaned.
    func mapTitle(for window: PhysicalWindowIdentity, appName: String?, wanting: Set<PhysicalWindowIdentity>) -> String? {
        guard wanting.contains(window), let raw = windowTitles[window] else { return nil }
        return WindowTitle.clean(raw, appName: appName)
    }
}
