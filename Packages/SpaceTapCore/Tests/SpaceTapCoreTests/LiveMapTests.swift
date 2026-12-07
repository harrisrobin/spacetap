import Foundation
import Testing
@testable import SpaceTapCore

private func tile(_ name: String?, x: Double, y: Double, width: Double = 0.5, height: Double = 0.5) -> WorkspaceMapTile {
    WorkspaceMapTile(
        slotID: nil,
        app: name.map { WorkspaceMapApp(name: $0, bundleIdentifier: nil) },
        frame: .init(x: x, y: y, width: width, height: height),
        isFocused: false
    )
}

private func workspace(_ label: String, tiles: [WorkspaceMapTile], onScreen: Bool = false) -> WorkspaceMapWorkspace {
    WorkspaceMapWorkspace(label: label, tileDetailsAvailable: true, tiles: tiles, isOnScreen: onScreen, isFullscreenLayout: false)
}

private func map(onScreen: String) -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(name: "Studio", workspaces: [
            workspace("1", tiles: [tile("Notes", x: 0, y: 0)], onScreen: onScreen == "1"),
            workspace("2", tiles: [], onScreen: onScreen == "2"),
        ]),
    ])
}

@Test("the shared map survives the wire unchanged")
func workspaceMapRoundTrip() throws {
    let original = LiveMapUpdate(version: .init(sessionID: UUID(), revision: 3), map: map(onScreen: "2"))
    let decoded = try JSONDecoder().decode(LiveMapUpdate.self, from: JSONEncoder().encode(original))
    #expect(decoded == original)
}

@Test("tiles read top to bottom, then left to right, ignoring window gaps")
func tilesReadingOrder() {
    let nested = workspace("3", tiles: [
        tile("Right", x: 0.5, y: 0.004, height: 1),
        tile("Bottom left", x: 0, y: 0.5),
        tile("Top left", x: 0.003, y: 0),
    ])
    #expect(nested.tilesInReadingOrder.map(\.appName) == ["Top left", "Right", "Bottom left"])

    let columns = workspace("4", tiles: [
        tile("Mail", x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75),
        tile("Notes", x: 0, y: 0, width: 2.0 / 3.0, height: 1),
        tile("Notes", x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 0.25),
    ])
    #expect(columns.tilesInReadingOrder.map(\.frame.x) == [0, 2.0 / 3.0, 2.0 / 3.0])
    #expect(columns.tilesInReadingOrder.map(\.appName) == ["Notes", "Notes", "Mail"])
}

@Test("the iPad keeps the map it was sent until a reply carries a different version")
func heldMapFollowsUpdates() {
    let session = UUID()
    var health = RemoteHealthState(macName: "MacBook")
    #expect(health.map(at: .zero) == .hidden)
    #expect(health.heldMapVersion == nil)

    let first = LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: map(onScreen: "1"))
    health.received(.init(
        requestID: 1, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
        mapUpdate: first
    ), at: .zero)
    #expect(health.map(at: .zero) == .shown(first.map))
    #expect(health.heldMapVersion == first.version)

    health.received(.init(
        requestID: 2, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000)
    ), at: .seconds(3))
    #expect(health.map(at: .seconds(3)) == .shown(first.map))

    let second = LiveMapUpdate(version: .init(sessionID: session, revision: 2), map: map(onScreen: "2"))
    health.received(.init(
        requestID: 3, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
        mapUpdate: second
    ), at: .seconds(6))
    #expect(health.map(at: .seconds(6)) == .shown(second.map))
    #expect(health.heldMapVersion == second.version)
}

@Test("a reopened panel starts from the map it held")
func reopenedPanelCarriesHeldMap() {
    let update = LiveMapUpdate(version: .init(sessionID: UUID(), revision: 4), map: map(onScreen: "1"))
    let reopened = RemoteHealthState(macName: "MacBook", heldMap: update)
    #expect(reopened.heldMapVersion == update.version)
    #expect(reopened.map(at: .zero) == .shown(update.map))
}

@Test("rows keep the Mac's display order and give same-named displays their own groups")
func rowsForSameNamedDisplays() {
    let rows = LiveMapRows(map: WorkspaceMap(displays: [
        .init(name: "LG", workspaces: [workspace("1", tiles: [tile("Notes", x: 0, y: 0)], onScreen: true)]),
        .init(name: "LG", workspaces: [workspace("2", tiles: [])]),
    ]))
    #expect(rows.sections.map(\.title) == ["LG", "LG"])
    #expect(Set(rows.sections.map(\.id)).count == 2)
    #expect(rows.transcript == ["LG", "Workspace 1 · On screen: N", "LG", "Workspace 2: No tiled windows"])
}

@Test("a tile's spoken position names where it sits on its display")
func tileRegions() {
    #expect(LiveMapRows.region(of: .init(x: 0, y: 0, width: 1, height: 1)) == "full screen")
    #expect(LiveMapRows.region(of: .init(x: 0, y: 0, width: 0.5, height: 1)) == "left")
    #expect(LiveMapRows.region(of: .init(x: 0.5, y: 0.5, width: 0.5, height: 0.5)) == "bottom right")
    #expect(LiveMapRows.region(of: .init(x: 0, y: 0, width: 1, height: 0.25)) == "top")
}
