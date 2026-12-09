import Foundation
import SpaceTapCore

nonisolated protocol SpacemanHealthSource: Sendable {
    func queryWorkspaceState() async throws -> SpacemanLiveState
    func queryTilingMode() async throws -> SpacemanTilingModeReport
}

nonisolated protocol SpacemanHealthClock: Sendable {
    func now() async -> Duration
    func sleep(until deadline: Duration) async throws
    func ticks(every interval: Duration, firstAfter delay: Duration) async -> AsyncStream<Void>
}

nonisolated struct ContinuousSpacemanHealthClock: SpacemanHealthClock {
    private let origin = ContinuousClock.now

    func now() async -> Duration {
        origin.duration(to: ContinuousClock.now)
    }

    func sleep(until deadline: Duration) async throws {
        try await ContinuousClock().sleep(until: origin.advanced(by: deadline))
    }

    func ticks(every interval: Duration, firstAfter delay: Duration) async -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @concurrent in
                let clock = ContinuousClock()
                var deadline = clock.now.advanced(by: delay)
                while !Task.isCancelled {
                    do {
                        try await clock.sleep(until: deadline)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    continuation.yield()
                    deadline = deadline.advanced(by: interval)
                    if deadline <= clock.now { deadline = clock.now.advanced(by: interval) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}

nonisolated struct SpacemanTilingModeReport: Equatable, Sendable {
    let name: String
    /// What `ctl status` lists under `capabilities`; empty from a Spaceman before the key.
    var capabilities: Set<String> = []
}

enum SpacemanHealthSurface: Hashable, Sendable {
    case menu
    case workspaceMap
    case remote(String)
}

nonisolated enum SpacemanHealthStatus: Equatable, Sendable {
    case checking
    case workspaceUnavailable
    case workspaceStale
    case workspaceCurrent(automaticTiling: Bool)
    case spacemanMode(String)

    var label: String {
        switch self {
        case .checking:
            "Checking Spaceman…"
        case .workspaceUnavailable:
            "Workspace state unavailable"
        case .workspaceStale:
            "Workspace state stale"
        case .workspaceCurrent(automaticTiling: true):
            "Workspace state current"
        case .workspaceCurrent(automaticTiling: false):
            "Workspace state current · tiling mode unknown"
        case let .spacemanMode(name):
            "Spaceman \(name)"
        }
    }
}

@MainActor
final class SpacemanHealthPresentation {
    private let source: any SpacemanHealthSource
    let clock: any SpacemanHealthClock
    private let pollingInterval: Duration
    let workspaceFreshness: Duration
    let modeFreshnessBudget: Duration
    private var firstWorkspaceProbeStartedAt: Duration?
    var workspaceObservedAt: Duration?
    private var initialWorkspaceProbeFailed = false
    private var workspaceEvidenceExpired = false
    var explicitMode: String?
    var automaticTilingObserved = false
    var modeReceivedAt: Duration?
    private var modeReportGeneration = 0
    private var openSurfaces: Set<SpacemanHealthSurface> = []
    private var pollingTask: Task<Void, Never>?
    private var workspaceProbeTask: Task<Void, Never>?
    private var modeProbeTask: Task<Void, Never>?
    private var visibilityGeneration = 0
    private var workspaceDeadlineTask: Task<Void, Never>?
    private var workspaceDeadlineGeneration = 0
    private var modeExpiryTask: Task<Void, Never>?
    private var remoteExpiryTasks: [String: Task<Void, Never>] = [:]
    private var workspaceReplyWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Held requests waiting for something the panel would show differently.
    private var heldReplyWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// The last reply sent to each iPad, health or tap, and when. A held
    /// request is compared with it when it names it as what the panel shows.
    var shownReplies: [String: (reply: RemoteHealthReply, sentAt: Duration)] = [:]
    /// Leaves out a map too large to send, given the reply and, for a tap, its
    /// outcome. The pairing service sets it; it applies again on the wire.
    var replyBound: (RemoteHealthReply, TapOutcome?) -> RemoteHealthReply = { reply, _ in reply }
    /// The same for a move's reply, which leaves as the larger `.moved` response.
    var moveReplyBound: (RemoteHealthReply, MoveOutcome, UUID?) -> RemoteHealthReply = { reply, _, _ in reply }
    let sessionID = UUID()
    private let mapReader: (any LiveMapReading)?
    private var mapReadTask: Task<Void, Never>?
    /// A change arrived during a read: exactly one more read follows it.
    private var mapReadQueued = false
    private let stateWatch: (any SpacemanChangeWatching)?
    private var stateWatchTask: Task<Void, Never>?
    private var mapRevision: UInt64 = 0
    var currentMap: LiveMapUpdate?
    private var currentIconSources: [String: URL] = [:]
    private let iconRenderer: any AppIconRendering
    let mapFreshness: Duration
    var mapReadAt: Duration?
    private var mapWatchStartedAt: Duration?
    private var mapWatchHasResult = false
    let session: any WorkspaceMapSessionSource
    var macLocked = false
    var mapLockGeneration = 0
    /// Lets tests wait for a read to land before asking for the next reply.
    private(set) var finishedMapReads = 0
    /// The windows behind the current map's tiles. They never leave the Mac.
    var currentEvidence = LiveMapEvidence()
    /// Reads are numbered as they start, so a slow read never replaces what a
    /// later one already recorded.
    private var mapReadsStarted = 0
    private var latestRecordedRead = 0
    let tapCommands: (any SpacemanTapCommanding)?
    let tapObserver: (any TapObserving)?
    /// Each device's taps by ID, for the life of this companion session.
    var taps: [String: [UUID: TapRecord]] = [:]
    /// Taps run one at a time, in arrival order.
    var tapQueue: Task<Void, Never>?
    /// What the installed Spaceman says it can do, from its last `ctl status`.
    var spacemanCapabilities: Set<String> = []
    /// Each device's moves by ID, for the life of this companion session.
    var moves: [String: [UUID: MoveRecord]] = [:]
    /// The Undo tokens “Moved” replies handed out, each honoured for 8 seconds.
    var undoGrants: [UUID: UndoGrant] = [:]
    /// The windows behind each map version's tiles, kept 10 seconds after a
    /// newer version replaces it.
    var rememberedWindows: [UInt64: RememberedWindows] = [:]
    /// The last read's map as Spaceman gave it. What the iPad is sent adds
    /// agent marks to it.
    var baseMap: WorkspaceMap?
    let agentSource: (any AgentSource)?
    /// What `spacetap signal` reports, also inside `agentSource`. Asks of
    /// agents no source knows become its agents.
    let signalSource: SignalAgentSource?
    /// What the source reported, and whether it is fresh. Memory only.
    var agentRoster = AgentRoster()
    var agentFollowTask: Task<Void, Never>?
    var agentStaleTask: Task<Void, Never>?
    /// The agent list as it was last versioned.
    var publishedAgents: PublishedAgentList?
    var agentRevision: UInt64 = 0
    /// Says how long ago an agent's state changed.
    let wallClock: @Sendable () -> Date
    private let sessionChanges: (any SessionChangeWatching)?
    let workspaceNames: WorkspaceNames
    let titleReader: (any WindowTitleReading)?
    /// Each window's title as last read, raw. Memory only, never logged.
    var windowTitles: [PhysicalWindowIdentity: String] = [:]
    var titleReadTask: Task<Void, Never>?
    var titleReadQueued = false
    /// Bumped when titles are turned on or off, so a read already in flight
    /// cannot bring back titles the owner just turned off.
    var titleGeneration = 0
    /// The publish a change of the titles setting starts; tests await it.
    var titleSettingPublish: Task<Void, Never>?
    private var sessionWatchTask: Task<Void, Never>?
    /// What the owner turned on for the console, read afresh each time.
    var consoleSettings: () -> ConsoleFeatures = { ConsoleSettings.current }
    /// Each agent's last lines as last read, kept a second for another
    /// request. Memory only, never logged, and dropped when the Mac locks.
    var screenReads: [String: (lines: [String], readAt: Duration)] = [:]
    /// The asks waiting for an answer from the iPad.
    let asks = AgentAskBook()

    private(set) var status: SpacemanHealthStatus = .checking {
        didSet { statusDidChange?(status) }
    }
    var statusDidChange: ((SpacemanHealthStatus) -> Void)?
    /// The last map read could not read Spaceman's saved state, so the iPad's
    /// hidden workspaces show no tile details. The panel's status still reads
    /// **Ready**, since switching works, so the menu says it instead. It
    /// lasts until a read succeeds, the Mac locks or no iPad watches.
    private(set) var mapIncomplete = false {
        didSet { if mapIncomplete != oldValue { statusDidChange?(status) } }
    }

    /// The menu's health line: the status, and the plan's words for partial
    /// availability when tile details could not be read.
    var statusLabel: String {
        mapIncomplete ? "\(status.label) · tile details unavailable" : status.label
    }

    init(
        source: any SpacemanHealthSource,
        clock: any SpacemanHealthClock = ContinuousSpacemanHealthClock(),
        pollingInterval: Duration = .seconds(3),
        workspaceFreshness: Duration = .seconds(6),
        modeFreshnessBudget: Duration = .seconds(6),
        mapFreshness: Duration = .seconds(6),
        mapReader: (any LiveMapReading)? = nil,
        // No default: the real lock state must never leak into a test by accident.
        session: any WorkspaceMapSessionSource,
        iconRenderer: any AppIconRendering = WorkspaceAppIconRenderer(),
        tapCommands: (any SpacemanTapCommanding)? = nil,
        tapObserver: (any TapObserving)? = nil,
        stateWatch: (any SpacemanChangeWatching)? = nil,
        agentSource: (any AgentSource)? = nil,
        signalSource: SignalAgentSource? = nil,
        sessionChanges: (any SessionChangeWatching)? = nil,
        wallClock: @escaping @Sendable () -> Date = { Date() },
        workspaceNames: WorkspaceNames = WorkspaceNames(file: nil),
        titleReader: (any WindowTitleReading)? = nil
    ) {
        self.workspaceNames = workspaceNames
        self.titleReader = titleReader
        self.agentSource = agentSource
        self.signalSource = signalSource
        self.sessionChanges = sessionChanges
        self.wallClock = wallClock
        self.stateWatch = stateWatch
        self.tapCommands = tapCommands
        self.tapObserver = tapObserver
        self.iconRenderer = iconRenderer
        self.mapFreshness = mapFreshness
        self.session = session
        self.source = source
        self.mapReader = mapReader
        self.clock = clock
        self.pollingInterval = pollingInterval
        self.workspaceFreshness = workspaceFreshness
        self.modeFreshnessBudget = modeFreshnessBudget
    }

    deinit {
        pollingTask?.cancel()
        stateWatchTask?.cancel()
        agentFollowTask?.cancel()
        agentStaleTask?.cancel()
        sessionWatchTask?.cancel()
        workspaceDeadlineTask?.cancel()
        modeExpiryTask?.cancel()
        remoteExpiryTasks.values.forEach { $0.cancel() }
    }

    func surfaceOpened(_ surface: SpacemanHealthSurface) {
        let shouldStartPolling = openSurfaces.isEmpty
        openSurfaces.insert(surface)
        probe()
        if shouldStartPolling { startPolling() }
    }

    func surfaceClosed(_ surface: SpacemanHealthSurface) {
        openSurfaces.remove(surface)
        if openSurfaces.isEmpty {
            pollingTask?.cancel()
            pollingTask = nil
            visibilityGeneration += 1
            workspaceProbeTask?.cancel()
            workspaceProbeTask = nil
            modeProbeTask?.cancel()
            modeProbeTask = nil
        }
    }

    func remoteHealthRequested(
        requestID: UInt64,
        observerID: String,
        heldMap: SnapshotVersion? = nil,
        hold: HealthHold? = nil,
        agents: AgentListAsk? = nil
    ) async -> RemoteHealthReply {
        let now = await clock.now()
        // The same lock and console-session check that masks the Mac's map window.
        await checkSession(at: now)
        renewRemoteDemand(observerID, at: now)
        // A request is held only against the reply its panel shows. Without
        // that, or a reply the Mac remembers sending under its ID, it is
        // answered at once like a request from a panel before held requests.
        if let hold, let shown = shownReplies[observerID], shown.reply.requestID == hold.shownReply {
            let reply = await heldReply(
                requestID: requestID, heldMap: heldMap, agents: agents, arrivedAt: now, until: now + hold.wait, shown: shown
            )
            return sent(reply, to: observerID, at: await clock.now())
        }
        if macLocked {
            return sent(remoteReply(requestID: requestID, heldMap: heldMap, agents: agents, at: now), to: observerID, at: now)
        }
        if let observedAt = workspaceObservedAt {
            let age = now - observedAt
            if age >= pollingInterval - .milliseconds(500), age < workspaceFreshness {
                await waitForUpcomingObservation(until: now + .seconds(1))
            }
        }
        // The iPad anchors these durations at request send. Keep that reference
        // even when a scheduled observation completes during this exchange.
        return sent(remoteReply(requestID: requestID, heldMap: heldMap, agents: agents, at: now), to: observerID, at: now)
    }

    /// Holds a reply until it would change what the panel shows from `shown`,
    /// or until `holdEnd`. Its evidence is measured when it is sent, and it
    /// says how long it was held, so the iPad anchors that evidence after the hold.
    private func heldReply(
        requestID: UInt64,
        heldMap: SnapshotVersion?,
        agents: AgentListAsk?,
        arrivedAt: Duration,
        until holdEnd: Duration,
        shown: (reply: RemoteHealthReply, sentAt: Duration)
    ) async -> RemoteHealthReply {
        while true {
            let now = await clock.now()
            // Compared as it would leave the Mac: a map too large to send is
            // not something the iPad can be given, so it wakes nothing.
            let candidate = replyBound(remoteReply(requestID: requestID, heldMap: heldMap, agents: agents, at: now), nil)
            if now >= holdEnd || candidate.changesPanel(from: shown.reply, shownAge: now - shown.sentAt) { break }
            // Fresh evidence coming within a second of running out on either
            // side can change the comparison with nothing else happening.
            let shownChange = shown.reply.nextFactsChange(after: now - shown.sentAt).map { shown.sentAt + $0 }
            let candidateChange = candidate.nextFactsChange(after: .zero).map { now + $0 }
            let nextCheck = [holdEnd, shownChange, candidateChange].compactMap(\.self).min() ?? holdEnd
            await waitForHeldReplyChange(until: nextCheck)
        }
        // A lock during the hold hides the map in this very reply.
        let sentAt = await clock.now()
        await checkSession(at: sentAt)
        let reply = remoteReply(requestID: requestID, heldMap: heldMap, agents: agents, at: sentAt)
        return reply.held(for: sentAt - arrivedAt)
    }

    func checkSession(at now: Duration) async {
        if await session.isAvailable() {
            if macLocked { sessionUnlocked(at: now) }
        } else {
            sessionLocked()
        }
    }

    /// Bounds the reply as the wire will, and records it as what this iPad was
    /// last sent, so its next held request can be compared with it.
    func sent(
        _ reply: RemoteHealthReply, to observerID: String, at sentAt: Duration, outcome: TapOutcome? = nil
    ) -> RemoteHealthReply {
        recorded(replyBound(reply, outcome), to: observerID, at: sentAt)
    }

    /// A move's reply, bounded and recorded as the `.moved` response it leaves in.
    func sent(
        _ reply: RemoteHealthReply, to observerID: String, at sentAt: Duration, move outcome: MoveOutcome, undo: UUID?
    ) -> RemoteHealthReply {
        recorded(moveReplyBound(reply, outcome, undo), to: observerID, at: sentAt)
    }

    private func recorded(_ bounded: RemoteHealthReply, to observerID: String, at sentAt: Duration) -> RemoteHealthReply {
        if hasRemoteWatcher(observerID) { shownReplies[observerID] = (bounded, sentAt) }
        return bounded
    }

    private func waitForHeldReplyChange(until deadline: Duration) async {
        let id = UUID()
        let (events, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        heldReplyWaiters[id] = wake
        let timeout = Task { [clock] in
            try? await clock.sleep(until: deadline)
            wake.finish()
        }
        defer {
            timeout.cancel()
            heldReplyWaiters[id] = nil
        }
        for await _ in events { return }
    }

    /// Something a reply carries may have changed: held requests look again.
    func heldReplyStateChanged() {
        for waiter in heldReplyWaiters.values { waiter.yield() }
    }

    private func waitForUpcomingObservation(until deadline: Duration) async {
        // Independent polling clocks can drift into phase. Include the next scheduled
        // result when it is imminent, but keep answering if Spaceman is blocked.
        let id = UUID()
        let (events, completion) = AsyncStream<Void>.makeStream()
        workspaceReplyWaiters[id] = completion
        let timeout = Task { [clock] in
            try? await clock.sleep(until: deadline)
            completion.finish()
        }
        defer {
            timeout.cancel()
            workspaceReplyWaiters[id] = nil
        }
        for await _ in events {}
    }

    func remoteAccessRevoked(observerID: String) {
        remoteExpiryTasks.removeValue(forKey: observerID)?.cancel()
        remoteWatcherLeft(observerID)
    }

    private func remoteWatcherLeft(_ observerID: String) {
        shownReplies[observerID] = nil
        surfaceClosed(.remote(observerID))
        if !hasRemoteWatcher {
            mapWatchStartedAt = nil
            mapReadQueued = false
            // No reads run without an iPad, so nothing would clear it.
            mapIncomplete = false
            stateWatchTask?.cancel()
            stateWatchTask = nil
            sessionWatchTask?.cancel()
            sessionWatchTask = nil
            // Agents are followed only while an iPad watches, and nobody is left to answer.
            stopFollowingAgents()
            withdrawAllAsks()
            screenReads = [:]
        }
    }

    /// While an iPad watches, a change to Spaceman's state file reads the map
    /// at once. The 3-second check stays beside it as a safety net.
    private func startStateWatch() {
        guard let stateWatch, stateWatchTask == nil else { return }
        let changes = stateWatch.changes()
        stateWatchTask = Task { [weak self] in
            for await _ in changes {
                guard let self, !Task.isCancelled else { return }
                self.startMapRead(sharing: nil)
            }
        }
    }

    /// While an iPad watches, a lock or unlock reaches a held reply as it
    /// happens rather than at the next request or check.
    private func startSessionWatch() {
        guard let sessionChanges, sessionWatchTask == nil else { return }
        let changes = sessionChanges.changes()
        sessionWatchTask = Task { [weak self, clock] in
            for await change in changes {
                guard let self, !Task.isCancelled else { return }
                switch change {
                case .locked: self.sessionLocked()
                case .changed: await self.checkSession(at: await clock.now())
                }
            }
        }
    }

    func renewRemoteDemand(_ observerID: String, at now: Duration) {
        let surface = SpacemanHealthSurface.remote(observerID)
        if !openSurfaces.contains(surface) {
            let shouldStartPolling = openSurfaces.isEmpty
            let firstRemote = remoteExpiryTasks.isEmpty
            if !hasRemoteWatcher {
                // A watch begins: its first map read counts as being read for
                // up to the freshness budget, measured from now.
                mapWatchStartedAt = now
                mapWatchHasResult = false
            }
            openSurfaces.insert(surface)
            startStateWatch()
            startSessionWatch()
            startFollowingAgents()
            if shouldStartPolling { probe() }
            // A new watch reads the map right away rather than waiting for the
            // next scheduled health check to share its live state.
            startMapRead(sharing: nil)
            if firstRemote {
                // Sample between iPad heartbeats so a healthy reply carries enough
                // workspace evidence to last through the next request.
                startPolling(firstAfter: pollingInterval / 2)
            }
        }
        remoteExpiryTasks[observerID]?.cancel()
        remoteExpiryTasks[observerID] = Task { [weak self, clock] in
            do { try await clock.sleep(until: now + .seconds(6)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.remoteDemandExpired(observerID)
        }
    }

    private func remoteDemandExpired(_ observerID: String) {
        remoteExpiryTasks[observerID] = nil
        remoteWatcherLeft(observerID)
    }

    func remoteReply(
        requestID: UInt64, heldMap: SnapshotVersion?, agents ask: AgentListAsk? = nil, at now: Duration
    ) -> RemoteHealthReply {
        let workspace: RemoteHealthReply.WorkspaceEvidence
        if let observedAt = workspaceObservedAt {
            workspace = .observed(remainingMilliseconds: milliseconds(until: observedAt + workspaceFreshness, from: now))
        } else if initialWorkspaceProbeFailed || workspaceEvidenceExpired {
            workspace = .unavailable
        } else {
            workspace = .checking
        }

        let mode: RemoteHealthReply.ModeEvidence
        if let modeReceivedAt {
            let remaining = milliseconds(until: modeReceivedAt + modeFreshnessBudget, from: now)
            if let explicitMode, remaining > 0 {
                mode = .report(name: explicitMode, remainingMilliseconds: remaining)
            } else if automaticTilingObserved, remaining > 0 {
                mode = .automatic(remainingMilliseconds: remaining)
            } else {
                mode = .unknown
            }
        } else {
            mode = .unknown
        }
        let map: RemoteHealthReply.MapEvidence
        var mapUpdate: LiveMapUpdate?
        if macLocked {
            map = .unavailable
        } else if let currentMap, let mapReadAt, now < mapReadAt + mapFreshness {
            map = .verified(
                version: currentMap.version,
                remainingMilliseconds: milliseconds(until: mapReadAt + mapFreshness, from: now)
            )
            // Only a verified map is sent, and only when the iPad lacks it.
            if currentMap.version != heldMap { mapUpdate = currentMap }
        } else if let mapWatchStartedAt, !mapWatchHasResult, now < mapWatchStartedAt + mapFreshness {
            map = .reading
        } else {
            map = .unavailable
        }
        // Only a panel that shows agents is told about them.
        var agents: RemoteHealthReply.AgentEvidence?
        var agentUpdate: AgentListUpdate?
        if let ask, !macLocked, let publishedAgents {
            agents = .verified(
                version: publishedAgents.version,
                remainingMilliseconds: milliseconds(until: now + agentRoster.remaining(at: now), from: now)
            )
            if publishedAgents.version != ask.held { agentUpdate = wireAgents(publishedAgents) }
        }
        return .init(
            requestID: requestID,
            sessionID: sessionID,
            workspace: workspace,
            mode: mode,
            map: map,
            mapUpdate: mapUpdate,
            macLocked: macLocked,
            holdsRequests: true,
            agents: agents,
            agentUpdate: agentUpdate,
            console: agents == nil ? nil : consoleSettings()
        )
    }

    /// A locked Mac forgets its live map, so nothing read before the lock can
    /// be sent after it. Revisions keep counting up within the session.
    func sessionLocked() {
        guard !macLocked else { return }
        macLocked = true
        mapReadQueued = false
        mapLockGeneration += 1
        currentMap = nil
        baseMap = nil
        windowTitles = [:]
        currentEvidence = LiveMapEvidence()
        rememberedWindows = [:]
        currentIconSources = [:]
        mapReadAt = nil
        mapIncomplete = false
        screenReads = [:]
        // A locked Mac sends no asks: the terminal's prompts carry on alone.
        withdrawAllAsks()
        heldReplyStateChanged()
    }

    /// An icon only for a key in the current map, so a paired iPad cannot use
    /// keys to learn what else is installed. Asking does not count as watching.
    func appIconRequested(iconKey: String) async -> Data? {
        guard await session.isAvailable() else {
            sessionLocked()
            return nil
        }
        guard !macLocked, let bundle = currentIconSources[iconKey],
              currentMap?.map.iconKeys.contains(iconKey) == true else { return nil }
        return await iconRenderer.png(forBundleAt: bundle, pixels: AppIconSize.pixels)
    }

    /// Unlocking starts the watch over with an immediate fresh read.
    func sessionUnlocked(at now: Duration) {
        macLocked = false
        heldReplyStateChanged()
        guard hasRemoteWatcher else { return }
        mapWatchStartedAt = now
        mapWatchHasResult = false
        startMapRead(sharing: nil)
    }

    /// Map reads run only while an iPad is watching, never for the Mac menu or
    /// map window, and never two at once: a reason to read that arrives during
    /// a read queues exactly one more, however many arrive. A reply always
    /// answers from the last finished read, so a stalled read cannot hold one up.
    @discardableResult
    private func startMapRead(sharing liveState: SpacemanLiveState?) -> Bool {
        guard let mapReader, hasRemoteWatcher, !macLocked else { return false }
        guard mapReadTask == nil else {
            mapReadQueued = true
            return false
        }
        let lockGeneration = mapLockGeneration
        let ticket = nextMapReadTicket()
        mapReadTask = Task { [weak self, clock, session] in
            // No map read runs while the Mac is locked.
            guard await session.isAvailable() else {
                let skippedAt = await clock.now()
                self?.mapReadFinished(nil, at: skippedAt, ticket: ticket, lockGeneration: lockGeneration, locked: true)
                return
            }
            let result: LiveMapRead?
            do { result = try await mapReader.readMap(sharing: liveState) }
            catch { result = nil }
            let finishedAt = await clock.now()
            let locked = !(await session.isAvailable())
            self?.mapReadFinished(result, at: finishedAt, ticket: ticket, lockGeneration: lockGeneration, locked: locked)
        }
        return true
    }

    var hasRemoteWatcher: Bool {
        openSurfaces.contains { if case .remote = $0 { true } else { false } }
    }

    func hasRemoteWatcher(_ observerID: String) -> Bool {
        openSurfaces.contains(.remote(observerID))
    }

    private func mapReadFinished(
        _ result: LiveMapRead?,
        at finishedAt: Duration,
        ticket: Int,
        lockGeneration: Int,
        locked: Bool
    ) {
        mapReadTask = nil
        finishedMapReads += 1
        if locked { sessionLocked() }
        // A read that overlapped a lock is discarded, whatever it found.
        if !locked, lockGeneration == mapLockGeneration {
            recordMapRead(result, at: finishedAt, ticket: ticket)
        }
        heldReplyStateChanged()
        if mapReadQueued {
            mapReadQueued = false
            startMapRead(sharing: nil)
        }
    }

    func nextMapReadTicket() -> Int {
        mapReadsStarted += 1
        return mapReadsStarted
    }

    func recordMapRead(_ result: LiveMapRead?, at finishedAt: Duration, ticket: Int) {
        mapWatchHasResult = true
        guard let result, ticket > latestRecordedRead else { return }
        latestRecordedRead = ticket
        mapReadAt = finishedAt
        mapIncomplete = result.incomplete
        currentIconSources = result.iconSources
        // A new window behind an unchanged tile is a new version too, so a
        // tap names exactly the windows the iPad was shown.
        let windowsChanged = result.evidence.windows != currentEvidence.windows
        baseMap = result.map
        currentEvidence = result.evidence
        publishMap(at: finishedAt, windowsChanged: windowsChanged)
        readWindowTitles()
        rememberedWindows = rememberedWindows.filter { _, remembered in
            remembered.replacedAt.map { finishedAt < $0 + .seconds(10) } ?? true
        }
        heldReplyStateChanged()
    }

    /// Versions the map the iPad is sent: the last read with its agent marks.
    /// A change in either, or a new window behind a tile, is a new revision.
    func publishMap(at now: Duration, windowsChanged: Bool = false) {
        publishAgents(at: now)
        guard let baseMap else { return }
        let map = decorated(baseMap, at: now)
        guard map != currentMap?.map || windowsChanged || currentMap == nil else { return }
        if let replaced = currentMap?.version.revision {
            rememberedWindows[replaced]?.replacedAt = now
        }
        mapRevision += 1
        currentMap = LiveMapUpdate(version: SnapshotVersion(sessionID: sessionID, revision: mapRevision), map: map)
        rememberedWindows[mapRevision] = RememberedWindows(windows: currentEvidence.windows)
    }

    func milliseconds(until deadline: Duration, from now: Duration) -> Int64 {
        let components = max(.zero, deadline - now).components
        return components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    }

    private func startPolling(firstAfter delay: Duration? = nil) {
        pollingTask?.cancel()
        let clock = clock
        let interval = pollingInterval
        pollingTask = Task { [weak self] in
            let ticks = await clock.ticks(every: interval, firstAfter: delay ?? interval)
            for await _ in ticks {
                guard !Task.isCancelled else { return }
                self?.probe()
            }
        }
    }

    private func probe() {
        let generation = visibilityGeneration
        if workspaceProbeTask == nil {
            workspaceProbeTask = Task { [weak self, source, clock] in
                let startedAt = await clock.now()
                guard self?.visibilityGeneration == generation else { return }
                self?.workspaceProbeStarted(at: startedAt)
                do {
                    let liveState = try await source.queryWorkspaceState()
                    let observedAt = await clock.now()
                    guard let self, self.visibilityGeneration == generation else { return }
                    // The map read shares this live state. A waiting reply goes out
                    // now and answers from the last finished map read, so this read
                    // cannot delay it even if it stalls.
                    self.startMapRead(sharing: liveState)
                    self.workspaceProbeFinished(generation: generation)
                    self.workspaceProbeSucceeded(at: observedAt)
                } catch {
                    guard self?.visibilityGeneration == generation else { return }
                    self?.workspaceProbeFinished(generation: generation)
                    self?.workspaceProbeFailed()
                }
            }
        }
        if modeProbeTask == nil {
            modeProbeTask = Task { [weak self, source, clock] in
                do {
                    let mode = try await source.queryTilingMode()
                    let receivedAt = await clock.now()
                    guard self?.visibilityGeneration == generation else { return }
                    self?.modeProbeFinished(generation: generation)
                    self?.receive(mode, at: receivedAt)
                } catch {
                    self?.modeProbeFinished(generation: generation)
                }
            }
        }
    }

    private func workspaceProbeFinished(generation: Int) {
        guard visibilityGeneration == generation else { return }
        workspaceProbeTask = nil
        for waiter in workspaceReplyWaiters.values { waiter.finish() }
    }

    private func modeProbeFinished(generation: Int) {
        guard visibilityGeneration == generation else { return }
        modeProbeTask = nil
    }

    private func workspaceProbeStarted(at startedAt: Duration) {
        guard firstWorkspaceProbeStartedAt == nil else { return }
        firstWorkspaceProbeStartedAt = startedAt
        scheduleWorkspaceDeadline(from: startedAt)
    }

    private func workspaceProbeSucceeded(at observedAt: Duration) {
        workspaceObservedAt = observedAt
        initialWorkspaceProbeFailed = false
        scheduleWorkspaceDeadline(from: observedAt)
        publishStatus()
    }

    private func workspaceProbeFailed() {
        if workspaceObservedAt == nil {
            initialWorkspaceProbeFailed = true
            publishStatus()
        }
    }

    private func scheduleWorkspaceDeadline(from observedAt: Duration) {
        workspaceEvidenceExpired = false
        workspaceDeadlineGeneration += 1
        let generation = workspaceDeadlineGeneration
        let deadline = observedAt + workspaceFreshness
        workspaceDeadlineTask?.cancel()
        workspaceDeadlineTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.workspaceDeadlineReached(generation: generation)
        }
    }

    private func workspaceDeadlineReached(generation: Int) {
        guard generation == workspaceDeadlineGeneration else { return }
        workspaceEvidenceExpired = true
        publishStatus()
    }

    private func receive(_ report: SpacemanTilingModeReport, at receivedAt: Duration) {
        modeReportGeneration += 1
        let generation = modeReportGeneration
        explicitMode = switch report.name {
        case "paused", "restoring", "restarting", "updating", "quitting", "terminating":
            report.name
        default:
            nil
        }
        automaticTilingObserved = report.name == "automatic"
        modeReceivedAt = receivedAt
        spacemanCapabilitiesChanged(report.capabilities, at: receivedAt)
        publishStatus()

        modeExpiryTask?.cancel()
        let deadline = receivedAt + modeFreshnessBudget
        modeExpiryTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, self.modeReportGeneration == generation else { return }
            self.expireModeReport()
        }
    }

    private func expireModeReport() {
        explicitMode = nil
        automaticTilingObserved = false
        modeReceivedAt = nil
        publishStatus()
    }

    private func publishStatus() {
        // Every change to workspace or mode evidence comes through here.
        defer { heldReplyStateChanged() }
        if let explicitMode {
            status = .spacemanMode(explicitMode)
        } else if workspaceObservedAt != nil {
            if workspaceEvidenceExpired {
                status = .workspaceStale
            } else {
                status = .workspaceCurrent(automaticTiling: automaticTilingObserved)
            }
        } else {
            status = initialWorkspaceProbeFailed || workspaceEvidenceExpired
                ? .workspaceUnavailable
                : .checking
        }
    }
}
