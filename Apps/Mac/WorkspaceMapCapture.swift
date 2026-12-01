import CoreFoundation
import Foundation

public nonisolated struct SpacemanApplication: Sendable {
    public let pid: Int
    public let launchedAt: UInt64?
    public let name: String
    public let bundleIdentifier: String?

    public init(pid: Int, launchedAt: UInt64? = nil, name: String, bundleIdentifier: String?) {
        self.pid = pid
        self.launchedAt = launchedAt
        self.name = name
        self.bundleIdentifier = bundleIdentifier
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

public nonisolated struct WorkspaceMapSnapshot: Equatable, Sendable {
    public let capturedAt: Date
    public let displays: [WorkspaceMapDisplay]
}

public nonisolated struct WorkspaceMapDisplay: Equatable, Sendable {
    public let name: String
    public let workspaces: [WorkspaceMapWorkspace]
}

public nonisolated struct WorkspaceMapWorkspace: Equatable, Sendable {
    public let label: String
    public let tileDetailsAvailable: Bool
    public let tiles: [WorkspaceMapTile]
    public let isOnScreen: Bool
    public let isFullscreenLayout: Bool
}

public nonisolated struct WorkspaceMapTile: Equatable, Sendable {
    public let slotID: UInt64?
    public let windowID: UInt32?
    public let appName: String
    public let bundleIdentifier: String?
    public let frame: WorkspaceMapFrame
    public let isFocused: Bool
}

public nonisolated struct WorkspaceMapFrame: Equatable, Sendable {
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

public nonisolated enum WorkspaceMapCaptureError: Error, Equatable {
    case invalidInput(String)
}

public nonisolated struct WorkspaceMapCapture: Sendable {
    public init() {}

    public func capture(_ input: SpacemanCaptureInput, at date: Date = Date()) throws -> WorkspaceMapSnapshot {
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

        let requestedOrder = ((config["settings"] as? [String: Any])?["workspace_order"] as? [Any] ?? [])
            .compactMap(WorkspaceID.init)
        let entries = listed.compactMap(Route.init)
        let routeIDs = entries.map(\.workspace)
        let liveIDs = live.visibleWorkspaceIDs
        let orderedIDs = requestedOrder
            + routeIDs.filter { !requestedOrder.contains($0) }
            + liveIDs.filter { !requestedOrder.contains($0) && !routeIDs.contains($0) }

        func resolvedDisplay(for id: WorkspaceID) -> LiveWorkspaceProjection.Display? {
            if let visible = live.displayShowing(id) { return visible }
            guard let selector = entries.first(where: { $0.workspace == id })?.display else { return nil }
            return live.resolve(selector: selector)
        }

        var displayOrder: [LiveWorkspaceProjection.Display] = []
        for id in orderedIDs {
            guard let display = resolvedDisplay(for: id) else { continue }
            guard !displayOrder.contains(where: { $0.identity == display.identity })
            else { continue }
            displayOrder.append(display)
        }

        let displays = displayOrder.map { display in
            let workspaces = orderedIDs.compactMap { id -> WorkspaceMapWorkspace? in
                guard resolvedDisplay(for: id)?.identity == display.identity
                else { return nil }
                let index = id.index
                let saved = workspaceDetail(index: index, state: state, applications: input.applications)
                if let visible = live.visibleWorkspace(id, on: display) {
                    return WorkspaceMapWorkspace(
                        label: id.label,
                        tileDetailsAvailable: true,
                        tiles: visible.tiles(
                            applications: input.applications,
                            savedSlotIDs: savedSlotIDs(index: index, state: state)
                        ),
                        isOnScreen: true,
                        isFullscreenLayout: visible.isFullscreenLayout
                    )
                }
                return WorkspaceMapWorkspace(
                    label: id.label,
                    tileDetailsAvailable: saved != nil,
                    tiles: saved ?? [],
                    isOnScreen: false,
                    isFullscreenLayout: savedFullscreenLayout(index: index, state: state)
                )
            }
            return WorkspaceMapDisplay(name: display.name, workspaces: workspaces)
        }
        return WorkspaceMapSnapshot(capturedAt: date, displays: displays)
    }

    private func workspaceDetail(
        index: Int,
        state: [String: Any]?,
        applications: [SpacemanApplication]
    ) -> [WorkspaceMapTile]? {
        guard let state, let allSlots = state["slots"] as? [Any] else { return nil }
        // Spaceman saves only up to its last non-empty workspace (at least the ten
        // numbered ones) and restores a missing entry as an empty layout.
        guard index < allSlots.count else {
            // A legacy file has no layouts; a current one saves both arrays at the same length.
            if state.keys.contains("layouts") {
                guard (state["layouts"] as? [Any])?.count == allSlots.count else { return nil }
            }
            return []
        }
        guard let savedSlots = allSlots[index] as? [Any] else { return nil }

        let frames: [UInt64: WorkspaceMapFrame]
        do {
            if state.keys.contains("layouts") {
                guard let layouts = state["layouts"] as? [Any] else { return nil }
                guard index < layouts.count else { return nil }
                frames = try layoutFrames(layouts[index])
            } else {
                let axes = state["axes"] as? [Any]
                let axis = axes.flatMap { index < $0.count ? $0[index] as? String : nil } ?? "horizontal"
                frames = try legacyFrames(savedSlots, axis: axis)
            }
            let slots = try savedSlots.map(savedSlot)
            guard Set(slots.map(\.slotID)) == Set(frames.keys), slots.count == frames.count else { return nil }
            return slots.compactMap { slot in
                guard let splitFrame = frames[slot.slotID] else { return nil }
                let descriptor = slot.incarnation.flatMap { application(matching: $0, in: applications) }
                let frame = savedFullscreenLayout(index: index, state: state)
                    ? WorkspaceMapFrame(x: 0, y: 0, width: 1, height: 1)
                    : splitFrame
                return WorkspaceMapTile(
                    slotID: slot.slotID,
                    windowID: descriptor == nil ? nil : slot.windowID,
                    appName: descriptor?.name ?? "Window unavailable",
                    bundleIdentifier: descriptor?.bundleIdentifier,
                    frame: frame,
                    isFocused: false
                )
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
                  validPhysicalWindow(previous)
            else { throw WorkspaceMapCaptureError.invalidInput("invalid unresolved slot") }
            return SavedTile(slotID: slot, incarnation: nil, windowID: nil)
        }
        guard state == "bound",
              let app = binding["app"] as? [String: Any],
              let pid = integer(app["pid"]), (1...Int(Int32.max)).contains(pid),
              let launchedAt = uint(app["launched_at"]),
              let window = uint(binding["window_id"]), window <= UInt32.max
        else { throw WorkspaceMapCaptureError.invalidInput("invalid bound slot") }
        return SavedTile(
            slotID: slot,
            incarnation: AppIncarnation(pid: pid, launchedAt: launchedAt),
            windowID: UInt32(window)
        )
    }

    private func savedSlotIDs(
        index: Int,
        state: [String: Any]?
    ) -> [PhysicalWindowIdentity: UInt64] {
        guard let allSlots = state?["slots"] as? [Any],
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

    private func validPhysicalWindow(_ raw: [String: Any]) -> Bool {
        guard let app = raw["app"] as? [String: Any],
              let pid = integer(app["pid"]), (1...Int(Int32.max)).contains(pid),
              uint(app["launched_at"]) != nil,
              let window = uint(raw["window_id"]), window <= UInt32.max
        else { return false }
        return true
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

    private func savedFullscreenLayout(index: Int, state: [String: Any]?) -> Bool {
        guard let values = state?["fullscreen_layout"] as? [Any], index < values.count else { return false }
        return values[index] as? Bool ?? false
    }

    private func application(
        matching incarnation: AppIncarnation,
        in applications: [SpacemanApplication]
    ) -> SpacemanApplication? {
        applications.first { application in
            guard application.pid == incarnation.pid, let launchedAt = application.launchedAt else { return false }
            return sameLaunch(launchedAt, incarnation.launchedAt)
        }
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

nonisolated struct WorkspaceID: Equatable, Hashable {
    let label: String
    let index: Int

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

nonisolated struct AppIncarnation: Equatable, Hashable {
    let pid: Int
    let launchedAt: UInt64
}

private nonisolated struct SavedTile {
    let slotID: UInt64
    let incarnation: AppIncarnation?
    let windowID: UInt32?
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

nonisolated func sameLaunch(_ observed: UInt64, _ recorded: UInt64) -> Bool {
    observed == recorded
        || (observed != 0 && recorded != 0
            && (observed >= recorded ? observed - recorded : recorded - observed) <= 250)
}
