import Foundation

public struct RemoteHealthReply: Codable, Equatable, Sendable {
    public enum WorkspaceEvidence: Codable, Equatable, Sendable {
        case checking
        case unavailable
        case observed(remainingMilliseconds: Int64)
    }

    public enum ModeEvidence: Codable, Equatable, Sendable {
        case unknown
        case automatic(remainingMilliseconds: Int64)
        case report(name: String, remainingMilliseconds: Int64)
    }

    /// The Mac's live map reads, aged like workspace evidence.
    public enum MapEvidence: Codable, Equatable, Sendable {
        /// The first read of this watch has not finished and is under 6 seconds old.
        case reading
        /// No successful read is fresh.
        case unavailable
        /// The last successful read produced `version` and stays fresh this long.
        case verified(version: SnapshotVersion, remainingMilliseconds: Int64)
    }

    /// How fresh the Mac's **agent** list is, aged like the map's evidence.
    public enum AgentEvidence: Codable, Equatable, Sendable {
        /// The list `version` is current for this long. Zero is stale.
        case verified(version: SnapshotVersion, remainingMilliseconds: Int64)
    }

    public let requestID: UInt64
    public let sessionID: UUID
    public let workspace: WorkspaceEvidence
    public let mode: ModeEvidence
    public let map: MapEvidence
    /// The whole live map, present only when the Mac's current version differs
    /// from the one the request said the iPad holds.
    public let mapUpdate: LiveMapUpdate?
    /// The Mac's screen is locked or another user's session is active. A
    /// locked reply never carries a map.
    public let macLocked: Bool
    /// The Mac holds a request that carries a `HealthHold`. False from a Mac
    /// from before held requests, which leaves the iPad on the 3-second poll.
    public let holdsRequests: Bool
    /// How long the Mac held this request before answering. The evidence
    /// durations above are measured when the reply was sent, so the iPad
    /// anchors them this much after it sent the request.
    public let heldMilliseconds: Int64?
    /// Nil when the Mac has no **source** that reported agents, when it is
    /// locked, and from a Mac before agents: the panel shows no console.
    public let agents: AgentEvidence?
    /// The whole agent list, present only when the Mac's current version
    /// differs from the one the request said the iPad holds.
    public let agentUpdate: AgentListUpdate?
    /// What the owner turned on for the console, sent with the agents. Nil
    /// from a Mac before last lines and answers: both off.
    public let console: ConsoleFeatures?

    public init(
        requestID: UInt64,
        sessionID: UUID,
        workspace: WorkspaceEvidence,
        mode: ModeEvidence,
        map: MapEvidence = .reading,
        mapUpdate: LiveMapUpdate? = nil,
        macLocked: Bool = false,
        holdsRequests: Bool = false,
        heldMilliseconds: Int64? = nil,
        agents: AgentEvidence? = nil,
        agentUpdate: AgentListUpdate? = nil,
        console: ConsoleFeatures? = nil
    ) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.workspace = workspace
        self.mode = mode
        self.map = map
        self.mapUpdate = macLocked ? nil : mapUpdate
        self.macLocked = macLocked
        self.holdsRequests = holdsRequests
        self.heldMilliseconds = heldMilliseconds
        // Nothing about agents leaves a locked Mac.
        self.agents = macLocked ? nil : agents
        self.agentUpdate = macLocked || agents == nil ? nil : agentUpdate
        self.console = macLocked || agents == nil ? nil : console
    }

    private enum CodingKeys: String, CodingKey {
        case requestID, sessionID, workspace, mode, map, mapUpdate, macLocked, holdsRequests, heldMilliseconds
        case agents, agentUpdate, console
    }

    /// Every field added with held requests is optional on the wire, so a
    /// reply from an older Mac still reads.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            requestID: try container.decode(UInt64.self, forKey: .requestID),
            sessionID: try container.decode(UUID.self, forKey: .sessionID),
            workspace: try container.decode(WorkspaceEvidence.self, forKey: .workspace),
            mode: try container.decode(ModeEvidence.self, forKey: .mode),
            map: try container.decode(MapEvidence.self, forKey: .map),
            mapUpdate: try container.decodeIfPresent(LiveMapUpdate.self, forKey: .mapUpdate),
            macLocked: try container.decode(Bool.self, forKey: .macLocked),
            holdsRequests: try container.decodeIfPresent(Bool.self, forKey: .holdsRequests) ?? false,
            heldMilliseconds: try container.decodeIfPresent(Int64.self, forKey: .heldMilliseconds),
            agents: try container.decodeIfPresent(AgentEvidence.self, forKey: .agents),
            agentUpdate: try container.decodeIfPresent(AgentListUpdate.self, forKey: .agentUpdate),
            console: try? container.decodeIfPresent(ConsoleFeatures.self, forKey: .console)
        )
    }

    /// The reply without its map, reporting the map unavailable so the iPad
    /// says so rather than waiting for a map that cannot arrive.
    public func withoutMapUpdate() -> Self {
        .init(
            requestID: requestID, sessionID: sessionID, workspace: workspace, mode: mode, map: .unavailable,
            macLocked: macLocked, holdsRequests: holdsRequests, heldMilliseconds: heldMilliseconds,
            agents: agents, agentUpdate: agentUpdate, console: console
        )
    }

    /// The reply without its agent list either, saying nothing about agents,
    /// for a reply that is too large to send even without its map.
    public func withoutAgents() -> Self {
        .init(
            requestID: requestID, sessionID: sessionID, workspace: workspace, mode: mode, map: map,
            mapUpdate: mapUpdate, macLocked: macLocked, holdsRequests: holdsRequests, heldMilliseconds: heldMilliseconds
        )
    }
}

/// The paired iPad's status as the panel shows it: a dot in the status's
/// tone, the Mac's name and the status words.
public struct RemoteStatus: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// **Ready**.
        case ready
        /// Something needs the owner's attention, or taps are held back.
        case attention
        /// A switch failed.
        case failure
        /// Nothing is wrong, and nothing can be done yet.
        case inactive
    }

    /// Nil for a status that is not about a Mac.
    public let macName: String?
    public let words: String
    public let tone: Tone
    /// The whole status in one string, as VoiceOver reads it and as the panel
    /// always showed it: “MacBook · Ready”.
    public let label: String

    public init(macName: String?, words: String, tone: Tone, label: String? = nil) {
        self.macName = macName
        self.words = words
        self.tone = tone
        self.label = label ?? macName.map { "\($0) · \(words)" } ?? words
    }
}

/// What the paired iPad panel shows below its status.
public enum LiveMapPresentation: Equatable, Sendable {
    case hidden
    /// Verified: the whole panel can be trusted.
    case shown(WorkspaceMap)
    /// Kept in view for context while its accuracy is in doubt.
    case dimmed(WorkspaceMap)
}

/// What the panel shows of the Mac's **agents**.
public enum AgentConsoleState: Equatable, Sendable {
    /// No source, no agents, or a locked Mac: no console at all.
    case absent
    /// The list, with the moment its ages were measured on this iPad's
    /// clock. Stale when the Mac stopped hearing from its source, or this
    /// iPad stopped hearing from the Mac.
    case listed(agents: [Agent], measuredAt: Duration, stale: Bool)
}

/// Decides, from authenticated replies and local monotonic time, the paired
/// iPad's status label and whether its live map is shown, dimmed or hidden.
public struct RemoteHealthState: Sendable {
    private let macName: String
    private var currentSessionID: UUID?
    private var retiredSessionIDs: Set<UUID> = []
    private var latestRequestID: UInt64?
    private var connectionAttemptedAt: Duration?
    private var replyReceivedAt: Duration?
    private var explicitlyDisconnected = false
    private var workspace: TimedWorkspace = .checking
    private var mode: TimedMode = .unknown
    private var mapEvidence: TimedMap = .reading
    private var macLocked = false
    private let linkFreshness: Duration
    public private(set) var heldMap: LiveMapUpdate?
    private var agentEvidence: TimedAgents = .none
    /// The agent list the panel holds, from the companion's current session.
    public private(set) var heldAgents: AgentListUpdate?
    /// When the held list's ages were measured, on this iPad's clock.
    private var agentsMeasuredAt: Duration = .zero
    /// What the owner turned on for the console, as the last reply said.
    private var console: ConsoleFeatures = .off
    /// The request ID of the last reply taken in, which is what the panel
    /// shows. A held request names it so the Mac knows what to compare with.
    public private(set) var shownReplyID: UInt64?
    /// The target of the **tap** waiting for its answer, if any.
    public private(set) var pendingTap: TapTarget?
    /// The **move** waiting for its answer, if any. It holds taps back like a tap.
    public private(set) var pendingMove: PendingMove?
    /// “Moved Safari to 4” with Undo, after a move the Mac saw land.
    private var moved: MovedNotice?
    private var outcome: (status: RemoteStatus, until: Duration)?
    /// How long an outcome label replaces **Ready**. Provisional.
    public static let outcomeLabelDuration: Duration = .seconds(5)

    /// `heldMap` carries the live map across a panel reopen within one launch.
    /// It stays dimmed until a fresh reply verifies or replaces it.
    public init(macName: String, linkFreshness: Duration = .seconds(6), heldMap: LiveMapUpdate? = nil) {
        self.macName = macName
        self.linkFreshness = linkFreshness
        self.heldMap = heldMap
    }

    /// The version to name in the next health request.
    public var heldMapVersion: SnapshotVersion? { heldMap?.version }

    /// What the next request says about the agent list: this panel shows
    /// agents, and holds this version.
    public var agentAsk: AgentListAsk { AgentListAsk(held: heldAgents?.version) }

    /// `isTapReply`: the reply answers a tap. The Mac builds it only after
    /// watching for the tap's result, so it is no older than a health reply to
    /// a request sent while the tap was out, whatever their request IDs.
    public mutating func received(
        _ reply: RemoteHealthReply,
        requestStartedAt: Duration? = nil,
        isTapReply: Bool = false,
        at now: Duration
    ) {
        if let currentSessionID, currentSessionID != reply.sessionID {
            guard !retiredSessionIDs.contains(reply.sessionID) else { return }
            retiredSessionIDs.insert(currentSessionID)
            self.currentSessionID = reply.sessionID
            latestRequestID = nil
            workspace = .checking
            mode = .unknown
            mapEvidence = .reading
            agentEvidence = .none
            heldAgents = nil
            console = .off
        } else if currentSessionID == nil {
            currentSessionID = reply.sessionID
        }
        guard isTapReply || latestRequestID.map({ reply.requestID > $0 }) ?? true else { return }
        explicitlyDisconnected = false
        if connectionAttemptedAt == nil { connectionAttemptedAt = now }
        latestRequestID = max(latestRequestID ?? 0, reply.requestID)
        shownReplyID = reply.requestID
        replyReceivedAt = now
        // A held reply's durations start when the Mac sent it, which is at
        // least the hold after the request left the iPad.
        let held = Duration.milliseconds(max(0, reply.heldMilliseconds ?? 0))
        let evidenceAnchor = requestStartedAt.map { min($0 + held, now) } ?? now
        func expiry(_ milliseconds: Int64) -> Duration { evidenceAnchor + .milliseconds(max(0, milliseconds)) }
        workspace = switch reply.workspace {
        case .checking: .checking
        case .unavailable: .unavailable
        case let .observed(milliseconds): .observed(expiresAt: expiry(milliseconds))
        }
        mode = switch reply.mode {
        case .unknown: .unknown
        case let .automatic(milliseconds): .automatic(expiresAt: expiry(milliseconds))
        case let .report(name, milliseconds): .report(name: name, expiresAt: expiry(milliseconds))
        }
        mapEvidence = switch reply.map {
        case .reading: .reading
        case .unavailable: .unavailable
        case let .verified(version, milliseconds): .verified(version: version, expiresAt: expiry(milliseconds))
        }
        macLocked = reply.macLocked
        if macLocked {
            // Forget the map so that only an unlocked reply delivering a map
            // can show one again; a cached map never reappears first.
            heldMap = nil
        } else if let update = reply.mapUpdate, update.version.sessionID == reply.sessionID {
            heldMap = update
        }
        console = reply.console ?? .off
        switch reply.agents {
        case nil:
            // No source, a locked Mac, or a Mac before agents: no console.
            agentEvidence = .none
            heldAgents = nil
        case let .verified(version, milliseconds)?:
            agentEvidence = .verified(version: version, expiresAt: expiry(milliseconds))
            if let update = reply.agentUpdate, update.version.sessionID == reply.sessionID {
                heldAgents = update
                // The Mac measured the ages as the reply left it.
                agentsMeasuredAt = evidenceAnchor
            }
        }
    }

    /// The console: absent without agents, listed otherwise, and stale once
    /// the list is no longer known to be current.
    public func agents(at now: Duration) -> AgentConsoleState {
        guard let heldAgents, !heldAgents.agents.isEmpty, !macLocked else { return .absent }
        return .listed(agents: heldAgents.agents, measuredAt: agentsMeasuredAt, stale: !agentsAreFresh(at: now))
    }

    /// What the console may show besides its list: nothing without agents.
    public func consoleFeatures(at now: Duration) -> ConsoleFeatures {
        guard case .listed = agents(at: now) else { return .off }
        return console
    }

    /// The status is **Ready**, whatever outcome label shows over it.
    public func isReady(at now: Duration) -> Bool {
        healthStatus(at: now).tone == .ready
    }

    private func agentsAreFresh(at now: Duration) -> Bool {
        guard linkStatus(at: now) == nil, case let .verified(version, expiresAt) = agentEvidence, now < expiresAt,
              heldAgents?.version == version else { return false }
        return true
    }

    public mutating func connectionStarted(at now: Duration) {
        explicitlyDisconnected = false
        connectionAttemptedAt = now
    }

    public mutating func connectionFailed() {
        explicitlyDisconnected = true
    }

    /// A tap starts. Every target waits until it ends.
    public mutating func tapBegan(_ target: TapTarget) {
        pendingTap = target
        outcome = nil
    }

    /// The tap's answer arrived, or the iPad stopped waiting for one. An
    /// outcome other than confirmed replaces **Ready** for 5 seconds or until
    /// the next tap begins.
    public mutating func tapEnded(_ outcome: TapOutcome, at now: Duration) {
        pendingTap = nil
        let status: RemoteStatus? = switch outcome {
        case .switchUnconfirmed: status("Switch unconfirmed", .attention)
        case .switchFailed: status("Switch failed", .failure)
        case .targetChanged: status("Target changed", .attention)
        // A locked or not-Ready Mac says so through its evidence.
        case .confirmed, .notReady: nil
        }
        self.outcome = status.map { ($0, now + Self.outcomeLabelDuration) }
    }

    /// An answer to an ask ended. One that found its ask gone says
    /// “Already answered” in place of **Ready** for 5 seconds.
    public mutating func answerEnded(_ outcome: AskAnswerOutcome, at now: Duration) {
        guard outcome == .alreadyAnswered else { return }
        self.outcome = (status("Already answered", .attention), now + Self.outcomeLabelDuration)
    }

    /// The outcome label in place of **Ready** right now, if any.
    public func outcomeLabel(at now: Duration) -> String? {
        outcomeStatus(at: now)?.label
    }

    private func outcomeStatus(at now: Duration) -> RemoteStatus? {
        guard let outcome, now < outcome.until, healthStatus(at: now).tone == .ready else { return nil }
        return outcome.status
    }

    /// The panel left the foreground with a tap pending: it ends without a label.
    public mutating func tapDropped() {
        pendingTap = nil
    }

    // The move state's own storage; `MoveStatus.swift` holds its rules.
    mutating func setPendingMove(_ move: PendingMove?) { pendingMove = move }
    mutating func setMoved(_ notice: MovedNotice?) { moved = notice }
    var currentMoved: MovedNotice? { moved }
    mutating func clearOutcome() { outcome = nil }
    mutating func showOutcome(_ words: String, _ tone: RemoteStatus.Tone, at now: Duration) {
        outcome = (status(words, tone), now + Self.outcomeLabelDuration)
    }

    /// Taps work only at **Ready** and one at a time.
    public func tapsEnabled(at now: Duration) -> Bool {
        pendingTap == nil && pendingMove == nil && healthStatus(at: now).tone == .ready
    }

    public func label(at now: Duration) -> String {
        status(at: now).label
    }

    /// The status the panel shows: the Mac's name, the words and their tone.
    /// Its label is what VoiceOver reads.
    public func status(at now: Duration) -> RemoteStatus {
        // Every status other than Ready shows as itself.
        outcomeStatus(at: now) ?? healthStatus(at: now)
    }

    private func status(_ words: String, _ tone: RemoteStatus.Tone) -> RemoteStatus {
        RemoteStatus(macName: macName, words: words, tone: tone)
    }

    private func healthStatus(at now: Duration) -> RemoteStatus {
        if let link = linkStatus(at: now) { return link }
        if macLocked { return status("Mac locked", .inactive) }
        if case let .report(name, expiresAt) = mode, now < expiresAt {
            return status("Spaceman \(name)", .attention)
        }
        switch workspace {
        case .checking:
            return status("Checking Spaceman…", .inactive)
        case .unavailable:
            return status("Workspace state unavailable", .attention)
        case let .observed(expiresAt) where now >= expiresAt:
            return status("Mac connected · workspace state stale", .attention)
        case .observed:
            break
        }
        if mapReadFailed(at: now) { return status("Workspace map unavailable", .attention) }
        guard case let .automatic(modeExpiresAt) = mode, now < modeExpiresAt else {
            return status("Workspace state current · tiling mode unknown", .attention)
        }
        // While the first map read of a watch is in flight the health label stays.
        return holdsVerifiedMap(at: now) ? status("Ready", .ready) : status("Workspace state current", .inactive)
    }

    public func map(at now: Duration) -> LiveMapPresentation {
        guard let heldMap, !macLocked else { return .hidden }
        // A pause, a named transition or an unknown tiling mode leaves a
        // verified map undimmed; only doubt about its accuracy dims it.
        let trusted = linkStatus(at: now) == nil && workspaceIsCurrent(at: now) && holdsVerifiedMap(at: now)
        // Marks come from agent data; once it is stale they leave the tiles.
        let map = heldMap.map.hasAgentMarks && !agentsAreFresh(at: now) ? heldMap.map.withoutAgentMarks : heldMap.map
        return trusted ? .shown(map) : .dimmed(map)
    }

    public func nextDeadline(after now: Duration) -> Duration? {
        if explicitlyDisconnected { return nil }
        var candidates: [Duration] = []
        if latestRequestID == nil, let connectionAttemptedAt { candidates.append(connectionAttemptedAt + linkFreshness) }
        if let replyReceivedAt { candidates.append(replyReceivedAt + linkFreshness) }
        if case let .observed(expiresAt) = workspace { candidates.append(expiresAt) }
        switch mode {
        case let .automatic(expiresAt): candidates.append(expiresAt)
        case let .report(_, expiresAt): candidates.append(expiresAt)
        case .unknown: break
        }
        if case let .verified(_, expiresAt) = mapEvidence { candidates.append(expiresAt) }
        if case let .verified(_, expiresAt) = agentEvidence { candidates.append(expiresAt) }
        if let outcome { candidates.append(outcome.until) }
        if let moved { candidates.append(moved.until) }
        return candidates.filter { $0 > now }.min()
    }

    private func linkStatus(at now: Duration) -> RemoteStatus? {
        let connecting = RemoteStatus(macName: macName, words: "Connecting…", tone: .inactive, label: "Connecting to \(macName)…")
        let silent = status("Mac not responding", .attention)
        if explicitlyDisconnected { return silent }
        guard let replyReceivedAt, now < replyReceivedAt + linkFreshness else {
            if latestRequestID == nil, let connectionAttemptedAt, now < connectionAttemptedAt + linkFreshness {
                return connecting
            }
            return connectionAttemptedAt == nil ? connecting : silent
        }
        return nil
    }

    private func workspaceIsCurrent(at now: Duration) -> Bool {
        if case let .observed(expiresAt) = workspace { return now < expiresAt }
        return false
    }

    private func mapReadFailed(at now: Duration) -> Bool {
        switch mapEvidence {
        case .reading: false
        case .unavailable: true
        case let .verified(_, expiresAt): now >= expiresAt
        }
    }

    /// The iPad holds the version the Mac last read successfully, from the
    /// companion's current session, and that read is still fresh.
    private func holdsVerifiedMap(at now: Duration) -> Bool {
        guard case let .verified(version, expiresAt) = mapEvidence, now < expiresAt,
              let heldMap, heldMap.version == version, version.sessionID == currentSessionID else { return false }
        return true
    }

    private enum TimedWorkspace: Sendable {
        case checking
        case unavailable
        case observed(expiresAt: Duration)
    }

    private enum TimedMode: Sendable {
        case unknown
        case automatic(expiresAt: Duration)
        case report(name: String, expiresAt: Duration)
    }

    private enum TimedAgents: Sendable {
        case none
        case verified(version: SnapshotVersion, expiresAt: Duration)
    }

    private enum TimedMap: Sendable {
        case reading
        case unavailable
        case verified(version: SnapshotVersion, expiresAt: Duration)
    }
}
