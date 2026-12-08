import CoreFoundation
import CryptoKit
import Foundation
import SpaceTapCore

public nonisolated struct SpacemanApplication: Sendable {
    public let pid: Int
    public let launchedAt: UInt64?
    public let name: String
    public let bundleIdentifier: String?
    /// Names the app's current icon; see `AppIconKey`.
    public let iconKey: String?

    public init(pid: Int, launchedAt: UInt64? = nil, name: String, bundleIdentifier: String?, iconKey: String? = nil) {
        self.pid = pid
        self.launchedAt = launchedAt
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.iconKey = iconKey
    }
}

public nonisolated struct SpacemanCaptureInput: Sendable {
    public let workspaceListJSON: Data
    public let effectiveConfigJSON: Data
    public let displayListJSON: Data?
    public let liveDebugJSON: Data?
    public let workspaceStateJSON: Data?
    public let applications: [SpacemanApplication]

    public init(
        workspaceListJSON: Data,
        effectiveConfigJSON: Data,
        displayListJSON: Data? = nil,
        liveDebugJSON: Data? = nil,
        workspaceStateJSON: Data?,
        applications: [SpacemanApplication]
    ) {
        self.workspaceListJSON = workspaceListJSON
        self.effectiveConfigJSON = effectiveConfigJSON
        self.displayListJSON = displayListJSON
        self.liveDebugJSON = liveDebugJSON
        self.workspaceStateJSON = workspaceStateJSON
        self.applications = applications
    }
}

/// A **captured map**: a workspace map read once, with the time it was read.
public nonisolated struct WorkspaceMapSnapshot: Equatable, Sendable {
    public let capturedAt: Date
    public let map: WorkspaceMap

    public init(capturedAt: Date, map: WorkspaceMap) {
        self.capturedAt = capturedAt
        self.map = map
    }

    public init(capturedAt: Date, displays: [WorkspaceMapDisplay]) {
        self.init(capturedAt: capturedAt, map: WorkspaceMap(displays: displays))
    }

    public var displays: [WorkspaceMapDisplay] { map.displays }
}

public nonisolated enum WorkspaceMapCaptureError: Error, Equatable {
    case invalidInput(String)
}

/// Identifies a row of the workspace map: its display's opaque identity and its label.
nonisolated struct LiveMapRowKey: Hashable, Sendable {
    let display: String
    let label: String
}

/// Identifies a tile by its row and Spaceman slot.
nonisolated struct LiveMapTileKey: Hashable, Sendable {
    let row: LiveMapRowKey
    let slotID: UInt64
}

/// How the Mac names a row's workspace to Spaceman.
nonisolated enum LiveMapRowName: Hashable, Sendable {
    /// The label alone names it: per-display workspaces are off, or it is a named workspace.
    case label
    /// A number alone would mean the focused display's workspace, so a window
    /// on the row names it (anomalyco/spaceman#909).
    case window(PhysicalWindowIdentity)
    /// A numbered row with no window to name it through, named by Spaceman's
    /// own id for its display (`switch-target N --display ID`). Only with a
    /// Spaceman that offers it; the id never leaves the Mac.
    case display(String)
}

/// What the Mac knows about a map but never sends: the window behind each
/// tile that has a slot, how each row that takes taps is named, and the
/// focused window.
nonisolated struct LiveMapEvidence: Equatable, Sendable {
    var windows: [LiveMapTileKey: PhysicalWindowIdentity] = [:]
    /// Rows missing here are **view only**.
    var rowNames: [LiveMapRowKey: LiveMapRowName] = [:]
    var focusedWindow: PhysicalWindowIdentity?
    /// Each display's identity as Spaceman gives it, which outlives a
    /// restart, by the opaque identity the map uses. It never leaves the Mac.
    var durableDisplays: [String: String] = [:]
    /// Whether every display has its own workspaces 1 to 10.
    var perDisplayWorkspaces = false
    /// The workspace each identified window sits in, slot or no slot. A
    /// **move** is confirmed by it, because a moved window gets a new slot.
    var placements: [PhysicalWindowIdentity: LiveMapRowKey] = [:]
}

/// Opaque display identities, stable for the life of one companion process.
/// They reveal nothing about the display beyond telling two apart.
nonisolated enum DisplayIdentity {
    static let processSalt = UUID().uuidString

    static func opaque(_ spacemanID: String, salt: String) -> String {
        let digest = Data(SHA256.hash(data: Data("\(salt)\n\(spacemanID)".utf8)).prefix(12))
        return "display-" + digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public nonisolated struct WorkspaceMapCapture: Sendable {
    private let displaySalt: String

    public init() { displaySalt = DisplayIdentity.processSalt }

    init(displaySalt: String) { self.displaySalt = displaySalt }

    public func capture(_ input: SpacemanCaptureInput, at date: Date = Date()) throws -> WorkspaceMapSnapshot {
        try captureWithEvidence(input, at: date).snapshot
    }

    func captureWithEvidence(
        _ input: SpacemanCaptureInput,
        at date: Date = Date()
    ) throws -> (snapshot: WorkspaceMapSnapshot, evidence: LiveMapEvidence) {
        let list = try object(input.workspaceListJSON, named: "workspace list")
        let config = try object(input.effectiveConfigJSON, named: "effective config")
        let live = try LiveWorkspaceProjection(
            displaysJSON: input.displayListJSON,
            debugJSON: input.liveDebugJSON
        )
        guard let listed = list["workspaces"] as? [[String: Any]] else {
            throw WorkspaceMapCaptureError.invalidInput("missing workspace list")
        }
        let state = input.workspaceStateJSON.flatMap {
            try? object($0, named: "workspace state")
        }

        let settings = config["settings"] as? [String: Any]
        // Absent before Spaceman 0.3.9 and off by default.
        let perDisplay = settings?["per_display_workspaces"] as? Bool ?? false
        let requestedOrder = (settings?["workspace_order"] as? [Any] ?? []).compactMap(WorkspaceID.init)
        let entries = listed.compactMap(Route.init)
        let routeIDs = entries.map(\.workspace)
        let liveIDs = live.visibleWorkspaceIDs
        var orderedIDs = requestedOrder
            + routeIDs.filter { !requestedOrder.contains($0) }
            + liveIDs.filter { !requestedOrder.contains($0) && !routeIDs.contains($0) }

        func resolvedDisplay(for id: WorkspaceID) -> LiveWorkspaceProjection.Display? {
            if let visible = live.displayShowing(id) { return visible }
            guard let selector = entries.first(where: { $0.workspace == id })?.display else { return nil }
            return live.resolve(selector: selector)
        }

        var evidence = LiveMapEvidence(focusedWindow: live.focusedWindow)
        let mainSet = state.map { SavedWorkspaceSet(values: $0, allowsLegacy: true) }
        let applications = input.applications

        let displayOrder: [LiveWorkspaceProjection.Display]
        let rows: (LiveWorkspaceProjection.Display) -> [WorkspaceMapWorkspace]
        if perDisplay, let main = live.mainDisplay {
            // Every display has its own workspaces 1 to 10, and Spaceman prints
            // the same numbers for all of them. Named workspaces keep their display.
            for number in 1...10 {
                if let id = WorkspaceID(number), !orderedIDs.contains(id) { orderedIDs.append(id) }
            }
            displayOrder = [main] + live.connectedDisplays.filter { $0.identity != main.identity }
            let pools = (state?["display_pools"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            rows = { display in
                let saved = display.identity == main.identity
                    ? mainSet
                    : live.pool(for: display, in: pools).map { SavedWorkspaceSet(values: $0, allowsLegacy: false) }
                return orderedIDs.compactMap { id in
                    if id.isNumbered {
                        // A number alone means the focused display's workspace N.
                        return row(
                            id, on: display, applications: applications, live: live, withinDisplay: true,
                            saved: saved, namedByLabel: false,
                            displayID: opaque(display), evidence: &evidence
                        )
                    }
                    guard resolvedDisplay(for: id)?.identity == display.identity else { return nil }
                    return row(
                        id, on: display, applications: applications, live: live, withinDisplay: true,
                        saved: mainSet, namedByLabel: true,
                        displayID: opaque(display), evidence: &evidence
                    )
                }
            }
        } else {
            var order: [LiveWorkspaceProjection.Display] = []
            for id in orderedIDs {
                guard let display = resolvedDisplay(for: id) else { continue }
                guard !order.contains(where: { $0.identity == display.identity }) else { continue }
                order.append(display)
            }
            displayOrder = order
            rows = { display in
                orderedIDs.compactMap { id in
                    guard resolvedDisplay(for: id)?.identity == display.identity else { return nil }
                    return row(
                        id, on: display, applications: applications, live: live, withinDisplay: false,
                        saved: mainSet, namedByLabel: true,
                        displayID: opaque(display), evidence: &evidence
                    )
                }
            }
        }

        let displays = displayOrder.map { display in
            WorkspaceMapDisplay(id: opaque(display), name: display.name, size: display.size, workspaces: rows(display))
        }
        for display in displayOrder { evidence.durableDisplays[opaque(display)] = display.identity }
        evidence.perDisplayWorkspaces = perDisplay
        return (WorkspaceMapSnapshot(capturedAt: date, displays: displays), evidence)
    }

    private func opaque(_ display: LiveWorkspaceProjection.Display) -> String {
        DisplayIdentity.opaque(display.identity, salt: displaySalt)
    }

    /// One workspace's row on one display: its live tiles when it is that
    /// display's on-screen workspace, otherwise the tiles of its saved layout.
    private func row(
        _ id: WorkspaceID,
        on display: LiveWorkspaceProjection.Display,
        applications: [SpacemanApplication],
        live: LiveWorkspaceProjection,
        withinDisplay: Bool,
        saved: SavedWorkspaceSet?,
        namedByLabel: Bool,
        displayID: String,
        evidence: inout LiveMapEvidence
    ) -> WorkspaceMapWorkspace {
        let key = LiveMapRowKey(display: displayID, label: id.label)
        let index = id.index
        let visible = live.visibleWorkspace(id, on: display, withinDisplay: withinDisplay)
        let pairs: [(tile: WorkspaceMapTile, window: PhysicalWindowIdentity?)]?
        if let visible {
            pairs = visible.tiles(applications: applications, savedSlotIDs: savedSlotIDs(index: index, in: saved))
        } else {
            pairs = workspaceDetail(index: index, in: saved, applications: applications)
        }
        for (tile, window) in pairs ?? [] {
            if let slot = tile.slotID, let window { evidence.windows[.init(row: key, slotID: slot)] = window }
            if let window { evidence.placements[window] = key }
        }
        let name = rowName(
            namedByLabel: namedByLabel, tiles: pairs ?? [],
            focused: visible == nil ? nil : evidence.focusedWindow,
            rememberedSlot: lastFocusedSlot(index: index, in: saved)
        )
        evidence.rowNames[key] = name
        return WorkspaceMapWorkspace(
            label: id.label,
            tileDetailsAvailable: pairs != nil,
            tiles: pairs?.map(\.tile) ?? [],
            isOnScreen: visible != nil,
            isFullscreenLayout: visible?.isFullscreenLayout ?? savedFullscreenLayout(index: index, in: saved),
            acceptsTaps: name != nil
        )
    }

    /// The one rule for naming a row to Spaceman. A label when it is enough;
    /// otherwise a window on the row: its focused tile, else the tile Spaceman
    /// remembers as its focus, else its first identified tile in reading
    /// order. Nil, **view only**, when there is no such window.
    private func rowName(
        namedByLabel: Bool,
        tiles: [(tile: WorkspaceMapTile, window: PhysicalWindowIdentity?)],
        focused: PhysicalWindowIdentity?,
        rememberedSlot: UInt64?
    ) -> LiveMapRowName? {
        if namedByLabel { return .label }
        let identified = tiles.filter { $0.tile.app != nil && $0.window != nil }
        if let focused, identified.contains(where: { $0.window == focused }) { return .window(focused) }
        if let rememberedSlot, let window = identified.first(where: { $0.tile.slotID == rememberedSlot })?.window {
            return .window(window)
        }
        let reading = WorkspaceMapWorkspace(
            label: "", tileDetailsAvailable: true, tiles: identified.map(\.tile), isOnScreen: false, isFullscreenLayout: false
        ).tilesInReadingOrder
        guard let first = reading.first else { return nil }
        return identified.first { $0.tile == first }?.window.map(LiveMapRowName.window)
    }

    private func lastFocusedSlot(index: Int, in saved: SavedWorkspaceSet?) -> UInt64? {
        guard let values = saved?.values["last_focused"] as? [Any], index < values.count else { return nil }
        return uint(values[index])
    }

    private func workspaceDetail(
        index: Int,
        in saved: SavedWorkspaceSet?,
        applications: [SpacemanApplication]
    ) -> [(tile: WorkspaceMapTile, window: PhysicalWindowIdentity?)]? {
        guard let saved, let allSlots = saved.values["slots"] as? [Any] else { return nil }
        let state = saved.values
        let hasLayouts = state.keys.contains("layouts")
        // Spaceman saves only up to its last non-empty workspace (at least the ten
        // numbered ones) and restores a missing entry as an empty layout.
        guard index < allSlots.count else {
            // A legacy file has no layouts; a current one saves both arrays at the same length.
            if hasLayouts {
                guard (state["layouts"] as? [Any])?.count == allSlots.count else { return nil }
            }
            return []
        }
        guard let savedSlots = allSlots[index] as? [Any] else { return nil }

        let frames: [UInt64: WorkspaceMapFrame]
        do {
            if hasLayouts {
                guard let layouts = state["layouts"] as? [Any] else { return nil }
                guard index < layouts.count else { return nil }
                frames = try layoutFrames(layouts[index])
            } else if saved.allowsLegacy {
                let axes = state["axes"] as? [Any]
                let axis = axes.flatMap { index < $0.count ? $0[index] as? String : nil } ?? "horizontal"
                frames = try legacyFrames(savedSlots, axis: axis)
            } else {
                // A display's own saved set omits its layouts only when it has none.
                guard savedSlots.isEmpty else { return nil }
                frames = [:]
            }
            let slots = try savedSlots.map(savedSlot)
            guard Set(slots.map(\.slotID)) == Set(frames.keys), slots.count == frames.count else { return nil }
            let fullscreen = savedFullscreenLayout(index: index, in: saved)
            return slots.compactMap { slot in
                guard let splitFrame = frames[slot.slotID] else { return nil }
                let descriptor = slot.window.flatMap { applications.running($0.app) }
                let frame = fullscreen ? WorkspaceMapFrame(x: 0, y: 0, width: 1, height: 1) : splitFrame
                return (WorkspaceMapTile(
                    slotID: slot.slotID,
                    app: descriptor?.mapApp,
                    frame: frame,
                    isFocused: false
                ), slot.window)
            }
        } catch {
            return nil
        }
    }

    private func savedSlot(_ raw: Any) throws -> SavedTile {
        guard let saved = raw as? [String: Any],
              let slot = uint(saved["id"]),
              let binding = saved["binding"] as? [String: Any],
              let state = binding["state"] as? String
        else { throw WorkspaceMapCaptureError.invalidInput("invalid saved slot") }
        if state == "unresolved" {
            guard let previous = binding["previous"] as? [String: Any],
                  PhysicalWindowIdentity(previous) != nil
            else { throw WorkspaceMapCaptureError.invalidInput("invalid unresolved slot") }
            return SavedTile(slotID: slot, window: nil)
        }
        guard state == "bound", let window = PhysicalWindowIdentity(binding)
        else { throw WorkspaceMapCaptureError.invalidInput("invalid bound slot") }
        return SavedTile(slotID: slot, window: window)
    }

    private func savedSlotIDs(
        index: Int,
        in saved: SavedWorkspaceSet?
    ) -> [PhysicalWindowIdentity: UInt64] {
        guard let allSlots = saved?.values["slots"] as? [Any],
              index < allSlots.count,
              let slots = allSlots[index] as? [[String: Any]]
        else { return [:] }
        var result: [PhysicalWindowIdentity: UInt64] = [:]
        for slot in slots {
            guard let slotID = uint(slot["id"]),
                  let binding = slot["binding"] as? [String: Any],
                  binding["state"] as? String == "bound",
                  let identity = PhysicalWindowIdentity(binding)
            else { continue }
            guard result[identity] == nil else { return [:] }
            result[identity] = slotID
        }
        return result
    }

    private func object(_ data: Data, named name: String) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkspaceMapCaptureError.invalidInput("invalid \(name)")
        }
        return value
    }

    private func layoutFrames(_ raw: Any) throws -> [UInt64: WorkspaceMapFrame] {
        guard let tree = raw as? [String: Any], let root = tree["root"] else {
            throw WorkspaceMapCaptureError.invalidInput("invalid saved layout")
        }
        var frames: [UInt64: WorkspaceMapFrame] = [:]
        try place(root, in: .init(x: 0, y: 0, width: 1, height: 1), result: &frames)
        return frames
    }

    private func place(_ raw: Any, in frame: WorkspaceMapFrame, result: inout [UInt64: WorkspaceMapFrame]) throws {
        guard let node = raw as? [String: Any] else {
            throw WorkspaceMapCaptureError.invalidInput("invalid layout node")
        }
        if let leaf = uint(node["Leaf"]) {
            guard result[leaf] == nil else {
                throw WorkspaceMapCaptureError.invalidInput("duplicate layout leaf")
            }
            result[leaf] = frame
            return
        }
        guard let split = node["Split"] as? [String: Any],
              let axis = split["axis"] as? String,
              let children = split["children"] as? [[String: Any]]
        else { throw WorkspaceMapCaptureError.invalidInput("invalid split") }
        let weights = try children.map { child -> UInt64 in
            guard let weight = uint(child["weight"]), weight > 0 else {
                throw WorkspaceMapCaptureError.invalidInput("invalid split weight")
            }
            return weight
        }
        let total = weights.reduce(0.0) { $0 + Double($1) }
        var offset = 0.0
        for (child, weight) in zip(children, weights) {
            guard let childNode = child["node"] else { throw WorkspaceMapCaptureError.invalidInput("missing child node") }
            let fraction = Double(weight) / total
            let childFrame: WorkspaceMapFrame
            if axis == "horizontal" {
                childFrame = .init(x: frame.x + frame.width * offset, y: frame.y, width: frame.width * fraction, height: frame.height)
            } else if axis == "vertical" {
                childFrame = .init(x: frame.x, y: frame.y + frame.height * offset, width: frame.width, height: frame.height * fraction)
            } else {
                throw WorkspaceMapCaptureError.invalidInput("unknown split axis")
            }
            try place(childNode, in: childFrame, result: &result)
            offset += fraction
        }
    }

    private func legacyFrames(_ slots: [Any], axis: String) throws -> [UInt64: WorkspaceMapFrame] {
        guard axis == "horizontal" || axis == "vertical" else {
            throw WorkspaceMapCaptureError.invalidInput("unknown legacy axis")
        }
        let weights = try slots.map { raw -> UInt64 in
            guard let weight = uint((raw as? [String: Any])?["weight"]), weight > 0 else {
                throw WorkspaceMapCaptureError.invalidInput("invalid legacy weight")
            }
            return weight
        }
        let total = weights.reduce(0.0) { $0 + Double($1) }
        var offset = 0.0
        var result: [UInt64: WorkspaceMapFrame] = [:]
        for (raw, weight) in zip(slots, weights) {
            guard let slot = uint((raw as? [String: Any])?["id"]) else {
                throw WorkspaceMapCaptureError.invalidInput("invalid legacy slot")
            }
            let fraction = Double(weight) / total
            result[slot] = axis == "horizontal"
                ? .init(x: offset, y: 0, width: fraction, height: 1)
                : .init(x: 0, y: offset, width: 1, height: fraction)
            offset += fraction
        }
        return result
    }

    private func savedFullscreenLayout(index: Int, in saved: SavedWorkspaceSet?) -> Bool {
        guard let values = saved?.values["fullscreen_layout"] as? [Any], index < values.count else { return false }
        return values[index] as? Bool ?? false
    }
}

private nonisolated struct Route {
    let workspace: WorkspaceID
    let display: String

    init?(_ raw: [String: Any]) {
        guard let workspace = WorkspaceID(raw["workspace"]),
              let display = raw["monitor"] as? String else { return nil }
        self.workspace = workspace
        self.display = display
    }
}

nonisolated struct WorkspaceID: Equatable, Hashable, Sendable {
    let label: String
    let index: Int

    var isNumbered: Bool { index < 10 }

    init?(_ raw: Any?) {
        if let number = raw as? Int, (1...10).contains(number) {
            label = String(number)
            index = number - 1
        } else if let string = raw as? String,
                  string.count == 1,
                  let ascii = string.uppercased().utf8.first,
                  (65...90).contains(ascii) {
            label = string.uppercased()
            index = 10 + Int(ascii - 65)
        } else {
            return nil
        }
    }
}

nonisolated struct AppIncarnation: Equatable, Hashable, Sendable {
    let pid: Int
    let launchedAt: UInt64
}

private nonisolated struct SavedTile {
    let slotID: UInt64
    /// Nil for a slot whose window Spaceman can no longer identify.
    let window: PhysicalWindowIdentity?
}

/// The saved slots and layouts of one set of workspaces: the main display's
/// and named workspaces at the top of Spaceman's state file, or one other
/// display's own pool when per-display workspaces are on.
private nonisolated struct SavedWorkspaceSet {
    let values: [String: Any]
    /// Only the top-level set predates saved layouts.
    let allowsLegacy: Bool
}

nonisolated func uint(_ raw: Any?) -> UInt64? {
    guard let value = raw as? NSNumber,
          CFGetTypeID(value) != CFBooleanGetTypeID()
    else { return nil }
    let decimal = value.decimalValue
    guard decimal >= 0, decimal <= Decimal(UInt64.max), decimal.rounded() == decimal else { return nil }
    return value.uint64Value
}

nonisolated func integer(_ raw: Any?) -> Int? {
    guard let value = uint(raw), value <= UInt64(Int.max) else { return nil }
    return Int(value)
}

nonisolated private extension Decimal {
    func rounded() -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, 0, .plain)
        return result
    }
}

nonisolated extension SpacemanApplication {
    var mapApp: WorkspaceMapApp { WorkspaceMapApp(name: name, iconKey: iconKey) }
}

nonisolated extension [SpacemanApplication] {
    /// The running application for a recorded incarnation; a reused PID with a
    /// different launch time matches nothing.
    func running(_ incarnation: AppIncarnation) -> SpacemanApplication? {
        first { application in
            guard application.pid == incarnation.pid, let launchedAt = application.launchedAt else { return false }
            return sameLaunch(launchedAt, incarnation.launchedAt)
        }
    }
}

nonisolated func sameLaunch(_ observed: UInt64, _ recorded: UInt64) -> Bool {
    observed == recorded
        || (observed != 0 && recorded != 0
            && (observed >= recorded ? observed - recorded : recorded - observed) <= 250)
}
