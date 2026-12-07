import Foundation
import SpaceTapCore

nonisolated struct PhysicalWindowIdentity: Equatable, Hashable, Sendable {
    let app: AppIncarnation
    let windowID: UInt32

    init(app: AppIncarnation, windowID: UInt32) {
        self.app = app
        self.windowID = windowID
    }

    init?(_ raw: [String: Any]) {
        guard let app = raw["app"] as? [String: Any],
              let pid = integer(app["pid"]), (1...Int(Int32.max)).contains(pid),
              let launchedAt = uint(app["launched_at"]),
              let windowID = uint(raw["window_id"]), windowID <= UInt32.max
        else { return nil }
        self.app = AppIncarnation(pid: pid, launchedAt: launchedAt)
        self.windowID = UInt32(windowID)
    }
}

/// Decodes Spaceman's sanitized live report and projects physical identities
/// into the workspace map. Saved state never decides what is visible or focused.
nonisolated struct LiveWorkspaceProjection {
    struct Display: Equatable {
        let identity: String
        let id: String
        let name: String
        let frame: WorkspaceMapFrame
        let isMain: Bool
        let workspace: WorkspaceID?
        let isFullscreenLayout: Bool
        let layout: [WorkspaceMapFrame]
        /// False for a display known only by a route's selector, whose frame is a stand-in.
        var frameIsReported = true

        /// The size of the rectangle tile frames are normalized to. Nil when
        /// Spaceman reported no frame for the display, or one with no area.
        var size: WorkspaceMapDisplaySize? {
            frameIsReported ? WorkspaceMapDisplaySize(width: frame.width, height: frame.height) : nil
        }
    }

    struct LiveTile {
        let workspace: WorkspaceID
        let window: PhysicalWindowIdentity
        let frame: WorkspaceMapFrame
    }

    struct VisibleWorkspace {
        let display: Display
        let rawTiles: [LiveTile]
        let focused: PhysicalWindowIdentity?

        var isFullscreenLayout: Bool { display.isFullscreenLayout }

        /// Each tile with the window behind it, nil for a layout position whose
        /// window Spaceman cannot identify.
        func tiles(
            applications: [SpacemanApplication],
            savedSlotIDs: [PhysicalWindowIdentity: UInt64]
        ) -> [(tile: WorkspaceMapTile, window: PhysicalWindowIdentity?)] {
            var remainingLayout = Array(display.layout.indices)
            var placed: [(Int, WorkspaceMapTile, PhysicalWindowIdentity?)] = []

            for tile in rawTiles {
                let normalized = tile.frame.normalized(to: display.frame)
                let layoutIndex = remainingLayout.min { left, right in
                    display.layout[left].distance(to: normalized) < display.layout[right].distance(to: normalized)
                }
                if let layoutIndex { remainingLayout.removeAll { $0 == layoutIndex } }
                let application = applications.running(tile.window.app)
                placed.append((layoutIndex ?? Int.max, WorkspaceMapTile(
                    slotID: savedSlotIDs[tile.window],
                    app: application?.mapApp,
                    frame: normalized,
                    isFocused: tile.window == focused
                ), tile.window))
            }

            for index in remainingLayout {
                placed.append((index, WorkspaceMapTile(
                    slotID: nil,
                    app: nil,
                    frame: display.layout[index],
                    isFocused: false
                ), nil))
            }
            return placed.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
    }

    private let displays: [Display]
    private let tiles: [LiveTile]
    private let focused: PhysicalWindowIdentity?

    init(displaysJSON: Data?, debugJSON: Data?) throws {
        guard let displaysJSON, let debugJSON else {
            displays = []
            tiles = []
            focused = nil
            return
        }
        guard let rawMetadata = try JSONSerialization.jsonObject(with: displaysJSON) as? [[String: Any]],
              let debug = try JSONSerialization.jsonObject(with: debugJSON) as? [String: Any],
              let rawDisplays = debug["displays"] as? [[String: Any]],
              let rawTiles = debug["tiles"] as? [[String: Any]]
        else { throw WorkspaceMapCaptureError.invalidInput("invalid live display report") }

        var metadata: [String: DisplayMetadata] = [:]
        for raw in rawMetadata {
            guard let id = raw["id"] as? String,
                  let name = raw["name"] as? String,
                  let frame = WorkspaceMapFrame(raw["frame"]),
                  let isMain = raw["is_main"] as? Bool
            else { continue }
            guard metadata[id] == nil else { throw WorkspaceMapCaptureError.invalidInput("duplicate display ID") }
            metadata[id] = DisplayMetadata(name: name, frame: frame, isMain: isMain)
        }
        guard !metadata.isEmpty else {
            throw WorkspaceMapCaptureError.invalidInput("display report has no displays")
        }

        var liveByID: [String: LiveDisplay] = [:]
        for raw in rawDisplays {
            guard let id = raw["id"] as? String,
                  let workspace = WorkspaceID(raw["workspace"]),
                  let layout = raw["layout"] as? [Any]
            else { continue }
            guard liveByID[id] == nil else { throw WorkspaceMapCaptureError.invalidInput("duplicate live display ID") }
            liveByID[id] = LiveDisplay(
                workspace: workspace,
                isFullscreenLayout: raw["fullscreen_layout"] as? Bool ?? false,
                layout: layout.compactMap(WorkspaceMapFrame.init).map { $0.normalizedPreview }
            )
        }
        displays = rawMetadata.compactMap { raw in
            guard let id = raw["id"] as? String, let details = metadata[id] else { return nil }
            let live = liveByID[id]
            return Display(
                identity: id,
                id: id,
                name: details.name,
                frame: details.frame,
                isMain: details.isMain,
                workspace: live?.workspace,
                isFullscreenLayout: live?.isFullscreenLayout ?? false,
                layout: live?.layout ?? []
            )
        }
        guard displays.contains(where: \.isMain) else {
            throw WorkspaceMapCaptureError.invalidInput("display report has no main display")
        }

        tiles = rawTiles.compactMap { raw in
            guard let workspace = WorkspaceID(raw["workspace"]),
                  let window = raw["window"] as? [String: Any],
                  let identity = PhysicalWindowIdentity(window),
                  let frame = WorkspaceMapFrame(raw["frame"])
            else { return nil }
            return LiveTile(workspace: workspace, window: identity, frame: frame)
        }
        focused = (debug["focused"] as? [String: Any]).flatMap(PhysicalWindowIdentity.init)
    }

    func resolve(selector: String) -> Display {
        guard !displays.isEmpty else {
            return Display(
                identity: "selector:\(selector)",
                id: selector,
                name: selector,
                frame: .init(x: 0, y: 0, width: 1, height: 1),
                isMain: selector == "main",
                workspace: nil,
                isFullscreenLayout: false,
                layout: [],
                frameIsReported: false
            )
        }
        let main = displays.first(where: \.isMain)!
        if selector == "main" { return main }
        if selector == "secondary" { return displays.first(where: { !$0.isMain }) ?? main }
        return displays.first(where: { $0.id == selector || $0.name == selector }) ?? main
    }

    func displayShowing(_ workspace: WorkspaceID) -> Display? {
        displays.first { $0.workspace == workspace }
    }

    var visibleWorkspaceIDs: [WorkspaceID] { displays.compactMap(\.workspace) }

    /// Displays in the order Spaceman reports them.
    var connectedDisplays: [Display] { displays }

    var mainDisplay: Display? { displays.first(where: \.isMain) }

    var focusedWindow: PhysicalWindowIdentity? { focused }

    /// `withinDisplay` keeps only tiles whose centre lies on the display: with
    /// per-display workspaces on, two displays can both show a Workspace 1.
    func visibleWorkspace(_ workspace: WorkspaceID, on display: Display, withinDisplay: Bool = false) -> VisibleWorkspace? {
        guard display.workspace == workspace else { return nil }
        return VisibleWorkspace(
            display: display,
            rawTiles: tiles.filter { tile in
                tile.workspace == workspace && (!withinDisplay || display.frame.containsCentre(of: tile.frame))
            },
            focused: focused
        )
    }

    /// The saved workspaces Spaceman keeps for one display other than the main
    /// one, found by the selector it saved them under.
    func pool(for display: Display, in pools: [[String: Any]]) -> [String: Any]? {
        pools.first { pool in
            switch pool["selector"] {
            case let name as String:
                name == "Secondary" && displays.first(where: { !$0.isMain })?.identity == display.identity
            case let selector as [String: Any]:
                (selector["Preferred"] as? String).map { $0 == display.id || $0 == display.name } ?? false
            default:
                false
            }
        }
    }
}

private nonisolated struct DisplayMetadata {
    let name: String
    let frame: WorkspaceMapFrame
    let isMain: Bool
}

private nonisolated struct LiveDisplay {
    let workspace: WorkspaceID
    let isFullscreenLayout: Bool
    let layout: [WorkspaceMapFrame]
}

nonisolated private extension WorkspaceMapFrame {
    init?(_ raw: Any?) {
        guard let object = raw as? [String: Any],
              let x = number(object["x"]),
              let y = number(object["y"]),
              let width = number(object["width"]),
              let height = number(object["height"])
        else { return nil }
        self.init(x: x, y: y, width: width, height: height)
    }

    var normalizedPreview: WorkspaceMapFrame {
        WorkspaceMapFrame(x: x / 1_500, y: y / 1_100, width: width / 1_500, height: height / 1_100)
    }

    func normalized(to display: WorkspaceMapFrame) -> WorkspaceMapFrame {
        guard display.width > 0, display.height > 0 else { return self }
        return WorkspaceMapFrame(
            x: (x - display.x) / display.width,
            y: (y - display.y) / display.height,
            width: width / display.width,
            height: height / display.height
        )
    }

    func containsCentre(of other: WorkspaceMapFrame) -> Bool {
        let centreX = other.x + other.width / 2
        let centreY = other.y + other.height / 2
        return centreX >= x && centreX < x + width && centreY >= y && centreY < y + height
    }

    func distance(to other: WorkspaceMapFrame) -> Double {
        let dx = x + width / 2 - other.x - other.width / 2
        let dy = y + height / 2 - other.y - other.height / 2
        let dw = width - other.width
        let dh = height - other.height
        return dx * dx + dy * dy + dw * dw + dh * dh
    }
}

nonisolated private func number(_ raw: Any?) -> Double? {
    (raw as? NSNumber)?.doubleValue
}
