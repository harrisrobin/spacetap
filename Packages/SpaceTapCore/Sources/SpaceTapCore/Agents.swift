import Foundation

/// An **agent** as it leaves the Mac: what its **source** reported, with an
/// opaque identity. It never carries a process, a window, a session or a path.
public struct Agent: Codable, Equatable, Sendable {
    /// The **agent state**. An agent that reports nothing has none.
    public enum State: String, Codable, Sendable {
        case working, waiting, failed, done
    }

    /// What a waiting agent needs from its owner.
    public enum WaitingFor: String, Codable, Sendable {
        case permission, question, login
    }

    /// The longest message the Mac sends, in characters.
    public static let messageLimit = 120

    /// Opaque, and the same for as long as the agent lasts.
    public let id: String
    public let group: String
    public let name: String
    public let state: State?
    public let waitingFor: WaitingFor?
    /// One line, at most `messageLimit` characters.
    public let message: String?
    /// Whole seconds since the state changed, measured when the list left the Mac.
    public let stateAgeSeconds: Int64
    /// The Mac can **jump** to it: the window it lives in has a tile that takes taps.
    public let jumps: Bool
    /// Its permission request, when the owner turned answers on and a hook asked.
    public let ask: AgentAsk?

    public init(
        id: String,
        group: String,
        name: String,
        state: State?,
        waitingFor: WaitingFor? = nil,
        message: String?,
        stateAgeSeconds: Int64,
        jumps: Bool,
        ask: AgentAsk? = nil
    ) {
        self.id = id
        self.group = group
        self.name = name
        self.state = state
        self.waitingFor = state == .waiting ? waitingFor : nil
        self.message = message.map(Self.oneLine).flatMap { $0.isEmpty ? nil : $0 }
        self.stateAgeSeconds = max(0, stateAgeSeconds)
        self.jumps = jumps
        self.ask = ask
    }

    private enum CodingKeys: String, CodingKey {
        case id, group, name, state, waitingFor, message, stateAgeSeconds, jumps, ask
    }

    /// A state or need this panel does not know, from a newer Mac, reads as
    /// none rather than failing the whole reply.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            group: try container.decode(String.self, forKey: .group),
            name: try container.decode(String.self, forKey: .name),
            state: (try? container.decodeIfPresent(State.self, forKey: .state)) ?? nil,
            waitingFor: (try? container.decodeIfPresent(WaitingFor.self, forKey: .waitingFor)) ?? nil,
            message: try container.decodeIfPresent(String.self, forKey: .message),
            stateAgeSeconds: try container.decodeIfPresent(Int64.self, forKey: .stateAgeSeconds) ?? 0,
            jumps: try container.decodeIfPresent(Bool.self, forKey: .jumps) ?? false,
            ask: try? container.decodeIfPresent(AgentAsk.self, forKey: .ask)
        )
    }

    /// Trimmed, on one line, and cut to `messageLimit` characters.
    public static func oneLine(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > messageLimit else { return flat }
        return String(flat.prefix(messageLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// The agent list the Mac sends with its version, like the map. Revisions
/// are comparable only within the companion session the version names.
public struct AgentListUpdate: Codable, Equatable, Sendable {
    public let version: SnapshotVersion
    /// In the order the Mac first heard of each agent, so rows never reorder.
    public let agents: [Agent]

    public init(version: SnapshotVersion, agents: [Agent]) {
        self.version = version
        self.agents = agents
    }
}

/// What a panel that shows **agents** says about the list it holds. A panel
/// from before agents sends none, and the Mac then sends it no agents at all.
public struct AgentListAsk: Codable, Equatable, Sendable {
    /// The list version the panel holds, nil when it holds none.
    public let held: SnapshotVersion?

    public init(held: SnapshotVersion?) {
        self.held = held
    }
}

/// The mark a tile carries for the agents its window shows: the most urgent
/// state among them and how many are in it. Working and no state mark nothing.
public struct AgentMark: Codable, Equatable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case waiting, failed, done
    }

    public let state: State
    public let count: Int

    public init(state: State, count: Int) {
        self.state = state
        self.count = max(1, count)
    }

    /// “1 waiting”, “2 failed”, “1 done”.
    public var words: String { "\(count) \(state.rawValue)" }

    /// What VoiceOver adds to a marked tile: “1 agent waiting”.
    public var spoken: String {
        let agents = count == 1 ? "agent" : "agents"
        return switch state {
        case .waiting: "\(count) \(agents) waiting"
        case .failed: "\(count) \(agents) failed"
        case .done: "\(count) \(agents) done"
        }
    }

    /// Waiting, then failed, then done; nil when none of them is there.
    public static func mostUrgent(among states: [Agent.State?]) -> AgentMark? {
        for (agentState, markState) in [(Agent.State.waiting, State.waiting), (.failed, .failed), (.done, .done)] {
            let count = states.count { $0 == agentState }
            if count > 0 { return AgentMark(state: markState, count: count) }
        }
        return nil
    }
}

/// How long ago a state changed, in the console's words: “now” under a
/// minute, then “4m”, “2h”, “3d”.
public enum AgentAge {
    public static func short(_ seconds: Int64) -> String {
        switch max(0, seconds) {
        case ..<60: "now"
        case ..<3_600: "\(seconds / 60)m"
        case ..<86_400: "\(seconds / 3_600)h"
        default: "\(seconds / 86_400)d"
        }
    }

    /// As VoiceOver says it: “1 minute ago”.
    public static func spoken(_ seconds: Int64) -> String {
        func unit(_ value: Int64, _ name: String) -> String { "\(value) \(name)\(value == 1 ? "" : "s") ago" }
        return switch max(0, seconds) {
        case ..<60: "just now"
        case ..<3_600: unit(seconds / 60, "minute")
        case ..<86_400: unit(seconds / 3_600, "hour")
        default: unit(seconds / 86_400, "day")
        }
    }
}
