import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// The marked fixture desk with the names of the reference pictures.
@MainActor
func namedDesk(_ map: WorkspaceMap = consoleDesk(), names: [String: String] = ["main 1": "Code", "main 2": "Research", "main 4": "Comms", "side 1": "Chat"]) -> WorkspaceMap {
    WorkspaceMap(displays: map.displays.map { display in
        let side = display.id == "display-side" ? "side" : "main"
        return WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.named(names["\(side) \(workspace.label)"])
        })
    })
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

@MainActor
@Test("a name sits beside the label at 13 points, 12 at compact widths, and the empty line shows numbers only", arguments: [1194.0, 375])
func nameBesideTheLabel(width: Double) async throws {
    let hosted = try HostedPanel(width: width)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(namedDesk(names: ["main 2": "Research", "main 3": "Spare"])), taps: .init(enabled: true))
    let header = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main")?.headerControl)
    header.layoutIfNeeded()
    #expect(header.nameLabel.text == "Research" && !header.nameLabel.isHidden)
    #expect(header.nameLabel.font.pointSize == (width < 500 ? 12 : 13))
    #expect(header.nameLabel.textColor == PanelTheme.secondaryText)
    #expect(header.nameLabel.frame.minX > header.label.frame.maxX)
    // Workspace 3 is on the empty line: its number alone.
    #expect(hosted.panel.liveMap.emptyLabel(forWorkspace: "3", onDisplay: "display-main")?.label.text == "3")
}

@MainActor
@Test("a long name is cut short before On screen is, which keeps its words")
func longNameIsCut() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(namedDesk(names: ["main 1": "Everything for the release"])), taps: .init(enabled: true))
    let header = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.headerControl)
    header.layoutIfNeeded()
    #expect(header.showsOnScreenWords)
    #expect(!header.showsWholeName)
    #expect(header.nameLabel.frame.maxX <= header.bounds.width - 4 - (header.subviews.first { ($0 as? UILabel)?.text == "On screen" }?.bounds.width ?? 0))
}

@MainActor
@Test("VoiceOver reads the name after the workspace, and offers Rename as an action, on view-only cards too")
func nameAccessibility() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    var renamed: [String] = []
    hosted.panel.liveMap.onRename = { renamed.append($0.label) }
    hosted.show(ready, map: .shown(namedDesk()), taps: .init(enabled: true))
    let header = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main")?.headerControl)
    #expect(header.accessibilityLabel == "Workspace 2, Research")
    let rename = try #require(header.accessibilityCustomActions?.first)
    #expect(rename.name == "Rename")
    _ = rename.actionHandler?(rename)
    #expect(renamed == ["2"])
    let onScreen = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.headerControl)
    #expect(onScreen.accessibilityLabel == "Workspace 1, Code, On screen")
}

@MainActor
@Test("renaming opens the system alert titled with the workspace: its name, Save, Cancel and Remove Name")
func renameAlert() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(namedDesk()), taps: .init(enabled: true))
    let card = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main")?.card)
    hosted.panel.rename(card)
    let alert = try #require(hosted.panel.presentedViewController as? UIAlertController)
    #expect(alert.title == "Workspace 2")
    #expect(alert.textFields?.first?.text == "Research")
    #expect(alert.actions.map(\.title) == ["Cancel", "Remove Name", "Save"])
    #expect(alert.preferredAction?.title == "Save")

    let unnamed = try #require(hosted.panel.liveMap.card(forWorkspace: "5", onDisplay: "display-main")?.card)
    let second = hosted.panel.renameAlert(for: unnamed)
    #expect(second.actions.map(\.title) == ["Cancel", "Save"])
    #expect(second.textFields?.first?.text?.isEmpty != false)
}

@MainActor
@Test("a hold on the header is no tap: the header's press ends without sending", .timeLimit(.minutes(1)))
func holdIsNoTap() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    var taps: [TapTarget] = []
    var renamed = 0
    hosted.panel.liveMap.onTap = { taps.append($0) }
    hosted.panel.liveMap.onRename = { _ in renamed += 1 }
    hosted.show(ready, map: .shown(namedDesk()), taps: .init(enabled: true))
    let cell = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main"))
    let hold = try #require(cell.contentView.gestureRecognizers?.compactMap { $0 as? UILongPressGestureRecognizer }.first)
    #expect(hold.minimumPressDuration == 0.5)
    // A quick touch still selects the workspace.
    cell.headerControl.sendActions(for: .touchDown)
    cell.headerControl.sendActions(for: .touchUpInside)
    #expect(taps == [.workspace(display: "display-main", label: "2")])
}

@MainActor
@Test("naming sends one request and the reply's map shows the name", .timeLimit(.minutes(1)))
func namingFromTheController() async throws {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)
    controller.start()
    await sender.waitForRequests(1)
    let update = tapUpdate(1, onScreen: "1")
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update))
    await recorder.waitFor("MacBook · Ready")

    controller.nameWorkspace(display: "display-main", label: "2", name: "  Research  ")
    await sender.waitForRequests(2)
    guard case let .nameWorkspace(_, _, request) = await sender.requests[1] else { Issue.record("Expected a naming request"); return }
    #expect(request.display == "display-main" && request.label == "2" && request.name == "Research")
    #expect(request.heldMap == update.version)

    let named = WorkspaceMap(displays: update.map.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map {
            $0.label == "2" ? $0.named("Research") : $0
        })
    })
    let namedUpdate = LiveMapUpdate(version: .init(sessionID: update.version.sessionID, revision: 2), map: named)
    guard case let .health(macID, macName, reply) = verifiedResponse(requestID: 2, namedUpdate) else { return }
    await sender.succeedRequest(2, response: .workspaceNamed(macID: macID, macName: macName, named: true, reply: reply))
    await maps.waitFor { if case let .shown(map) = $0 { map.displays.first?.workspaces[1].name == "Research" } else { false } }
    controller.stop()
}

@MainActor
@Test("pictures of named workspaces at 1194 and 375 points")
func namePictures() async throws {
    for width in [1194.0, 375] {
        let hosted = try HostedPanel(width: width)
        defer { hosted.close() }
        hosted.show(ready, map: .shown(namedDesk()), taps: .init(enabled: true))
        hosted.panel.showAgents(AgentFixture.listed())
        hosted.window.layoutIfNeeded()
        try await hosted.picture(named: "names-\(Int(width))")
    }
}

@MainActor
@Test("an older name's late answer never replaces a newer one", .timeLimit(.minutes(1)))
func lateNameAnswerIsIgnored() async throws {
    let clock = TestRemoteHealthClock()
    // Requests are not cancelled by this sender, so the older answer really arrives late.
    let sender = ControlledHealthSender(cancelsRequests: false)
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)
    controller.start()
    await sender.waitForRequests(1)
    let update = tapUpdate(1, onScreen: "1")
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update))
    await recorder.waitFor("MacBook · Ready")

    func named(_ name: String, revision: UInt64, requestID: UInt64) -> PairingWireResponse {
        let map = WorkspaceMap(displays: update.map.displays.map { display in
            WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map {
                $0.label == "2" ? $0.named(name) : $0
            })
        })
        let mapUpdate = LiveMapUpdate(version: .init(sessionID: update.version.sessionID, revision: revision), map: map)
        guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, mapUpdate) else { fatalError() }
        return .workspaceNamed(macID: macID, macName: macName, named: true, reply: reply)
    }

    controller.nameWorkspace(display: "display-main", label: "2", name: "Research")
    await sender.waitForRequests(2)
    controller.nameWorkspace(display: "display-main", label: "2", name: "Reading")
    await sender.waitForRequests(3)
    await sender.succeedRequest(3, response: named("Reading", revision: 3, requestID: 3))
    await maps.waitFor { if case let .shown(map) = $0 { map.displays[0].workspaces[1].name == "Reading" } else { false } }
    // The first request's answer comes last; the panel keeps the newer name.
    await sender.succeedRequest(2, response: named("Research", revision: 2, requestID: 2))
    // A health exchange after it: once it is taken in, so is anything queued before it.
    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(4)
    let reading = LiveMapUpdate(version: .init(sessionID: update.version.sessionID, revision: 3), map: update.map)
    await sender.succeedRequest(4, response: verifiedResponse(requestID: 4, reading, sending: false))
    await panelCondition { !controller.isAskingForHealth }
    #expect(maps.values.compactMap { if case let .shown(map) = $0 { map.displays[0].workspaces[1].name } else { nil } }.last == "Reading")
    controller.stop()
}
