import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A landscape main display and a portrait side display, as the desk in the
/// panel design's pictures has them.
private let portraitDesk = #"[{"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":2560,"height":1410},"is_main":true},{"id":"side-id","name":"Studio","frame":{"x":-1440,"y":-500,"width":1440,"height":2530},"is_main":false}]"#

private let portraitLive = #"""
{
  "focused":null,
  "displays":[
    {"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":2560,"height":1410},"workspace":1,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]},
    {"id":"side-id","name":"Studio","frame":{"x":-1440,"y":-500,"width":1440,"height":2530},"workspace":7,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]}
  ],
  "tiles":[
    {"workspace":1,"window":{"app":{"pid":100,"launched_at":10},"window_id":11},"frame":{"x":0,"y":0,"width":2560,"height":1410}},
    {"workspace":7,"window":{"app":{"pid":700,"launched_at":70},"window_id":77},"frame":{"x":-1440,"y":-500,"width":1440,"height":1265}}
  ]
}
"""#

private func size(_ width: Double, _ height: Double) -> WorkspaceMapDisplaySize? {
    WorkspaceMapDisplaySize(width: width, height: height)
}

@Test("each display carries the size its tile frames are normalized to, with per-display workspaces on and off")
func displaysCarryTheirSize() throws {
    for perDisplay in [true, false] {
        let map = try WorkspaceMapCapture().capture(PerDisplayFixtures.input(perDisplay: perDisplay)).map
        #expect(map.displays.map(\.name) == ["Studio", "Side"])
        #expect(map.displays.map(\.size) == [size(1200, 800), size(800, 600)])
    }
}

@Test("a portrait display carries its portrait size, and its tiles stay normalized to it")
func portraitDisplayCarriesItsSize() throws {
    for perDisplay in [true, false] {
        let input = PerDisplayFixtures.input(perDisplay: perDisplay, displays: portraitDesk, live: portraitLive)
        let map = try WorkspaceMapCapture().capture(input).map
        #expect(map.displays.map(\.size) == [size(2560, 1410), size(1440, 2530)])
        let side = try #require(map.displays.last)
        let onScreen = try #require(side.workspaces.first { $0.isOnScreen })
        #expect(onScreen.tiles.map(\.frame) == [.init(x: 0, y: 0, width: 1, height: 0.5)])
    }
}

@Test("a display with no reported frame carries no size, and the map is otherwise unchanged")
func displayWithoutFrameCarriesNoSize() throws {
    // No display report: displays are known only by the routes' selectors.
    let map = try WorkspaceMapCapture().capture(CaptureFixtures.hiddenNestedSplit).map
    #expect(map.displays.map(\.name) == ["Studio", "Built-in"])
    #expect(map.displays.allSatisfy { $0.size == nil })
    #expect(map.displays[0].workspaces[0].tiles.map(\.appName) == ["Notes", "Notes", "Mail"])

    // A frame with no area is no usable size either.
    let flat = #"[{"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":0,"height":800},"is_main":true},{"id":"side-id","name":"Side","frame":{"x":-800,"y":0,"width":800,"height":600},"is_main":false}]"#
    let flatMap = try WorkspaceMapCapture().capture(PerDisplayFixtures.input(perDisplay: false, displays: flat)).map
    #expect(flatMap.displays.map(\.size) == [nil, size(800, 600)])
}

@Test("a display's size adds no window identity, title or process identifier to the map")
func sizedMapCarriesNoWindowIdentities() throws {
    let input = PerDisplayFixtures.input(perDisplay: false, displays: portraitDesk, live: portraitLive)
    let map = try WorkspaceMapCapture().capture(input).map
    let json = String(decoding: try JSONEncoder().encode(map), as: UTF8.self)
    #expect(json.contains(#""size""#))
    for forbidden in ["pid", "window_id", "launched", "main-id", "side-id", "title"] {
        #expect(!json.contains(forbidden), "map JSON contains \(forbidden)")
    }
}
