import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// The agents of a report as a person reads a row: “group · name: state, message”.
nonisolated func readings(_ report: AgentSourceReport) -> [String] {
    report.agents.map { agent in
        var state = agent.state?.rawValue ?? "none"
        if let waitingFor = agent.waitingFor { state += " (\(waitingFor.rawValue))" }
        return "\(agent.group) · \(agent.name): \(state), \(agent.message ?? "–")"
    }
}

@MainActor
private func nextReport(_ iterator: inout AsyncStream<AgentSourceEvent>.Iterator) async throws -> AgentSourceReport {
    guard case let .report(report)? = await iterator.next(isolation: #isolation) else {
        Issue.record("Expected a report")
        throw TestHealthError.failed
    }
    return report
}

@MainActor
@Test("the Rex source lists every pane that reports a status, named by session and tab", .timeLimit(.minutes(1)))
func rexListsAgents() async throws {
    let runner = RexFixture.desk()
    let backoff = TestBackoff()
    let source = RexAgentSource(runner: runner, sleep: { try await backoff.sleep($0) })
    var events = source.follow().makeAsyncIterator()

    let report = try await nextReport(&events)
    #expect(readings(report) == [
        "api · auth: waiting (permission), Wants to run a command",
        "api · migrate · left: working, Running migrations",
        // Idle is no state; with no message the record's title stands in.
        "api · migrate · right: none, Waiting for input",
        "web · checkout: done, Opened pull request 212",
    ])
    // Only the Rex app on this Mac shows them, not one connected from elsewhere.
    #expect(report.processIDs == [777])
    // The files pane is no terminal and the quiet pane never reported: neither is asked or listed.
    #expect(!runner.calls.contains(["block", "call", "-s", "session:api", "-b", "block:files", "program_status"]))
    #expect(runner.calls.first == ["events", "--all", "--json"])
}

@MainActor
@Test("two agents never read the same, even with no pane labels to tell them apart", .timeLimit(.minutes(1)))
func rexAgentsNeverReadTheSame() async throws {
    let runner = FakeRexRunner(outputs: [
        "ls --json": RexFixture.sessions([("session:docs", "docs")]),
        "client ls --json": RexFixture.clients(appPID: 777),
        "api call -s session:docs session.view": RexFixture.view(session: "session:docs", label: "docs", tabs: [
            .init(id: "window:guide", label: "guide", panes: [.init(id: "block:g1"), .init(id: "block:g2")]),
        ]),
        "block call -s session:docs -b block:g1 program_status": RexFixture.status([RexFixture.record("working", msg: "Writing the setup page")]),
        "block call -s session:docs -b block:g2 program_status": RexFixture.status([RexFixture.record("working", msg: "Checking links")]),
    ])
    let source = RexAgentSource(runner: runner, sleep: { _ in })
    var events = source.follow().makeAsyncIterator()
    let report = try await nextReport(&events)
    #expect(report.agents.map(\.name) == ["guide", "guide 2"])
}

@MainActor
@Test("a message is one line of at most 120 characters", .timeLimit(.minutes(1)))
func rexMessageIsCut() async throws {
    let long = String(repeating: "word ", count: 40) + "\nsecond line"
    let runner = FakeRexRunner(outputs: [
        "ls --json": RexFixture.sessions([("session:api", "api")]),
        "client ls --json": RexFixture.clients(appPID: 777),
        "api call -s session:api session.view": RexFixture.view(session: "session:api", label: "api", tabs: [
            .init(id: "window:auth", label: "auth", panes: [.init(id: "block:a1")]),
        ]),
        "block call -s session:api -b block:a1 program_status": RexFixture.status([RexFixture.record("working", msg: long)]),
    ])
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    let message = try #require(try await nextReport(&events).agents.first?.message)
    #expect(message.count == 120)
    #expect(!message.contains("\n"))
    #expect(message.hasSuffix("…"))
}

@MainActor
@Test("events change a state at once, remove a pane's agent and follow new tabs", .timeLimit(.minutes(1)))
func rexFollowsEvents() async throws {
    let runner = RexFixture.desk()
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    let first = try await nextReport(&events)
    let migratingSince = try #require(first.agents.first { $0.name == "migrate · left" }?.stateChangedAt)

    // A new message in the same state keeps the state's age.
    runner.send(RexFixture.changed(session: "session:api", pane: "block:m1",
                                   RexFixture.record("working", msg: "Applying 0042", at: "2026-12-08T10:01:00.000Z")))
    var report = try await nextReport(&events)
    #expect(report.agents.first { $0.name == "migrate · left" }?.message == "Applying 0042")
    #expect(report.agents.first { $0.name == "migrate · left" }?.stateChangedAt == migratingSince)

    runner.send(RexFixture.changed(session: "session:api", pane: "block:m1",
                                   RexFixture.record("error", msg: "Migration failed", at: "2026-12-08T10:02:00.000Z")))
    report = try await nextReport(&events)
    let failed = try #require(report.agents.first { $0.name == "migrate · left" })
    #expect(failed.state == .failed)
    #expect(failed.stateChangedAt == RexDesk.date("2026-12-08T10:02:00.000Z"))

    runner.send(RexFixture.removed(session: "session:web", pane: "block:w1", ids: [""]))
    report = try await nextReport(&events)
    #expect(!report.agents.contains { $0.group == "web" })

    // A new tab in a session is read once its view changes.
    runner.setOutput(RexFixture.view(session: "session:web", label: "web", tabs: [
        .init(id: "window:checkout", label: "checkout", panes: [.init(id: "block:w1"), .init(id: "block:w2")]),
        .init(id: "window:search", label: "search", panes: [.init(id: "block:w3")]),
    ]), for: "api call -s session:web session.view")
    runner.setOutput(RexFixture.status([RexFixture.record("blocked", kind: "question", msg: "Which index?")]),
                     for: "block call -s session:web -b block:w3 program_status")
    runner.send(RexFixture.viewChanged(session: "session:web"))
    report = try await nextReport(&events)
    #expect(readings(report).last == "web · search: waiting (question), Which index?")
    // Panes it already followed are not asked again.
    #expect(runner.calls.filter { $0 == ["block", "call", "-s", "session:api", "-b", "block:a1", "program_status"] }.count == 1)
}

@MainActor
@Test("an event older than what the Mac holds changes nothing", .timeLimit(.minutes(1)))
func rexIgnoresOlderRecords() async throws {
    let runner = RexFixture.desk()
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    _ = try await nextReport(&events)
    runner.send(RexFixture.changed(session: "session:api", pane: "block:a1",
                                   RexFixture.record("working", msg: "Stale", at: "2026-12-08T09:00:00.000Z")))
    runner.send(RexFixture.changed(session: "session:api", pane: "block:m1",
                                   RexFixture.record("done", msg: "Migrated", at: "2026-12-08T10:05:00.000Z")))
    let report = try await nextReport(&events)
    #expect(readings(report).first == "api · auth: waiting (permission), Wants to run a command")
    #expect(report.agents.first { $0.name == "migrate · left" }?.state == .done)
}

@MainActor
@Test("the event stream restarts after 1 second, then up to 30, and the data is reported lost", .timeLimit(.minutes(1)))
func rexRestartsWithBackoff() async throws {
    let runner = RexFixture.desk()
    let backoff = TestBackoff()
    var events = RexAgentSource(runner: runner, sleep: { try await backoff.sleep($0) }).follow().makeAsyncIterator()
    _ = try await nextReport(&events)

    runner.endStream()
    #expect(await events.next(isolation: #isolation) == .lost)
    await backoff.waitForSleeps(1)
    // Rex stays away: each list fails and the wait doubles.
    runner.removeOutput(for: "ls --json")
    for (index, expected) in [2, 4, 8, 16, 30, 30].enumerated() {
        await backoff.release()
        await backoff.waitForSleeps(index + 2)
        #expect(await backoff.requested.last == .seconds(expected))
    }
    #expect(await backoff.requested.first == .seconds(1))
    // Every event stream it started was stopped: no `rex events` is left running.
    await runner.waitForStreams(7)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while runner.streamsStopped < runner.streamsStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runner.streamsStopped == runner.streamsStarted)

    // Rex comes back.
    runner.setOutput(RexFixture.sessions([("session:api", "api"), ("session:web", "web")]), for: "ls --json")
    await backoff.release()
    let back = try await nextReport(&events)
    #expect(back.agents.count == 4)
}

@MainActor
@Test("without rex installed the source says nothing and runs nothing", .timeLimit(.minutes(1)))
func rexNotInstalled() async {
    let runner = FakeRexRunner(installed: false)
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    #expect(await events.next(isolation: #isolation) == nil)
    #expect(runner.calls.isEmpty)
}

@MainActor
@Test("following stops, and its process is killed, when nobody follows any more", .timeLimit(.minutes(1)))
func rexStopsWhenDropped() async throws {
    let runner = RexFixture.desk()
    var stream: AsyncStream<AgentSourceEvent>? = RexAgentSource(runner: runner, sleep: { _ in }).follow()
    var events = stream!.makeAsyncIterator()
    _ = try await nextReport(&events)
    stream = nil
    events = AsyncStream<AgentSourceEvent> { $0.finish() }.makeAsyncIterator()
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while runner.streamsStopped < 1, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runner.streamsStopped == 1)
}

@MainActor
@Test("a window title places the agents of the session it names, and nothing else", .timeLimit(.minutes(1)))
func rexPlacesWindowTitles() async throws {
    var events = RexAgentSource(runner: RexFixture.desk(), sleep: { _ in }).follow().makeAsyncIterator()
    let report = try await nextReport(&events)
    let api = Set(report.agents.filter { $0.group == "api" }.map(\.key))
    #expect(report.agentKeys(shownByWindowTitled: "auth - api") == api)
    #expect(report.agentKeys(shownByWindowTitled: "checkout - web")?.count == 1)
    #expect(report.agentKeys(shownByWindowTitled: "migrate - api") == nil)
    #expect(report.agentKeys(shownByWindowTitled: "Rex") == nil)
}

@MainActor
@Test("a jump selects the session and tab in the Rex app of the tile's process, then focuses the pane", .timeLimit(.minutes(1)))
func rexShowsAnAgent() async throws {
    let runner = RexFixture.desk()
    runner.setOutput("{}", for: "-C client:app do session.select session_id=session:api window_id=window:migrate")
    runner.setOutput("", for: "focus -s session:api block:m2")
    let source = RexAgentSource(runner: runner, sleep: { _ in })
    var events = source.follow().makeAsyncIterator()
    let report = try await nextReport(&events)
    let key = try #require(report.agents.first { $0.name == "migrate · right" }?.key)

    let callsBefore = runner.calls.count
    try await source.show(agentKey: key, inProcess: 777)
    // The follower already knows the app's client: the jump makes two calls, not three.
    #expect(Array(runner.calls.dropFirst(callsBefore)) == [
        ["-C", "client:app", "do", "session.select", "session_id=session:api", "window_id=window:migrate"],
        ["focus", "-s", "session:api", "block:m2"],
    ])
    // No Rex app runs as that process: nothing is selected.
    await #expect(throws: RexCLIError.self) { try await source.show(agentKey: key, inProcess: 999) }
    // Remote Control off: Rex refuses the selection, and the jump fails.
    runner.removeOutput(for: "-C client:app do session.select session_id=session:api window_id=window:migrate")
    await #expect(throws: RexCLIError.self) { try await source.show(agentKey: key, inProcess: 777) }
}

@MainActor
@Test("a jump to a Rex app the follower does not know yet looks its client up first", .timeLimit(.minutes(1)))
func rexShowsAnAgentInANewApp() async throws {
    let runner = RexFixture.desk()
    // The app is not connected when the follower lists, and connects before the jump.
    runner.setOutput(RexFixture.clients(appPID: nil), for: "client ls --json")
    runner.setOutput("{}", for: "-C client:app do session.select session_id=session:api window_id=window:migrate")
    runner.setOutput("", for: "focus -s session:api block:m2")
    let source = RexAgentSource(runner: runner, sleep: { _ in })
    var events = source.follow().makeAsyncIterator()
    let report = try await nextReport(&events)
    #expect(report.processIDs.isEmpty)
    let key = try #require(report.agents.first { $0.name == "migrate · right" }?.key)
    runner.setOutput(RexFixture.clients(appPID: 777), for: "client ls --json")

    let callsBefore = runner.calls.count
    try await source.show(agentKey: key, inProcess: 777)
    #expect(Array(runner.calls.dropFirst(callsBefore)) == [
        ["client", "ls", "--json"],
        ["-C", "client:app", "do", "session.select", "session_id=session:api", "window_id=window:migrate"],
        ["focus", "-s", "session:api", "block:m2"],
    ])
}

@MainActor
@Test("a jump whose remembered Rex client has gone stale looks the client up once and selects with the fresh one", .timeLimit(.minutes(1)))
func rexShowsAnAgentAfterTheClientChanged() async throws {
    let runner = RexFixture.desk()
    runner.setOutput("", for: "focus -s session:api block:m2")
    let source = RexAgentSource(runner: runner, sleep: { _ in })
    var events = source.follow().makeAsyncIterator()
    let report = try await nextReport(&events)
    let key = try #require(report.agents.first { $0.name == "migrate · right" }?.key)
    // The Rex app reconnected as the same process under a new client, and no
    // client event has reached the follower: the remembered client is refused.
    runner.setOutput(RexFixture.clients(appPID: 777).replacingOccurrences(of: "client:app", with: "client:new"), for: "client ls --json")
    runner.setOutput("{}", for: "-C client:new do session.select session_id=session:api window_id=window:migrate")

    let callsBefore = runner.calls.count
    try await source.show(agentKey: key, inProcess: 777)
    #expect(Array(runner.calls.dropFirst(callsBefore)) == [
        ["-C", "client:app", "do", "session.select", "session_id=session:api", "window_id=window:migrate"],
        ["client", "ls", "--json"],
        ["-C", "client:new", "do", "session.select", "session_id=session:api", "window_id=window:migrate"],
        ["focus", "-s", "session:api", "block:m2"],
    ])
}

@Test("the command line never starts a Rex server and reads through pipes only", .timeLimit(.minutes(1)))
func rexCLIArguments() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rex-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appending(path: "rex")
    try "#!/bin/sh\necho \"$@\"\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
    let cli = RexCLI(executable: script)

    let once = String(decoding: try await cli.run(["ls", "--json"]), as: UTF8.self)
    #expect(once == "--autostart=false --timeout=3s ls --json\n")
    var lines: [String] = []
    for try await line in cli.lines(["events", "--all", "--json"]) { lines.append(line) }
    #expect(lines == ["--autostart=false events --all --json"])
    #expect(RexCLI(executable: nil).isInstalled == false)
}

@Test("agent data is stale 6 seconds after the source stops hearing it, never while it follows")
func rosterStaleness() {
    var roster = AgentRoster(salt: "test")
    #expect(roster.isStale(at: .zero))
    let agent = SourceAgent(key: "k", group: "api", name: "auth", state: .working, waitingFor: nil, message: nil, stateChangedAt: .distantPast)
    roster.received(.report(AgentSourceReport(agents: [agent])), at: .seconds(1))
    #expect(!roster.isStale(at: .seconds(60)))
    #expect(roster.remaining(at: .seconds(60)) == .seconds(6))
    roster.received(.lost, at: .seconds(61))
    #expect(!roster.isStale(at: .milliseconds(66_999)))
    #expect(roster.isStale(at: .seconds(67)))
    #expect(roster.remaining(at: .seconds(64)) == .seconds(3))
}

@Test("rows keep the order agents first appeared in, and ids are opaque")
func rosterOrder() {
    func agent(_ key: String) -> SourceAgent {
        SourceAgent(key: key, group: "g", name: key, state: nil, waitingFor: nil, message: nil, stateChangedAt: .distantPast)
    }
    var roster = AgentRoster(salt: "test")
    roster.received(.report(AgentSourceReport(agents: [agent("b"), agent("c")])), at: .zero)
    roster.received(.report(AgentSourceReport(agents: [agent("a"), agent("c"), agent("b")])), at: .seconds(1))
    #expect(roster.agents.map(\.key) == ["b", "c", "a"])
    let id = roster.opaqueID(for: "rex\u{1F}session:api\u{1F}block:a1")
    #expect(!id.contains("session") && !id.contains("block"))
    #expect(roster.opaqueID(for: "b") != roster.opaqueID(for: "c"))
    #expect(roster.key(forOpaqueID: roster.opaqueID(for: "a")) == "a")
}

@MainActor
@Test("a session or pane that closes mid-stream drops out; the stream goes on and the data never goes stale", .timeLimit(.minutes(1)))
func rexCarriesOnWhenAReadFails() async throws {
    let runner = RexFixture.desk()
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    _ = try await nextReport(&events)

    // The web session closed: Rex no longer lists it or answers for it (it exits 3).
    runner.removeOutput(for: "api call -s session:web session.view")
    runner.setOutput(RexFixture.sessions([("session:api", "api")]), for: "ls --json")
    runner.send(RexFixture.viewChanged(session: "session:web"))
    var report = try await nextReport(&events)
    #expect(!report.agents.contains { $0.group == "web" })

    // A new pane whose status read fails reports nothing, and the list carries on.
    runner.setOutput(RexFixture.view(session: "session:api", label: "api", tabs: [
        .init(id: "window:auth", label: "auth", panes: [.init(id: "block:a1"), .init(id: "block:gone")]),
    ]), for: "api call -s session:api session.view")
    runner.send(RexFixture.viewChanged(session: "session:api"))
    report = try await nextReport(&events)
    #expect(readings(report) == ["api · auth: waiting (permission), Wants to run a command"])

    runner.send(RexFixture.changed(session: "session:api", pane: "block:a1",
                                   RexFixture.record("done", msg: "Allowed", at: "2026-12-08T10:09:00.000Z")))
    report = try await nextReport(&events)
    #expect(report.agents.first?.state == .done)
    // One event stream, never stopped, and nothing was reported lost.
    #expect(runner.streamsStarted == 1 && runner.streamsStopped == 0)
}

@MainActor
@Test("a live session whose view read fails once keeps its agents, and its next event reads it again", .timeLimit(.minutes(1)))
func rexKeepsASlowSession() async throws {
    let runner = RexFixture.desk()
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    _ = try await nextReport(&events)
    let webView = RexFixture.view(session: "session:web", label: "web", tabs: [
        .init(id: "window:checkout", label: "checkout", panes: [.init(id: "block:w1"), .init(id: "block:w2")]),
    ])

    // Rex is busy: the web session's view read fails once, but Rex still lists the session.
    runner.removeOutput(for: "api call -s session:web session.view")
    runner.send(RexFixture.viewChanged(session: "session:web"))
    // Wait until the read has failed and Rex has been asked for its sessions again.
    let viewRead = ["api", "call", "-s", "session:web", "session.view"]
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while (runner.calls.filter { $0 == viewRead }.count < 2 || runner.calls.filter { $0 == ["ls", "--json"] }.count < 2),
          ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(runner.calls.filter { $0 == ["ls", "--json"] }.count == 2)
    // It answers on the next event, which also changes a state, so a report follows.
    runner.setOutput(webView, for: "api call -s session:web session.view")
    runner.send(RexFixture.viewChanged(session: "session:web"))
    runner.send(RexFixture.changed(session: "session:web", pane: "block:w1",
                                   RexFixture.record("blocked", kind: "question", msg: "Which branch?", at: "2026-12-08T10:10:00.000Z")))
    let report = try await nextReport(&events)
    #expect(readings(report).last == "web · checkout: waiting (question), Which branch?")
    #expect(report.agents.count == 4)
    #expect(runner.streamsStarted == 1 && runner.streamsStopped == 0)
}

@MainActor
@Test("a view event for a session the source does not know lists the sessions again", .timeLimit(.minutes(1)))
func rexListsAgainForAnUnknownSession() async throws {
    let runner = RexFixture.desk()
    var events = RexAgentSource(runner: runner, sleep: { _ in }).follow().makeAsyncIterator()
    _ = try await nextReport(&events)
    runner.setOutput(RexFixture.sessions([("session:api", "api"), ("session:web", "web"), ("session:docs", "docs")]), for: "ls --json")
    runner.setOutput(RexFixture.view(session: "session:docs", label: "docs", tabs: [
        .init(id: "window:guide", label: "guide", panes: [.init(id: "block:d1")]),
    ]), for: "api call -s session:docs session.view")
    runner.setOutput(RexFixture.status([RexFixture.record("working", msg: "Writing the setup page")]),
                     for: "block call -s session:docs -b block:d1 program_status")
    runner.send(RexFixture.viewChanged(session: "session:docs"))
    let report = try await nextReport(&events)
    #expect(readings(report).last == "docs · guide: working, Writing the setup page")
}
