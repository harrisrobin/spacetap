import CoreGraphics

/// What the panel's agent console shows: a row per **agent** in the Mac's
/// order, a summary, and the words of the one bar it folds into.
public struct AgentConsole: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let id: String
        public let group: String
        public let name: String
        public let state: Agent.State?
        public let message: String?
        /// The state in words, as the row draws it: so colour is never the only signal.
        public let stateWord: String?
        /// “now”, “4m”, “2h”, “3d”.
        public let age: String
        /// What VoiceOver reads: “api, auth. Waiting. Wants to run a command. 1 minute ago”.
        public let spoken: String
        /// Whether the agent has a tile a **jump** can reach.
        public let jumps: Bool
        /// Its permission request, when there is one.
        public var ask: AgentAsk? = nil
    }

    /// One piece of the summary, in its state's colour; no state is tertiary text.
    public struct SummaryPart: Equatable, Sendable {
        public let text: String
        public let state: Agent.State?
    }

    public static let title = "Agents"
    public static let notUpdating = "Not updating"
    /// Rows a column shows before the console scrolls.
    public static let rowsPerColumn = 5

    public let rows: [Row]
    /// The Mac stopped hearing from its source, or this panel from the Mac.
    public let isStale: Bool

    /// `elapsedSeconds` is how long ago, on this iPad, the Mac measured the ages.
    public init(agents: [Agent], elapsedSeconds: Int64, isStale: Bool) {
        self.isStale = isStale
        rows = agents.map { agent in
            let age = agent.stateAgeSeconds + max(0, elapsedSeconds)
            let state: String? = switch agent.state {
            case .working: "Working"
            case .waiting: "Waiting"
            case .failed: "Failed"
            case .done: "Done"
            case nil: nil
            }
            let spoken = ["\(agent.group), \(agent.name)", state, agent.message, AgentAge.spoken(age)]
                .compactMap { $0 }.joined(separator: ". ")
            return Row(
                id: agent.id, group: agent.group, name: agent.name, state: agent.state, message: agent.message,
                stateWord: state, age: AgentAge.short(age), spoken: spoken, jumps: agent.jumps, ask: agent.ask
            )
        }
    }

    /// The counts that are not zero, waiting, then failed, then done; else the
    /// number of agents. “Not updating” while stale.
    public var summary: [SummaryPart] {
        if isStale { return [SummaryPart(text: Self.notUpdating, state: .waiting)] }
        let parts = [Agent.State.waiting, .failed, .done].compactMap { state -> SummaryPart? in
            let count = rows.count { $0.state == state }
            return count == 0 ? nil : SummaryPart(text: "\(count) \(state.rawValue)", state: state)
        }
        return parts.isEmpty ? [SummaryPart(text: agentCount, state: nil)] : parts
    }

    /// The summary as one line, as VoiceOver reads it.
    public var spokenSummary: String { summary.map(\.text).joined(separator: ", ") }

    /// What a row's message line says: the state's word ahead of the message
    /// for waiting, failed and done (“Waiting · Wants to run a command”), the
    /// message alone while working, the state's word when there is no message.
    public static func line(for row: Row) -> String? {
        switch row.state {
        case .waiting, .failed, .done:
            return [row.stateWord, row.message].compactMap { $0 }.joined(separator: " · ")
        case .working, nil:
            return row.message ?? row.stateWord
        }
    }

    /// The row the detail pane follows until the owner picks one: the first
    /// with an ask, else waiting, else failed, else done, else the first row.
    public var mostUrgentRowID: String? {
        if let row = rows.first(where: { $0.ask != nil }) { return row.id }
        for state in [Agent.State.waiting, .failed, .done] {
            if let row = rows.first(where: { $0.state == state }) { return row.id }
        }
        return rows.first?.id
    }

    /// “5 agents”.
    public var agentCount: String { "\(rows.count) \(rows.count == 1 ? "agent" : "agents")" }

    /// The bar's lead: the most urgent state's count in its colour, or nil
    /// when nobody waits, failed or is done. “Not updating” while stale.
    public var barLead: SummaryPart? {
        if isStale { return SummaryPart(text: Self.notUpdating, state: .waiting) }
        return summary.first { $0.state != nil }
    }

    /// Rows fill the first column, then the second: each holds half the
    /// agents, rounded up.
    public var firstColumnCount: Int { (rows.count + 1) / 2 }

    /// How many rows tall the card is: half the agents, rounded up, at most 5.
    public var visibleRowsPerColumn: Int { min(Self.rowsPerColumn, firstColumnCount) }

    /// Where the console goes at a panel width: a card under the map at 900
    /// points and wider, otherwise, and at accessibility text sizes, one bar.
    public static func isCard(width: CGFloat, accessibilityText: Bool) -> Bool {
        width >= 900 && !accessibilityText
    }
}

/// The console's measurements from the panel design.
public enum AgentConsoleMetrics {
    public static let headerHeight: CGFloat = 44
    public static let rowHeight: CGFloat = 46
    public static let rowGap: CGFloat = 2
    public static let columnGap: CGFloat = 8
    /// At the card's sides and bottom.
    public static let cardPadding: CGFloat = 6
    public static let cardBottom: CGFloat = 16
    public static let barHeight: CGFloat = 52
    public static let barBottom: CGFloat = 12
    /// Between the map's end and the console.
    public static let mapGap: CGFloat = 12
    /// The wide console with a detail pane: its height, the list pane's
    /// width, and the gap between the panes.
    public static let detailHeight: CGFloat = 292
    public static let listPaneWidth: CGFloat = 400
    public static let paneGap: CGFloat = 12

    /// The card's height for this many rows a column.
    public static func cardHeight(rows: Int) -> CGFloat {
        headerHeight + CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowGap + cardPadding
    }
}
