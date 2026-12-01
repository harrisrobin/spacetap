import Foundation

public struct SpacemanApplication: Sendable {
    public let pid: Int
    public let name: String
    public let bundleIdentifier: String?

    public init(pid: Int, name: String, bundleIdentifier: String?) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}

public struct SpacemanCaptureInput: Sendable {
    public let workspaceListJSON: Data
    public let effectiveConfigJSON: Data
    public let workspaceStateJSON: Data
    public let applications: [SpacemanApplication]

    public init(
        workspaceListJSON: Data,
        effectiveConfigJSON: Data,
        workspaceStateJSON: Data,
        applications: [SpacemanApplication]
    ) {
        self.workspaceListJSON = workspaceListJSON
        self.effectiveConfigJSON = effectiveConfigJSON
        self.workspaceStateJSON = workspaceStateJSON
        self.applications = applications
    }
}

public struct WorkspaceMapSnapshot: Equatable, Sendable {
    public let capturedAt: Date
    public let displays: [WorkspaceMapDisplay]
}

public struct WorkspaceMapDisplay: Equatable, Sendable {
    public let name: String
    public let workspaces: [WorkspaceMapWorkspace]
}

public struct WorkspaceMapWorkspace: Equatable, Sendable {
    public let label: String
    public let tiles: [WorkspaceMapTile]
}

public struct WorkspaceMapTile: Equatable, Sendable {
    public let slotID: UInt64
    public let windowID: UInt32
    public let appName: String
    public let bundleIdentifier: String?
    public let frame: WorkspaceMapFrame
}

public struct WorkspaceMapFrame: Equatable, Sendable {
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

public enum WorkspaceMapCaptureError: Error, Equatable {
    case invalidInput(String)
}

public struct WorkspaceMapCapture: Sendable {
    public init() {}

    public func capture(_ input: SpacemanCaptureInput, at date: Date = Date()) throws -> WorkspaceMapSnapshot {
        let list = try object(input.workspaceListJSON, named: "workspace list")
        let config = try object(input.effectiveConfigJSON, named: "effective config")
        let state = try object(input.workspaceStateJSON, named: "workspace state")
        guard let listed = list["workspaces"] as? [[String: Any]],
              let slots = state["slots"] as? [[Any]]
        else { throw WorkspaceMapCaptureError.invalidInput("missing workspace list or saved slots") }

        let requestedOrder = ((config["settings"] as? [String: Any])?["workspace_order"] as? [Any] ?? [])
            .compactMap(WorkspaceID.init)
        let entries = listed.compactMap(Route.init)
        let orderedIDs = requestedOrder + entries.map(\.workspace).filter { !requestedOrder.contains($0) }
        let applications = Dictionary(uniqueKeysWithValues: input.applications.map { ($0.pid, $0) })
        let layouts = state["layouts"] as? [Any] ?? []

        var displayOrder: [String] = []
        for id in orderedIDs {
            guard let display = entries.first(where: { $0.workspace == id })?.display,
                  !displayOrder.contains(display)
            else { continue }
            displayOrder.append(display)
        }

        let displays = try displayOrder.map { display in
            let workspaces = try orderedIDs.compactMap { id -> WorkspaceMapWorkspace? in
                guard entries.contains(where: { $0.workspace == id && $0.display == display }) else { return nil }
                let index = id.index
                let savedSlots = index < slots.count ? slots[index] : []
                let layout = index < layouts.count ? layouts[index] : nil
                let frames = try layout.map(layoutFrames) ?? legacyFrames(savedSlots)
                let tiles = savedSlots.compactMap { raw -> WorkspaceMapTile? in
                    guard let saved = raw as? [String: Any],
                          let slot = uint(saved["id"]),
                          let binding = saved["binding"] as? [String: Any],
                          binding["state"] as? String == "bound",
                          let app = binding["app"] as? [String: Any],
                          let pid = app["pid"] as? Int,
                          let window = uint(binding["window_id"]),
                          let frame = frames[slot]
                    else { return nil }
                    let descriptor = applications[pid]
                    return WorkspaceMapTile(
                        slotID: slot,
                        windowID: UInt32(clamping: window),
                        appName: descriptor?.name ?? "App \(pid)",
                        bundleIdentifier: descriptor?.bundleIdentifier,
                        frame: frame
                    )
                }
                return WorkspaceMapWorkspace(label: id.label, tiles: tiles)
            }
            return WorkspaceMapDisplay(name: display, workspaces: workspaces)
        }
        return WorkspaceMapSnapshot(capturedAt: date, displays: displays)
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
            result[leaf] = frame
            return
        }
        guard let split = node["Split"] as? [String: Any],
              let axis = split["axis"] as? String,
              let children = split["children"] as? [[String: Any]]
        else { throw WorkspaceMapCaptureError.invalidInput("invalid split") }
        let weights = children.map { max(1, uint($0["weight"]) ?? 1) }
        let total = Double(weights.reduce(0, +))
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

    private func legacyFrames(_ slots: [Any]) -> [UInt64: WorkspaceMapFrame] {
        let weights = slots.map { max(1, uint(($0 as? [String: Any])?["weight"]) ?? 1) }
        let total = Double(weights.reduce(0, +))
        var x = 0.0
        var result: [UInt64: WorkspaceMapFrame] = [:]
        for (raw, weight) in zip(slots, weights) {
            guard let slot = uint((raw as? [String: Any])?["id"]) else { continue }
            let width = Double(weight) / total
            result[slot] = .init(x: x, y: 0, width: width, height: 1)
            x += width
        }
        return result
    }
}

private struct Route {
    let workspace: WorkspaceID
    let display: String

    init?(_ raw: [String: Any]) {
        guard let workspace = WorkspaceID(raw["workspace"]),
              let display = raw["monitor"] as? String else { return nil }
        self.workspace = workspace
        self.display = display
    }
}

private struct WorkspaceID: Equatable, Hashable {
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

private func uint(_ raw: Any?) -> UInt64? {
    if let value = raw as? UInt64 { return value }
    if let value = raw as? Int, value >= 0 { return UInt64(value) }
    if let value = raw as? NSNumber, value.int64Value >= 0 { return value.uint64Value }
    return nil
}
