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
    /// A **move**: this window into a workspace, switching nothing and
    /// taking no focus. `display` is Spaceman's own id for the target's
    /// display, given only when a number alone would mean another display's
    /// workspace. Never `--follow`.
    case moveWindow(window: UInt32, workspace: String, display: String?)
    /// That workspace on this display, by Spaceman's own display id, for a
    /// numbered workspace no window can name.
    case switchTargetDisplay(workspace: String, display: String)

    var arguments: [String] {
        switch self {
        case .backAndForth: ["ctl", "back-and-forth"]
        case let .switchTarget(workspace): ["ctl", "switch-target", workspace]
        case let .switchTargetWindow(workspace, window): ["ctl", "switch-target", workspace, "--window", String(window)]
        case let .moveWindow(window, workspace, display):
            ["ctl", "move-window", "--window", String(window), workspace] + (display.map { ["--display", $0] } ?? [])
        case let .switchTargetDisplay(workspace, display): ["ctl", "switch-target", workspace, "--display", display]
        }
    }
}

nonisolated protocol SpacemanTapCommanding: Sendable {
    /// Passes one command to Spaceman. Throws when Spaceman refuses it or
    /// cannot be reached; returning means only that it was queued.
    func run(_ command: SpacemanTapCommand) async throws
}

/// Which workspace each display shows, and which one holds the focused tile,
/// by the map's own display identities.
nonisolated struct TapLiveView: Equatable, Sendable {
    var onScreen: Set<LiveMapRowKey> = []
    var focused: LiveMapRowKey?

    /// From `ctl debug` alone. The focused tile belongs to the display whose
    /// frame holds its centre, as in the map.
    init(debugJSON: Data, displaySalt: String = DisplayIdentity.processSalt) {
        guard let debug = try? JSONSerialization.jsonObject(with: debugJSON) as? [String: Any] else { return }
        var frames: [(id: String, frame: (x: Double, y: Double, width: Double, height: Double))] = []
        for display in debug["displays"] as? [[String: Any]] ?? [] {
            guard let id = display["id"] as? String, let workspace = WorkspaceID(display["workspace"]) else { continue }
            onScreen.insert(.init(display: DisplayIdentity.opaque(id, salt: displaySalt), label: workspace.label))
            if let frame = display["frame"] as? [String: Any],
               let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
               let width = (frame["width"] as? NSNumber)?.doubleValue, let height = (frame["height"] as? NSNumber)?.doubleValue {
                frames.append((id, (x, y, width, height)))
            }
        }
        guard let focusedWindow = (debug["focused"] as? [String: Any]).flatMap(PhysicalWindowIdentity.init) else { return }
        for tile in debug["tiles"] as? [[String: Any]] ?? [] {
            guard let window = (tile["window"] as? [String: Any]).flatMap(PhysicalWindowIdentity.init),
                  window == focusedWindow,
                  let workspace = WorkspaceID(tile["workspace"]),
                  let frame = tile["frame"] as? [String: Any],
                  let x = (frame["x"] as? NSNumber)?.doubleValue, let y = (frame["y"] as? NSNumber)?.doubleValue,
                  let width = (frame["width"] as? NSNumber)?.doubleValue, let height = (frame["height"] as? NSNumber)?.doubleValue
            else { continue }
            let centreX = x + width / 2, centreY = y + height / 2
            let display = frames.first { candidate in
                centreX >= candidate.frame.x && centreX < candidate.frame.x + candidate.frame.width
                    && centreY >= candidate.frame.y && centreY < candidate.frame.y + candidate.frame.height
            }
            focused = display.map { .init(display: DisplayIdentity.opaque($0.id, salt: displaySalt), label: workspace.label) }
            return
        }
    }

    init(map: WorkspaceMap) {
        onScreen = map.onScreenRows
        focused = map.focusedRow
    }
}

/// Spaceman's state just before a tap's command, from two quick read-only queries.
nonisolated struct TapBaseline: Sendable {
    /// What `ctl status` reports as Spaceman's last error.
    let lastError: String?
    let live: TapLiveView
}

/// One read of Spaceman's live state while a tap waits for its result.
nonisolated struct TapObservation: Sendable {
    let read: LiveMapRead
    /// What `ctl status` reports as Spaceman's last error.
    let lastError: String?

    var live: TapLiveView { TapLiveView(map: read.map) }
}

nonisolated protocol TapObserving: Sendable {
    /// `ctl status` and `ctl debug` only: cheap enough to take before every command.
    func baseline() async throws -> TapBaseline
    /// Reads the live map and Spaceman's last error with read-only queries.
    func observe() async throws -> TapObservation
}

/// Runs tap commands and observations against the installed Spaceman.
nonisolated struct InstalledSpacemanTapDriver: SpacemanTapCommanding, TapObserving {
    /// Commands keep going through the command line, exactly as before.
    private let cli = SpacemanCLI()
    /// Reads go over the control socket, one at a time, like every other read.
    var control: SpacemanControl = .installed
    var reader = InstalledSpacemanMapReader()

    @concurrent
    func run(_ command: SpacemanTapCommand) async throws {
        _ = try cli.run(command.arguments)
    }

    @concurrent
    func baseline() async throws -> TapBaseline {
        let lastError = try await self.lastError()
        return TapBaseline(lastError: lastError, live: TapLiveView(debugJSON: try await control.query(.debug)))
    }

    @concurrent
    func observe() async throws -> TapObservation {
        let debug = try await control.query(.debug)
        let read = try await reader.readMap(sharing: SpacemanLiveState(debugJSON: debug))
        return TapObservation(read: read, lastError: try await lastError())
    }

    private func lastError() async throws -> String? {
        let status = try JSONSerialization.jsonObject(with: try await control.query(.status)) as? [String: Any]
        return status?["last_error"] as? String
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
    /// For the quick read of Spaceman's state taken before the command. It
    /// never holds the command back: a late or failed read just leaves less
    /// to compare against.
    static let baseline: Duration = .seconds(1)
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
        func answer(_ outcome: TapOutcome, at instant: Duration) -> (TapOutcome, RemoteHealthReply) {
            (outcome, sent(
                remoteReply(requestID: tap.requestID, heldMap: tap.heldMap, agents: tap.agents, at: instant),
                to: observerID, at: instant, outcome: outcome
            ))
        }
        if macLocked { return answer(.notReady, at: now) }
        // A repeated tap never runs again. This comes before the Ready and
        // target checks on purpose: a repeat gets the first tap's outcome,
        // not a verdict on a map the first tap has since changed.
        switch taps[observerID]?[tap.tapID] {
        case .running:
            return answer(.switchUnconfirmed, at: now)
        case let .finished(outcome):
            return answer(outcome, at: now)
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
        return answer(outcome, at: answeredAt)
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
        // "a different workspace" means for the previous workspace. Without it
        // the Mac compares against its last map read and attributes no error.
        let baseline = await firstResult(until: now + TapTiming.baseline) { () -> TapBaseline? in
            try? await tapObserver.baseline()
        } ?? nil
        let before = baseline?.live ?? currentMap.map { TapLiveView(map: $0.map) } ?? TapLiveView(map: .init(displays: []))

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
        // A jump asks its source to show the agent once the switch is sent,
        // while the Mac watches for the switch. It is confirmed only if both landed.
        let shown: Task<Bool?, Never>? = plan.agent.map { agent in
            Task { [agentSource] in
                await self.firstResult(until: deadline) { () -> Bool in
                    guard let agentSource else { return false }
                    do {
                        try await agentSource.show(agentKey: agent.key, inProcess: agent.pid)
                        return true
                    } catch {
                        return false
                    }
                }
            }
        }
        let switched = await watchForResult(of: plan, observer: tapObserver, baseline: baseline, before: before, until: deadline)
        guard let shown else { return switched }
        let sourceShowed = await shown.value ?? false
        return switched == .confirmed && !sourceShowed ? .switchUnconfirmed : switched
    }

    /// Reads Spaceman's state until it shows the tap's result, reports an
    /// error for it, or the deadline passes.
    private func watchForResult(
        of plan: TapPlan,
        observer tapObserver: any TapObserving,
        baseline: TapBaseline?,
        before: TapLiveView,
        until deadline: Duration
    ) async -> TapOutcome {
        while true {
            switch await observe(tapObserver, until: deadline) {
            case nil:
                return .switchUnconfirmed
            case let .success(observation)?:
                // What the Mac sees wins over what Spaceman said along the way.
                if plan.isConfirmed(by: observation, before: before) { return .confirmed }
                if let baseline, let error = observation.lastError, error != baseline.lastError,
                   !Self.isWindowOperationsError(error) {
                    return .switchFailed
                }
            case .failure?:
                try? await clock.sleep(until: min(deadline, await clock.now() + TapTiming.retry))
            }
            if await clock.now() >= deadline { return .switchUnconfirmed }
        }
    }

    /// A cycle that switched but could not move some window says so in
    /// `last_error` ("2 window operations failed"); the switch itself landed.
    nonisolated static func isWindowOperationsError(_ error: String) -> Bool {
        guard let space = error.firstIndex(of: " ") else { return false }
        let count = error[..<space]
        let rest = error[error.index(after: space)...]
        return !count.isEmpty && count.allSatisfy(\.isASCII) && count.allSatisfy(\.isNumber)
            && (rest == "window operation failed" || rest == "window operations failed")
    }

    /// The Mac's own view is good enough for **Ready**.
    func readyForTaps(at now: Duration) -> Bool {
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
                  let name = rowName(for: .init(display: display, label: label)) else { return nil }
            let command: SpacemanTapCommand = switch name {
            case .label: .switchTarget(workspace: label)
            case let .window(window): .switchTargetWindow(workspace: label, window: window.windowID)
            case let .display(id): .switchTargetDisplay(workspace: label, display: id)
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
        case let .agent(id):
            // The agent must still be listed, current and reachable; its tile
            // is switched to with the command a tile tap uses.
            guard !agentRoster.isStale(at: now),
                  let agent = publishedAgents?.agents.first(where: { $0.id == id }), agent.jumps,
                  let (tile, window) = jumpTarget(forAgentKey: agent.key) else { return nil }
            return TapPlan(
                command: .switchTargetWindow(workspace: tile.row.label, window: window.windowID),
                confirmation: .focused(display: tile.row.display, label: tile.row.label, window: window),
                agent: (key: agent.key, pid: window.app.pid)
            )
        }
    }

    /// One observation, numbered as a map read so it can update the live map,
    /// or nil when the deadline comes first.
    func observe(_ observer: any TapObserving, until deadline: Duration) async -> Result<TapObservation, Error>? {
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
    func firstResult<Value: Sendable>(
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
    /// For a **jump**: the agent the source shows once the switch is sent, in the window of this process.
    var agent: (key: String, pid: Int)?

    func isConfirmed(by observation: TapObservation, before: TapLiveView) -> Bool {
        let read = observation.read
        return switch confirmation {
        case let .onScreen(display, label):
            read.map.workspace(display: display, label: label)?.isOnScreen == true
        case let .focused(display, label, window):
            read.map.workspace(display: display, label: label)?.isOnScreen == true
                && read.evidence.focusedWindow == window
        case .anotherWorkspace:
            // Spaceman reports no focus for an empty workspace: going back to one
            // already on screen elsewhere only moves the pointer, which no read shows.
            observation.live.onScreen != before.onScreen
                || observation.live.focused.map { $0 != before.focused } ?? false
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
