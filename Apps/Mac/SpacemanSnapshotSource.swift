import AppKit
import Darwin
import Foundation

nonisolated protocol WorkspaceMapSnapshotSource: Sendable {
    func capture() async throws -> WorkspaceMapSnapshot
}
actor InstalledSpacemanSnapshotSource: WorkspaceMapSnapshotSource {
    private let cli = SpacemanCLI()

    func capture() async throws -> WorkspaceMapSnapshot {
        let list = try cli.run(["workspaces", "list", "--json"])
        let config = try cli.run(["config", "show", "--json"])
        let displays = try cli.run(["displays"])
        let live = try cli.run(["ctl", "debug"])
        let state = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Spaceman/workspace-state.json")
        let stateData = try? Data(contentsOf: state)
        let applications = await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { application -> SpacemanApplication? in
                guard application.processIdentifier > 0 else { return nil }
                return SpacemanApplication(
                    pid: Int(application.processIdentifier),
                    launchedAt: launchMilliseconds(application),
                    name: application.localizedName ?? application.bundleIdentifier ?? "Application",
                    bundleIdentifier: application.bundleIdentifier
                )
            }
        }
        return try WorkspaceMapCapture().capture(.init(
            workspaceListJSON: list,
            effectiveConfigJSON: config,
            displayListJSON: displays,
            liveDebugJSON: live,
            workspaceStateJSON: stateData,
            applications: applications
        ))
    }

}

@MainActor
private func launchMilliseconds(_ application: NSRunningApplication) -> UInt64? {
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
