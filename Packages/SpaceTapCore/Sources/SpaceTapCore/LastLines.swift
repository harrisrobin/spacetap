import CryptoKit
import Foundation

/// What the owner turned on in the Mac companion for the console. Both are
/// off until turned on, and either one gives the wide console its detail pane.
public struct ConsoleFeatures: Codable, Equatable, Sendable {
    /// “Send agents' last lines to the iPad”.
    public var lastLines: Bool
    /// “Answer agents from the iPad”.
    public var answers: Bool

    public init(lastLines: Bool = false, answers: Bool = false) {
        self.lastLines = lastLines
        self.answers = answers
    }

    public static let off = ConsoleFeatures()

    /// The wide console has two panes.
    public var showsDetail: Bool { lastLines || answers }

    private enum CodingKeys: String, CodingKey { case lastLines, answers }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastLines = try container.decodeIfPresent(Bool.self, forKey: .lastLines) ?? false
        answers = try container.decodeIfPresent(Bool.self, forKey: .answers) ?? false
    }
}

/// An **agent**'s **last lines**: the end of its terminal as plain text.
public enum LastLines {
    /// At most this many lines, none of them blank.
    public static let count = 12
    /// Each line is cut to this many characters.
    public static let width = 200

    /// The last 12 lines that are not blank, each cut to 200 characters,
    /// with control sequences removed. The oldest comes first.
    public static func from(screen text: String) -> [String] {
        var lines: [String] = []
        for raw in plain(text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).reversed() {
            let line = String(raw).replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var kept = String(line.reversed().drop { $0 == " " }.reversed())
            if kept.count > width { kept = String(kept.prefix(width)) }
            lines.append(kept)
            if lines.count == count { break }
        }
        return lines.reversed()
    }

    /// The text without escape sequences and control characters, tabs and newlines kept.
    static func plain(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            switch scalar.value {
            case 0x1B:
                // ESC: CSI runs to a final byte, OSC, DCS, SOS, PM and APC to BEL or ST,
                // a character-set choice such as `ESC ( B` takes its intermediates and a final.
                guard let next = scalars.next() else { break }
                switch next.value {
                case 0x5B: // [
                    while let byte = scalars.next(), !(0x40...0x7E).contains(byte.value) {}
                case 0x5D, 0x50, 0x58, 0x5E, 0x5F: // ] P X ^ _
                    skipString(&scalars)
                case 0x20...0x2F:
                    while let byte = scalars.next(), (0x20...0x2F).contains(byte.value) {}
                case 0x0A, 0x0D:
                    // A lone ESC keeps the line break after it.
                    result.append("\n")
                default:
                    break
                }
            case 0x9B:
                // An eight-bit CSI.
                while let byte = scalars.next(), !(0x40...0x7E).contains(byte.value) {}
            case 0x90, 0x98, 0x9D, 0x9E, 0x9F:
                // Eight-bit DCS, SOS, OSC, PM and APC carry text up to their end.
                skipString(&scalars)
            case 0x09, 0x0A:
                result.append(scalar)
            case 0x0D:
                result.append("\n")
            case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200C, 0x200E...0x200F, 0x202A...0x202E, 0x2060, 0x2066...0x2069, 0xFEFF:
                // Controls, and the invisible marks that reorder or hide text; the joiner that builds emoji stays.
                break
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Skips a control string up to BEL, ESC \\ or an eight-bit ST.
    private static func skipString(_ scalars: inout String.UnicodeScalarView.Iterator) {
        var previous: Unicode.Scalar?
        while let byte = scalars.next() {
            if byte.value == 0x07 || byte.value == 0x9C || (previous?.value == 0x1B && byte == "\\") { return }
            previous = byte
        }
    }

    /// A short fingerprint of a set of lines, so a held request can name what
    /// it shows without sending the lines back.
    public static func digest(_ lines: [String]) -> String {
        let data = Data(lines.joined(separator: "\n").utf8)
        return Data(SHA256.hash(data: data).prefix(12)).base64EncodedString()
    }
}

/// The iPad's own request for one agent's last lines, beside the health exchange.
public struct LastLinesRequest: Codable, Equatable, Sendable {
    /// The opaque id the agent list gave.
    public let agentID: String
    /// The digest of the lines the panel shows for this agent, nil when none.
    public let held: String?
    let waitMilliseconds: Int64

    public init(agentID: String, held: String?, wait: Duration = HealthHold.longest) {
        self.agentID = agentID
        self.held = held
        let components = wait.components
        waitMilliseconds = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    }

    /// The wait asked for, never more than a health hold and never negative.
    public var wait: Duration { min(HealthHold.longest, .milliseconds(max(0, waitMilliseconds))) }

    public var isWellFormed: Bool {
        !agentID.isEmpty && agentID.utf8.count <= 64 && (held?.utf8.count ?? 0) <= 64
    }
}

/// The Mac's answer to a `LastLinesRequest`.
public struct LastLinesReply: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The owner has not turned last lines on: the console keeps its list form.
        case off
        /// Not now: no paired iPad watching and **Ready**, a locked Mac, an
        /// agent that is gone, or a source that cannot read its screen.
        case unavailable
        /// The agent's lines.
        case lines
    }

    public let state: State
    public let agentID: String
    /// Empty unless `state` is `lines`.
    public let lines: [String]

    public init(state: State, agentID: String, lines: [String] = []) {
        self.state = state
        self.agentID = agentID
        self.lines = state == .lines ? Array(lines.suffix(LastLines.count)) : []
    }

    public var digest: String? { state == .lines ? LastLines.digest(lines) : nil }

    private enum CodingKeys: String, CodingKey { case state, agentID, lines }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            state: (try? container.decode(State.self, forKey: .state)) ?? .unavailable,
            agentID: try container.decode(String.self, forKey: .agentID),
            lines: try container.decodeIfPresent([String].self, forKey: .lines) ?? []
        )
    }
}
