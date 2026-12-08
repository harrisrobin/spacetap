import Foundation

/// The hook entries answering adds to an agent's settings file, and the
/// edits that add or remove them. An edit touches only Space Tap's own
/// entries: every other byte of the file stays as it was.
public struct AgentHookSettings: Sendable {
    public struct Entry: Equatable, Sendable {
        public let event: String
        /// What follows the command's path.
        public let arguments: String
        /// Seconds the agent lets the hook run.
        public let timeout: Int
    }

    public enum Failure: Error, Equatable {
        /// The file is not plain JSON, or its `hooks` are not shaped as expected.
        case unreadable
    }

    /// `spacetap ask` on every permission request, waiting a little longer
    /// than an ask lives; `spacetap signal --hook` at the end of a turn, so
    /// an ask answered at the terminal leaves the panel by then.
    public static let entries: [Entry] = [
        Entry(event: "PermissionRequest", arguments: "ask", timeout: 130),
        Entry(event: "Stop", arguments: "signal --hook", timeout: 5),
    ]

    /// Lines an earlier build installed and no longer does: still Space Tap's,
    /// so uninstall and the next install take them out.
    static let retired: [Entry] = [
        Entry(event: "PostToolUse", arguments: "signal --hook", timeout: 5),
    ]

    /// The order every build has inserted its events in, each after the
    /// members already there.
    static let insertionOrder = ["PermissionRequest", "PostToolUse", "Stop"]

    /// The command's path, quoted for the shell the agent runs hooks with.
    public let command: String

    public init(commandPath: String) {
        command = Self.shellQuoted(commandPath)
    }

    /// The command line one entry runs.
    public func commandLine(_ entry: Entry) -> String { "\(command) \(entry.arguments)" }

    /// What turning answers on adds, as the owner is shown it.
    public var preview: String {
        render(.object([("hooks", .object(Self.entries.map { ($0.event, .array([entryValue($0)])) }))]), depth: 0, unit: "  ")
    }

    // MARK: Edits

    /// The file's text with every entry in place. `text` nil is a file that
    /// does not exist yet. Entries of an older path are replaced.
    public func installing(into text: String?) throws -> String {
        guard var text else {
            // A new file holds the hooks alone.
            let value = JSONOut.object(Self.entries.map { ($0.event, .array([entryValue($0)])) })
            return "{\n  \"hooks\": " + render(value, depth: 1, unit: "  ") + "\n}\n"
        }
        text = try removing(from: text, keeping: true)
        for entry in Self.entries {
            let root = try Self.root(text)
            let unit = Self.indentUnit(text, root)
            guard let hooks = root.member("hooks") else {
                // No hooks at all: one member holds every entry.
                let value = JSONOut.object(Self.entries.map { ($0.event, .array([entryValue($0)])) })
                return Self.insertMember(into: root, key: "hooks", value: render(value, depth: 1, unit: unit), depth: 1, unit: unit, text: text)
            }
            guard hooks.value.members != nil else { throw Failure.unreadable }
            if let event = hooks.value.member(entry.event) {
                guard let elements = event.value.elements else { throw Failure.unreadable }
                if elements.contains(where: { commands(in: $0, text: text) == [commandLine(entry)] }) { continue }
                text = Self.appendElement(to: event.value, value: render(entryValue(entry), depth: 3, unit: unit), depth: 3, unit: unit, text: text)
            } else {
                text = Self.insertMember(
                    into: hooks.value, key: entry.event, value: render(.array([entryValue(entry)]), depth: 2, unit: unit),
                    depth: 2, unit: unit, text: text
                )
            }
        }
        return text
    }

    /// The file's text without Space Tap's entries. An event or `hooks` left
    /// empty by that goes too. `keeping` leaves this path's own entries.
    public func removing(from text: String, keeping: Bool = false) throws -> String {
        var text = text
        while true {
            let root = try Self.root(text)
            guard let hooks = root.member("hooks") else { return text }
            guard let events = hooks.value.members else { throw Failure.unreadable }
            var edited = false
            for (eventIndex, event) in events.enumerated() {
                guard let elements = event.value.elements else { continue }
                guard let index = elements.firstIndex(where: { element in
                    let found = commands(in: element, text: text)
                    return !found.isEmpty && found.allSatisfy { Self.isOurs($0, event: event.key) }
                        && !(keeping && Self.entries.contains { $0.event == event.key && found == [commandLine($0)] })
                }) else { continue }
                let unit = Self.indentUnit(text, root)
                let spans = JSONSpans(text)
                let element = spans.text(elements[index].start, elements[index].end)
                // An event list or hooks object goes only when install made it,
                // which it would have written exactly so; one the owner had,
                // even empty, keeps every byte it had. An owner's empty list
                // filled by install reads as a fresh list, so the member is
                // compared as install inserts one: after every member already
                // there, so that of the events holding Space Tap's entries only
                // later ones it inserted follow it. An event holding none of
                // them, even one an earlier build wrote to, says nothing either
                // way: after ours, the owner added it later.
                let freshHooks = "{\n" + String(repeating: unit, count: 2) + Self.quoted(event.key) + ": "
                    + Self.freshArray(element, unit: unit) + "\n" + unit + "}"
                let order = Self.insertionOrder.firstIndex(of: event.key) ?? Self.insertionOrder.count
                let laterOnly = events.indices.dropFirst(eventIndex + 1).allSatisfy { later in
                    guard holdsOurs(events[later], text: text) else { return true }
                    guard let laterOrder = Self.insertionOrder.firstIndex(of: events[later].key) else { return false }
                    return laterOrder > order && isInsertedMember(later, of: events, in: hooks.value, unit: unit, text: text)
                }
                if elements.count > 1 {
                    text = Self.removeElement(at: index, of: elements, text: text)
                } else if !isInsertedMember(eventIndex, of: events, in: hooks.value, unit: unit, text: text) || !laterOnly {
                    text = Self.splice(text, event.value.start + 1, elements[0].end, "")
                } else if events.count > 1 || spans.text(hooks.value.start, hooks.value.end) != freshHooks {
                    text = Self.removeMember(at: eventIndex, of: events, in: hooks.value, text: text)
                } else if let members = root.members, let hooksIndex = members.firstIndex(where: { $0.key == "hooks" }) {
                    text = Self.removeMember(at: hooksIndex, of: members, in: root, text: text)
                }
                edited = true
                break
            }
            if !edited { return text }
        }
    }

    /// A list as install writes it around one element.
    private static func freshArray(_ element: String, unit: String) -> String {
        "[\n" + String(repeating: unit, count: 3) + element + "\n" + String(repeating: unit, count: 2) + "]"
    }

    /// Whether any entry of the event is wholly Space Tap's.
    private func holdsOurs(_ event: JSONSpans.Member, text: String) -> Bool {
        (event.value.elements ?? []).contains { element in
            let found = commands(in: element, text: text)
            return !found.isEmpty && found.allSatisfy { Self.isOurs($0, event: event.key) }
        }
    }

    /// Whether the event at `index` reads exactly as install inserts a
    /// member: its separator, key and a fresh list of one Space Tap entry.
    private func isInsertedMember(
        _ index: Int, of events: [JSONSpans.Member], in hooks: JSONSpans.Value, unit: String, text: String
    ) -> Bool {
        let event = events[index]
        guard let elements = event.value.elements, elements.count == 1 else { return false }
        let found = commands(in: elements[0], text: text)
        guard !found.isEmpty, found.allSatisfy({ Self.isOurs($0, event: event.key) }) else { return false }
        let spans = JSONSpans(text)
        let start = index > 0 ? events[index - 1].value.end : hooks.start + 1
        let inserted = (index > 0 ? ",\n" : "\n") + String(repeating: unit, count: 2) + Self.quoted(event.key) + ": "
            + Self.freshArray(spans.text(elements[0].start, elements[0].end), unit: unit)
        return spans.text(start, event.value.end) == inserted
    }

    /// Each event's Space Tap commands in the file, by event.
    public func installed(in text: String?) throws -> [String: [String]] {
        guard let text else { return [:] }
        let root = try Self.root(text)
        var result: [String: [String]] = [:]
        for event in root.member("hooks")?.value.members ?? [] {
            for element in event.value.elements ?? [] {
                let ours = commands(in: element, text: text).filter { Self.isOurs($0, event: event.key) }
                if !ours.isEmpty { result[event.key, default: []] += ours }
            }
        }
        return result
    }

    /// Whether the file holds exactly this command's entries.
    public func isInstalled(in text: String?) throws -> Bool {
        let installed = try installed(in: text)
        return Self.entries.allSatisfy { installed[$0.event]?.contains(commandLine($0)) == true }
    }

    // MARK: Recognising entries

    /// Every hook command in one entry of an event's array.
    private func commands(in element: JSONSpans.Value, text: String) -> [String] {
        let spans = JSONSpans(text)
        let raw = Data(spans.bytes[element.start..<element.end])
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let hooks = object["hooks"] as? [[String: Any]] else { return [] }
        return hooks.compactMap { $0["command"] as? String }
    }

    /// A command is Space Tap's only when it is exactly a line Space Tap
    /// installs for that event, from any `spacetap`: `ask` on a permission
    /// request, `signal --hook` after a tool or a turn. An owner's own
    /// `spacetap signal --group …` hook is theirs, and an edit never touches it.
    public static func isOurs(_ command: String, event: String) -> Bool {
        let words = shellWords(command)
        guard words.count >= 2, URL(filePath: words[0]).lastPathComponent == "spacetap" else { return false }
        let arguments = words.dropFirst().joined(separator: " ")
        return (entries + retired).contains { $0.event == event && $0.arguments == arguments }
    }

    static func shellWords(_ command: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var inWord = false
        var characters = command.makeIterator()
        while let character = characters.next() {
            if let open = quote {
                if character == open { quote = nil } else if character == "\\", open == "\"", let next = characters.next() { current.append(next) } else { current.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                inWord = true
            } else if character == "\\" {
                if let next = characters.next() { current.append(next) }
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        if inWord { words.append(current) }
        return words
    }

    static func shellQuoted(_ path: String) -> String {
        let plain = path.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_/.@%+=:,-").contains($0) }
        return plain && !path.isEmpty ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Text

    private indirect enum JSONOut {
        case object([(String, JSONOut)])
        case array([JSONOut])
        case string(String)
        case number(Int)
    }

    private func entryValue(_ entry: Entry) -> JSONOut {
        .object([("hooks", .array([.object([
            ("type", .string("command")), ("command", .string(commandLine(entry))), ("timeout", .number(entry.timeout)),
        ])]))])
    }

    /// Pretty JSON whose first line sits where it is inserted and whose
    /// other lines are indented for `depth`.
    private func render(_ value: JSONOut, depth: Int, unit: String) -> String {
        let inner = String(repeating: unit, count: depth + 1)
        let outer = String(repeating: unit, count: depth)
        switch value {
        case let .object(members):
            guard !members.isEmpty else { return "{}" }
            return "{\n" + members.map { "\(inner)\(Self.quoted($0.0)): \(render($0.1, depth: depth + 1, unit: unit))" }
                .joined(separator: ",\n") + "\n\(outer)}"
        case let .array(elements):
            guard !elements.isEmpty else { return "[]" }
            return "[\n" + elements.map { inner + render($0, depth: depth + 1, unit: unit) }.joined(separator: ",\n") + "\n\(outer)]"
        case let .string(string): return Self.quoted(string)
        case let .number(number): return String(number)
        }
    }

    static func quoted(_ string: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The file's top object. A key given twice where an edit goes is
    /// refused: readers take the last one and this editor would change the first.
    private static func root(_ text: String) throws -> JSONSpans.Value {
        guard let root = try? JSONSpans(text).root(), let members = root.members else { throw Failure.unreadable }
        func unique(_ members: [JSONSpans.Member]) -> Bool { Set(members.map(\.key)).count == members.count }
        guard unique(members), unique(root.member("hooks")?.value.members ?? []) else { throw Failure.unreadable }
        return root
    }

    /// The file's own indent: what sits before the first key, else two spaces.
    private static func indentUnit(_ text: String, _ root: JSONSpans.Value) -> String {
        let bytes = Array(text.utf8)
        guard let first = root.members?.first else { return "  " }
        var start = first.keyStart
        while start > 0, bytes[start - 1] == 0x20 || bytes[start - 1] == 0x09 { start -= 1 }
        guard start > 0, bytes[start - 1] == 0x0A, start < first.keyStart else { return "  " }
        return String(decoding: bytes[start..<first.keyStart], as: UTF8.self)
    }

    static func splice(_ text: String, _ start: Int, _ end: Int, _ replacement: String) -> String {
        let bytes = Array(text.utf8)
        return String(decoding: bytes[0..<start] + Array(replacement.utf8) + bytes[end...], as: UTF8.self)
    }

    private static func insertMember(
        into object: JSONSpans.Value, key: String, value: String, depth: Int, unit: String, text: String
    ) -> String {
        let indent = String(repeating: unit, count: depth)
        let member = "\(quoted(key)): \(value)"
        if let last = object.members?.last {
            return splice(text, last.value.end, last.value.end, ",\n\(indent)\(member)")
        }
        // Into an empty object right after its brace, keeping what was inside,
        // so taking the member out again gives back exactly what was there.
        return splice(text, object.start + 1, object.start + 1, "\n\(indent)\(member)")
    }

    private static func appendElement(to array: JSONSpans.Value, value: String, depth: Int, unit: String, text: String) -> String {
        let indent = String(repeating: unit, count: depth)
        if let last = array.elements?.last {
            return splice(text, last.end, last.end, ",\n\(indent)\(value)")
        }
        // Into an empty list right after its bracket, keeping what was inside.
        return splice(text, array.start + 1, array.start + 1, "\n\(indent)\(value)")
    }

    /// Cuts one of several elements with the comma that joins it.
    private static func removeElement(at index: Int, of elements: [JSONSpans.Value], text: String) -> String {
        index > 0
            ? splice(text, elements[index - 1].end, elements[index].end, "")
            : splice(text, elements[0].start, elements[1].start, "")
    }

    /// Cuts one member with the comma that joins it. The last one is cut from
    /// the brace to its end, which gives back what an empty object held.
    private static func removeMember(
        at index: Int, of members: [JSONSpans.Member], in object: JSONSpans.Value, text: String
    ) -> String {
        if members.count == 1 { return splice(text, object.start + 1, members[0].value.end, "") }
        return index > 0
            ? splice(text, members[index - 1].value.end, members[index].value.end, "")
            : splice(text, members[0].keyStart, members[1].keyStart, "")
    }
}

/// One agent settings file on disk. An edit keeps a dated copy of the file
/// first, and writes through a link rather than replacing it.
public struct AgentSettingsFile: Sendable {
    public enum Change: Equatable, Sendable {
        case unchanged
        /// Written; the copy of the file as it was, when there was one.
        case written(backup: URL?)
    }

    public let url: URL
    public let hooks: AgentHookSettings

    public init(url: URL, commandPath: String) {
        self.url = url
        hooks = AgentHookSettings(commandPath: commandPath)
    }

    /// Claude Code's user settings: `CLAUDE_CONFIG_DIR`'s, else `~/.claude`'s.
    public static func defaultURL(environment: [String: String], home: URL) -> URL {
        if let folder = environment["CLAUDE_CONFIG_DIR"], !folder.isEmpty {
            return URL(filePath: folder, directoryHint: .isDirectory).appending(path: "settings.json")
        }
        return home.appending(path: ".claude/settings.json")
    }

    /// The file a write goes to: a link's target, so the link stays a link.
    var target: URL { url.resolvingSymlinksInPath() }

    /// The file's text and its bytes as they are. A file that is not valid
    /// UTF-8 is refused rather than rewritten with replacement characters.
    func read() throws -> (text: String, bytes: Data)? {
        guard FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else { return nil }
        let bytes = try Data(contentsOf: target)
        guard let text = String(data: bytes, encoding: .utf8) else { throw AgentHookSettings.Failure.unreadable }
        return (text, bytes)
    }

    public func status() throws -> [String: [String]] { try hooks.installed(in: try read()?.text) }

    public func isInstalled() throws -> Bool { try hooks.isInstalled(in: try read()?.text) }

    public func install(now: Date = Date()) throws -> Change {
        let before = try read()
        return try write(hooks.installing(into: before?.text), replacing: before, now: now)
    }

    public func uninstall(now: Date = Date()) throws -> Change {
        guard let before = try read() else { return .unchanged }
        return try write(hooks.removing(from: before.text), replacing: before, now: now)
    }

    private func write(_ text: String, replacing before: (text: String, bytes: Data)?, now: Date) throws -> Change {
        guard text != before?.text else { return .unchanged }
        let manager = FileManager.default
        let path = target.path(percentEncoded: false)
        var backup: URL?
        var permissions: Any?
        if let before {
            permissions = try? manager.attributesOfItem(atPath: path)[.posixPermissions]
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            // Two edits in one second get their own copies.
            let stem = "\(target.lastPathComponent).before-spacetap-\(formatter.string(from: now))"
            var copy = target.deletingLastPathComponent().appending(path: stem)
            var number = 2
            while manager.fileExists(atPath: copy.path(percentEncoded: false)) {
                copy = target.deletingLastPathComponent().appending(path: "\(stem)-\(number)")
                number += 1
            }
            // The copy is the file's own bytes, exactly.
            try before.bytes.write(to: copy, options: .withoutOverwriting)
            if let permissions { try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: copy.path(percentEncoded: false)) }
            backup = copy
        } else {
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data(text.utf8).write(to: target, options: .atomic)
        if let permissions { try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }
        return .written(backup: backup)
    }
}
