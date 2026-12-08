import Foundation

/// A **move** the panel sent and is waiting on, with what its notice will say.
public struct PendingMove: Equatable, Sendable {
    public let subject: MoveSubject
    /// The app whose window moves, for “Moved Safari to 4”.
    public let appName: String?

    /// The tile it lifted, which keeps the pending look in its old place.
    public var tile: MoveTile? {
        if case let .tile(tile, _) = subject { tile } else { nil }
    }
}

/// “Moved Safari to 4”, with Undo while the Mac honours it.
public struct MovedNotice: Equatable, Sendable {
    public let appName: String
    /// The workspace's label: a move names workspaces by label, never by name.
    public let label: String
    /// What Undo sends.
    public let undo: UUID
    public let until: Duration

    public init(appName: String, label: String, undo: UUID, until: Duration) {
        self.appName = appName
        self.label = label
        self.undo = undo
        self.until = until
    }

    /// What VoiceOver hears as the capsule appears.
    public var spoken: String { "Moved \(appName) to \(label)" }
}

public extension RemoteHealthState {
    /// Tiles lift only at **Ready**, with nothing pending, and when the Mac's
    /// Spaceman can move a window by name.
    func movesEnabled(at now: Duration) -> Bool {
        tapsEnabled(at: now) && heldMap?.map.movesWindows == true
    }

    /// A move starts. Every target waits until it ends, and an earlier
    /// notice or outcome label gives way to it.
    mutating func moveBegan(_ subject: MoveSubject, appName: String?) {
        setPendingMove(PendingMove(subject: subject, appName: appName))
        clearOutcome()
        if case .undo = subject { setMoved(nil) }
    }

    /// The move's answer arrived, or the iPad stopped waiting for one.
    /// “Moved” shows its notice with Undo for 8 seconds; any other outcome
    /// replaces **Ready** for 5 seconds, like a tap's.
    mutating func moveEnded(_ outcome: MoveOutcome, undo: UUID?, at now: Duration) {
        let pending = pendingMove
        setPendingMove(nil)
        switch outcome {
        case .moved:
            // An Undo that landed says so through the map; it offers no Undo of its own.
            if let undo, case let .tile(_, to)? = pending?.subject, let appName = pending?.appName {
                setMoved(MovedNotice(appName: appName, label: to.label, undo: undo, until: now + MoveUndo.duration))
            }
        case .moveUnconfirmed: showOutcome("Move unconfirmed", .attention, at: now)
        case .moveFailed: showOutcome("Move failed", .failure, at: now)
        case .targetChanged: showOutcome("Target changed", .attention, at: now)
        // A locked or not-Ready Mac says so through its evidence.
        case .notReady: break
        }
    }

    /// The panel left the foreground with a move pending: it ends without a label.
    mutating func moveDropped() {
        setPendingMove(nil)
    }

    /// The “Moved” notice to show right now, if any.
    func movedNotice(at now: Duration) -> MovedNotice? {
        guard let notice = currentMoved, now < notice.until else { return nil }
        return notice
    }

    /// Undo was pressed, or the notice should go: it leaves at once.
    mutating func dismissMoved() {
        setMoved(nil)
    }
}
