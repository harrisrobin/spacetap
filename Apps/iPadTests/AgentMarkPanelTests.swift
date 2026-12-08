import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// The fixture desk with marks: the terminal beside the browser on screen
/// waits, the small browser in Workspace 5 (slot 52) has failed, and the
/// small Safari below it (slot 53) carries `safariMark`, none by default.
@MainActor
func markedDesk(
    mainMark: AgentMark? = .init(state: .waiting, count: 1), smallMark: AgentMark? = .init(state: .failed, count: 2), safariMark: AgentMark? = nil
) -> WorkspaceMap {
    let desk = PanelFixture.desk()
    return WorkspaceMap(displays: desk.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.withTiles(workspace.tiles.map { tile in
                switch (display.id, workspace.label, tile.slotID) {
                case ("display-main", "1", 12?): tile.marked(mainMark)
                case ("display-main", "5", 52?): tile.marked(smallMark)
                case ("display-main", "5", 53?): tile.marked(safariMark)
                default: tile
                }
            })
        })
    })
}

/// The fixture desk marked as the Mac would for the five fixture agents with
/// titles off: every tile of the terminal's process carries the most urgent
/// state among them, one waiting.
@MainActor
func consoleDesk() -> WorkspaceMap {
    let desk = PanelFixture.desk()
    return WorkspaceMap(displays: desk.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.withTiles(workspace.tiles.map { tile in
                tile.app?.name == "Terminal" ? tile.marked(.init(state: .waiting, count: 1)) : tile
            })
        })
    })
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

@MainActor
@Test("a marked tile draws the ring in its state's colour, and its count under the name")
func markOnALargeTile() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(markedDesk()), taps: .init(enabled: true))
    let terminal = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.last)
    terminal.layoutIfNeeded()
    #expect(terminal.markText == "1 waiting")
    #expect(!terminal.showsCornerDot)
    #expect(terminal.layer.borderWidth == 1.5)
    #expect(terminal.layer.borderColor == PanelTheme.amber.withAlphaComponent(0.75).cgColor)
    #expect(terminal.accessibilityLabel?.hasSuffix("1 agent waiting") == true)
    // The browser beside it carries nothing.
    let browser = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.first)
    #expect(browser.markText == nil && !browser.showsCornerDot)
}

@MainActor
@Test("a tile too small for a name shows an 8 point dot in its top trailing corner, and failed a diamond, on a wide panel with no bar")
func markOnASmallTile() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    // Both small tiles in Workspace 5: the browser failed, Safari waiting.
    hosted.show(ready, map: .shown(markedDesk(safariMark: .init(state: .waiting, count: 1))), taps: .init(enabled: true))
    let card = try #require(hosted.panel.liveMap.card(forWorkspace: "5", onDisplay: "display-main"))
    let failed = try #require(card.tileViews.first { $0.tile.id == "slot 52" })
    let waiting = try #require(card.tileViews.first { $0.tile.id == "slot 53" })
    failed.layoutIfNeeded()
    waiting.layoutIfNeeded()

    #expect(waiting.markText == nil)
    #expect(waiting.showsCornerDot && !waiting.cornerMarkIsDiamond)
    #expect(waiting.cornerDotFrame == CGRect(x: waiting.bounds.width - 15, y: 7, width: 8, height: 8))

    // Both ring their tiles: the mark's shape tells them apart, not only its colour.
    #expect(failed.markText == nil)
    #expect(failed.showsCornerDot && failed.cornerMarkIsDiamond)
    #expect(abs(failed.cornerDotFrame.midX - (failed.bounds.width - 11)) < 0.01)
    #expect(abs(failed.cornerDotFrame.midY - 11) < 0.01)
    #expect(abs(failed.cornerDotFrame.width - 6 * 2.squareRoot()) < 0.01)
    #expect(failed.layer.borderWidth == 1.5 && waiting.layer.borderWidth == 1.5)
    #expect(failed.markColor == PanelTheme.red)
    #expect(failed.accessibilityLabel?.hasSuffix("2 agents failed") == true)
}

@MainActor
@Test("done marks in the text colour with no ring, and a focused tile keeps its focus look under a mark")
func doneAndFocusedMarks() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(markedDesk(mainMark: .init(state: .done, count: 1))), taps: .init(enabled: true))
    let terminal = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.last)
    terminal.layoutIfNeeded()
    #expect(terminal.markText == "1 done")
    #expect(terminal.layer.borderWidth == 0)
    #expect(terminal.markColor == PanelTheme.text)

    let focused = WorkspaceMap(displays: markedDesk().displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.withTiles(workspace.tiles.map { tile in
                tile.slotID == 12 ? WorkspaceMapTile(slotID: 12, app: tile.app, frame: tile.frame, isFocused: true, agentMark: tile.agentMark) : tile
            })
        })
    })
    hosted.show(ready, map: .shown(focused), taps: .init(enabled: true))
    #expect(terminal.backgroundColor == PanelTheme.focusedTile)
    #expect(terminal.layer.borderColor == PanelTheme.amber.withAlphaComponent(0.75).cgColor)
}

@MainActor
@Test("a mark that changes cross-fades in place: the tile neither moves nor resizes")
func markChangeDoesNotMove() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(markedDesk(mainMark: nil)), taps: .init(enabled: true))
    let terminal = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.last)
    let before = (terminal.center, terminal.bounds)
    hosted.show(ready, map: .shown(markedDesk()), taps: .init(enabled: true))
    #expect(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.last === terminal)
    #expect(terminal.layer.animation(forKey: kCATransition)?.duration == PanelTheme.Duration.agentState)
    #expect((terminal.center, terminal.bounds) == before)
}

@MainActor
@Test("the panel asks for agents with every request and tap, naming the list it holds", .timeLimit(.minutes(1)))
func panelAsksForAgents() async throws {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)
    var consoles: [AgentConsoleState] = []
    controller.agentsDidChange = { consoles.append($0) }
    controller.start()
    await sender.waitForRequests(1)
    guard case let .health(_, _, _, _, _, ask) = await sender.requests[0] else { Issue.record("Expected a health request"); return }
    #expect(ask == AgentListAsk(held: nil))

    let update = tapUpdate(1, onScreen: "1")
    let list = AgentListUpdate(version: .init(sessionID: update.version.sessionID, revision: 3), agents: [
        Agent(id: "agent-1", group: "api", name: "auth", state: .waiting, waitingFor: .permission, message: "Wants to run a command", stateAgeSeconds: 60, jumps: true),
    ])
    guard case let .health(macID, macName, reply) = verifiedResponse(requestID: 1, update) else { return }
    await sender.succeedRequest(1, response: .health(macID: macID, macName: macName, reply: .init(
        requestID: 1, sessionID: reply.sessionID, workspace: reply.workspace, mode: reply.mode, map: reply.map,
        mapUpdate: reply.mapUpdate, agents: .verified(version: list.version, remainingMilliseconds: 6_000), agentUpdate: list
    )))
    await recorder.waitFor("MacBook · Ready")
    #expect(consoles.last == .listed(agents: list.agents, measuredAt: .zero, stale: false))

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    guard case let .health(_, _, _, _, _, second) = await sender.requests[1] else { Issue.record("Expected a health request"); return }
    #expect(second == AgentListAsk(held: list.version))
    controller.stop()
}
