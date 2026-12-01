import Foundation
import Testing
@testable import SpaceTapCompanion

@Test("an unresolved tile keeps its position without presenting the previous app")
func unresolvedTileKeepsItsPosition() throws {
    let snapshot = try capture(state: #"""
    {
      "active": [],
      "layouts": [{"root":{"Split":{"axis":"horizontal","children":[
        {"weight":1,"node":{"Leaf":11}},
        {"weight":1,"node":{"Leaf":12}}
      ]}}}],
      "slots": [[
        {"id":11,"weight":1,"binding":{"state":"unresolved","previous":{"app":{"pid":70,"launched_at":100},"window_id":101},"candidates":[],"since":1}},
        {"id":12,"weight":1,"binding":{"state":"bound","app":{"pid":80,"launched_at":200},"window_id":202}}
      ]]
    }
    """#, applications: [
        .init(pid: 70, launchedAt: 100, name: "Previous App", bundleIdentifier: "example.previous"),
        .init(pid: 80, launchedAt: 200, name: "Neighbor", bundleIdentifier: "example.neighbor"),
    ])

    let workspace = snapshot.displays[0].workspaces[0]
    #expect(workspace.tileDetailsAvailable)
    #expect(workspace.tiles.map(\.appName) == ["Window unavailable", "Neighbor"])
    #expect(workspace.tiles.map(\.windowID) == [nil, 202])
    #expect(workspace.tiles[0].frame == .init(x: 0, y: 0, width: 0.5, height: 1))
    #expect(workspace.tiles[1].frame == .init(x: 0.5, y: 0, width: 0.5, height: 1))
}

@Test("a reused PID does not identify a bound tile from an older app incarnation")
func reusedPIDIsUnavailable() throws {
    let snapshot = try capture(state: #"""
    {"active":[],"slots":[[
      {"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}
    ]]}
    """#, applications: [
        .init(pid: 70, launchedAt: 900, name: "Replacement", bundleIdentifier: "example.replacement")
    ])

    let tile = snapshot.displays[0].workspaces[0].tiles[0]
    #expect(tile.appName == "Window unavailable")
    #expect(tile.bundleIdentifier == nil)
    #expect(tile.windowID == nil)
}

@Test("empty and floating-only workspaces are verified as having no tiled windows")
func verifiedZeroTileLayouts() throws {
    let snapshot = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":2,"monitor":"Studio"}]"#,
        order: #"[1,2]"#,
        state: #"""
        {
          "active":[],
          "layouts":[
            {"root":{"Split":{"axis":"horizontal","children":[]}}},
            {"root":{"Split":{"axis":"vertical","children":[]}}}
          ],
          "slots":[[],[]],
          "floating":[[{"app":{"pid":90,"launched_at":300},"window_id":303},2]]
        }
        """#
    )

    #expect(snapshot.displays[0].workspaces.map(\.tileDetailsAvailable) == [true, true])
    #expect(snapshot.displays[0].workspaces.allSatisfy { $0.tiles.isEmpty })
}

@Test("an empty letter workspace that Spaceman trims from the saved file has no tiled windows")
func trimmedEmptyLetterWorkspace() throws {
    let emptyNumbered = Array(repeating: "[]", count: 10).joined(separator: ",")
    let emptyLayouts = Array(repeating: #"{"root":{"Split":{"axis":"horizontal","children":[]}}}"#, count: 10)
        .joined(separator: ",")
    let snapshot = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":"A","monitor":"Studio"}]"#,
        order: #"[1,"A"]"#,
        state: #"{"active":[],"layouts":[\#(emptyLayouts)],"slots":[\#(emptyNumbered)]}"#
    )

    let letter = snapshot.displays[0].workspaces[1]
    #expect(letter.label == "A")
    #expect(letter.tileDetailsAvailable)
    #expect(letter.tiles.isEmpty)
}

@Test("one malformed saved layout hides only that workspace's tile details")
func malformedWorkspaceLayoutIsIsolated() throws {
    let snapshot = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":2,"monitor":"Studio"}]"#,
        order: #"[1,2]"#,
        state: #"""
        {
          "active":[],
          "layouts":[
            {"root":{"Split":{"axis":"diagonal","children":[{"weight":1,"node":{"Leaf":1}}]}}},
            {"root":{"Split":{"axis":"horizontal","children":[{"weight":1,"node":{"Leaf":2}}]}}}
          ],
          "slots":[
            [{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}],
            [{"id":2,"weight":1,"binding":{"state":"bound","app":{"pid":80,"launched_at":200},"window_id":202}}]
          ]
        }
        """#,
        applications: [.init(pid: 80, launchedAt: 200, name: "Neighbor", bundleIdentifier: nil)]
    )

    let workspaces = snapshot.displays[0].workspaces
    #expect(!workspaces[0].tileDetailsAvailable)
    #expect(workspaces[0].tiles.isEmpty)
    #expect(workspaces[1].tileDetailsAvailable)
    #expect(workspaces[1].tiles.map(\.appName) == ["Neighbor"])
}

@Test("an unreadable saved file preserves workspace headers as partial success")
func unreadableSavedStateIsPartialSuccess() throws {
    let snapshot = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":"D","monitor":"Built-in"}]"#,
        order: #"[1,"D"]"#,
        state: nil
    )
    let malformed = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":"D","monitor":"Built-in"}]"#,
        order: #"[1,"D"]"#,
        state: #"not json"#
    )

    #expect(snapshot.displays.map(\.name) == ["Studio", "Built-in"])
    #expect(snapshot.displays.flatMap(\.workspaces).map(\.label) == ["1", "D"])
    #expect(snapshot.displays.flatMap(\.workspaces).allSatisfy { !$0.tileDetailsAvailable })
    #expect(malformed.displays == snapshot.displays)
}

@Test("legacy layouts use the saved axis and reject boolean IDs")
func legacyAxisAndStrictIntegers() throws {
    let vertical = try capture(state: #"""
    {
      "active":[],
      "axes":["vertical"],
      "slots":[[
        {"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}},
        {"id":2,"weight":3,"binding":{"state":"bound","app":{"pid":80,"launched_at":200},"window_id":202}}
      ]]
    }
    """#)
    #expect(vertical.displays[0].workspaces[0].tiles[0].frame == .init(x: 0, y: 0, width: 1, height: 0.25))
    #expect(vertical.displays[0].workspaces[0].tiles[1].frame == .init(x: 0, y: 0.25, width: 1, height: 0.75))

    let invalid = try capture(state: #"""
    {"active":[],"slots":[[
      {"id":true,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}
    ]]}
    """#)
    #expect(!invalid.displays[0].workspaces[0].tileDetailsAvailable)
}

@Test("duplicate layout leaves make only that workspace unavailable")
func duplicateLayoutLeavesAreRejected() throws {
    let snapshot = try capture(state: #"""
    {"layouts":[{"root":{"Split":{"axis":"horizontal","children":[{"weight":1,"node":{"Leaf":1}},{"weight":1,"node":{"Leaf":1}}]}}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}]]}
    """#)
    #expect(!snapshot.displays[0].workspaces[0].tileDetailsAvailable)
}

@Test("a present but incomplete layouts array does not use legacy decoding")
func incompleteLayoutsAreRejected() throws {
    let snapshot = try capture(
        workspaces: #"[{"workspace":1,"monitor":"Studio"},{"workspace":2,"monitor":"Studio"}]"#,
        order: #"[1,2]"#,
        state: #"{"layouts":[{"root":{"Leaf":1}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}],[{"id":2,"weight":1,"binding":{"state":"bound","app":{"pid":80,"launched_at":200},"window_id":202}}]]}"#
    )
    #expect(snapshot.displays[0].workspaces[0].tileDetailsAvailable)
    #expect(!snapshot.displays[0].workspaces[1].tileDetailsAvailable)
}

@Test("a null layouts field does not use legacy decoding")
func nullLayoutsAreRejected() throws {
    let snapshot = try capture(state: #"{"layouts":null,"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}]]}"#)
    #expect(!snapshot.displays[0].workspaces[0].tileDetailsAvailable)
}

@Test("hidden fullscreen layout state is preserved")
func hiddenFullscreenLayoutIsPreserved() throws {
    let snapshot = try capture(state: #"{"fullscreen_layout":[true],"layouts":[{"root":{"Leaf":1}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"bound","app":{"pid":70,"launched_at":100},"window_id":101}}]]}"#)
    #expect(snapshot.displays[0].workspaces[0].isFullscreenLayout)
}

private func capture(
    workspaces: String = #"[{"workspace":1,"monitor":"Studio"}]"#,
    order: String = #"[1]"#,
    state: String?,
    applications: [SpacemanApplication] = [
        .init(pid: 70, launchedAt: 100, name: "Left", bundleIdentifier: nil),
        .init(pid: 80, launchedAt: 200, name: "Right", bundleIdentifier: nil),
    ]
) throws -> WorkspaceMapSnapshot {
    try WorkspaceMapCapture().capture(.init(
        workspaceListJSON: Data(#"{"workspaces":\#(workspaces)}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":\#(order)}}"#.utf8),
        workspaceStateJSON: state.map { Data($0.utf8) },
        applications: applications
    ), at: Date(timeIntervalSince1970: 1_800_000_000))
}
