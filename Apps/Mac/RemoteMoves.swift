import Foundation
import SpaceTapCore

enum MoveRecord {
    case running
    case finished(MoveOutcome, undo: UUID?)
}

/// What a “Moved” reply's Undo token stands for: the same window, back to
/// the workspace it came from, for the device that moved it.
struct UndoGrant {
    let observerID: String
    let window: PhysicalWindowIdentity
    let back: LiveMapRowKey
    let expiresAt: Duration
    /// The Undo arrived in time. It may still wait in the queue behind a
    /// tap, and is honoured when its turn comes, whatever the clock says then.
    var admitted = false

    /// How much longer than the panel's capsule the Mac honours Undo. The
    /// capsule's 8 seconds start when the reply reaches the iPad, after the
    /// Mac's start, so the Mac's must outlast them.
    static let grace: Duration = .seconds(1)
}

/// What a move will send and what the Mac must see before saying “Moved”.
private struct MovePlan {
    let command: SpacemanTapCommand
    let window: PhysicalWindowIdentity
    /// The workspace the window must be seen in.
    let to: LiveMapRowKey
    /// Where Undo puts it back; nil for an Undo, which offers none.
    let undoTo: LiveMapRowKey?
}

/// What `ctl status` lists under `capabilities`.
nonisolated enum SpacemanCapability {
    /// `ctl move-window`.
    static let moveWindow = "move-window"
    /// `switch-target N --display ID`.
    static let switchTargetDisplay = "switch-target-display"
}

extension SpacemanHealthPresentation {
    /// Tiles lift only when the installed Spaceman can move a window by name.
    var movesWindows: Bool { spacemanCapabilities.contains(SpacemanCapability.moveWindow) }

    /// How a row is named to Spaceman, or nil for **view only**. The capture
    /// names rows through a label or a window. With **per-display
    /// workspaces** and a Spaceman that can name a display, a numbered row no
    /// window names is named by its display instead, so it is view only no more.
    func rowName(for row: LiveMapRowKey) -> LiveMapRowName? {
        if let name = currentEvidence.rowNames[row] { return name }
        guard spacemanCapabilities.contains(SpacemanCapability.switchTargetDisplay),
              currentEvidence.perDisplayWorkspaces,
              let number = Int(row.label), (1...10).contains(number),
              let display = currentEvidence.durableDisplays[row.display]
        else { return nil }
        return .display(display)
    }

    /// Spaceman says what it can do with every `ctl status`, so a restart
    /// into another build is noticed at the next check. A change is a new map.
    func spacemanCapabilitiesChanged(_ capabilities: Set<String>, at now: Duration) {
        guard capabilities != spacemanCapabilities else { return }
        spacemanCapabilities = capabilities
        publishMap(at: now)
        heldReplyStateChanged()
    }

    /// Answers one **move** from a paired iPad: the outcome, an Undo token
    /// after “Moved”, and the same evidence a health reply carries. It runs
    /// in the queue taps use, so one tap or move runs at a time.
    func remoteMoveRequested(_ move: MoveRequest, observerID: String) async -> (MoveOutcome, UUID?, RemoteHealthReply) {
        let now = await clock.now()
        await checkSession(at: now)
        renewRemoteDemand(observerID, at: now)
        func answer(_ outcome: MoveOutcome, undo: UUID?, at instant: Duration) -> (MoveOutcome, UUID?, RemoteHealthReply) {
            (outcome, undo, sent(
                remoteReply(requestID: move.requestID, heldMap: move.heldMap, agents: move.agents, at: instant),
                to: observerID, at: instant, move: outcome, undo: undo
            ))
        }
        // A repeated move never runs again, and gets the first one's outcome.
        // This comes before the lock check on purpose, as it does for taps.
        switch moves[observerID]?[move.moveID] {
        case .running:
            return answer(.moveUnconfirmed, undo: nil, at: now)
        case let .finished(outcome, undo):
            return answer(outcome, undo: undo, at: now)
        case nil:
            break
        }
        if macLocked { return answer(.notReady, undo: nil, at: now) }
        moves[observerID, default: [:]][move.moveID] = .running
        // An Undo counts as in time when it arrives, not when its turn in the queue comes.
        if case let .undo(token) = move.subject, let grant = undoGrants[token],
           grant.observerID == observerID, now < grant.expiresAt {
            undoGrants[token]?.admitted = true
        }

        let previous = tapQueue
        let work = Task { [weak self] () -> (MoveOutcome, UUID?) in
            await previous?.value
            return await self?.runMove(move, observerID: observerID) ?? (.moveFailed, nil)
        }
        tapQueue = Task { _ = await work.value }
        let (outcome, undo) = await work.value
        moves[observerID, default: [:]][move.moveID] = .finished(outcome, undo: undo)
        // An Undo is used up by its run, whatever came of it, so it can never
        // be replayed. Only one that found the Mac not Ready keeps its token,
        // admitted no longer: it reached no plan.
        // Another device's Undo touches nothing: the token is not its to spend.
        if case let .undo(token) = move.subject, undoGrants[token]?.observerID == observerID {
            if outcome == .notReady { undoGrants[token]?.admitted = false } else { undoGrants[token] = nil }
        }

        let answeredAt = await clock.now()
        if !(await session.isAvailable()) { sessionLocked() }
        return answer(outcome, undo: undo, at: answeredAt)
    }

    /// Checks the move, passes at most one command to Spaceman, and watches
    /// for the window in its new workspace.
    private func runMove(_ move: MoveRequest, observerID: String) async -> (MoveOutcome, UUID?) {
        let now = await clock.now()
        guard await session.isAvailable() else {
            sessionLocked()
            return (.notReady, nil)
        }
        guard let tapCommands, let tapObserver, readyForTaps(at: now) else { return (.notReady, nil) }
        guard let plan = movePlan(for: move, observerID: observerID, at: now) else { return (.targetChanged, nil) }

        // Spaceman's last error just before the command, so an error it
        // reports while the Mac watches is known to be new.
        let baseline = await firstResult(until: now + TapTiming.baseline) { () -> TapBaseline? in
            try? await tapObserver.baseline()
        } ?? nil

        let commandStartedAt = await clock.now()
        let accepted = await firstResult(until: commandStartedAt + TapTiming.command) { () -> Bool in
            do {
                try await tapCommands.run(plan.command)
                return true
            } catch {
                return false
            }
        }
        switch accepted {
        case nil: return (.moveUnconfirmed, nil)
        case false?: return (.moveFailed, nil)
        case true?: break
        }

        let deadline = await clock.now() + TapTiming.confirmation
        while true {
            switch await observe(tapObserver, until: deadline) {
            case nil:
                return (.moveUnconfirmed, nil)
            case let .success(observation)?:
                // What the Mac sees wins: the window, by its identity, in the
                // target workspace. A moved window gets a new slot, so never by slot.
                if observation.read.evidence.placements[plan.window] == plan.to {
                    return (.moved, await grantUndo(for: plan, observerID: observerID))
                }
                // A cycle that moved the window can report that some other
                // window would not move ("2 window operations failed"): keep
                // watching, so a sighting of the window still wins.
                if let baseline, let error = observation.lastError, error != baseline.lastError,
                   !Self.isWindowOperationsError(error) {
                    return (.moveFailed, nil)
                }
            case .failure?:
                try? await clock.sleep(until: min(deadline, await clock.now() + TapTiming.retry))
            }
            if await clock.now() >= deadline { return (.moveUnconfirmed, nil) }
        }
    }

    private func grantUndo(for plan: MovePlan, observerID: String) async -> UUID? {
        guard let back = plan.undoTo else { return nil }
        let now = await clock.now()
        undoGrants = undoGrants.filter { now < $0.value.expiresAt || $0.value.admitted }
        let token = UUID()
        undoGrants[token] = UndoGrant(
            observerID: observerID, window: plan.window, back: back, expiresAt: now + MoveUndo.duration + UndoGrant.grace
        )
        return token
    }

    /// The command for a move whose tile and target still stand, or nil:
    /// **Target changed**.
    private func movePlan(for move: MoveRequest, observerID: String, at now: Duration) -> MovePlan? {
        guard movesWindows, let current = currentMap?.map else { return nil }
        switch move.subject {
        case let .tile(tile, to):
            // The window the iPad was shown behind this tile must still be there.
            guard let held = move.heldMap, held.sessionID == sessionID else { return nil }
            let from = LiveMapRowKey(display: tile.display, label: tile.label)
            let key = LiveMapTileKey(row: from, slotID: tile.slotID)
            let target = LiveMapRowKey(display: to.display, label: to.label)
            guard target != from,
                  current.workspace(display: to.display, label: to.label) != nil,
                  let remembered = rememberedWindows[held.revision],
                  remembered.replacedAt.map({ now < $0 + .seconds(10) }) ?? true,
                  let window = remembered.windows[key],
                  currentEvidence.windows[key] == window,
                  let command = moveCommand(window: window, from: from.display, to: target)
            else { return nil }
            return MovePlan(command: command, window: window, to: target, undoTo: from)
        case let .undo(token):
            // An Undo is honoured once, by the device it was given to, when it
            // arrived within 8 seconds of the capsule appearing.
            guard let grant = undoGrants[token], grant.observerID == observerID, grant.admitted else { return nil }
            undoGrants[token] = nil
            guard let place = currentEvidence.placements[grant.window], place != grant.back,
                  current.workspace(display: grant.back.display, label: grant.back.label) != nil,
                  let command = moveCommand(window: grant.window, from: place.display, to: grant.back)
            else { return nil }
            return MovePlan(command: command, window: grant.window, to: grant.back, undoTo: nil)
        }
    }

    /// `move-window` with fixed arguments. With **per-display workspaces**, a
    /// number alone means that workspace on the window's own display, so a
    /// numbered target on another display names that display by Spaceman's
    /// own id, which never leaves the Mac. A named workspace, and every
    /// workspace with the setting off, is named by its label alone.
    private func moveCommand(window: PhysicalWindowIdentity, from display: String, to target: LiveMapRowKey) -> SpacemanTapCommand? {
        let numbered = Int(target.label).map { (1...10).contains($0) } ?? false
        guard currentEvidence.perDisplayWorkspaces, numbered, target.display != display else {
            return .moveWindow(window: window.windowID, workspace: target.label, display: nil)
        }
        guard let spacemanDisplay = currentEvidence.durableDisplays[target.display] else { return nil }
        return .moveWindow(window: window.windowID, workspace: target.label, display: spacemanDisplay)
    }
}
