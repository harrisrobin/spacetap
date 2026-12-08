import Darwin
import Foundation
import Synchronization

/// A file as `stat` sees it, enough to tell that it changed without reading it.
nonisolated struct FileSignature: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int

    /// Nil when the file is missing.
    static func of(_ file: URL) -> FileSignature? {
        var info = stat()
        guard stat(file.path(percentEncoded: false), &info) == 0 else { return nil }
        return FileSignature(
            device: info.st_dev, inode: info.st_ino, size: info.st_size,
            modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }
}

/// Counts changes to the display arrangement, as AppKit announces them.
nonisolated final class DisplayArrangement: Sendable {
    static let installed = DisplayArrangement()

    private final class Counter: Sendable {
        let value = Atomic<UInt64>(0)
    }

    private let changes = Counter()

    private init() {
        // Named by string: AppKit's constant belongs to the main actor, and
        // this counter is read from any thread. The one instance lives as long
        // as the companion, so its observer is never removed.
        _ = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationDidChangeScreenParametersNotification"), object: nil, queue: nil
        ) { [changes] _ in
            changes.value.add(1, ordering: .relaxed)
        }
    }

    var generation: UInt64 { changes.value.load(ordering: .relaxed) }
}

/// What `workspaces list --json`, `config show --json` and `displays` print.
/// They change only with Spaceman's config file and the display arrangement,
/// so the companion keeps them instead of starting three processes a read.
nonisolated struct SpacemanSettings: Sendable {
    let workspaceList: Data
    let config: Data
    let displays: Data
}

/// Keeps `SpacemanSettings` and reads them again when the config file or the
/// display arrangement changed, or after a failed map read.
nonisolated final class SpacemanSettingsCache: Sendable {
    static let installed = SpacemanSettingsCache()

    private struct Entry: Sendable {
        var workspaceList: Data
        var config: Data
        var configFile: FileSignature?
        var displays: Data
        var displayGeneration: UInt64
    }

    private let entry = Mutex<Entry?>(nil)

    func settings(
        configFile: FileSignature?,
        displayGeneration: UInt64,
        runner: any SpacemanCommandRunning
    ) throws -> SpacemanSettings {
        let kept = entry.withLock { $0 }
        let configCurrent = kept.map { $0.configFile == configFile } ?? false
        let displaysCurrent = kept.map { $0.displayGeneration == displayGeneration } ?? false
        // The commands run outside the lock: two reads that both find the
        // cache stale may both refresh it, which costs processes, never truth.
        let workspaceList = try configCurrent ? kept!.workspaceList : runner.run(["workspaces", "list", "--json"])
        let config = try configCurrent ? kept!.config : runner.run(["config", "show", "--json"])
        let displays = try displaysCurrent ? kept!.displays : runner.run(["displays"])
        entry.withLock {
            $0 = Entry(
                workspaceList: workspaceList, config: config, configFile: configFile,
                displays: displays, displayGeneration: displayGeneration
            )
        }
        return SpacemanSettings(workspaceList: workspaceList, config: config, displays: displays)
    }

    func forget() {
        entry.withLock { $0 = nil }
    }
}

/// Tells the companion that Spaceman rewrote its state file or its config.
nonisolated protocol SpacemanChangeWatching: Sendable {
    /// Yields after each change until the stream is dropped. A change that
    /// arrives while the last one is still unhandled is folded into it.
    func changes() -> AsyncStream<Void>
}

/// Watches the folder holding Spaceman's state file. Spaceman replaces the
/// file on every write (a temporary file, then a rename), so the file itself
/// cannot be watched. Each event in the folder is checked against the files'
/// signatures, so Spaceman's temporary files alone yield nothing. A missing
/// folder yields nothing either; the 3-second check still reads the map.
nonisolated struct SpacemanFolderWatch: SpacemanChangeWatching {
    let folder: URL
    let files: [URL]

    static let installed = SpacemanFolderWatch(
        folder: SpacemanPaths.installedStateFolder,
        files: [SpacemanPaths.installedStateFile, SpacemanPaths.configFile()]
    )

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let descriptor = open(folder.path(percentEncoded: false), O_EVTONLY)
        guard descriptor >= 0 else { return stream }
        let files = files
        let signatures = Mutex(files.map(FileSignature.of))
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .attrib, .link, .rename, .delete],
            queue: DispatchQueue(label: "org.spacetap.spaceman-folder-watch")
        )
        source.setEventHandler {
            let current = files.map(FileSignature.of)
            let changed = signatures.withLock { known in
                defer { known = current }
                return known != current
            }
            if changed { continuation.yield() }
        }
        source.setCancelHandler { close(descriptor) }
        continuation.onTermination = { _ in source.cancel() }
        source.resume()
        return stream
    }
}
