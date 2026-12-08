import Foundation

/// What a **tap** asks the Mac to show. The iPad names targets only by what
/// the map it holds says; the Mac turns them into Spaceman commands.
public enum TapTarget: Codable, Hashable, Sendable {
    /// A workspace row's heading: switch to that workspace with its remembered focus.
    case workspace(display: String, label: String)
    /// One tile: show its workspace and focus that exact window. The slot only
    /// tells tiles apart; the Mac finds the window behind it.
    case tile(display: String, label: String, slotID: UInt64)
    /// The workspace that had focus before, by Spaceman's own history.
    case previousWorkspace
    /// A **jump**: show the window an **agent** lives in, and the agent in it.
    /// The id is the opaque one the agent list gave.
    case agent(id: String)
}

/// How a tap ended, as the Mac saw it.
public enum TapOutcome: String, Codable, Sendable {
    /// The Mac saw the result in Spaceman's own state.
    case confirmed
    /// The command reached Spaceman but the Mac did not see the result in time.
    case switchUnconfirmed
    /// Spaceman refused the command or reported an error for it.
    case switchFailed
    /// The target was no longer what the iPad showed. Nothing reached Spaceman.
    case targetChanged
    /// Nothing reached Spaceman because the Mac is locked or its own view is
    /// not good enough for **Ready**. The reply's evidence says which.
    case notReady
}

/// One tap as the iPad sends it. `tapID` names the tap for good: the Mac runs
/// each one at most once, however often it arrives.
public struct TapRequest: Codable, Equatable, Sendable {
    public let tapID: UUID
    /// The health sequence number the reply answers, like a health request's.
    public let requestID: UInt64
    /// The live map version the iPad showed when the tap was made.
    public let heldMap: SnapshotVersion?
    public let target: TapTarget
    /// The agent list the iPad showed, so the reply leaves an unchanged
    /// list out. Nil from a panel before agents.
    public let agents: AgentListAsk?

    public init(
        tapID: UUID = UUID(),
        requestID: UInt64,
        heldMap: SnapshotVersion?,
        target: TapTarget,
        agents: AgentListAsk? = nil
    ) {
        self.tapID = tapID
        self.requestID = requestID
        self.heldMap = heldMap
        self.target = target
        self.agents = agents
    }

    /// Short enough identities that a tap always fits the request limit.
    public var isWellFormed: Bool {
        switch target {
        case let .workspace(display, label), let .tile(display, label, _):
            !display.isEmpty && display.utf8.count <= 128 && !label.isEmpty && label.utf8.count <= 8
        case .previousWorkspace:
            true
        case let .agent(id):
            !id.isEmpty && id.utf8.count <= 64
        }
    }
}

/// Naming a workspace from the panel. It is not a **tap**: it changes
/// nothing on the Mac's screen and works whenever the panel shows a map.
public struct WorkspaceNameRequest: Codable, Equatable, Sendable {
    /// The health sequence number the reply answers, like a tap's.
    public let requestID: UInt64
    public let heldMap: SnapshotVersion?
    /// The workspace, by the display and label the map the iPad holds gives it.
    public let display: String
    public let label: String
    /// The new name; nil or empty takes the name away.
    public let name: String?
    public let agents: AgentListAsk?

    public init(requestID: UInt64, heldMap: SnapshotVersion?, display: String, label: String, name: String?, agents: AgentListAsk? = nil) {
        self.requestID = requestID
        self.heldMap = heldMap
        self.display = display
        self.label = label
        self.name = name
        self.agents = agents
    }

    /// Short enough that it always fits the request limit.
    public var isWellFormed: Bool {
        !display.isEmpty && display.utf8.count <= 128 && !label.isEmpty && label.utf8.count <= 8
            && (name?.utf8.count ?? 0) <= 1_024
    }
}
