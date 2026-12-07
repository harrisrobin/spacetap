import Foundation
import Testing
@testable import SpaceTapCore

private func tile(_ name: String?, x: Double, y: Double, width: Double = 0.5, height: Double = 0.5) -> WorkspaceMapTile {
    WorkspaceMapTile(
        slotID: nil,
        app: name.map { WorkspaceMapApp(name: $0, iconKey: nil) },
        frame: .init(x: x, y: y, width: width, height: height),
        isFocused: false
    )
}

private func workspace(_ label: String, tiles: [WorkspaceMapTile], onScreen: Bool = false) -> WorkspaceMapWorkspace {
    WorkspaceMapWorkspace(label: label, tileDetailsAvailable: true, tiles: tiles, isOnScreen: onScreen, isFullscreenLayout: false)
}

private func reply(
    _ requestID: UInt64,
    session: UUID,
    workspace: Int64? = 6_000,
    mode: RemoteHealthReply.ModeEvidence = .automatic(remainingMilliseconds: 6_000),
    map: RemoteHealthReply.MapEvidence,
    update: LiveMapUpdate? = nil
) -> RemoteHealthReply {
    .init(
        requestID: requestID,
        sessionID: session,
        workspace: workspace.map { .observed(remainingMilliseconds: $0) } ?? .unavailable,
        mode: mode,
        map: map,
        mapUpdate: update
    )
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
    health.received(reply(1, session: session, map: .verified(version: first.version, remainingMilliseconds: 6_000), update: first), at: .zero)
    #expect(health.map(at: .zero) == .shown(first.map))
    #expect(health.heldMapVersion == first.version)

    health.received(reply(2, session: session, map: .verified(version: first.version, remainingMilliseconds: 6_000)), at: .seconds(3))
    #expect(health.map(at: .seconds(3)) == .shown(first.map))

    let second = LiveMapUpdate(version: .init(sessionID: session, revision: 2), map: map(onScreen: "2"))
    health.received(reply(3, session: session, map: .verified(version: second.version, remainingMilliseconds: 6_000), update: second), at: .seconds(6))
    #expect(health.map(at: .seconds(6)) == .shown(second.map))
    #expect(health.heldMapVersion == second.version)
}

@Test("a reopened panel shows the map it held, dimmed, until a fresh reply verifies it")
func reopenedPanelCarriesHeldMap() {
    let session = UUID()
    let update = LiveMapUpdate(version: .init(sessionID: session, revision: 4), map: map(onScreen: "1"))
    var reopened = RemoteHealthState(macName: "MacBook", heldMap: update)
    reopened.connectionStarted(at: .seconds(100))
    #expect(reopened.heldMapVersion == update.version)
    #expect(reopened.label(at: .seconds(100)) == "Connecting to MacBook…")
    #expect(reopened.map(at: .seconds(100)) == .dimmed(update.map))

    reopened.received(reply(1, session: session, map: .verified(version: update.version, remainingMilliseconds: 6_000)), at: .seconds(101))
    #expect(reopened.label(at: .seconds(101)) == "MacBook · Ready")
    #expect(reopened.map(at: .seconds(101)) == .shown(update.map))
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

@Test("a map from a companion without display sizes still decodes, with no size")
func mapWithoutSizesDecodes() throws {
    let json = #"{"displays":[{"id":"display-a","name":"Studio","workspaces":[{"label":"1","tileDetailsAvailable":true,"tiles":[],"isOnScreen":true,"isFullscreenLayout":false,"acceptsTaps":true}]}]}"#
    let map = try JSONDecoder().decode(WorkspaceMap.self, from: Data(json.utf8))
    #expect(map.displays.map(\.name) == ["Studio"])
    #expect(map.displays[0].size == nil)
}

/// A display as a panel from before display sizes decoded it.
private struct DisplayBeforeSizes: Decodable {
    let id: String
    let name: String
    let workspaces: [WorkspaceMapWorkspace]
}

@Test("a panel from before display sizes still decodes a map that carries them")
func olderPanelDecodesSizedMap() throws {
    let sized = WorkspaceMap(displays: [
        .init(id: "display-a", name: "Studio", size: .init(width: 2560, height: 1410), workspaces: map(onScreen: "1").displays[0].workspaces),
    ])
    let data = try JSONEncoder().encode(sized)
    let decoded = try JSONDecoder().decode([String: [DisplayBeforeSizes]].self, from: data)
    #expect(decoded["displays"]?.map(\.name) == ["Studio"])
    #expect(decoded["displays"]?.first?.workspaces == sized.displays[0].workspaces)
    #expect(try JSONDecoder().decode(WorkspaceMap.self, from: data) == sized)
}

@Test("a display size has area or is no size at all")
func displaySizeNeedsArea() {
    #expect(WorkspaceMapDisplaySize(width: 1440, height: 2530) != nil)
    #expect(WorkspaceMapDisplaySize(width: 0, height: 800) == nil)
    #expect(WorkspaceMapDisplaySize(width: 800, height: -1) == nil)
    #expect(WorkspaceMapDisplaySize(width: .infinity, height: 800) == nil)
}
