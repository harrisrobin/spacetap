import Foundation

nonisolated struct InstalledSpacemanHealthSource: SpacemanHealthSource {
    private let cli = SpacemanCLI()

    @concurrent
    func queryWorkspaceState() async throws -> SpacemanLiveState {
        let data = try cli.run(["ctl", "debug"])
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
        let data = try cli.run(["ctl", "status"])
        return .init(name: try JSONDecoder().decode(StatusReply.self, from: data).mode)
    }
}

private nonisolated struct StatusReply: Decodable {
    let mode: String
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
