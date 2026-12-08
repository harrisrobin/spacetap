import Foundation

/// The tile a **move** lifts, by what the map the iPad holds says. The slot
/// only tells tiles apart; the Mac finds the window behind it.
public struct MoveTile: Codable, Hashable, Sendable {
    public let display: String
    public let label: String
    public let slotID: UInt64

    public init(display: String, label: String, slotID: UInt64) {
        self.display = display
        self.label = label
        self.slotID = slotID
    }
}

/// Where a **move** puts its window: a workspace by display and label, never
/// by its **workspace name**.
public struct MoveDestination: Codable, Hashable, Sendable {
    public let display: String
    public let label: String

    public init(display: String, label: String) {
        self.display = display
        self.label = label
    }
}

/// What a **move** asks for.
public enum MoveSubject: Codable, Hashable, Sendable {
    /// Put the tile's window in another workspace.
    case tile(MoveTile, to: MoveDestination)
    /// Put the window a “Moved” reply named back in the workspace it came
    /// from. The token is the one that reply carried.
    case undo(token: UUID)
}

/// How a move ended, as the Mac saw it.
public enum MoveOutcome: String, Codable, Sendable {
    /// The Mac saw the window in the target workspace: “Moved”.
    case moved
    /// The command reached Spaceman but the Mac did not see the window land in time.
    case moveUnconfirmed
    /// Spaceman refused the command or newly reported an error while the Mac watched.
    case moveFailed
    /// The tile no longer held that window, or the target is gone. Nothing reached Spaceman.
    case targetChanged
    /// Nothing reached Spaceman because the Mac is locked or its own view is
    /// not good enough for **Ready**. The reply's evidence says which.
    case notReady
}

/// One move as the iPad sends it. `moveID` names it for good: the Mac passes
/// each one to Spaceman at most once, however often it arrives.
public struct MoveRequest: Codable, Equatable, Sendable {
    public let moveID: UUID
    /// The health sequence number the reply answers, like a tap's.
    public let requestID: UInt64
    /// The live map version the iPad showed when the tile was dropped.
    public let heldMap: SnapshotVersion?
    public let subject: MoveSubject
    public let agents: AgentListAsk?

    public init(
        moveID: UUID = UUID(),
        requestID: UInt64,
        heldMap: SnapshotVersion?,
        subject: MoveSubject,
        agents: AgentListAsk? = nil
    ) {
        self.moveID = moveID
        self.requestID = requestID
        self.heldMap = heldMap
        self.subject = subject
        self.agents = agents
    }

    /// Short enough identities that a move always fits the request limit.
    public var isWellFormed: Bool {
        func fits(_ display: String, _ label: String) -> Bool {
            !display.isEmpty && display.utf8.count <= 128 && !label.isEmpty && label.utf8.count <= 8
        }
        return switch subject {
        case let .tile(tile, to): fits(tile.display, tile.label) && fits(to.display, to.label)
        case .undo: true
        }
    }
}

/// How long a “Moved” reply's Undo lasts, on both devices.
public enum MoveUndo {
    public static let duration: Duration = .seconds(8)
}
