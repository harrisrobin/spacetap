import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A desk at Ready holding one agent, “api · auth”, in the terminal.
@MainActor
private func jumpDesk() async -> (AgentDesk, String) {
    var desk = await AgentDesk()
    await desk.send(AgentDeskFixture.report([sourceAgent("rex-auth", name: "auth", .waiting, message: "Wants to run a command")]))
    let reply = await desk.ask()
    return (desk, reply.agentUpdate?.agents.first?.id ?? "")
}

@MainActor
private func jump(_ desk: AgentDesk, _ id: String, tapID: UUID = UUID()) -> Task<(TapOutcome, RemoteHealthReply), Never> {
    let request = TapRequest(tapID: tapID, requestID: 50, heldMap: desk.heldMap, target: .agent(id: id), agents: AgentListAsk(held: desk.heldAgents))
    return Task { await desk.health.remoteTapRequested(request, observerID: "ipad") }
}

private let terminalWindow = PhysicalWindowIdentity(app: AgentDeskFixture.terminal, windowID: 1)

/// Answers the jump's baseline, then one read showing the terminal focused on screen.
@MainActor
private func showTerminalFocused(_ desk: AgentDesk) async {
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(AgentDeskFixture.map())
    await desk.commands.waitForCommands(1)
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(AgentDeskFixture.map(), windows: AgentDeskFixture.evidence().windows, focused: terminalWindow)
}

@MainActor
@Test("a jump sends the tile's command once, then asks the source to show the agent, and is confirmed when both land", .timeLimit(.minutes(1)))
func jumpConfirmed() async throws {
    let (desk, id) = await jumpDesk()
    defer { desk.finish() }
    let outcome = jump(desk, id)
    await showTerminalFocused(desk)
    #expect(await outcome.value.0 == .confirmed)
    // The workspace on screen holding the terminal, by its window: never a bare number.
    #expect(await desk.commands.sent == [.switchTargetWindow(workspace: "1", window: 1)])
    #expect(desk.agents.shown.map(\.key) == ["rex-auth"])
    #expect(desk.agents.shown.map(\.pid) == [7])
}

@MainActor
@Test("a source that fails after the switch makes the jump Switch unconfirmed", .timeLimit(.minutes(1)))
func jumpSourceFails() async throws {
    let (desk, id) = await jumpDesk()
    defer { desk.finish() }
    desk.agents.failShows(true)
    let outcome = jump(desk, id)
    await showTerminalFocused(desk)
    #expect(await outcome.value.0 == .switchUnconfirmed)
    #expect(await desk.commands.sent.count == 1)
}

@MainActor
@Test("Spaceman refusing the switch is Switch failed, and the source is never asked", .timeLimit(.minutes(1)))
func jumpRefused() async throws {
    let (desk, id) = await jumpDesk()
    defer { desk.finish() }
    await desk.commands.answer(with: .refuse)
    let outcome = jump(desk, id)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(AgentDeskFixture.map())
    #expect(await outcome.value.0 == .switchFailed)
    #expect(desk.agents.shown.isEmpty)
}

@MainActor
@Test("an agent that is gone, or stale, is Target changed and nothing is sent", .timeLimit(.minutes(1)))
func jumpTargetChanged() async throws {
    var (desk, id) = await jumpDesk()
    defer { desk.finish() }
    await desk.send(AgentDeskFixture.report([sourceAgent("rex-other", name: "migrate", .working)]))
    _ = await desk.ask()
    #expect(await jump(desk, id).value.0 == .targetChanged)
    #expect(await jump(desk, "agent-unknown").value.0 == .targetChanged)
    #expect(await desk.commands.sent.isEmpty)
    #expect(desk.agents.shown.isEmpty)
}

@MainActor
@Test("an agent whose window has no tile that takes taps cannot be jumped to", .timeLimit(.minutes(1)))
func jumpWithoutATile() async throws {
    var desk = await AgentDesk()
    defer { desk.finish() }
    // The source names a process with no tile on the map.
    desk.agents.send(.report(AgentSourceReport(agents: [sourceAgent("x", .waiting)], processIDs: [99])))
    await desk.waitForAgents { $0.publishedAgents != nil }
    let reply = await desk.ask()
    let agent = try #require(reply.agentUpdate?.agents.first)
    #expect(!agent.jumps)
    #expect(await jump(desk, agent.id).value.0 == .targetChanged)
    #expect(await desk.commands.sent.isEmpty)
}

@MainActor
@Test("a repeated jump gets the first outcome and nothing is sent twice", .timeLimit(.minutes(1)))
func jumpRepeated() async throws {
    let (desk, id) = await jumpDesk()
    defer { desk.finish() }
    let tapID = UUID()
    let first = jump(desk, id, tapID: tapID)
    await showTerminalFocused(desk)
    #expect(await first.value.0 == .confirmed)
    #expect(await jump(desk, id, tapID: tapID).value.0 == .confirmed)
    #expect(await desk.commands.sent.count == 1)
    #expect(desk.agents.shown.count == 1)
}

@Test("a jump survives the wire, and an agent id is bounded")
func jumpOnTheWire() throws {
    let tap = TapRequest(requestID: 4, heldMap: nil, target: .agent(id: "agent-abc"), agents: AgentListAsk(held: nil))
    let decoded = try JSONDecoder().decode(TapRequest.self, from: try JSONEncoder().encode(tap))
    #expect(decoded == tap)
    #expect(tap.isWellFormed)
    #expect(!TapRequest(requestID: 4, heldMap: nil, target: .agent(id: "")).isWellFormed)
    #expect(!TapRequest(requestID: 4, heldMap: nil, target: .agent(id: String(repeating: "a", count: 65))).isWellFormed)
}

@MainActor
@Test("a jump to an agent whose data is stale is Target changed, and nothing is sent", .timeLimit(.minutes(1)))
func jumpStale() async throws {
    var (desk, id) = await jumpDesk()
    defer { desk.finish() }
    desk.agents.send(.lost)
    await desk.waitForAgents { !$0.agentRoster.isLive }
    // Keep the rest of the desk fresh, so only the agents are old.
    await desk.clock.advance(to: .seconds(2))
    await desk.source.waitForWorkspaceProbe(count: 2)
    await desk.source.completeHealthProbe()
    await desk.reader.waitForRead(count: 2)
    await desk.reader.finishRead(with: AgentDeskFixture.map(), evidence: AgentDeskFixture.evidence())
    await waitForFinishedMapReads(2, in: desk.health)
    _ = await desk.ask()
    await desk.clock.advance(to: .milliseconds(6_500))
    #expect(desk.health.agentRoster.isStale(at: .milliseconds(6_500)))
    #expect(await jump(desk, id).value.0 == .targetChanged)
    #expect(await desk.commands.sent.isEmpty)
    #expect(desk.agents.shown.isEmpty)
}
