import Foundation

nonisolated struct InstalledSpacemanHealthSource: SpacemanHealthSource {
    var control: SpacemanControl = .installed

    @concurrent
    func queryWorkspaceState() async throws -> SpacemanLiveState {
        let data = try await control.query(.debug)
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["active_workspaces"] is [Any],
            object["displays"] is [Any]
        else {
            throw SpacemanHealthSourceError.invalidWorkspaceState
        }
        return SpacemanLiveState(debugJSON: data)
    }

    @concurrent
    func queryTilingMode() async throws -> SpacemanTilingModeReport {
        let data = try await control.query(.status)
        let status = try JSONDecoder().decode(StatusReply.self, from: data)
        return .init(name: status.mode, capabilities: Set(status.capabilities ?? []))
    }
}

private nonisolated struct StatusReply: Decodable {
    let mode: String
    /// Absent before Spaceman listed what it can do.
    let capabilities: [String]?
}

private enum SpacemanHealthSourceError: LocalizedError {
    case invalidWorkspaceState

    var errorDescription: String? {
        switch self {
        case .invalidWorkspaceState:
            "Spaceman returned invalid workspace state."
        }
    }
}
