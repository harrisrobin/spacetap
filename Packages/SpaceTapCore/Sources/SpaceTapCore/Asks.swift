import Foundation

/// An **ask**: an agent's permission request the owner can allow or deny
/// from the panel. The terminal's own prompt stays in charge.
public struct AgentAsk: Codable, Equatable, Sendable {
    /// The longest request text the Mac sends, in characters.
    public static let textLimit = 2_000
    /// The most lines an ask may take and still offer Allow: in the card, and in the sheet.
    public static let cardLines = 8
    public static let sheetLines = 10
    /// How long the buttons refuse presses after an ask appears.
    public static let wake: Duration = .milliseconds(600)

    /// Opaque; names this one request.
    public let id: String
    /// “Run a command”, “Edit a file”, “Use the web”, or “Use” and the tool's name.
    public let label: String
    /// The request as the owner reads it, at most 2,000 characters.
    public let text: String
    /// False when the Mac could not send all of it: there is then no Allow.
    public let complete: Bool

    public init(id: String, label: String, text: String, complete: Bool) {
        self.id = id
        self.label = label
        let bounded = text.count > Self.textLimit ? String(text.prefix(Self.textLimit)) : text
        self.text = bounded
        self.complete = complete && bounded.count == text.count
    }

    private enum CodingKeys: String, CodingKey { case id, label, text, complete }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            label: try container.decode(String.self, forKey: .label),
            text: try container.decode(String.self, forKey: .text),
            complete: try container.decodeIfPresent(Bool.self, forKey: .complete) ?? false
        )
    }

    /// What VoiceOver reads before the buttons: the label and the whole request.
    public var spoken: String { "\(label). \(text)" }
}

/// The owner's answer to one ask. Allow covers that one request, never a rule.
public enum AskAnswer: String, Codable, Sendable {
    case allow, deny
}

/// An answer as the iPad sends it. It names the ask, and the Mac passes it
/// on at most once.
public struct AskAnswerRequest: Codable, Equatable, Sendable {
    /// The health sequence number the reply answers, like a tap's.
    public let requestID: UInt64
    public let askID: String
    public let answer: AskAnswer
    public let heldMap: SnapshotVersion?
    public let agents: AgentListAsk?

    public init(requestID: UInt64, askID: String, answer: AskAnswer, heldMap: SnapshotVersion?, agents: AgentListAsk?) {
        self.requestID = requestID
        self.askID = askID
        self.answer = answer
        self.heldMap = heldMap
        self.agents = agents
    }

    public var isWellFormed: Bool { !askID.isEmpty && askID.utf8.count <= 64 }
}

/// What became of an answer.
public enum AskAnswerOutcome: String, Codable, Sendable {
    /// Passed to the waiting hook.
    case passed
    /// The ask was gone: answered at the terminal, withdrawn, or timed out.
    case alreadyAnswered
    /// Nothing was passed on: the Mac is locked or not good enough for **Ready**.
    case notReady
    /// Allow for a request the Mac could not send whole. Nothing was passed
    /// on and the ask stays, whatever the panel offered.
    case refused
}
