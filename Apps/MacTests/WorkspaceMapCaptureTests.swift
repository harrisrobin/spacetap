import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@Test("a hidden nested split preserves same-app tile identity, order, and proportions")
func hiddenNestedSplit() throws {
    let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let input = CaptureFixtures.hiddenNestedSplit

    let snapshot = try WorkspaceMapCapture().capture(input, at: capturedAt)

    #expect(snapshot.capturedAt == capturedAt)
    #expect(snapshot.displays.map(\.name) == ["Studio", "Built-in"])
    #expect(snapshot.displays[0].workspaces.map(\.label) == ["3", "1"])
    let tiles = snapshot.displays[0].workspaces[0].tiles
    #expect(tiles.map(\.slotID) == [41, 42, 43])
    #expect(tiles.map(\.appName) == ["Notes", "Notes", "Mail"])
    #expect(tiles[0].frame == .init(x: 0, y: 0, width: 2.0 / 3.0, height: 1))
    #expect(tiles[1].frame == .init(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 0.25))
    #expect(tiles[2].frame == .init(x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75))
}

@Test("live displays replace stale visible state and focus matches physical window identity")
func liveDisplayProjection() throws {
    let input = CaptureFixtures.savedAndLiveDisagree

    let snapshot = try WorkspaceMapCapture().capture(input)

    let studio = snapshot.displays[0]
    #expect(studio.name == "Studio")
    #expect(studio.workspaces.map(\.isOnScreen) == [false, true])
    #expect(studio.workspaces[0].tiles.map(\.appName) == ["Saved"])
    #expect(studio.workspaces[1].tiles.map(\.appName) == ["Live Main"])
    #expect(studio.workspaces[1].tiles[0].frame == .init(x: 0, y: 0, width: 1, height: 1))
    #expect(studio.workspaces[1].tiles.map(\.isFocused) == [true])
    #expect(studio.workspaces[1].isFullscreenLayout)

    let builtIn = snapshot.displays[1]
    #expect(builtIn.name == "Built-in")
    #expect(builtIn.workspaces.map(\.isOnScreen) == [false, true])
    #expect(builtIn.workspaces[0].tiles.map(\.appName) == ["Stale Side"])
    #expect(builtIn.workspaces[1].tiles.map(\.appName) == ["Live Side"])
}

@Test("a live unresolved tile keeps its reported geometry without inheriting saved focus")
func liveUnresolvedTile() throws {
    let input = CaptureFixtures.liveUnidentifiedWindow

    let tile = try WorkspaceMapCapture().capture(input).displays[0].workspaces[0].tiles[0]

    #expect(tile.appName == "Window unavailable")
    #expect(tile.frame == .init(x: 0, y: 0, width: 0.5, height: 1))
    #expect(!tile.isFocused)
}

@Test("unmatched or missing live focus is omitted and an empty visible layout replaces saved tiles")
func unmatchedFocusAndEmptyVisibleLayout() throws {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
        displayListJSON: Data(#"[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
        liveDebugJSON: Data(#"{"focused":{"app":{"pid":10,"launched_at":999},"window_id":1},"displays":[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"workspace":1,"fullscreen_layout":false,"layout":[]}],"tiles":[]}"#.utf8),
        workspaceStateJSON: Data(#"{"active":[["Main",1]],"layouts":[{"root":{"Leaf":1}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":10,"launched_at":10},"window_id":1}}]],"last_focused":[1]}"#.utf8),
        applications: [.init(pid: 10, launchedAt: 10, name: "Editor", bundleIdentifier: "editor")]
    )

    let workspace = try WorkspaceMapCapture().capture(input).displays[0].workspaces[0]

    #expect(workspace.isOnScreen)
    #expect(workspace.tiles.isEmpty)
}

@Test("an unmatched live focus does not mark a visible tile")
func unmatchedLiveFocus() throws {
    let input = CaptureFixtures.unmatchedLiveFocus

    let tile = try WorkspaceMapCapture().capture(input).displays[0].workspaces[0].tiles[0]
    #expect(!tile.isFocused)
}

@Test("display selectors resolve main, secondary, UUID, name, and missing fallback")
func displaySelectors() throws {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"},{"workspace":2,"monitor":"secondary"},{"workspace":3,"monitor":"third-id"},{"workspace":4,"monitor":"Projector"},{"workspace":5,"monitor":"missing"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1,2,3,4,5]}}"#.utf8),
        displayListJSON: Data(#"[{"id":"side-id","name":"Side","frame":{"x":100,"y":0,"width":100,"height":100},"is_main":false},{"id":"third-id","name":"Projector","frame":{"x":200,"y":0,"width":100,"height":100},"is_main":false},{"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
        liveDebugJSON: Data(#"{"focused":null,"displays":[{"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":100,"height":100},"workspace":1,"fullscreen_layout":false,"layout":[]},{"id":"side-id","name":"Side","frame":{"x":100,"y":0,"width":100,"height":100},"workspace":2,"fullscreen_layout":false,"layout":[]},{"id":"third-id","name":"Projector","frame":{"x":200,"y":0,"width":100,"height":100},"workspace":3,"fullscreen_layout":false,"layout":[]}],"tiles":[]}"#.utf8),
        workspaceStateJSON: Data(#"{"active":[],"layouts":[],"slots":[[],[],[],[],[]]}"#.utf8),
        applications: []
    )

    let displays = try WorkspaceMapCapture().capture(input).displays

    #expect(displays[0].workspaces.map(\.label) == ["1", "5"])
    #expect(displays[1].workspaces.map(\.label) == ["2"])
    #expect(displays[2].workspaces.map(\.label) == ["3", "4"])
}

@Test("duplicate display IDs fail without trapping")
func duplicateDisplayIDsAreRejected() {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
        displayListJSON: Data(#"[{"id":"same","name":"One","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true},{"id":"same","name":"Two","frame":{"x":100,"y":0,"width":100,"height":100},"is_main":false}]"#.utf8),
        liveDebugJSON: Data(#"{"focused":null,"displays":[],"tiles":[]}"#.utf8), workspaceStateJSON: nil, applications: [])
    #expect(throws: WorkspaceMapCaptureError.invalidInput("duplicate display ID")) { try WorkspaceMapCapture().capture(input) }
}

@Test("a live workspace absent from routes is still included")
func liveOnlyWorkspaceIsIncluded() throws {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
        displayListJSON: Data(#"[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
        liveDebugJSON: Data(#"{"focused":null,"displays":[{"id":"main","workspace":"D","fullscreen_layout":false,"layout":[]}],"tiles":[]}"#.utf8), workspaceStateJSON: nil, applications: [])
    let workspaces = try WorkspaceMapCapture().capture(input).displays[0].workspaces
    #expect(workspaces.map(\.label) == ["1", "D"])
    #expect(workspaces.map(\.isOnScreen) == [false, true])
}

@Test("launch timestamps within Spaceman tolerance identify the application")
func launchTimestampTolerance() throws {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
        workspaceStateJSON: Data(#"{"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":10,"launched_at":1000},"window_id":9}}]]}"#.utf8),
        applications: [.init(pid: 10, launchedAt: 1_200, name: "Editor", bundleIdentifier: "editor")])
    #expect(try WorkspaceMapCapture().capture(input).displays[0].workspaces[0].tiles[0].appName == "Editor")
}

@Test("duplicate saved physical windows do not compromise live tile data")
func duplicateSavedPhysicalWindowsAreIgnoredForLiveSlots() throws {
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
        displayListJSON: Data(#"[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
        liveDebugJSON: Data(#"{"focused":{"app":{"pid":10,"launched_at":1000},"window_id":9},"displays":[{"id":"main","workspace":1,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]}],"tiles":[{"workspace":1,"window":{"app":{"pid":10,"launched_at":1000},"window_id":9},"frame":{"x":0,"y":0,"width":100,"height":100}}]}"#.utf8),
        workspaceStateJSON: Data(#"{"layouts":[{"root":{"Leaf":1}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":10,"launched_at":1000},"window_id":9}},{"id":2,"weight":1,"binding":{"state":"bound","app":{"pid":10,"launched_at":1000},"window_id":9}}]]}"#.utf8),
        applications: [.init(pid: 10, launchedAt: 1_000, name: "Editor", bundleIdentifier: "editor")])

    let tile = try WorkspaceMapCapture().capture(input).displays[0].workspaces[0].tiles[0]
    #expect(tile.slotID == nil)
    #expect(tile.app == WorkspaceMapApp(name: "Editor", bundleIdentifier: "editor"))
    #expect(tile.isFocused)
}
