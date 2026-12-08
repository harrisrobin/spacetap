import Foundation

/// What an **agent** says about itself through `spacetap signal`. Nothing in
/// it leaves the Mac as given: the companion turns it into a row with an
/// opaque id, and never sends a process, a pane, a session or a path.
public struct AgentSignal: Codable, Equatable, Sendable {
    /// The **agent state** as a word: working, waiting, failed or done. Nil, or
    /// any other word, is no state.
    public var state: String?
    /// What a waiting agent needs: permission, question or login.
    public var waitingFor: String?
    public var group: String?
    public var name: String?
    public var message: String?
    /// The agent's own process. The agent leaves the list when it ends.
    public var pid: Int32?
    /// The Rex pane the command ran in, from `REX_BLOCK`. When Rex already
    /// knows that pane, the signal only withdraws its **ask**.
    public var rexBlock: String?
    /// A hook's session. It names the agent when no group and name do.
    public var session: String?
    /// Sent by an agent's hook (`--hook`) rather than written by the owner:
    /// it only withdraws asks and updates an agent a source already lists,
    /// and only while answering is on.
    public var hook: Bool?

    public init(
        state: String? = nil, waitingFor: String? = nil, group: String? = nil, name: String? = nil,
        message: String? = nil, pid: Int32? = nil, rexBlock: String? = nil, session: String? = nil, hook: Bool? = nil
    ) {
        self.hook = hook
        self.state = state
        self.waitingFor = waitingFor
        self.group = group
        self.name = name
        self.message = message
        self.pid = pid
        self.rexBlock = rexBlock
        self.session = session
    }
}

/// A permission hook's request, as `spacetap ask` hands it to the companion.
public struct AgentAskRequest: Codable, Equatable, Sendable {
    /// The tool the agent wants to use, as the hook named it.
    public var toolName: String
    /// What the owner reads: the command for a shell tool, else the tool's input as text.
    public var text: String
    /// False when `text` was cut short on its way here.
    public var complete: Bool
    public var rexBlock: String?
    public var session: String?
    /// The folder the agent works in: its name is the group of an agent no source knows.
    public var folder: String?
    /// The agent's process, when `spacetap` could find it.
    public var pid: Int32?

    public init(
        toolName: String, text: String, complete: Bool, rexBlock: String? = nil, session: String? = nil,
        folder: String? = nil, pid: Int32? = nil
    ) {
        self.toolName = toolName
        self.text = text
        self.complete = complete
        self.rexBlock = rexBlock
        self.session = session
        self.folder = folder
        self.pid = pid
    }
}

/// One message from `spacetap` to the companion: a JSON object on one line.
public enum CommandMessage: Codable, Equatable, Sendable {
    case signal(AgentSignal)
    case ask(AgentAskRequest)
}

/// The owner's answer to an **ask**. Allow covers that one request, never a rule.
public enum AskDecision: String, Codable, Equatable, Sendable {
    case allow, deny
}

/// The companion's one line back to `spacetap ask`. No decision leaves the
/// terminal's own prompt in charge.
public struct CommandReply: Codable, Equatable, Sendable {
    public var decision: AskDecision?

    public init(decision: AskDecision?) {
        self.decision = decision
    }
}

/// Bounds on the local socket's messages and the hook's input.
public enum CommandLimits {
    /// One message from `spacetap`.
    public static let message = 65_536
    /// What `spacetap` reads from a hook's standard input.
    public static let hookInput = 1_048_576
    /// The longest request text the Mac sends the iPad, in characters.
    public static let askText = 2_000
    /// How long `spacetap ask` waits for the owner.
    public static let askWait: Duration = .seconds(120)
}

/// Encodes and decodes the socket's lines.
public enum CommandCoding {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try JSONEncoder().encode(value)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }
}
