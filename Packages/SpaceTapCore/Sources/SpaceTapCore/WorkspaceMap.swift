import Foundation

/// The arrangement of workspaces by display, shared by the Mac companion and
/// the paired iPad. It names apps but never carries window titles or process
/// identifiers, so it can leave the Mac.
public struct WorkspaceMap: Codable, Equatable, Sendable {
    public let displays: [WorkspaceMapDisplay]
    /// The Mac's Spaceman can move a window by name (`ctl move-window`), so a
    /// tile can lift for a **move**. False in maps from a companion before
    /// moves, and with a Spaceman without the command: tiles do not lift.
    public let movesWindows: Bool

    public init(displays: [WorkspaceMapDisplay], movesWindows: Bool = false) {
        self.displays = displays
        self.movesWindows = movesWindows
    }

    private enum CodingKeys: String, CodingKey {
        case displays, movesWindows
    }

    /// `movesWindows` is optional on the wire, and left out when false, so a
    /// map from either side still reads on the other.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            displays: try container.decode([WorkspaceMapDisplay].self, forKey: .displays),
            movesWindows: try container.decodeIfPresent(Bool.self, forKey: .movesWindows) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displays, forKey: .displays)
        if movesWindows { try container.encode(true, forKey: .movesWindows) }
    }

    /// The same map, saying whether Spaceman can move windows.
    public func movingWindows(_ moves: Bool) -> WorkspaceMap {
        WorkspaceMap(displays: displays, movesWindows: moves)
    }
}

public struct WorkspaceMapDisplay: Codable, Equatable, Sendable {
    /// An opaque identity the Mac assigns, stable across reads within one
    /// companion session. Two displays can share a name, never an identity.
    public let id: String
    public let name: String
    public let workspaces: [WorkspaceMapWorkspace]
    /// The rectangle this display's tile frames are normalized to, in the
    /// Mac's points. Nil when Spaceman reported no usable frame, and in maps
    /// from a companion that predates it: the iPad then draws 16 to 10.
    public let size: WorkspaceMapDisplaySize?

    /// Without an `id`, the display is identified by its name.
    public init(
        id: String? = nil,
        name: String,
        size: WorkspaceMapDisplaySize? = nil,
        workspaces: [WorkspaceMapWorkspace]
    ) {
        self.id = id ?? name
        self.name = name
        self.size = size
        self.workspaces = workspaces
    }
}

/// A display's width and height in the Mac's points.
public struct WorkspaceMapDisplaySize: Codable, Equatable, Hashable, Sendable {
    public let width: Double
    public let height: Double

    /// Nil unless both sides are finite and positive.
    public init?(width: Double, height: Double) {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let width = try container.decode(Double.self, forKey: .width)
        let height = try container.decode(Double.self, forKey: .height)
        guard let size = Self(width: width, height: height) else {
            throw DecodingError.dataCorruptedError(forKey: .width, in: container, debugDescription: "display size must be positive")
        }
        self = size
    }
}

public struct WorkspaceMapWorkspace: Codable, Equatable, Sendable {
    public let label: String
    /// False when the layout of a hidden workspace could not be read. Its
    /// tiles are then unknown rather than absent.
    public let tileDetailsAvailable: Bool
    public let tiles: [WorkspaceMapTile]
    public let isOnScreen: Bool
    public let isFullscreenLayout: Bool
    /// False for a **view only** row: Spaceman offers no command that names
    /// this workspace, so the Mac accepts no tap on it.
    public let acceptsTaps: Bool
    /// The **workspace name** the owner gave it, shown beside the label. Never
    /// its identity: taps and moves still name the label. Nil without one, and
    /// in maps from a companion before names.
    public let name: String?

    public init(
        label: String,
        tileDetailsAvailable: Bool,
        tiles: [WorkspaceMapTile],
        isOnScreen: Bool,
        isFullscreenLayout: Bool,
        acceptsTaps: Bool = true,
        name: String? = nil
    ) {
        self.label = label
        self.tileDetailsAvailable = tileDetailsAvailable
        self.tiles = tiles
        self.isOnScreen = isOnScreen
        self.isFullscreenLayout = isFullscreenLayout
        self.acceptsTaps = acceptsTaps
        self.name = name.flatMap(WorkspaceName.clean)
    }
}

/// The rule for a **workspace name**: trimmed, one line, at most 24 characters.
public enum WorkspaceName {
    public static let limit = 24

    /// The name as kept and shown, or nil when nothing is left.
    public static func clean(_ text: String) -> String? {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }
}

public struct WorkspaceMapTile: Codable, Equatable, Sendable {
    public static let windowUnavailableName = "Window unavailable"

    public let slotID: UInt64?
    /// Nil when Spaceman cannot identify the tile's current window. The tile
    /// keeps its position as **Window unavailable**.
    public let app: WorkspaceMapApp?
    /// Normalized to its display, 0...1 on both axes.
    public let frame: WorkspaceMapFrame
    /// True only when the Mac matched its focused window to this tile.
    public let isFocused: Bool
    /// The most urgent state among the **agents** this tile's window shows,
    /// and how many are in it. Nil when none waits, failed or is done, and
    /// in maps from a companion before agents.
    public let agentMark: AgentMark?
    /// The **window title**, only for an app with two or more windows on the
    /// map and only while the owner has turned titles on. Never stored.
    public let title: String?

    public init(
        slotID: UInt64?,
        app: WorkspaceMapApp?,
        frame: WorkspaceMapFrame,
        isFocused: Bool,
        agentMark: AgentMark? = nil,
        title: String? = nil
    ) {
        self.slotID = slotID
        self.app = app
        self.frame = frame
        self.isFocused = isFocused
        self.agentMark = agentMark
        self.title = title
    }

    private enum CodingKeys: String, CodingKey {
        case slotID, app, frame, isFocused, agentMark, title
    }

    /// A mark this panel cannot read, from a newer Mac, is left off rather
    /// than failing the map.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            slotID: try container.decodeIfPresent(UInt64.self, forKey: .slotID),
            app: try container.decodeIfPresent(WorkspaceMapApp.self, forKey: .app),
            frame: try container.decode(WorkspaceMapFrame.self, forKey: .frame),
            isFocused: try container.decode(Bool.self, forKey: .isFocused),
            agentMark: (try? container.decodeIfPresent(AgentMark.self, forKey: .agentMark)) ?? nil,
            title: try container.decodeIfPresent(String.self, forKey: .title)
        )
    }

    /// The same tile with another mark.
    public func marked(_ mark: AgentMark?) -> Self {
        .init(slotID: slotID, app: app, frame: frame, isFocused: isFocused, agentMark: mark, title: title)
    }

    /// The same tile with another title.
    public func titled(_ title: String?) -> Self {
        .init(slotID: slotID, app: app, frame: frame, isFocused: isFocused, agentMark: agentMark, title: title)
    }

    public var appName: String { app?.name ?? Self.windowUnavailableName }
}

public struct WorkspaceMapApp: Codable, Equatable, Sendable {
    public let name: String
    /// Names the app's current icon. It changes when the icon does, and the
    /// Mac serves an icon only for a key in its current map. Nil when the app
    /// has no icon to fetch.
    public let iconKey: String?

    public init(name: String, iconKey: String?) {
        self.name = name
        self.iconKey = iconKey
    }
}

/// The one pixel size the Mac renders app icons at.
public enum AppIconSize {
    public static let pixels = 128
}

public struct WorkspaceMapFrame: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A **live map** the Mac sends with its version. Revisions are comparable only
/// within the companion session that the version names.
public struct LiveMapUpdate: Codable, Equatable, Sendable {
    public let version: SnapshotVersion
    public let map: WorkspaceMap

    public init(version: SnapshotVersion, map: WorkspaceMap) {
        self.version = version
        self.map = map
    }
}

public extension WorkspaceMap {
    /// The same map with every tile's agent mark taken off: stale agent data
    /// marks nothing.
    var withoutAgentMarks: WorkspaceMap {
        WorkspaceMap(displays: displays.map { display in
            WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
                workspace.withTiles(workspace.tiles.map { $0.marked(nil) })
            })
        }, movesWindows: movesWindows)
    }

    var hasAgentMarks: Bool {
        displays.contains { $0.workspaces.contains { $0.tiles.contains { $0.agentMark != nil } } }
    }
}

public extension WorkspaceMapWorkspace {
    /// The same workspace with other tiles.
    func withTiles(_ tiles: [WorkspaceMapTile]) -> WorkspaceMapWorkspace {
        WorkspaceMapWorkspace(
            label: label, tileDetailsAvailable: tileDetailsAvailable, tiles: tiles,
            isOnScreen: isOnScreen, isFullscreenLayout: isFullscreenLayout, acceptsTaps: acceptsTaps, name: name
        )
    }

    /// The same workspace, taking taps or **view only**.
    func acceptingTaps(_ accepts: Bool) -> WorkspaceMapWorkspace {
        WorkspaceMapWorkspace(
            label: label, tileDetailsAvailable: tileDetailsAvailable, tiles: tiles,
            isOnScreen: isOnScreen, isFullscreenLayout: isFullscreenLayout, acceptsTaps: accepts, name: name
        )
    }

    /// The same workspace with another name.
    func named(_ name: String?) -> WorkspaceMapWorkspace {
        WorkspaceMapWorkspace(
            label: label, tileDetailsAvailable: tileDetailsAvailable, tiles: tiles,
            isOnScreen: isOnScreen, isFullscreenLayout: isFullscreenLayout, acceptsTaps: acceptsTaps, name: name
        )
    }

    /// Tiles top to bottom, then left to right. Tiles whose top edges sit
    /// within a hair of each other share a row, so window gaps cannot reorder them.
    var tilesInReadingOrder: [WorkspaceMapTile] {
        let tolerance = 0.02
        let byTop = tiles.enumerated().sorted { left, right in
            left.element.frame.y == right.element.frame.y
                ? left.offset < right.offset
                : left.element.frame.y < right.element.frame.y
        }
        var rows: [[(offset: Int, element: WorkspaceMapTile)]] = []
        for tile in byTop {
            if let rowTop = rows.last?.first?.element.frame.y, tile.element.frame.y - rowTop <= tolerance {
                rows[rows.count - 1].append(tile)
            } else {
                rows.append([tile])
            }
        }
        return rows.flatMap { row in
            row.sorted { left, right in
                left.element.frame.x == right.element.frame.x
                    ? left.offset < right.offset
                    : left.element.frame.x < right.element.frame.x
            }.map(\.element)
        }
    }
}

/// The rule for a **window title** on the map: trimmed, without a trailing
/// “ - App name”, at most 80 characters.
public enum WindowTitle {
    public static let limit = 80

    public static func clean(_ title: String, appName: String?) -> String? {
        var text = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if let appName, !appName.isEmpty {
            for separator in [" - ", " — ", " – "] where text.hasSuffix(separator + appName) {
                text = String(text.dropLast(separator.count + appName.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !text.isEmpty else { return nil }
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
