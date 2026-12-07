/// What the narrow iPad panel renders for a **live map**: a group per display
/// and a row per workspace, in the Mac's order. Identities stay stable across
/// updates, so the panel redraws only the rows whose content changed.
public struct LiveMapRows: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public let id: String
        public let title: String
        public let rows: [Row]
    }

    public struct Row: Equatable, Sendable {
        /// The row's display identity plus its label, so two displays can each
        /// list a Workspace 1 and keep their own row.
        public let id: String
        public let displayID: String
        public let label: String
        public let title: String
        public let markers: [String]
        /// Tiles in reading order: top to bottom, then left to right.
        public let tiles: [Tile]
        /// Said instead of tiles when a workspace shows none.
        public let detail: String?
        /// What a tap on the heading asks for; nil for a **view only** row.
        public let target: TapTarget?

        public var heading: String { ([title] + markers).joined(separator: " · ") }
    }

    public struct Tile: Equatable, Sendable {
        /// The app's initial, or nil for a **Window unavailable** tile, which
        /// shows a neutral placeholder.
        public let initial: String?
        public let appName: String
        /// The icon to show in place of the initial once the iPad has it.
        public let iconKey: String?
        public let isFocused: Bool
        public let accessibilityLabel: String
        /// What a tap on the tile asks for; nil for a **Window unavailable**
        /// tile, a tile with no slot, or a tile in a **view only** row.
        public let target: TapTarget?
    }

    public static let onScreen = "On screen"
    public static let viewOnly = "View only"
    public static let fullscreenLayout = "Fullscreen Layout"
    public static let noTiledWindows = "No tiled windows"
    public static let tileDetailsUnavailable = "Tile details unavailable"

    public let sections: [Section]

    public init(map: WorkspaceMap) {
        var seenDisplayIDs: [String: Int] = [:]
        sections = map.displays.map { display in
            let occurrence = seenDisplayIDs[display.id, default: 0] + 1
            seenDisplayIDs[display.id] = occurrence
            // The Mac never repeats an identity; should one repeat anyway, the
            // second display still keeps its own group and rows.
            let id = occurrence == 1 ? display.id : "\(display.id) #\(occurrence)"
            return Section(
                id: id,
                title: display.name,
                rows: display.workspaces.map { Self.row($0, displayID: id) }
            )
        }
    }

    /// The identity of a display's row for a workspace label.
    public static func rowID(display: String, label: String) -> String {
        "\(display)\u{1F}\(label)"
    }

    public var rows: [Row] { sections.flatMap(\.rows) }

    /// The first row with this label, in the Mac's order.
    public func row(labelled label: String) -> Row? { rows.first { $0.label == label } }

    private static func row(_ workspace: WorkspaceMapWorkspace, displayID: String) -> Row {
        let ordered = workspace.tilesInReadingOrder
        var markers: [String] = []
        if workspace.isOnScreen { markers.append(onScreen) }
        if workspace.isFullscreenLayout { markers.append(fullscreenLayout) }
        if !workspace.acceptsTaps { markers.append(viewOnly) }
        return Row(
            id: rowID(display: displayID, label: workspace.label),
            displayID: displayID,
            label: workspace.label,
            title: "Workspace \(workspace.label)",
            markers: markers,
            tiles: ordered.enumerated().map { index, tile in
                Self.tile(tile, at: index, of: ordered.count, in: workspace, displayID: displayID)
            },
            detail: ordered.isEmpty
                ? (workspace.tileDetailsAvailable ? noTiledWindows : tileDetailsUnavailable)
                : nil,
            target: workspace.acceptsTaps ? .workspace(display: displayID, label: workspace.label) : nil
        )
    }

    private static func tile(
        _ tile: WorkspaceMapTile,
        at index: Int,
        of count: Int,
        in workspace: WorkspaceMapWorkspace,
        displayID: String
    ) -> Tile {
        var spoken = ["Workspace \(workspace.label)", tile.appName, "\(index + 1) of \(count)"]
        spoken.append(region(of: tile.frame))
        if tile.isFocused { spoken.append("focused") }
        return Tile(
            initial: tile.app.map { initial(of: $0.name) },
            appName: tile.appName,
            iconKey: tile.app?.iconKey,
            isFocused: tile.isFocused,
            accessibilityLabel: spoken.joined(separator: ", "),
            target: workspace.acceptsTaps && tile.app != nil
                ? tile.slotID.map { .tile(display: displayID, label: workspace.label, slotID: $0) }
                : nil
        )
    }

    static func initial(of name: String) -> String {
        name.first.map { String($0).uppercased() } ?? "?"
    }

    /// Where a tile sits on its display, in words a listener can picture.
    static func region(of frame: WorkspaceMapFrame) -> String {
        func place(_ start: Double, _ length: Double, _ low: String, _ middle: String, _ high: String) -> String? {
            guard length < 0.9 else { return nil }
            let center = start + length / 2
            return center < 0.34 ? low : (center > 0.66 ? high : middle)
        }
        let words = [
            place(frame.y, frame.height, "top", "middle", "bottom"),
            place(frame.x, frame.width, "left", "center", "right"),
        ].compactMap { $0 }
        return words.isEmpty ? "full screen" : words.joined(separator: " ")
    }
}

public extension LiveMapRows {
    /// The rows as plain text, one line per display and per workspace. A tile
    /// reads as its initial, `–` when its window is unavailable, and in brackets
    /// when it has focus.
    var transcript: [String] {
        sections.flatMap { section in
            [section.title] + section.rows.map { row in
                let tiles = row.tiles.map { tile in
                    let mark = tile.initial ?? "–"
                    return tile.isFocused ? "[\(mark)]" : mark
                }
                let body = row.detail ?? tiles.joined(separator: " ")
                return "\(row.heading): \(body)"
            }
        }
    }
}
