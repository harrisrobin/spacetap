import AppKit
import Darwin
import Foundation

nonisolated protocol WorkspaceMapSnapshotSource: Sendable {
    func capture() async throws -> WorkspaceMapSnapshot
}

actor InstalledSpacemanSnapshotSource: WorkspaceMapSnapshotSource {
    func capture() async throws -> WorkspaceMapSnapshot {
        let executable = try executableURL()
        let list = try run(executable, arguments: ["workspaces", "list", "--json"])
        let config = try run(executable, arguments: ["config", "show", "--json"])
        let displays = try run(executable, arguments: ["displays"])
        let live = try run(executable, arguments: ["ctl", "debug"])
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

    private func executableURL() throws -> URL {
        let candidates = [
            "/Applications/Spaceman.app/Contents/MacOS/spaceman",
            "/opt/homebrew/bin/spaceman",
            "/usr/local/bin/spaceman",
        ]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw SnapshotSourceError.spacemanNotInstalled
        }
        return URL(filePath: path)
    }

    private func run(_ executable: URL, arguments: [String]) throws -> Data {
        let process = Process()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "spacetap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appending(path: "stdout")
        let errorURL = directory.appending(path: "stderr")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer {
            try? output.close()
            try? errors.close()
        }
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try errors.synchronize()
            let detail = String(decoding: try Data(contentsOf: errorURL), as: UTF8.self)
            throw SnapshotSourceError.commandFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try output.synchronize()
        return try Data(contentsOf: outputURL)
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

private enum SnapshotSourceError: LocalizedError {
    case spacemanNotInstalled
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .spacemanNotInstalled: "Spaceman is not installed in a supported location."
        case let .commandFailed(message): message.isEmpty ? "Spaceman did not return workspace data." : message
        }
    }
}
