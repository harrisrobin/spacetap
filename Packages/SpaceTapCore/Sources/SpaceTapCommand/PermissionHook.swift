import Foundation

/// What an agent's hook gives `spacetap` on its standard input. Only the
/// fields Space Tap reads; everything else in it is ignored.
public struct HookInput: Equatable, Sendable {
    public var eventName: String?
    public var session: String?
    /// The folder the agent works in.
    public var cwd: String?
    public var toolName: String?
    /// The request as the owner reads it: the command for a shell tool, else
    /// the tool's input as text. Empty when the hook gave no input.
    public var requestText: String

    public init(eventName: String? = nil, session: String? = nil, cwd: String? = nil, toolName: String? = nil, requestText: String = "") {
        self.eventName = eventName
        self.session = session
        self.cwd = cwd
        self.toolName = toolName
        self.requestText = requestText
    }

    /// Nil when the input is not a JSON object.
    public init?(json: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        eventName = object["hook_event_name"] as? String
        session = object["session_id"] as? String
        cwd = object["cwd"] as? String
        toolName = object["tool_name"] as? String
        requestText = AskWording.text(tool: toolName ?? "", input: object["tool_input"])
    }

    /// The folder's own name, the group of an agent no source knows.
    public var folderName: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = URL(filePath: cwd).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }
}

/// How an **ask** reads on the panel.
public enum AskWording {
    /// “Run a command”, “Edit a file”, “Use the web”, else “Use” and the tool's name.
    public static func label(forTool tool: String) -> String {
        switch tool {
        case "Bash", "Shell", "shell", "run_shell_command", "exec_command": "Run a command"
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch", "write_file", "replace": "Edit a file"
        case "WebFetch", "WebSearch", "web_fetch", "web_search", "google_web_search": "Use the web"
        case "": "Use a tool"
        default: "Use \(tool)"
        }
    }

    /// The request's text: the command for a shell tool, else the tool's
    /// input as text, keys sorted.
    public static func text(tool: String, input: Any?) -> String {
        guard let input, !(input is NSNull) else { return "" }
        if label(forTool: tool) == "Run a command", let command = (input as? [String: Any])?["command"] as? String {
            return command
        }
        if let text = input as? String { return text }
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return String(describing: input) }
        return String(decoding: data, as: UTF8.self)
    }

    /// The text cut to `limit` characters, and whether that was all of it.
    public static func bounded(_ text: String, limit: Int = CommandLimits.askText) -> (text: String, complete: Bool) {
        text.count <= limit ? (text, true) : (String(text.prefix(limit)), false)
    }
}

/// What `spacetap ask` prints when the owner answered: the hook's decision
/// for that one request, with no permission suggestions and no rule changes.
public enum PermissionHookOutput {
    public static func json(for decision: AskDecision) -> String {
        "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"\(decision.rawValue)\"}}}"
    }
}
