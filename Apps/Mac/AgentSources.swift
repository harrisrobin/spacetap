import CryptoKit
import Foundation
import SpaceTapCore

/// One **agent** as its **source** knows it. The key names it inside the
/// source and never leaves the Mac; the roster gives it an opaque identity.
nonisolated struct SourceAgent: Equatable, Sendable {
    let key: String
    let group: String
    let name: String
    let state: Agent.State?
    let waitingFor: Agent.WaitingFor?
    let message: String?
    /// When the agent's state last changed, by the source's clock.
    let stateChangedAt: Date
    /// The processes whose windows show this agent, when they are its own
    /// rather than the report's.
    var processIDs: Set<Int>? = nil
    /// The terminal pane the agent runs in, for a source that has panes. A
    /// hook started in that pane names it, so its **ask** finds this agent.
    var pane: String? = nil
}

/// Everything a source knows right now. Nothing here is logged or written down.
nonisolated struct AgentSourceReport: Equatable, Sendable {
    /// In the source's own order: sessions, then tabs, then panes.
    var agents: [SourceAgent] = []
    /// The processes whose windows show these agents.
    var processIDs: Set<Int> = []
    /// The window titles the source can place exactly, with the agents each
    /// shows. A title missing here shows no agent the source can name.
    var windowTitles: [String: Set<String>] = [:]

    /// The agents a window with this title shows, or nil when the source
    /// cannot place the title.
    func agentKeys(shownByWindowTitled title: String) -> Set<String>? {
        windowTitles[title]
    }
}

/// What a source says as it follows its agents.
nonisolated enum AgentSourceEvent: Equatable, Sendable {
    /// The whole picture, current as of now.
    case report(AgentSourceReport)
    /// The source stopped hearing its agents. The last report ages from here.
    case lost
}

/// The one seam between the companion and whatever reports **agents**.
/// Nothing above it knows which source answered.
nonisolated protocol AgentSource: Sendable {
    /// Follows the agents until the stream is dropped. A source that cannot
    /// run at all, such as one whose terminal is not installed, finishes
    /// without saying anything.
    func follow() -> AsyncStream<AgentSourceEvent>
    /// Brings the agent to the front inside the window of process `pid`.
    /// Throws when the source could not.
    func show(agentKey: String, inProcess pid: Int) async throws
    /// The text on the agent's screen now, oldest line first. Throws when
    /// the source cannot read it.
    func screenText(agentKey: String) async throws -> String
}

nonisolated enum AgentSourceError: Error, Equatable {
    /// The source has no way to do that for this agent.
    case unsupported
}

extension AgentSource {
    func screenText(agentKey: String) async throws -> String { throw AgentSourceError.unsupported }
}

/// Turns a source's reports into the agent list: opaque identities, rows in
/// the order agents first appeared, and whether the data is still fresh.
nonisolated struct AgentRoster: Sendable {
    /// Agent data older than this is stale.
    static let freshness: Duration = .seconds(6)
    /// A source unheard this long, its restarts all failing, is taken to be
    /// gone: its agents are forgotten and the console leaves the panel.
    static let absence: Duration = .seconds(30)

    private(set) var report: AgentSourceReport?
    /// While the source follows its agents, what it said last is current.
    private(set) var isLive = false
    /// When the source last heard its agents: its last report while live,
    /// or the moment it lost them.
    private(set) var heardAt: Duration?
    private var order: [String] = []
    private let salt: String

    init(salt: String = DisplayIdentity.processSalt) {
        self.salt = salt
    }

    mutating func received(_ event: AgentSourceEvent, at now: Duration) {
        switch event {
        case let .report(report):
            self.report = report
            isLive = true
            heardAt = now
            for agent in report.agents where !order.contains(agent.key) { order.append(agent.key) }
            // Keys that left are forgotten, so the order cannot grow without bound.
            let present = Set(report.agents.map(\.key))
            order.removeAll { !present.contains($0) }
        case .lost:
            if isLive { heardAt = now }
            isLive = false
        }
    }

    /// The source went away entirely: no agents, no console.
    mutating func forget() {
        report = nil
        isLive = false
        heardAt = nil
        order = []
    }

    /// Whether the data is older than six seconds at `now`.
    func isStale(at now: Duration) -> Bool {
        guard let heardAt else { return true }
        return !isLive && now >= heardAt + Self.freshness
    }

    /// How long the data stays fresh from `now`; zero once it is stale.
    func remaining(at now: Duration) -> Duration {
        guard let heardAt else { return .zero }
        if isLive { return Self.freshness }
        return max(.zero, heardAt + Self.freshness - now)
    }

    /// When the data goes stale, if it is not live.
    var staleAt: Duration? {
        guard !isLive, let heardAt else { return nil }
        return heardAt + Self.freshness
    }

    /// When the source counts as gone, if it is not live.
    var goneAt: Duration? {
        guard !isLive, let heardAt else { return nil }
        return heardAt + Self.absence
    }

    /// The agents in the order they first appeared, so rows never reorder.
    var agents: [SourceAgent] {
        guard let report else { return [] }
        let byKey = Dictionary(report.agents.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byKey[$0] }
    }

    /// The identity an agent has on the wire: it tells agents apart and
    /// reveals nothing about the source.
    func opaqueID(for key: String) -> String {
        let digest = Data(SHA256.hash(data: Data("\(salt)\nagent\n\(key)".utf8)).prefix(12))
        return "agent-" + digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func key(forOpaqueID id: String) -> String? {
        report?.agents.first { opaqueID(for: $0.key) == id }?.key
    }
}
