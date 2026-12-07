import Foundation
import SpaceTapCore

/// The only commands a tap can reach Spaceman with, each with fixed arguments.
/// The iPad never supplies an argument: the Mac resolves its target to one of these.
/// Never `--slot`: slot numbers repeat across displays.
nonisolated enum SpacemanTapCommand: Equatable, Sendable {
    /// A workspace its label alone names.
    case switchTarget(workspace: String)
    /// The workspace holding this window-server window, on whichever display
    /// holds it, with that window focused.
    case switchTargetWindow(workspace: String, window: UInt32)
    /// The **previous workspace**, by Spaceman's own focus history.
    case backAndForth

    var arguments: [String] {
        switch self {
        case .backAndForth: ["ctl", "back-and-forth"]
        case let .switchTarget(workspace): ["ctl", "switch-target", workspace]
        case let .switchTargetWindow(workspace, window): ["ctl", "switch-target", workspace, "--window", String(window)]
        }
    }
}

nonisolated protocol SpacemanTapCommanding: Sendable {
    /// Passes one command to Spaceman. Throws when Spaceman refuses it or
    /// cannot be reached; returning means only that it was queued.
    func run(_ command: SpacemanTapCommand) async throws
}

/// One read of Spaceman's live state while a tap waits for its result.
nonisolated struct TapObservation: Sendable {
    let read: LiveMapRead
    /// What `ctl status` reports as Spaceman's last error.
    let lastError: String?
}

nonisolated protocol TapObserving: Sendable {
    /// Reads the live map and Spaceman's last error with read-only queries.
    func observe() async throws -> TapObservation
}

/// Runs tap commands and observations against the installed Spaceman.
nonisolated struct InstalledSpacemanTapDriver: SpacemanTapCommanding, TapObserving {
    private let cli = SpacemanCLI()

    @concurrent
    func run(_ command: SpacemanTapCommand) async throws {
        _ = try cli.run(command.arguments)
    }

    @concurrent
    func observe() async throws -> TapObservation {
        let read = try await InstalledSpacemanMapReader().readMap(sharing: nil)
        let status = try JSONSerialization.jsonObject(with: try cli.run(["ctl", "status"])) as? [String: Any]
        return TapObservation(read: read, lastError: status?["last_error"] as? String)
    }
}

enum TapRecord {
    case running
    case finished(TapOutcome)
}

struct RememberedWindows {
    let windows: [LiveMapTileKey: PhysicalWindowIdentity]
    var replacedAt: Duration?
}

/// How long the Mac waits for each step of a tap. The confirmation window is provisional.
nonisolated enum TapTiming {
    /// For the read of Spaceman's state taken before the command.
    static let baseline: Duration = .milliseconds(500)
    /// For Spaceman to accept the command.
    static let command: Duration = .seconds(1)
    /// For the result to show in Spaceman's state once the command is accepted.
    static let confirmation: Duration = .seconds(2)
    /// Between observations that failed outright.
    static let retry: Duration = .milliseconds(100)
}

extension SpacemanHealthPresentation {
    /// Answers one tap from a paired iPad: the outcome, and the same evidence
    /// a health reply carries. Health replies to every device keep flowing
    /// while a tap waits for its result.
    func remoteTapRequested(_ tap: TapRequest, observerID: String) async -> (TapOutcome, RemoteHealthReply) {
        let now = await clock.now()
        if await session.isAvailable() {
            if macLocked { sessionUnlocked(at: now) }
        } else {
            sessionLocked()
        }
        renewRemoteDemand(observerID, at: now)
        if macLocked {
            return (.notReady, remoteReply(requestID: tap.requestID, heldMap: tap.heldMap, at: now))
        }
        // A repeated tap never runs again.
        switch taps[observerID]?[tap.tapID] {
        case .running:
            return (.switchUnconfirmed, remoteReply(requestID: tap.requestID, heldMap: tap.heldMap, at: now))
        case let .finished(outcome):
            return (outcome, remoteReply(requestID: tap.requestID, heldMap: tap.heldMap, at: now))
        case nil:
            break
        }
        taps[observerID, default: [:]][tap.tapID] = .running

        let previous = tapQueue
        let work = Task { [weak self] () -> TapOutcome in
            await previous?.value
            return await self?.runTap(tap) ?? .switchFailed
        }
        tapQueue = Task { _ = await work.value }
        let outcome = await work.value
        taps[observerID, default: [:]][tap.tapID] = .finished(outcome)

        let answeredAt = await clock.now()
        if !(await session.isAvailable()) { sessionLocked() }
        return (outcome, remoteReply(requestID: tap.requestID, heldMap: tap.heldMap, at: answeredAt))
    }

    /// Checks the tap, passes at most one command to Spaceman, and watches for its result.
    private func runTap(_ tap: TapRequest) async -> TapOutcome {
        let now = await clock.now()
        guard await session.isAvailable() else {
            sessionLocked()
            return .notReady
        }
        guard let tapCommands, let tapObserver, readyForTaps(at: now) else { return .notReady }
        guard let plan = plan(for: tap, at: now) else { return .targetChanged }

        // Spaceman's state just before the command: its last error, and what
        // "a different workspace" means for the previous workspace.
        guard case let .success(baseline)? = await observe(tapObserver, until: now + TapTiming.baseline) else {
            return .switchFailed
        }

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
        case nil: return .switchUnconfirmed
        case false?: return .switchFailed
        case true?: break
        }

        let deadline = await clock.now() + TapTiming.confirmation
        while true {
            switch await observe(tapObserver, until: deadline) {
            case nil:
                return .switchUnconfirmed
            case let .success(observation)?:
                if let error = observation.lastError, error != baseline.lastError { return .switchFailed }
                if plan.isConfirmed(by: observation.read, baseline: baseline.read) { return .confirmed }
            case .failure?:
                try? await clock.sleep(until: min(deadline, await clock.now() + TapTiming.retry))
            }
            if await clock.now() >= deadline { return .switchUnconfirmed }
        }
    }

    /// The Mac's own view is good enough for **Ready**.
    private func readyForTaps(at now: Duration) -> Bool {
        guard !macLocked,
              let workspaceObservedAt, now < workspaceObservedAt + workspaceFreshness,
              explicitMode == nil, automaticTilingObserved,
              let modeReceivedAt, now < modeReceivedAt + modeFreshnessBudget,
              currentMap != nil, let mapReadAt, now < mapReadAt + mapFreshness
        else { return false }
        return true
    }

    /// The command for a target that still stands, or nil when it changed.
    private func plan(for tap: TapRequest, at now: Duration) -> TapPlan? {
        guard let held = tap.heldMap, held.sessionID == sessionID, let current = currentMap?.map else { return nil }
        switch tap.target {
        case let .workspace(display, label):
            guard current.workspace(display: display, label: label)?.acceptsTaps == true,
                  let name = currentEvidence.rowNames[.init(display: display, label: label)] else { return nil }
            let command: SpacemanTapCommand = switch name {
            case .label: .switchTarget(workspace: label)
            case let .window(window): .switchTargetWindow(workspace: label, window: window.windowID)
            }
            return TapPlan(command: command, confirmation: .onScreen(display: display, label: label))
        case let .tile(display, label, slotID):
            // The window the iPad was shown behind this tile must still be there.
            let key = LiveMapTileKey(row: .init(display: display, label: label), slotID: slotID)
            guard current.workspace(display: display, label: label)?.acceptsTaps == true,
                  let remembered = rememberedWindows[held.revision],
                  remembered.replacedAt.map({ now < $0 + .seconds(10) }) ?? true,
                  let window = remembered.windows[key],
                  currentEvidence.windows[key] == window
            else { return nil }
            return TapPlan(
                command: .switchTargetWindow(workspace: label, window: window.windowID),
                confirmation: .focused(display: display, label: label, window: window)
            )
        case .previousWorkspace:
            return TapPlan(command: .backAndForth, confirmation: .anotherWorkspace)
        }
    }

    /// One observation, numbered as a map read so it can update the live map,
    /// or nil when the deadline comes first.
    private func observe(_ observer: any TapObserving, until deadline: Duration) async -> Result<TapObservation, Error>? {
        let ticket = nextMapReadTicket()
        let lockGeneration = mapLockGeneration
        let result = await firstResult(until: deadline) { () -> Result<TapObservation, Error> in
            do { return .success(try await observer.observe()) }
            catch { return .failure(error) }
        }
        if case let .success(observation)? = result, lockGeneration == mapLockGeneration, !macLocked {
            recordMapRead(observation.read, at: await clock.now(), ticket: ticket)
        }
        return result
    }

    /// The work's result, or nil when the deadline comes first. Work that
    /// stalls is left behind rather than awaited.
    private func firstResult<Value: Sendable>(
        until deadline: Duration,
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let (results, continuation) = AsyncStream<Value>.makeStream()
        let worker = Task { @concurrent in
            continuation.yield(await work())
            continuation.finish()
        }
        let timer = Task { [clock] in
            try? await clock.sleep(until: deadline)
            continuation.finish()
        }
        defer { timer.cancel() }
        for await value in results { return value }
        _ = worker
        return nil
    }
}

/// What a tap will send and what the Mac must see before calling it confirmed.
private struct TapPlan {
    enum Confirmation {
        /// The workspace is on screen on its display.
        case onScreen(display: String, label: String)
        /// The same, and that window has focus.
        case focused(display: String, label: String, window: PhysicalWindowIdentity)
        /// A different workspace is on screen on some display, or focus sits
        /// in a different workspace than just before the command.
        case anotherWorkspace
    }

    let command: SpacemanTapCommand
    let confirmation: Confirmation

    func isConfirmed(by read: LiveMapRead, baseline: LiveMapRead) -> Bool {
        switch confirmation {
        case let .onScreen(display, label):
            read.map.workspace(display: display, label: label)?.isOnScreen == true
        case let .focused(display, label, window):
            read.map.workspace(display: display, label: label)?.isOnScreen == true
                && read.evidence.focusedWindow == window
        case .anotherWorkspace:
            read.map.onScreenRows != baseline.map.onScreenRows
                || read.map.focusedRow.map { $0 != baseline.map.focusedRow } ?? false
        }
    }
}

nonisolated extension WorkspaceMap {
    func workspace(display: String, label: String) -> WorkspaceMapWorkspace? {
        displays.first { $0.id == display }?.workspaces.first { $0.label == label }
    }

    /// Every display's on-screen workspace.
    var onScreenRows: Set<LiveMapRowKey> {
        Set(displays.flatMap { display in
            display.workspaces.filter(\.isOnScreen).map { LiveMapRowKey(display: display.id, label: $0.label) }
        })
    }

    /// The workspace holding the focused tile, when the Mac identified one.
    var focusedRow: LiveMapRowKey? {
        for display in displays {
            for workspace in display.workspaces where workspace.tiles.contains(where: \.isFocused) {
                return LiveMapRowKey(display: display.id, label: workspace.label)
            }
        }
        return nil
    }
}
