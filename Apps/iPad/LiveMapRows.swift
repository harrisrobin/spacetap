import SpaceTapCore

/// What the narrow panel renders for a **live map**: a group per display and a
/// row per workspace. Identities stay stable across updates, so the panel
/// redraws only the rows whose content changed.
struct LiveMapRows: Equatable {
    struct Section: Equatable {
        let id: String
        let title: String
        let rows: [Row]
    }

    struct Row: Equatable {
        let id: String
        let title: String
        let markers: [String]
        let tiles: [Tile]

        var heading: String { ([title] + markers).joined(separator: " · ") }
    }

    struct Tile: Equatable {
        let initial: String
        let appName: String
    }

    let sections: [Section]

    init(map: WorkspaceMap) {
        var seenDisplayNames: [String: Int] = [:]
        sections = map.displays.map { display in
            let occurrence = seenDisplayNames[display.name, default: 0] + 1
            seenDisplayNames[display.name] = occurrence
            return Section(
                // Two displays can share a name; the second keeps its own group.
                id: occurrence == 1 ? display.name : "\(display.name) #\(occurrence)",
                title: display.name,
                rows: display.workspaces.map(Self.row)
            )
        }
    }

    var rows: [Row] { sections.flatMap(\.rows) }

    private static func row(_ workspace: WorkspaceMapWorkspace) -> Row {
        Row(
            id: workspace.label,
            title: "Workspace \(workspace.label)",
            markers: workspace.isOnScreen ? ["On screen"] : [],
            tiles: workspace.tilesInReadingOrder.map { tile in
                Tile(initial: initial(of: tile.appName), appName: tile.appName)
            }
        )
    }

    static func initial(of name: String) -> String {
        name.first.map { String($0).uppercased() } ?? "?"
    }
}
