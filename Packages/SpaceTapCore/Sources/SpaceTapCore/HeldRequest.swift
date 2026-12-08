import Foundation

/// Lets the Mac hold a health request until its reply would change what the
/// panel shows, or until the wait ends. A Mac from before held requests
/// ignores it and answers at once.
public struct HealthHold: Codable, Equatable, Sendable {
    /// The longest a Mac holds a request.
    public static let longest: Duration = .seconds(2)
    /// Evidence with less than this left counts as already old when the Mac
    /// compares replies, so a fresher reply reaches the iPad before its own
    /// copy runs out, whatever the network adds.
    public static let lookahead: Duration = .seconds(1)
    /// How soon the iPad asks again after a reply from a Mac that holds.
    public static let followUp: Duration = .milliseconds(100)

    let waitMilliseconds: Int64
    /// The request ID of the last reply the panel took in, which is what it
    /// shows now. The Mac holds only against a reply it remembers sending
    /// under that ID, and answers at once otherwise.
    public let shownReply: UInt64?

    public init(wait: Duration = HealthHold.longest, shownReply: UInt64?) {
        let components = wait.components
        waitMilliseconds = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
        self.shownReply = shownReply
    }

    /// The wait asked for, never more than `longest` and never negative.
    public var wait: Duration {
        min(Self.longest, .milliseconds(max(0, waitMilliseconds)))
    }
}

extension RemoteHealthReply {
    /// Everything about a reply that changes what the panel shows: the kinds
    /// of evidence, whether each is still fresh, the map's version and the
    /// lock. How much time is left on fresh evidence is not part of it.
    public struct PanelFacts: Equatable, Sendable {
        public enum Workspace: Equatable, Sendable { case checking, unavailable, fresh, stale }
        /// Expired automatic tiling and an expired report both read as unknown.
        public enum Mode: Equatable, Sendable { case unknown, automatic, report(String) }
        /// An expired verified read is as good as a failed one.
        public enum Map: Equatable, Sendable { case reading, unavailable, verified(SnapshotVersion) }

        public let workspace: Workspace
        public let mode: Mode
        public let map: Map
        public let macLocked: Bool
        /// No source, a fresh list of a version, or a stale list.
        public enum Agents: Equatable, Sendable { case none, fresh(SnapshotVersion), stale }
        public let agents: Agents
        public let console: ConsoleFeatures?
    }

    /// What the panel shows from this reply `age` after the Mac sent it,
    /// counting evidence as old `lookahead` before it runs out.
    public func panelFacts(age: Duration, lookahead: Duration = HealthHold.lookahead) -> PanelFacts {
        func fresh(_ milliseconds: Int64) -> Bool { age + lookahead < .milliseconds(milliseconds) }
        let workspace: PanelFacts.Workspace = switch self.workspace {
        case .checking: .checking
        case .unavailable: .unavailable
        case let .observed(remaining): fresh(remaining) ? .fresh : .stale
        }
        let mode: PanelFacts.Mode = switch self.mode {
        case .unknown: .unknown
        case let .automatic(remaining): fresh(remaining) ? .automatic : .unknown
        case let .report(name, remaining): fresh(remaining) ? .report(name) : .unknown
        }
        let map: PanelFacts.Map = switch self.map {
        case .reading: .reading
        case .unavailable: .unavailable
        case let .verified(version, remaining): fresh(remaining) ? .verified(version) : .unavailable
        }
        let agents: PanelFacts.Agents = switch self.agents {
        case nil: .none
        case let .verified(version, remaining)?: fresh(remaining) ? .fresh(version) : .stale
        }
        return PanelFacts(workspace: workspace, mode: mode, map: map, macLocked: macLocked, agents: agents, console: console)
    }

    /// Whether a held request must be answered with this reply, built just
    /// now, because the panel would show something other than it shows from
    /// `shown`, sent `shownAge` ago. A map the iPad lacks always counts.
    /// Evidence that only grew older never does.
    public func changesPanel(from shown: RemoteHealthReply, shownAge: Duration) -> Bool {
        mapUpdate != nil || agentUpdate != nil || panelFacts(age: .zero) != shown.panelFacts(age: shownAge)
    }

    /// The same reply, saying the Mac held it this long before sending it.
    public func held(for duration: Duration) -> Self {
        let components = max(.zero, duration).components
        return .init(
            requestID: requestID, sessionID: sessionID, workspace: workspace, mode: mode, map: map,
            mapUpdate: mapUpdate, macLocked: macLocked, holdsRequests: holdsRequests,
            heldMilliseconds: components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000,
            agents: agents, agentUpdate: agentUpdate, console: console
        )
    }

    /// The age after `age` at which `panelFacts` next changes on its own, as
    /// fresh evidence comes within `lookahead` of running out.
    public func nextFactsChange(after age: Duration, lookahead: Duration = HealthHold.lookahead) -> Duration? {
        var remaining: [Int64] = []
        if case let .observed(milliseconds) = workspace { remaining.append(milliseconds) }
        switch mode {
        case let .automatic(milliseconds), let .report(_, milliseconds): remaining.append(milliseconds)
        case .unknown: break
        }
        if case let .verified(_, milliseconds) = map { remaining.append(milliseconds) }
        if case let .verified(_, milliseconds)? = agents { remaining.append(milliseconds) }
        return remaining.map { Duration.milliseconds($0) - lookahead }.filter { $0 > age }.min()
    }
}
