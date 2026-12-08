import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// The agent console and the health controller, wired as the panel wires them.
@MainActor
private struct JumpPanel {
    let window: UIWindow
    let console: AgentConsoleView
    let controller: RemoteHealthController
    let clock: TestRemoteHealthClock
    let sender: ControlledHealthSender
    let status: StatusRecorder
    let update = tapUpdate(1, onScreen: "1")

    static func ready(_ agents: [Agent] = AgentFixture.five(), remaining: Int64 = 6_000) async throws -> JumpPanel {
        let clock = TestRemoteHealthClock()
        let sender = ControlledHealthSender()
        let status = StatusRecorder()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 300)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        let console = AgentConsoleView()
        console.frame = CGRect(x: 24, y: 40, width: 1146, height: AgentConsoleMetrics.cardHeight(rows: 3))
        host.view.addSubview(console)
        let controller = makeController(clock: clock, sender: sender, recorder: status)
        console.now = { clock.now }
        controller.agentsDidChange = { console.show($0); console.layoutIfNeeded() }
        controller.tapsDidChange = { console.showTaps($0) }
        console.onTap = { controller.tap($0) }
        controller.start()
        await sender.waitForRequests(1)
        let panel = JumpPanel(window: window, console: console, controller: controller, clock: clock, sender: sender, status: status)
        let list = AgentListUpdate(version: .init(sessionID: panel.update.version.sessionID, revision: 1), agents: agents)
        guard case let .health(macID, macName, reply) = verifiedResponse(requestID: 1, panel.update) else { throw TestFailure() }
        await sender.succeedRequest(1, response: .health(macID: macID, macName: macName, reply: .init(
            requestID: 1, sessionID: reply.sessionID, workspace: reply.workspace, mode: reply.mode, map: reply.map,
            mapUpdate: reply.mapUpdate, agents: .verified(version: list.version, remainingMilliseconds: remaining), agentUpdate: list
        )))
        await status.waitFor("MacBook · Ready")
        console.layoutIfNeeded()
        return panel
    }

    func row(_ id: String) throws -> AgentRowControl { try #require(console.row(forAgent: id)) }

    /// A tap's reply as the Mac sends it: with its outcome and the agent list's evidence.
    func jumpReply(requestID: UInt64, outcome: TapOutcome) -> PairingWireResponse {
        guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, update, sending: false) else {
            fatalError("verifiedResponse returns a health reply")
        }
        let version = SnapshotVersion(sessionID: update.version.sessionID, revision: 1)
        return .tap(macID: macID, macName: macName, outcome: outcome, reply: .init(
            requestID: requestID, sessionID: reply.sessionID, workspace: reply.workspace, mode: reply.mode, map: reply.map,
            agents: .verified(version: version, remainingMilliseconds: 6_000)
        ))
    }

    func press(_ control: UIControl) {
        control.sendActions(for: .touchDown)
        control.sendActions(for: .touchUpInside)
    }

    func close() {
        controller.stop()
        window.isHidden = true
    }
}

private struct TestFailure: Error {}

@MainActor
@Test("a press on a row sends one tap whose target is the agent, shows the pending look, and the outcome shows for 5 seconds", .timeLimit(.minutes(1)))
func rowPressIsAJump() async throws {
    let panel = try await JumpPanel.ready()
    defer { panel.close() }
    let auth = try panel.row("agent-auth")
    #expect(auth.tapTarget == .agent(id: "agent-auth"))
    #expect(auth.accessibilityTraits.contains(.button))

    panel.press(auth)
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .agent(id: "agent-auth"))
    #expect(auth.isPending && auth.backgroundColor == PanelTheme.pendingTile)
    // Every other row refuses presses while the jump is pending.
    #expect(try !panel.row("agent-panel").isAvailable)

    await panel.sender.succeedRequest(2, response: panel.jumpReply(requestID: 2, outcome: .switchUnconfirmed))
    await panel.status.waitFor("MacBook · Switch unconfirmed")
    #expect(!auth.isPending && auth.isAvailable)
    #expect(await panel.sender.taps.count == 1)
    await panel.clock.advance(to: .seconds(5))
    await panel.status.waitFor("MacBook · Ready", count: 2)
}

@MainActor
@Test("a row whose agent has no tile that takes taps is not a button", .timeLimit(.minutes(1)))
func unreachableRowIsNoButton() async throws {
    var agents = AgentFixture.five()
    agents[0] = AgentFixture.agent("agent-panel", "spacetap", "panel", .working, "Editing", jumps: false)
    let panel = try await JumpPanel.ready(agents)
    defer { panel.close() }
    let row = try panel.row("agent-panel")
    #expect(row.tapTarget == nil)
    #expect(!row.accessibilityTraits.contains(.button))
    panel.press(row)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("a stale list's rows are no buttons", .timeLimit(.minutes(1)))
func staleRowsAreNoButtons() async throws {
    let panel = try await JumpPanel.ready(remaining: 2_000)
    defer { panel.close() }
    #expect(try panel.row("agent-auth").tapTarget != nil)
    await panel.clock.advance(to: .seconds(2))
    await panelCondition { panel.console.console?.isStale == true }
    #expect(try panel.row("agent-auth").tapTarget == nil)
}
