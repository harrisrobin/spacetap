import Foundation
import SpaceTapCore
import Synchronization
import Testing
@testable import SpaceTapCompanion

/// A **source** the test speaks for. Records each follow and each jump.
nonisolated final class FakeAgentSource: AgentSource {
    private struct State {
        var streams: [AsyncStream<AgentSourceEvent>.Continuation] = []
        var stopped = 0
        var shown: [(key: String, pid: Int)] = []
        var showFails = false
        var showWaits = false
        var held: [CheckedContinuation<Void, Never>] = []
        var screens: [String: String] = [:]
        var screenReads: [String] = []
    }

    private let state = Mutex(State())

    var follows: Int { state.withLock { $0.streams.count } }
    var stops: Int { state.withLock { $0.stopped } }
    var shown: [(key: String, pid: Int)] { state.withLock { $0.shown } }

    func follow() -> AsyncStream<AgentSourceEvent> {
        let (stream, continuation) = AsyncStream<AgentSourceEvent>.makeStream()
        continuation.onTermination = { _ in self.noteStopped() }
        state.withLock { $0.streams.append(continuation) }
        return stream
    }

    private func noteStopped() { state.withLock { $0.stopped += 1 } }

    func send(_ event: AgentSourceEvent) {
        _ = state.withLock { $0.streams.last }?.yield(event)
    }

    func failShows(_ fails: Bool) { state.withLock { $0.showFails = fails } }

    /// What each agent's screen shows; an agent with none cannot be read.
    func setScreen(_ text: String?, for key: String) { state.withLock { $0.screens[key] = text } }

    /// Every screen read, by agent key, in order.
    var screenReads: [String] { state.withLock { $0.screenReads } }

    func screenText(agentKey: String) async throws -> String {
        let text = state.withLock { state -> String? in
            state.screenReads.append(agentKey)
            return state.screens[agentKey]
        }
        guard let text else { throw AgentSourceError.unsupported }
        return text
    }

    func show(agentKey: String, inProcess pid: Int) async throws {
        let fails = state.withLock { state -> Bool in
            state.shown.append((agentKey, pid))
            return state.showFails
        }
        if fails { throw RexCLIError.commandFailed }
    }
}

/// The system's lock announcements, sent by the test.
nonisolated final class TestSessionChanges: SessionChangeWatching {
    private let continuation = Mutex<AsyncStream<SessionChange>.Continuation?>(nil)

    func changes() -> AsyncStream<SessionChange> {
        let (stream, continuation) = AsyncStream<SessionChange>.makeStream()
        self.continuation.withLock { $0 = continuation }
        return stream
    }

    func send(_ change: SessionChange) {
        _ = continuation.withLock { $0 }?.yield(change)
    }
}

nonisolated func sourceAgent(
    _ key: String, group: String = "api", name: String? = nil, _ state: Agent.State?,
    waitingFor: Agent.WaitingFor? = nil, message: String? = nil, since: Date = Date(timeIntervalSince1970: 1_000)
) -> SourceAgent {
    SourceAgent(key: key, group: group, name: name ?? key, state: state, waitingFor: waitingFor, message: message, stateChangedAt: since)
}

/// A one-display desk: Workspace 1 holds a terminal (window 1, process 7)
/// and a browser (window 2, process 8); Workspace 2 holds a second terminal
/// window (window 3, process 7).
nonisolated enum AgentDeskFixture {
    static let terminal = AppIncarnation(pid: 7, launchedAt: 1)
    static let browser = AppIncarnation(pid: 8, launchedAt: 1)

    static func map(onScreen: String = "1") -> WorkspaceMap {
        func tile(_ slot: UInt64, _ app: String, x: Double) -> WorkspaceMapTile {
            .init(slotID: slot, app: .init(name: app, iconKey: nil), frame: .init(x: x, y: 0, width: 0.5, height: 1), isFocused: false)
        }
        return WorkspaceMap(displays: [
            .init(id: "display-main", name: "Studio", workspaces: [
                .init(label: "1", tileDetailsAvailable: true, tiles: [tile(1, "Terminal", x: 0), tile(2, "Browser", x: 0.5)],
                      isOnScreen: onScreen == "1", isFullscreenLayout: false),
                .init(label: "2", tileDetailsAvailable: true, tiles: [tile(3, "Terminal", x: 0)],
                      isOnScreen: onScreen == "2", isFullscreenLayout: false),
            ]),
        ])
    }

    static func evidence() -> LiveMapEvidence {
        var evidence = map().testEvidence()
        let row1 = LiveMapRowKey(display: "display-main", label: "1"), row2 = LiveMapRowKey(display: "display-main", label: "2")
        evidence.windows = [
            .init(row: row1, slotID: 1): .init(app: terminal, windowID: 1),
            .init(row: row1, slotID: 2): .init(app: browser, windowID: 2),
            .init(row: row2, slotID: 3): .init(app: terminal, windowID: 3),
        ]
        return evidence
    }

    static func report(_ agents: [SourceAgent], windowTitles: [String: Set<String>] = [:]) -> AgentSourceEvent {
        .report(AgentSourceReport(agents: agents, processIDs: [7], windowTitles: windowTitles))
    }
}

/// A watching iPad that shows agents, at Ready, holding the desk's map.
@MainActor
struct AgentDesk {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let session = TestSessionSource()
    let agents = FakeAgentSource()
    let changes = TestSessionChanges()
    let commands = TestTapCommands()
    let observer = TestTapObserver()
    let health: SpacemanHealthPresentation
    var heldMap: SnapshotVersion?
    var heldAgents: SnapshotVersion?
    var nextRequest: UInt64 = 1

    init(
        names: WorkspaceNames = WorkspaceNames(file: nil), titleReader: (any WindowTitleReading)? = nil,
        signals: SignalAgentSource? = nil
    ) async {
        // With a signal source, the fake stands for Rex beside it.
        let rex = agents
        let agentSource: any AgentSource = signals.map { CombinedAgentSource(rex: rex, signals: $0) } ?? rex
        health = SpacemanHealthPresentation(
            source: source, clock: clock, mapReader: reader, session: session,
            tapCommands: commands, tapObserver: observer,
            agentSource: agentSource, signalSource: signals, sessionChanges: changes, wallClock: { Date(timeIntervalSince1970: 1_090) },
            workspaceNames: names, titleReader: titleReader
        )
        // Never the owner's own settings: each test turns on what it needs.
        health.consoleSettings = { .off }
        _ = await ask()
        await reader.waitForRead(count: 1)
        await reader.finishRead(with: AgentDeskFixture.map(), evidence: AgentDeskFixture.evidence())
        await waitForFinishedMapReads(1, in: health)
        await source.waitForWorkspaceProbe(count: 1)
        await source.completeHealthProbe()
        await waitForHealthStatus("Workspace state current", from: health)
    }

    /// A health request from a panel that shows agents, taking in what the reply carries.
    mutating func ask(hold: Bool = false, showsAgents: Bool = true) async -> RemoteHealthReply {
        let requestID = nextRequest
        nextRequest += 1
        let reply = await health.remoteHealthRequested(
            requestID: requestID, observerID: "ipad", heldMap: heldMap,
            hold: hold ? HealthHold(shownReply: requestID - 1) : nil,
            agents: showsAgents ? AgentListAsk(held: heldAgents) : nil
        )
        if let update = reply.mapUpdate { heldMap = update.version }
        if let update = reply.agentUpdate { heldAgents = update.version }
        return reply
    }

    /// Waits until the presentation has taken in a source event.
    func waitForAgents(_ predicate: @MainActor (SpacemanHealthPresentation) -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate(health), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(predicate(health))
    }

    func send(_ event: AgentSourceEvent) async {
        let revision = health.agentRevision
        let map = health.currentMap?.version
        agents.send(event)
        await waitForAgents { $0.agentRevision != revision || $0.currentMap?.version != map || event == .lost }
    }

    func finish() { health.remoteAccessRevoked(observerID: "ipad") }
}

/// Each tile's mark as a person reads it: “Terminal: 1 waiting”.
nonisolated func marks(_ map: WorkspaceMap?) -> [String] {
    (map?.displays ?? []).flatMap(\.workspaces).flatMap { workspace in
        workspace.tiles.map { "\(workspace.label) \($0.appName): \($0.agentMark?.words ?? "–")" }
    }
}

@MainActor
@Test("the health reply carries the agent list only when the iPad's version differs, with each state's age", .timeLimit(.minutes(1)))
func agentListRidesTheReply() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    #expect(desk.agents.follows == 1)
    _ = await desk.ask()
    await desk.send(AgentDeskFixture.report([
        sourceAgent("a", name: "auth", .waiting, waitingFor: .permission, message: "Wants to run a command"),
        sourceAgent("m", name: "migrate", .working, message: "Running migrations", since: Date(timeIntervalSince1970: 1_085)),
    ]))
    let first = await desk.ask()
    let list = try #require(first.agentUpdate)
    #expect(list.agents.map { "\($0.group) · \($0.name): \($0.state?.rawValue ?? "none"), \($0.message ?? "–"), \($0.stateAgeSeconds)s" } == [
        "api · auth: waiting, Wants to run a command, 90s",
        "api · migrate: working, Running migrations, 5s",
    ])
    #expect(list.agents.first?.waitingFor == .permission)
    #expect(first.agents == .verified(version: list.version, remainingMilliseconds: 6_000))
    // Nothing on the wire names the source's panes or the process.
    let json = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
    #expect(!json.contains("\"a\"") && !json.contains("pid"))

    let unchanged = await desk.ask()
    #expect(unchanged.agentUpdate == nil)
    #expect(unchanged.agents == first.agents)

    // A panel from before agents is told nothing about them.
    let older = await desk.ask(showsAgents: false)
    #expect(older.agents == nil && older.agentUpdate == nil)
}

@MainActor
@Test("tiles of the source's process carry the most urgent state and its count; working and none mark nothing", .timeLimit(.minutes(1)))
func tilesCarryAgentMarks() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    await desk.send(AgentDeskFixture.report([sourceAgent("w", .working), sourceAgent("n", nil)]))
    #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: –", "1 Browser: –", "2 Terminal: –"])

    await desk.send(AgentDeskFixture.report([
        sourceAgent("w", .working), sourceAgent("d", .done), sourceAgent("f1", .failed), sourceAgent("f2", .failed),
    ]))
    // Both windows of the terminal show every agent; the browser shows none.
    #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: 2 failed", "1 Browser: –", "2 Terminal: 2 failed"])

    await desk.send(AgentDeskFixture.report([sourceAgent("w", .waiting), sourceAgent("d", .done), sourceAgent("f1", .failed)]))
    let reply = await desk.ask()
    #expect(marks(reply.mapUpdate?.map) == ["1 Terminal: 1 waiting", "1 Browser: –", "2 Terminal: 1 waiting"])
}

@MainActor
@Test("a change in the agent list wakes a held request", .timeLimit(.minutes(1)))
func agentChangeWakesHeldRequest() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    await desk.send(AgentDeskFixture.report([sourceAgent("m", .working, message: "Running migrations")]))
    _ = await desk.ask()
    _ = await desk.ask()

    var held = desk
    let reply = Task { await held.ask(hold: true) }
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    // Only the message changes: the list is a new version, the map is not.
    let map = desk.health.currentMap?.version
    desk.agents.send(AgentDeskFixture.report([sourceAgent("m", .working, message: "Applying 0042")]))
    let woken = await reply.value
    #expect(woken.agentUpdate?.agents.first?.message == "Applying 0042")
    #expect(woken.mapUpdate == nil)
    #expect(desk.health.currentMap?.version == map)
}

@MainActor
@Test("six seconds after the source stops hearing, the data is stale and the marks leave the tiles", .timeLimit(.minutes(1)))
func staleAgentsLoseTheirMarks() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    await desk.send(AgentDeskFixture.report([sourceAgent("a", .waiting)]))
    _ = await desk.ask()
    await desk.clock.advance(to: .seconds(1))
    desk.agents.send(.lost)
    await desk.waitForAgents { !$0.agentRoster.isLive }
    var reply = await desk.ask()
    #expect(reply.agents.map { if case let .verified(_, remaining) = $0 { remaining } else { -1 } } == Int64(6_000))
    #expect(marks(desk.health.currentMap?.map).first == "1 Terminal: 1 waiting")

    await desk.clock.waitForSleeper(deadline: .seconds(7))
    // The iPad keeps asking, so the watch outlives the six seconds.
    await desk.clock.advance(to: .seconds(2))
    _ = await desk.ask()
    await desk.clock.advance(to: .seconds(7))
    await desk.waitForAgents { $0.currentMap?.map.hasAgentMarks == false }
    // Keep the rest of the desk fresh, so only the agents are old.
    reply = await desk.ask()
    #expect(reply.agents.map { if case let .verified(_, remaining) = $0 { remaining } else { -1 } } == Int64(0))
    #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: –", "1 Browser: –", "2 Terminal: –"])
}

@MainActor
@Test("nothing about agents leaves a locked Mac, and agents are followed only while an iPad watches", .timeLimit(.minutes(1)))
func agentsNeedAWatcherAndAnUnlockedMac() async throws {
    var desk = await AgentDesk()
    await desk.send(AgentDeskFixture.report([sourceAgent("a", .waiting, message: "Wants to run a command")]))
    await desk.session.setLocked(true)
    let locked = await desk.ask()
    #expect(locked.macLocked && locked.agents == nil && locked.agentUpdate == nil && locked.mapUpdate == nil)

    desk.finish()
    #expect(desk.agents.stops == 1)
    #expect(desk.health.publishedAgents == nil)
}

@MainActor
@Test("a screen lock wakes a held request at once, before any check", .timeLimit(.minutes(1)))
func lockWakesHeldRequest() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    _ = await desk.ask()
    var held = desk
    let reply = Task { await held.ask(hold: true) }
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.session.setLocked(true)
    desk.changes.send(.locked)
    let woken = await reply.value
    #expect(woken.macLocked)
    #expect(woken.heldMilliseconds == 0)
}

@Test("an agent list and a mark from a newer Mac read on a panel that knows less")
func agentWireCompatibility() throws {
    let newer = """
    {"id":"agent-1","group":"api","name":"auth","state":"thinking","waitingFor":"payment","stateAgeSeconds":3,"jumps":true}
    """
    let agent = try JSONDecoder().decode(Agent.self, from: Data(newer.utf8))
    #expect(agent.state == nil && agent.waitingFor == nil && agent.jumps)
    let tile = """
    {"slotID":1,"frame":{"x":0,"y":0,"width":1,"height":1},"isFocused":false,"agentMark":{"state":"sleeping","count":2}}
    """
    #expect(try JSONDecoder().decode(WorkspaceMapTile.self, from: Data(tile.utf8)).agentMark == nil)
}

@MainActor
@Test("30 seconds after the source stops answering the console leaves, and it comes back when the source answers", .timeLimit(.minutes(1)))
func absentSourceRemovesTheConsole() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    await desk.send(AgentDeskFixture.report([sourceAgent("a", .waiting)]))
    _ = await desk.ask()
    desk.agents.send(.lost)
    await desk.waitForAgents { !$0.agentRoster.isLive }
    // The iPad keeps asking; each request comes when no health check is due.
    for second in [2, 7, 12, 17, 22, 27] {
        await desk.clock.advance(to: .seconds(second))
        let reply = await desk.ask()
        #expect(reply.agents != nil, "still listed, stale, at \(second) s")
    }
    await desk.clock.waitForSleeper(deadline: .seconds(30))
    await desk.clock.advance(to: .milliseconds(29_999))
    #expect(desk.health.publishedAgents != nil)
    await desk.clock.advance(to: .seconds(30))
    await desk.waitForAgents { $0.publishedAgents == nil }
    let gone = await desk.ask()
    #expect(gone.agents == nil && gone.agentUpdate == nil)
    #expect(desk.health.currentMap?.map.hasAgentMarks == false)

    // Rex answers again: the console comes back.
    await desk.send(AgentDeskFixture.report([sourceAgent("a", .waiting)]))
    let back = await desk.ask()
    #expect(back.agentUpdate?.agents.map(\.name) == ["a"])
}
