import Foundation
import Testing
@testable import SpaceTapCompanion

@Test("a hidden nested split preserves same-app tile identity, order, and proportions")
func hiddenNestedSplit() throws {
    let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let input = SpacemanCaptureInput(
        workspaceListJSON: Data(#"{"workspaces":[{"workspace":3,"monitor":"Studio","default_monitor":"main","configured":true},{"workspace":1,"monitor":"Studio","default_monitor":"main","configured":true},{"workspace":"D","monitor":"Built-in","default_monitor":"main","configured":true}]}"#.utf8),
        effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[3,1,"D"]},"workspaces":[{"workspace":3,"monitor":"Studio"},{"workspace":1,"monitor":"Studio"},{"workspace":"D","monitor":"Built-in"}]}"#.utf8),
        workspaceStateJSON: Data(#"""
        {
          "active": [[{"Preferred":"Studio"}, 1]],
          "layouts": [
            {"root":{"Split":{"axis":"horizontal","children":[]}}},
            {"root":{"Split":{"axis":"horizontal","children":[]}}},
            {"root":{"Split":{"axis":"horizontal","children":[
              {"weight":2,"node":{"Leaf":41}},
              {"weight":1,"node":{"Split":{"axis":"vertical","children":[
                {"weight":1,"node":{"Leaf":42}},
                {"weight":3,"node":{"Leaf":43}}
              ]}}}
            ]}}}
          ],
          "slots": [[],[],[
            {"id":41,"weight":2,"binding":{"state":"bound","app":{"pid":700,"launched_at":99},"window_id":101}},
            {"id":42,"weight":1,"binding":{"state":"bound","app":{"pid":700,"launched_at":99},"window_id":202}},
            {"id":43,"weight":3,"binding":{"state":"bound","app":{"pid":800,"launched_at":100},"window_id":303}}
          ]]
        }
        """#.utf8),
        applications: [
            .init(pid: 700, launchedAt: 99, name: "Notes", bundleIdentifier: "com.apple.Notes"),
            .init(pid: 800, launchedAt: 100, name: "Mail", bundleIdentifier: "com.apple.Mail"),
        ]
    )

    let snapshot = try WorkspaceMapCapture().capture(input, at: capturedAt)

    #expect(snapshot.capturedAt == capturedAt)
    #expect(snapshot.displays.map(\.name) == ["Studio", "Built-in"])
    #expect(snapshot.displays[0].workspaces.map(\.label) == ["3", "1"])
    let tiles = snapshot.displays[0].workspaces[0].tiles
    #expect(tiles.map(\.windowID) == [101, 202, 303])
    #expect(tiles.map(\.appName) == ["Notes", "Notes", "Mail"])
    #expect(tiles[0].frame == .init(x: 0, y: 0, width: 2.0 / 3.0, height: 1))
    #expect(tiles[1].frame == .init(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 0.25))
    #expect(tiles[2].frame == .init(x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75))
}
