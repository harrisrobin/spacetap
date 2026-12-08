import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// The named desk with titles on the windows of apps that have two or more on
/// the map, as in the reference picture. Each terminal window is marked as the
/// Mac would mark it with titles on: for the session its title names.
@MainActor
func titledDesk() -> WorkspaceMap {
    let titles: [UInt64: String] = [
        11: "Pull requests · spacetap", 52: "Hacker News",
        21: "Trip to Lisbon", 121: "Recipe ideas",
        12: "auth - api", 22: "checkout - web", 51: "docs - guide",
        41: "Team calendar", 112: "Launch week",
        42: "design · Acme", 111: "eng · Acme",
    ]
    let desk = namedDesk()
    return WorkspaceMap(displays: desk.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.withTiles(workspace.tiles.map { tile in
                let marks: [UInt64: AgentMark] = [12: .init(state: .waiting, count: 1), 22: .init(state: .done, count: 1)]
                let titled = tile.titled(tile.slotID.flatMap { titles[$0] })
                return tile.app?.name == "Terminal" ? titled.marked(tile.slotID.flatMap { marks[$0] }) : titled
            })
        })
    })
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

@MainActor
@Test("a title takes the place of the app's name: 11.5 point semibold, two lines on a tile at least 96 points tall, else one")
func titleOnATile() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(titledDesk()), taps: .init(enabled: true))
    let browser = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.first)
    browser.layoutIfNeeded()
    #expect(browser.nameText == "Pull requests · spacetap")
    #expect(browser.nameFont.pointSize == 11.5, "\(browser.nameFont)")
    #expect(browser.bounds.height >= 96 && browser.nameLines == 2)
    #expect(browser.accessibilityLabel == "Workspace 1, Browser, Pull requests · spacetap, 1 of 2, left, focused")

    // Workspace 5's right-hand tiles are under 96 points tall: one line, and no name there at all.
    let notes = try #require(hosted.panel.liveMap.card(forWorkspace: "10", onDisplay: "display-main")?.tileViews.first)
    notes.layoutIfNeeded()
    #expect(notes.nameText == "Notes")
    #expect(notes.nameFont.pointSize == 11)
}

@MainActor
@Test("at compact widths a title shows nowhere, as names do not, and VoiceOver still reads it")
func titleAtCompactWidths() async throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(titledDesk()), taps: .init(enabled: true))
    let browser = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.first)
    browser.layoutIfNeeded()
    #expect(browser.nameText == nil)
    #expect(browser.accessibilityLabel?.contains("Pull requests · spacetap") == true)
}

@MainActor
@Test("pictures of window titles at 1194 points")
func titlePictures() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(titledDesk()), taps: .init(enabled: true))
    hosted.panel.showAgents(AgentFixture.listed())
    hosted.window.layoutIfNeeded()
    try await hosted.picture(named: "titles-1194")
}
