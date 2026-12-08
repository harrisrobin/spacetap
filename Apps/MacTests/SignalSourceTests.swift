import Darwin
import Foundation
import SpaceTapCommand
import SpaceTapCore
import Synchronization
import Testing
@testable import SpaceTapCompanion

/// The `spacetap` this build bundles, run as an agent would run it, with an
/// environment of the test's own: nothing of this Mac's leaks in.
nonisolated struct BundledCommand {
    let url: URL

    init() throws {
        url = try #require(Bundle.main.url(forAuxiliaryExecutable: "spacetap"), "the companion bundles spacetap")
    }

    struct Result {
        let status: Int32
        let output: String
        let elapsed: Duration
    }

    /// Runs it to its end. `input` goes to standard input, which is then closed.
    func run(_ arguments: [String], socket: String, input: String? = nil, environment: [String: String] = [:]) async throws -> Result {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        var env = ["SPACETAP_SOCKET": socket, "HOME": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin"]
        env.merge(environment) { $1 }
        process.environment = env
        let output = Pipe()
        let stdin = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        let started = ContinuousClock.now
        try process.run()
        if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
        await Task.detached { process.waitUntilExit() }.value
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self), elapsed: ContinuousClock.now - started)
    }

    /// Starts it without waiting, for an ask that waits on the owner.
    func start(_ arguments: [String], socket: String, input: String, environment: [String: String] = [:]) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        var env = ["SPACETAP_SOCKET": socket, "HOME": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin"]
        env.merge(environment) { $1 }
        process.environment = env
        let output = Pipe()
        let stdin = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        return (process, output)
    }
}

/// A short socket path in a fresh temporary folder: a Unix socket path must
/// fit in 104 bytes.
nonisolated func temporarySocketPath() throws -> String {
    var template = Array((NSTemporaryDirectory() + "st.XXXXXX").utf8CString)
    let folder = try #require(template.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress) }.map { String(cString: $0) })
    return folder + "/spacetap.sock"
}

/// Process ends the test reports.
nonisolated final class TestProcessEnds: ProcessEndWatching {
    private let watchers = Mutex<[Int32: @Sendable () -> Void]>([:])

    func watch(_ pid: Int32, ended: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        watchers.withLock { $0[pid] = ended }
        return { [weak self] in _ = self?.watchers.withLock { $0.removeValue(forKey: pid) } }
    }

    func end(_ pid: Int32) {
        watchers.withLock { $0.removeValue(forKey: pid) }?()
    }

    var watched: Set<Int32> { watchers.withLock { Set($0.keys) } }
}

/// A clock the test moves by hand, for the 15-minute rule.
nonisolated final class TestWallClock: Sendable {
    private struct Sleeper {
        let id: UUID
        let until: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private let state = Mutex<(now: Date, sleepers: [Sleeper])>((Date(timeIntervalSince1970: 1_000), []))

    var now: Date { state.withLock { $0.now } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = state.withLock { state -> Bool in
                    guard !Task.isCancelled else { return true }
                    let seconds = TimeInterval(duration.components.seconds) + TimeInterval(duration.components.attoseconds) / 1e18
                    state.sleepers.append(Sleeper(id: id, until: state.now.addingTimeInterval(seconds), continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    var sleepers: Int { state.withLock { $0.sleepers.count } }

    func advance(by seconds: TimeInterval) {
        let woken = state.withLock { state -> [Sleeper] in
            state.now = state.now.addingTimeInterval(seconds)
            let due = state.sleepers.filter { $0.until <= state.now }
            state.sleepers.removeAll { $0.until <= state.now }
            return due
        }
        woken.forEach { $0.continuation.resume() }
    }
}

/// Waits, in real time, for something the test expects to happen.
@MainActor
func eventually(_ what: String, _ condition: @MainActor () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(condition(), "\(what)")
}

private func rows(_ reply: RemoteHealthReply?) -> [String] {
    (reply?.agentUpdate?.agents ?? []).map { "\($0.group) · \($0.name): \($0.state?.rawValue ?? "none")\($0.message.map { ", \($0)" } ?? "")" }
}

@MainActor
@Suite("spacetap and the signal source", .serialized, .timeLimit(.minutes(1)))
struct SignalSourceTests {
    @Test("an agent signalled through the real command appears in the list like any other")
    func signalReachesTheList() async throws {
        let signals = SignalAgentSource(processEnds: TestProcessEnds(), lineage: { [$0] })
        var desk = await AgentDesk(signals: signals)
        defer { desk.finish() }
        let path = try temporarySocketPath()
        let server = try #require(CompanionCommands.start(path: path, health: desk.health))
        defer { server.stop() }
        let command = try BundledCommand()

        let result = try await command.run(
            ["signal", "--group", "web", "--name", "checkout", "--state", "waiting", "--waiting-for", "question", "--message", "Which branch?"],
            socket: path
        )
        #expect(result.status == 0 && result.output.isEmpty)
        await eventually("the signal reached the roster") { desk.health.agentRoster.agents.count == 1 }
        let reply = await desk.ask()
        #expect(rows(reply) == ["web · checkout: waiting, Which branch?"])
        #expect(reply.agentUpdate?.agents.first?.waitingFor == .question)
        // The wire names neither the socket nor the agent's key.
        let json = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
        #expect(!json.contains("signal\\u001f") && !json.contains("spacetap.sock"))
    }

    @Test("with no companion listening, spacetap returns at once, succeeds and prints nothing")
    func noCompanion() async throws {
        let command = try BundledCommand()
        let path = try temporarySocketPath()
        let signal = try await command.run(["signal", "--group", "api", "--name", "auth", "--state", "working"], socket: path)
        let ask = try await command.run(
            ["ask"], socket: path,
            input: #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        )
        for result in [signal, ask] {
            #expect(result.status == 0)
            #expect(result.output.isEmpty)
            #expect(result.elapsed < .seconds(2))
        }
    }

    @Test("the socket is the owner's alone")
    func socketIsOwnerOnly() async throws {
        let path = try temporarySocketPath()
        let server = CommandSocketServer(path: path) { _, connection in connection.close() }
        try server.start()
        defer { server.stop() }
        var info = stat()
        #expect(stat(path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(info.st_uid == getuid())
        // Connections are checked against the companion's own user.
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        #expect(CommandSocketServer.isSameUser(pair[0]))
        close(pair[0])
        close(pair[1])
    }

    @Test("an agent given with a process leaves when that process ends")
    func processEndRemovesTheAgent() async throws {
        let ends = TestProcessEnds()
        let signals = SignalAgentSource(processEnds: ends, lineage: { [$0, 7] })
        var desk = await AgentDesk(signals: signals)
        defer { desk.finish() }
        signals.receive(AgentSignal(state: "working", group: "docs", name: "guide", pid: 4_321))
        await eventually("the agent arrived") { desk.health.agentRoster.agents.count == 1 }
        #expect(rows(await desk.ask()) == ["docs · guide: working"])
        // Its process's ancestors include the terminal's (7): its window is marked.
        signals.receive(AgentSignal(state: "waiting", group: "docs", name: "guide", pid: 4_321))
        await eventually("waiting arrived") { desk.health.agentRoster.agents.first?.state == .waiting }
        #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: 1 waiting", "1 Browser: –", "2 Terminal: 1 waiting"])
        #expect(ends.watched == [4_321])
        ends.end(4_321)
        await eventually("the agent left") { desk.health.agentRoster.agents.isEmpty }
        let reply = await desk.ask()
        #expect(reply.agentUpdate?.agents == [])
    }

    @Test("without a process, a working state older than 15 minutes shows no state")
    func workingExpires() async throws {
        let clock = TestWallClock()
        let signals = SignalAgentSource(
            processEnds: TestProcessEnds(), lineage: { [$0] }, wallClock: { clock.now }, sleep: { try await clock.sleep($0) }
        )
        let events = signals.follow()
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        signals.receive(AgentSignal(state: "working", group: "api", name: "migrate"))
        signals.receive(AgentSignal(state: "done", group: "web", name: "checkout"))
        guard case let .report(start)? = await iterator.next(), case .report? = await iterator.next() else {
            Issue.record("no reports")
            return
        }
        #expect(start.agents.map(\.state) == [.working])
        await eventually("the expiry waits") { clock.sleepers == 1 }
        clock.advance(by: 14 * 60 + 59)
        #expect(clock.sleepers == 1)
        clock.advance(by: 1)
        guard case let .report(later)? = await iterator.next() else {
            Issue.record("no report at 15 minutes")
            return
        }
        #expect(later.agents.map(\.state) == [nil, .done])
    }

    @Test("a hook's signal never adds an agent, and with answering off it is ignored; the owner's own signal still adds one")
    func hookSignalsNeverAdd() async throws {
        let signals = SignalAgentSource(processEnds: TestProcessEnds(), lineage: { [$0] })
        let desk = await AgentDesk(signals: signals)
        defer { desk.finish() }
        let hook = AgentSignal(state: "done", group: "docs", session: "s-hook", hook: true)
        let key = try #require(SignalAgentSource.key(for: hook))
        desk.health.consoleSettings = { .off }
        desk.health.signalArrived(hook)
        #expect(!signals.knows(agentKey: key))
        desk.health.consoleSettings = { ConsoleFeatures(answers: true) }
        desk.health.signalArrived(hook)
        #expect(!signals.knows(agentKey: key))
        // An agent the source already holds is updated by it.
        _ = signals.askArrived(session: "s-hook", folder: "docs", pid: nil)
        desk.health.signalArrived(AgentSignal(state: "working", session: "s-hook", hook: true))
        #expect(signals.knows(agentKey: key))
        // A signal the owner wrote adds its agent whatever answering says.
        desk.health.consoleSettings = { .off }
        let owners = AgentSignal(state: "waiting", group: "web", name: "checkout")
        desk.health.signalArrived(owners)
        #expect(signals.knows(agentKey: try #require(SignalAgentSource.key(for: owners))))
    }

    @Test("when Rex already reports the pane, a signal from it changes nothing in the list")
    func rexWins() async throws {
        let signals = SignalAgentSource(processEnds: TestProcessEnds(), lineage: { [$0] })
        var desk = await AgentDesk(signals: signals)
        defer { desk.finish() }
        var rexAgent = sourceAgent("rex-auth", name: "auth", .waiting, message: "Wants to run a command")
        rexAgent.pane = "block:1"
        await desk.send(AgentDeskFixture.report([rexAgent]))
        let before = await desk.ask()
        #expect(rows(before) == ["api · auth: waiting, Wants to run a command"])

        signals.receive(AgentSignal(state: "working", group: "spacetap", name: "agent", rexBlock: "block:1", session: "s-1"))
        signals.receive(AgentSignal(state: "done", group: "docs", name: "guide"))
        await eventually("the other signal arrived") { desk.health.agentRoster.agents.count == 2 }
        let after = await desk.ask()
        #expect(rows(after) == ["api · auth: waiting, Wants to run a command", "docs · guide: done"])
    }
}
