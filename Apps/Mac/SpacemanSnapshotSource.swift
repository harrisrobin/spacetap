import AppKit
import Darwin
import Foundation
import SpaceTapCore

nonisolated protocol WorkspaceMapSnapshotSource: Sendable {
    func capture() async throws -> WorkspaceMapSnapshot
}

/// Spaceman's live report from one `ctl debug` read. The health check takes it
/// anyway, so a live map read in the same cycle reuses it instead of asking again.
nonisolated struct SpacemanLiveState: Sendable {
    let debugJSON: Data
}

nonisolated struct LiveMapRead: Sendable {
    let map: WorkspaceMap
    /// Where to find the icon for each key the map names, and no other.
    let iconSources: [String: URL]
    /// The windows behind the map's tiles. It never leaves the Mac.
    let evidence: LiveMapEvidence
    /// Spaceman's saved state could not be read, so hidden workspaces show
    /// no tile details though they may have some.
    let incomplete: Bool

    init(
        map: WorkspaceMap, iconSources: [String: URL] = [:], evidence: LiveMapEvidence = .init(), incomplete: Bool = false
    ) {
        self.map = map
        self.iconSources = iconSources.filter { map.iconKeys.contains($0.key) }
        self.evidence = evidence
        self.incomplete = incomplete
    }
}

nonisolated protocol LiveMapReading: Sendable {
    /// Reads the **live map**. Without a shared live state it runs its own `ctl debug`.
    func readMap(sharing liveState: SpacemanLiveState?) async throws -> LiveMapRead
}

actor InstalledSpacemanSnapshotSource: WorkspaceMapSnapshotSource {
    func capture() async throws -> WorkspaceMapSnapshot {
        // A captured map is read whole each time, settings included.
        try WorkspaceMapCapture().capture(await InstalledSpacemanMapReader(settings: nil).captureInput(sharing: nil).input)
    }
}

/// Runs only the read-only queries the captured map has always used: `ctl
/// debug` over Spaceman's control socket, the kept settings, the state file
/// and the running apps.
nonisolated struct InstalledSpacemanMapReader: LiveMapReading {
    let runner: any SpacemanCommandRunning
    let control: SpacemanControl
    /// Nil reads the settings afresh each time.
    let settings: SpacemanSettingsCache?
    let stateFile: URL
    let configFile: URL
    let displayGeneration: @Sendable () -> UInt64

    init(
        runner: any SpacemanCommandRunning = SpacemanCLI(),
        control: SpacemanControl = .installed,
        settings: SpacemanSettingsCache? = .installed,
        stateFile: URL = SpacemanPaths.installedStateFile,
        configFile: URL = SpacemanPaths.configFile(),
        displayGeneration: @escaping @Sendable () -> UInt64 = { DisplayArrangement.installed.generation }
    ) {
        self.runner = runner
        self.control = control
        self.settings = settings
        self.stateFile = stateFile
        self.configFile = configFile
        self.displayGeneration = displayGeneration
    }

    @concurrent
    func readMap(sharing liveState: SpacemanLiveState?) async throws -> LiveMapRead {
        do {
            let (input, iconSources, stateUnreadable) = try await captureInput(sharing: liveState)
            let captured = try WorkspaceMapCapture().captureWithEvidence(input)
            return LiveMapRead(
                map: captured.snapshot.map, iconSources: iconSources, evidence: captured.evidence,
                incomplete: stateUnreadable
            )
        } catch {
            // Whatever went wrong, the next read starts from fresh settings.
            settings?.forget()
            throw error
        }
    }

    @concurrent
    func captureInput(
        sharing liveState: SpacemanLiveState?
    ) async throws -> (input: SpacemanCaptureInput, iconSources: [String: URL], stateUnreadable: Bool) {
        let kept: SpacemanSettings = if let settings {
            try settings.settings(
                configFile: FileSignature.of(configFile), displayGeneration: displayGeneration(), runner: runner
            )
        } else {
            SpacemanSettings(
                workspaceList: try runner.run(["workspaces", "list", "--json"]),
                config: try runner.run(["config", "show", "--json"]),
                displays: try runner.run(["displays"])
            )
        }
        let live = if let liveState { liveState.debugJSON } else { try await control.query(.debug) }
        let (stateData, stateUnreadable) = Self.readState(stateFile)
        // NSRunningApplication is thread-safe and returns its properties
        // atomically, so the running apps are read here, off the main actor:
        // with many apps, reading them there held up every reply waiting for it.
        let running = runningApplications()
        // Keys read each bundle's Info.plist date, so work them out off the main thread.
        var iconSources: [String: URL] = [:]
        let applications = running.map { application, bundle -> SpacemanApplication in
            guard let bundle, let key = AppIconKey.key(forBundleAt: bundle) else { return application }
            iconSources[key] = bundle
            return SpacemanApplication(
                pid: application.pid,
                launchedAt: application.launchedAt,
                name: application.name,
                bundleIdentifier: application.bundleIdentifier,
                iconKey: key
            )
        }
        let input = SpacemanCaptureInput(
            workspaceListJSON: kept.workspaceList,
            effectiveConfigJSON: kept.config,
            displayListJSON: kept.displays,
            liveDebugJSON: live,
            workspaceStateJSON: stateData,
            applications: applications
        )
        return (input, iconSources, stateUnreadable)
    }

    /// The saved state, or nil without it. A file that is not there yet is
    /// normal: the map simply has no hidden tiles. Any other failure, such as
    /// a companion out of descriptors, leaves the map incomplete and says so.
    static func readState(_ file: URL) -> (data: Data?, unreadable: Bool) {
        do {
            return (try Data(contentsOf: file), false)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return (nil, false)
        } catch {
            return (nil, true)
        }
    }
}

/// Every running app with a process, as Spaceman's identities name them.
nonisolated private func runningApplications() -> [(SpacemanApplication, URL?)] {
    NSWorkspace.shared.runningApplications.compactMap { application -> (SpacemanApplication, URL?)? in
        guard application.processIdentifier > 0 else { return nil }
        return (SpacemanApplication(
            pid: Int(application.processIdentifier),
            launchedAt: launchMilliseconds(application),
            name: application.localizedName ?? application.bundleIdentifier ?? "Application",
            bundleIdentifier: application.bundleIdentifier
        ), application.bundleURL)
    }
}

nonisolated private func launchMilliseconds(_ application: NSRunningApplication) -> UInt64? {
    if let date = application.launchDate {
        let milliseconds = (date.timeIntervalSince1970 * 1_000).rounded()
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds <= Double(UInt64.max) else { return nil }
        return UInt64(milliseconds)
    }
    return processStartMilliseconds(application.processIdentifier)
}

nonisolated func processStartMilliseconds(_ pid: pid_t) -> UInt64? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    let written = withUnsafeMutablePointer(to: &info) {
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, size)
    }
    guard written == size, info.pbi_start_tvsec >= 0, info.pbi_start_tvusec >= 0 else { return nil }
    let seconds = UInt64(info.pbi_start_tvsec)
    let micros = UInt64(info.pbi_start_tvusec)
    guard seconds <= (UInt64.max - micros / 1_000) / 1_000 else { return nil }
    return seconds * 1_000 + micros / 1_000
}
