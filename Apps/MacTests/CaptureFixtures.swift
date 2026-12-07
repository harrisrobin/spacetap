import Foundation
@testable import SpaceTapCompanion

/// Spaceman inputs shared by the capture tests and the live map row tests.
enum CaptureFixtures {
    /// Workspace 3 is a hidden nested split holding two Notes windows and Mail.
    static var hiddenNestedSplit: SpacemanCaptureInput {
        SpacemanCaptureInput(
            workspaceListJSON: Data(#"{"workspaces":[{"workspace":3,"monitor":"Studio","default_monitor":"main","configured":true},{"workspace":1,"monitor":"Studio","default_monitor":"main","configured":true},{"workspace":"D","monitor":"Built-in","default_monitor":"main","configured":true}]}"#.utf8),
            effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[3,1,"D"]},"workspaces":[{"workspace":3,"monitor":"Studio"},{"workspace":1,"monitor":"Studio"},{"workspace":"D","monitor":"Built-in"}]}"#.utf8),
            liveDebugJSON: Data(#"{"focused":null,"displays":[],"tiles":[]}"#.utf8),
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
    }

    /// The saved file says workspaces 1 and 6 are on screen; the live report says 3 and 7,
    /// with focus on workspace 3's window and 3 in a fullscreen layout.
    static var savedAndLiveDisagree: SpacemanCaptureInput {
        SpacemanCaptureInput(
            workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"},{"workspace":3,"monitor":"secondary"},{"workspace":6,"monitor":"secondary"},{"workspace":7,"monitor":"secondary"}]}"#.utf8),
            effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1,3,6,7]}}"#.utf8),
            displayListJSON: Data(#"[{"id":"side-id","name":"Built-in","frame":{"x":-800,"y":0,"width":800,"height":600},"is_main":false},{"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":1200,"height":800},"is_main":true}]"#.utf8),
            liveDebugJSON: Data(#"""
            {
              "focused":{"app":{"pid":300,"launched_at":30},"window_id":33},
              "displays":[
                {"id":"main-id","name":"Studio","frame":{"x":0,"y":0,"width":1200,"height":800},"workspace":3,"fullscreen_layout":true,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]},
                {"id":"side-id","name":"Built-in","frame":{"x":-800,"y":0,"width":800,"height":600},"workspace":7,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]}
              ],
              "tiles":[
                {"workspace":3,"window":{"app":{"pid":300,"launched_at":30},"window_id":33},"frame":{"x":0,"y":0,"width":1200,"height":800}},
                {"workspace":7,"window":{"app":{"pid":700,"launched_at":70},"window_id":77},"frame":{"x":-800,"y":0,"width":400,"height":600}}
              ]
            }
            """#.utf8),
            workspaceStateJSON: Data(#"""
            {
              "active":[["Main",1],["Secondary",6]],
              "layouts":[
                {"root":{"Leaf":11}},
                {"root":{"Split":{"axis":"horizontal","children":[]}}},
                {"root":{"Split":{"axis":"horizontal","children":[
                  {"weight":1,"node":{"Leaf":33}},
                  {"weight":1,"node":{"Leaf":34}}
                ]}}},
                {"root":{"Split":{"axis":"horizontal","children":[]}}},
                {"root":{"Split":{"axis":"horizontal","children":[]}}},
                {"root":{"Leaf":66}},
                {"root":{"Leaf":77}}
              ],
              "slots":[
                [{"id":11,"weight":1,"binding":{"state":"bound","app":{"pid":100,"launched_at":10},"window_id":11}}],
                [],
                [
                  {"id":33,"weight":1,"binding":{"state":"bound","app":{"pid":300,"launched_at":30},"window_id":33}},
                  {"id":34,"weight":1,"binding":{"state":"bound","app":{"pid":301,"launched_at":31},"window_id":34}}
                ],
                [],[],
                [{"id":66,"weight":1,"binding":{"state":"bound","app":{"pid":600,"launched_at":60},"window_id":66}}],
                [{"id":77,"weight":1,"binding":{"state":"bound","app":{"pid":700,"launched_at":70},"window_id":77}}]
              ],
              "last_focused":[11,null,33,null,null,66,77]
            }
            """#.utf8),
            applications: [
                .init(pid: 100, launchedAt: 10, name: "Saved", bundleIdentifier: "saved"),
                .init(pid: 300, launchedAt: 30, name: "Live Main", bundleIdentifier: "main"),
                .init(pid: 600, launchedAt: 60, name: "Stale Side", bundleIdentifier: "stale"),
                .init(pid: 700, launchedAt: 70, name: "Live Side", bundleIdentifier: "side"),
            ]
        )
    }

    /// A live tile whose window Spaceman can no longer identify.
    static var liveUnidentifiedWindow: SpacemanCaptureInput {
        SpacemanCaptureInput(
            workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
            effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
            displayListJSON: Data(#"[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
            liveDebugJSON: Data(#"{"focused":{"app":{"pid":10,"launched_at":10},"window_id":1},"displays":[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"workspace":1,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":750,"height":1100}]}],"tiles":[]}"#.utf8),
            workspaceStateJSON: Data(#"{"active":[],"layouts":[{"root":{"Leaf":1}}],"slots":[[{"id":1,"weight":1,"binding":{"state":"unresolved","previous":{"app":{"pid":10,"launched_at":10},"window_id":1},"candidates":[],"since":1}]],"last_focused":[1]}"#.utf8),
            applications: [.init(pid: 10, launchedAt: 10, name: "Stale App", bundleIdentifier: "stale")]
        )
    }

    /// Live focus names a window that matches no visible tile.
    static var unmatchedLiveFocus: SpacemanCaptureInput {
        SpacemanCaptureInput(
            workspaceListJSON: Data(#"{"workspaces":[{"workspace":1,"monitor":"main"}]}"#.utf8),
            effectiveConfigJSON: Data(#"{"settings":{"workspace_order":[1]}}"#.utf8),
            displayListJSON: Data(#"[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"is_main":true}]"#.utf8),
            liveDebugJSON: Data(#"{"focused":{"app":{"pid":10,"launched_at":999},"window_id":1},"displays":[{"id":"main","name":"Main","frame":{"x":0,"y":0,"width":100,"height":100},"workspace":1,"fullscreen_layout":false,"layout":[{"x":0,"y":0,"width":1500,"height":1100}]}],"tiles":[{"workspace":1,"window":{"app":{"pid":10,"launched_at":10},"window_id":1},"frame":{"x":0,"y":0,"width":100,"height":100}}]}"#.utf8),
            workspaceStateJSON: nil,
            applications: [.init(pid: 10, launchedAt: 10, name: "Editor", bundleIdentifier: "editor")]
        )
    }

    static let leftAndRight: [SpacemanApplication] = [
        .init(pid: 70, launchedAt: 100, name: "Left", bundleIdentifier: nil),
        .init(pid: 80, launchedAt: 200, name: "Right", bundleIdentifier: nil),
    ]

    /// Hidden workspaces described only by Spaceman's saved state file.
    static func savedLayout(
        workspaces: String = #"[{"workspace":1,"monitor":"Studio"}]"#,
        order: String = #"[1]"#,
        state: String?,
        applications: [SpacemanApplication] = leftAndRight
    ) -> SpacemanCaptureInput {
        SpacemanCaptureInput(
            workspaceListJSON: Data(#"{"workspaces":\#(workspaces)}"#.utf8),
            effectiveConfigJSON: Data(#"{"settings":{"workspace_order":\#(order)}}"#.utf8),
            workspaceStateJSON: state.map { Data($0.utf8) },
            applications: applications
        )
    }

    /// A hidden workspace whose first saved window can no longer be identified, beside a
    /// second window of the same app.
    static var unidentifiedSavedWindow: SpacemanCaptureInput {
        savedLayout(
            state: #"""
            {
              "active": [],
              "layouts": [{"root":{"Split":{"axis":"horizontal","children":[
                {"weight":1,"node":{"Leaf":11}},
                {"weight":1,"node":{"Leaf":12}}
              ]}}}],
              "slots": [[
                {"id":11,"weight":1,"binding":{"state":"unresolved","previous":{"app":{"pid":80,"launched_at":200},"window_id":101},"candidates":[],"since":1}},
                {"id":12,"weight":1,"binding":{"state":"bound","app":{"pid":80,"launched_at":200},"window_id":202}}
              ]]
            }
            """#,
            applications: [.init(pid: 80, launchedAt: 200, name: "Neighbor", bundleIdentifier: "example.neighbor")]
        )
    }

    /// Workspace 1 is empty and workspace 2 holds only a floating window.
    static var emptyAndFloatingOnly: SpacemanCaptureInput {
        savedLayout(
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
    }

    /// Workspace 1's saved layout cannot be read; workspace 2's can.
    static var unreadableHiddenLayout: SpacemanCaptureInput {
        savedLayout(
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
    }
}
