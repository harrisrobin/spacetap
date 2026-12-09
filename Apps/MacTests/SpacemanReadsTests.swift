import Foundation
import SpaceTapCore
import Synchronization
import Testing
@testable import SpaceTapCompanion

nonisolated private let debugJSON = #"{"focused":null,"displays":[],"tiles":[],"active_workspaces":[]}"#
nonisolated private let statusJSON = #"{"mode":"automatic","last_error":null}"#

private func control(_ socket: URL, fallback: CountingCommandRunner) -> SpacemanControl {
    SpacemanControl(socket: socket, fallback: fallback, gate: SpacemanControlGate(limit: 2), timeout: .seconds(2))
}

/// The commands the fallback would have run, joined as typed.
private func typed(_ runner: CountingCommandRunner) -> [String] {
    runner.commands.map { $0.joined(separator: " ") }
}

@Suite("Spaceman's control socket")
struct SpacemanControlTests {
    @Test("debug and status are read over the socket, one line each, starting no process")
    func readsOverTheSocket() async throws {
        let socket = try FakeSpacemanSocket(replies: ["debug": "ok\n\(debugJSON)\n", "status": "ok\n\(statusJSON)\n"])
        defer { socket.stop() }
        let runner = CountingCommandRunner()
        let control = control(socket.socket, fallback: runner)

        #expect(try await control.query(.debug) == Data(debugJSON.utf8))
        #expect(try await control.query(.status) == Data(statusJSON.utf8))
        #expect(socket.received == ["debug", "status"])
        #expect(runner.commands.isEmpty)
    }

    @Test("Spaceman's own error is reported as it is, without asking the command line")
    func errorIsNotRetried() async throws {
        let socket = try FakeSpacemanSocket(replies: ["debug": "error\nSpaceman agent is stopping\n"])
        defer { socket.stop() }
        let runner = CountingCommandRunner(outputs: ["ctl debug": debugJSON])

        do {
            _ = try await control(socket.socket, fallback: runner).query(.debug)
            Issue.record("Expected Spaceman's error")
        } catch let SpacemanCLIError.commandFailed(message) {
            #expect(message == "Spaceman agent is stopping")
        }
        #expect(runner.commands.isEmpty)
    }

    @Test("a missing socket falls back to the command line")
    func missingSocketFallsBack() async throws {
        let runner = CountingCommandRunner(outputs: ["ctl status": statusJSON])
        let missing = FileManager.default.temporaryDirectory.appending(path: "st-missing-\(UUID().uuidString.prefix(4))/control.sock")
        #expect(try await control(missing, fallback: runner).query(.status) == Data(statusJSON.utf8))
        #expect(typed(runner) == ["ctl status"])
    }

    @Test("a socket that refuses the connection falls back to the command line")
    func refusedSocketFallsBack() async throws {
        let socket = try FakeSpacemanSocket(replies: [:], listening: false)
        defer { socket.stop() }
        let runner = CountingCommandRunner(outputs: ["ctl debug": debugJSON])
        #expect(try await control(socket.socket, fallback: runner).query(.debug) == Data(debugJSON.utf8))
        #expect(typed(runner) == ["ctl debug"])
    }

    @Test("an answer that is not Spaceman's framing falls back to the command line")
    func unreadableAnswerFallsBack() async throws {
        let socket = try FakeSpacemanSocket(replies: ["debug": "hello\n"])
        defer { socket.stop() }
        let runner = CountingCommandRunner(outputs: ["ctl debug": debugJSON])
        #expect(try await control(socket.socket, fallback: runner).query(.debug) == Data(debugJSON.utf8))
        #expect(typed(runner) == ["ctl debug"])
    }

    @Test("at most two connections are open at once; the rest wait their turn", .timeLimit(.minutes(1)))
    func twoConnectionsAtMost() async throws {
        let socket = try FakeSpacemanSocket(replies: ["debug": "ok\n\(debugJSON)\n"])
        defer { socket.stop() }
        let control = control(socket.socket, fallback: CountingCommandRunner())
        socket.hold()
        let queries = (0..<4).map { _ in Task { try await control.query(.debug) } }
        #expect(await socket.waitForOpenConnections(2))
        // A third connection would show up within this time if the gate let it through.
        try await Task.sleep(for: .milliseconds(200))
        #expect(socket.mostOpen == 2)

        socket.release()
        for query in queries { #expect(try await query.value == Data(debugJSON.utf8)) }
        #expect(socket.received.count == 4)
        #expect(socket.mostOpen == 2)
    }
}

/// Spaceman's settings, as the command line prints them for the per-display fixtures.
nonisolated let settingsOutputs: [String: String] = [
    "workspaces list --json": PerDisplayFixtures.routes,
    "config show --json": PerDisplayFixtures.config(perDisplay: true),
    "displays": PerDisplayFixtures.displays,
]

/// A fake Spaceman folder: a control socket, a state file and a config file,
/// all in a temporary folder.
nonisolated final class FakeSpacemanDesk: @unchecked Sendable {
    let socket: FakeSpacemanSocket
    let runner = CountingCommandRunner(outputs: settingsOutputs)
    let displays = Atomic<UInt64>(0)
    var stateFile: URL { socket.folder.appending(path: "workspace-state.json") }
    var configFile: URL { socket.folder.appending(path: "config.toml") }

    init(live: String = PerDisplayFixtures.mainOneSideSeven) throws {
        socket = try FakeSpacemanSocket(replies: ["debug": Self.debugReply(live), "status": "ok\n\(statusJSON)\n"])
        try Data(PerDisplayFixtures.state().utf8).write(to: stateFile)
        try Data("per_display_workspaces = true\n".utf8).write(to: configFile)
    }

    func control() -> SpacemanControl {
        SpacemanControl(socket: socket.socket, fallback: runner, gate: SpacemanControlGate(limit: 2), timeout: .seconds(2))
    }

    func reader(settings: SpacemanSettingsCache = SpacemanSettingsCache()) -> InstalledSpacemanMapReader {
        InstalledSpacemanMapReader(
            runner: runner, control: control(), settings: settings,
            stateFile: stateFile, configFile: configFile,
            displayGeneration: { [self] in displays.load(ordering: .relaxed) }
        )
    }

    /// Spaceman's live state changes and it rewrites its state file, as it
    /// does: a temporary file, then a rename.
    func showOnScreen(_ live: String) throws {
        socket.setReply(Self.debugReply(live), for: "debug")
        let temporary = socket.folder.appending(path: ".workspace-state.json.tmp")
        try Data(PerDisplayFixtures.state().utf8).write(to: temporary)
        _ = try FileManager.default.replaceItemAt(stateFile, withItemAt: temporary)
    }

    func stop() { socket.stop() }

    /// Spaceman's `debug` answer for a capture fixture, with the field the
    /// health check looks for before it trusts the answer.
    static func debugReply(_ live: String) -> String {
        "ok\n{\"active_workspaces\":[],\(live.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst())\n"
    }
}

@Suite("Kept Spaceman settings")
struct SpacemanSettingsTests {
    @Test("the settings are read again only when the config file or the displays change, or after a failed read")
    func settingsAreKept() async throws {
        let desk = try FakeSpacemanDesk()
        defer { desk.stop() }
        let reader = desk.reader()
        let all = ["workspaces list --json", "config show --json", "displays"]

        _ = try await reader.readMap(sharing: nil)
        _ = try await reader.readMap(sharing: nil)
        #expect(typed(desk.runner) == all)

        try Data("per_display_workspaces = true\n# edited\n".utf8).write(to: desk.configFile)
        _ = try await reader.readMap(sharing: nil)
        #expect(typed(desk.runner) == all + ["workspaces list --json", "config show --json"])

        desk.displays.add(1, ordering: .relaxed)
        _ = try await reader.readMap(sharing: nil)
        #expect(typed(desk.runner) == all + ["workspaces list --json", "config show --json", "displays"])

        desk.socket.setReply("ok\nnot json\n", for: "debug")
        await #expect(throws: (any Error).self) { try await reader.readMap(sharing: nil) }
        desk.socket.setReply(FakeSpacemanDesk.debugReply(PerDisplayFixtures.bothShowOne), for: "debug")
        _ = try await reader.readMap(sharing: nil)
        #expect(typed(desk.runner) == all + ["workspaces list --json", "config show --json", "displays"] + all)
        // Every live read went over the socket.
        #expect(desk.socket.received == Array(repeating: "debug", count: 6))
    }
}

@Test("a live map read is incomplete only when the state file is there and cannot be read (#87)")
func liveMapReadReportsAnUnreadableState() async throws {
    let desk = try FakeSpacemanDesk()
    defer { desk.stop() }
    let reader = desk.reader()
    #expect(try await reader.readMap(sharing: nil).incomplete == false)

    // A folder where the file should be: there, and unreadable.
    try FileManager.default.removeItem(at: desk.stateFile)
    try FileManager.default.createDirectory(at: desk.stateFile, withIntermediateDirectories: false)
    #expect(try await reader.readMap(sharing: nil).incomplete == true)

    // Not saved yet is normal.
    try FileManager.default.removeItem(at: desk.stateFile)
    #expect(try await reader.readMap(sharing: nil).incomplete == false)
}

@Suite("Watching Spaceman's folder")
struct SpacemanFolderWatchTests {
    @Test("a rewritten state file or config file is a change; Spaceman's temporary files are not", .timeLimit(.minutes(1)))
    func watchFollowsTheFiles() async throws {
        let desk = try FakeSpacemanDesk()
        defer { desk.stop() }
        let watch = SpacemanFolderWatch(folder: desk.socket.folder, files: [desk.stateFile, desk.configFile])
        let seen = ChangeCounter()
        let watching = Task { for await _ in watch.changes() { seen.add() } }
        defer { watching.cancel() }

        try Data("{}".utf8).write(to: desk.socket.folder.appending(path: ".workspace-state.json.tmp"))
        // A change would show up well within this time.
        try await Task.sleep(for: .milliseconds(300))
        #expect(seen.count == 0)

        try desk.showOnScreen(PerDisplayFixtures.bothShowOne)
        #expect(await seen.waitFor(1))
        try Data("per_display_workspaces = false\n".utf8).write(to: desk.configFile, options: .atomic)
        #expect(await seen.waitFor(2))
    }
}

nonisolated final class ChangeCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }

    /// Waits up to five seconds for this many changes.
    func waitFor(_ expected: Int) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while count < expected {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

/// A state watch the test drives by hand. Like the real one, a change that
/// arrives before the last one is taken in folds into it.
nonisolated final class TestStateWatch: SpacemanChangeWatching {
    private struct State {
        var waiter: CheckedContinuation<Void?, Never>?
        var pending = false
        var takenIn = 0
        var started = 0
        var stopped = 0
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.started } }
    var stopped: Int { state.withLock { $0.stopped } }

    func changes() -> AsyncStream<Void> {
        state.withLock { $0.started += 1 }
        return AsyncStream(unfolding: { [self] in await nextChange() }, onCancel: { [self] in
            let waiter = state.withLock { state in
                state.stopped += 1
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: nil)
        })
    }

    private func nextChange() async -> Void? {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                guard state.pending else {
                    state.waiter = continuation
                    return false
                }
                state.pending = false
                state.takenIn += 1
                return true
            }
            if ready { continuation.resume(returning: ()) }
        }
    }

    /// Spaceman rewrote its state file.
    func change() {
        let waiter = state.withLock { state in
            guard let waiter = state.waiter else {
                state.pending = true
                return nil as CheckedContinuation<Void?, Never>?
            }
            state.waiter = nil
            state.takenIn += 1
            return waiter
        }
        waiter?.resume(returning: ())
    }

    /// Waits up to five seconds until the presentation has taken in this many changes.
    func waitUntilTakenIn(_ count: Int) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while state.withLock({ $0.takenIn }) < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
@Test("a change during a read queues exactly one more read, and the watch runs only while an iPad watches", .timeLimit(.minutes(1)))
func stateChangesAreCoalesced() async throws {
    let watch = TestStateWatch()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(
        source: TestHealthSource(), clock: TestHealthClock(), mapReader: reader,
        session: TestSessionSource(), stateWatch: watch
    )

    health.surfaceOpened(.menu)
    #expect(watch.started == 0)
    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    #expect(watch.started == 1)
    await reader.waitForRead(count: 1)

    // Three changes during the read, each taken in by the watch before the
    // next arrives, so the presentation sees three reasons to read.
    for count in 1...3 {
        watch.change()
        await watch.waitUntilTakenIn(count)
    }
    await reader.finishRead(with: testMap(onScreen: "1"))
    await reader.waitForRead(count: 2)
    await reader.finishRead(with: testMap(onScreen: "2"))
    await waitForFinishedMapReads(2, in: health)
    // A third read would have started within this time.
    try await Task.sleep(for: .milliseconds(100))
    #expect(await reader.readCount == 2)

    // A change with nothing running reads at once.
    watch.change()
    await reader.waitForRead(count: 3)
    await reader.finishRead(with: testMap(onScreen: "2"))
    await waitForFinishedMapReads(3, in: health)

    health.remoteAccessRevoked(observerID: "ipad")
    health.surfaceClosed(.menu)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while watch.stopped < 1, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(watch.stopped == 1)
}
