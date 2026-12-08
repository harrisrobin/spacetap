import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTap

/// The health controller at Ready with the five agents and the Mac's console settings.
@MainActor
struct LinesPanel {
    let controller: RemoteHealthController
    let clock: TestRemoteHealthClock
    let sender: ControlledHealthSender
    let status: StatusRecorder
    let update = tapUpdate(1, onScreen: "1")
    var lines: [AgentLinesState] { recorder.values }
    var consoles: [ConsoleFeatures] { recorder.consoles }
    let recorder: Recorder

    @MainActor
    final class Recorder {
        var values: [AgentLinesState] = []
        var consoles: [ConsoleFeatures] = []
    }

    static func ready(_ features: ConsoleFeatures) async throws -> LinesPanel {
        let clock = TestRemoteHealthClock()
        let sender = ControlledHealthSender()
        let status = StatusRecorder()
        let recorder = Recorder()
        let controller = makeController(clock: clock, sender: sender, recorder: status)
        controller.linesDidChange = { recorder.values.append($0) }
        controller.consoleDidChange = { recorder.consoles.append($0) }
        controller.start()
        await sender.waitForRequests(1)
        let panel = LinesPanel(controller: controller, clock: clock, sender: sender, status: status, recorder: recorder)
        await sender.succeedRequest(1, response: panel.health(requestID: 1, features))
        await status.waitFor("MacBook · Ready")
        return panel
    }

    /// A healthy reply holding the map and the five agents, with these settings.
    func health(requestID: UInt64, _ features: ConsoleFeatures, sendingMap: Bool = true) -> PairingWireResponse {
        guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, update, sending: sendingMap) else {
            fatalError("verifiedResponse returns a health reply")
        }
        let list = AgentListUpdate(version: .init(sessionID: update.version.sessionID, revision: 1), agents: AgentFixture.five())
        return .health(macID: macID, macName: macName, reply: .init(
            requestID: requestID, sessionID: reply.sessionID, workspace: reply.workspace, mode: reply.mode, map: reply.map,
            mapUpdate: reply.mapUpdate, agents: .verified(version: list.version, remainingMilliseconds: 6_000),
            agentUpdate: requestID == 1 ? list : nil, console: features
        ))
    }

    func linesRequest(_ index: Int) async -> LastLinesRequest? {
        guard case let .lastLines(_, _, request)? = await sender.requests.dropFirst(index - 1).first else { return nil }
        return request
    }
}

@MainActor
@Suite("The panel asks for last lines", .timeLimit(.minutes(1)))
struct LastLinesControllerTests {
    @Test("with the setting on it asks for the followed agent's lines on its own held request, naming what it shows")
    func asksAndHolds() async throws {
        let panel = try await LinesPanel.ready(.init(lastLines: true))
        defer { panel.controller.stop() }
        #expect(panel.consoles.last == .init(lastLines: true))
        panel.controller.followLines(of: "agent-auth")
        await panel.sender.waitForRequests(2)
        let first = try #require(await panel.linesRequest(2))
        #expect(first.agentID == "agent-auth" && first.held == nil && first.wait == .seconds(2))

        await panel.sender.succeedRequest(2, response: .lastLines(macID: "mac-1", reply: .init(state: .lines, agentID: "agent-auth", lines: ["one", "two"])))
        await panel.clock.waitForSleep(at: .milliseconds(100))
        #expect(panel.lines.last == .lines(agentID: "agent-auth", ["one", "two"]))
        await panel.clock.advance(to: .milliseconds(100))
        await panel.sender.waitForRequests(3)
        #expect(try #require(await panel.linesRequest(3)).held == LastLines.digest(["one", "two"]))

        // Leaving the screen forgets every line.
        panel.controller.stop()
        #expect(panel.lines.last == AgentLinesState.none)
    }

    @Test("with the setting off nothing is asked until the Mac says it is on")
    func offAsksNothing() async throws {
        let panel = try await LinesPanel.ready(.off)
        defer { panel.controller.stop() }
        panel.controller.followLines(of: "agent-auth")
        // The next request is the 3-second health poll, not lines.
        await panel.clock.advance(to: .seconds(3))
        await panel.sender.waitForRequests(2)
        guard case .health? = await panel.sender.requests.last else {
            Issue.record("the panel asked for lines with the setting off")
            return
        }
        await panel.sender.succeedRequest(2, response: panel.health(requestID: 2, .init(lastLines: true), sendingMap: false))
        await panel.sender.waitForRequests(3)
        #expect(try #require(await panel.linesRequest(3)).agentID == "agent-auth")
    }

    @Test("turning the setting off, or the Mac refusing, takes the lines away")
    func offForgets() async throws {
        let panel = try await LinesPanel.ready(.init(lastLines: true))
        defer { panel.controller.stop() }
        panel.controller.followLines(of: "agent-auth")
        await panel.sender.waitForRequests(2)
        await panel.sender.succeedRequest(2, response: .lastLines(macID: "mac-1", reply: .init(state: .lines, agentID: "agent-auth", lines: ["one"])))
        await panel.clock.waitForSleep(at: .milliseconds(100))
        await panel.clock.advance(to: .milliseconds(100))
        await panel.sender.waitForRequests(3)
        await panel.sender.succeedRequest(3, response: .lastLines(macID: "mac-1", reply: .init(state: .off, agentID: "agent-auth")))
        await panel.clock.waitForSleep(at: .milliseconds(1_100))
        #expect(panel.lines.last == AgentLinesState.none)
    }
}
