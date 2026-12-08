import Darwin
import Foundation

/// The `spacetap` command. `signal` and `ask` never fail their caller: they
/// exit 0 whatever happens, and with no companion listening they return at
/// once and print nothing. `hooks` edits an agent settings file and says
/// what it did.
public struct SpaceTapCommandLine {
    /// What the command reads and writes, so tests can run it whole.
    public struct Context {
        public var environment: [String: String]
        public var home: URL
        /// The path the command was started by, for the hooks it installs.
        public var invokedAs: String
        /// Standard input, read to its end up to `limit` bytes; nil when it is a terminal.
        public var readInput: (_ limit: Int) -> Data?
        public var print: (String) -> Void
        public var printError: (String) -> Void
        /// The agent behind a hook.
        public var hookOwner: () -> Int32?
        public var now: () -> Date

        public init(
            environment: [String: String], home: URL, invokedAs: String, readInput: @escaping (Int) -> Data?,
            print: @escaping (String) -> Void, printError: @escaping (String) -> Void,
            hookOwner: @escaping () -> Int32? = { AgentProcesses.hookOwner() }, now: @escaping () -> Date = Date.init
        ) {
            self.environment = environment
            self.home = home
            self.invokedAs = invokedAs
            self.readInput = readInput
            self.print = print
            self.printError = printError
            self.hookOwner = hookOwner
            self.now = now
        }

        /// The running process's own.
        public static var process: Context {
            Context(
                environment: ProcessInfo.processInfo.environment,
                home: FileManager.default.homeDirectoryForCurrentUser,
                invokedAs: Swift.CommandLine.arguments.first ?? "spacetap",
                readInput: { limit in
                    guard isatty(STDIN_FILENO) == 0 else { return nil }
                    return (try? FileHandle.standardInput.read(upToCount: limit)) ?? nil
                },
                print: { Swift.print($0) },
                printError: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            )
        }
    }

    public static let usage = """
    usage: spacetap signal [--group GROUP] [--name NAME] [--state working|waiting|failed|done|none]
                           [--waiting-for permission|question|login] [--message TEXT] [--pid PID] [--hook]
           spacetap ask                      (run by a permission hook; reads its request on standard input)
           spacetap hooks install|uninstall|status [--settings PATH] [--command PATH]
    """

    let context: Context

    public init(context: Context) {
        self.context = context
    }

    var client: CommandSocketClient {
        CommandSocketClient(path: CommandSocketPath.resolve(environment: context.environment, home: context.home))
    }

    /// Runs one command line, without the program's name, and returns the exit status.
    public func run(_ arguments: [String]) -> Int32 {
        guard let command = arguments.first else {
            context.printError(Self.usage)
            return 0
        }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "signal": signal(rest)
        case "ask": ask()
        case "hooks": return hooks(rest)
        case "help", "--help", "-h": context.print(Self.usage)
        default: context.printError(Self.usage)
        }
        return 0
    }

    // MARK: signal

    private func signal(_ arguments: [String]) {
        var signal = AgentSignal(rexBlock: context.environment["REX_BLOCK"].flatMap { $0.isEmpty ? nil : $0 })
        var options = Options(arguments)
        if options.flag("--hook"), let data = context.readInput(CommandLimits.hookInput), let input = HookInput(json: data) {
            signal.session = input.session
            signal.group = input.folderName
            signal.state = Self.state(afterHook: input.eventName)
            signal.pid = context.hookOwner()
            signal.hook = true
        }
        if let group = options.value("--group") { signal.group = group }
        if let name = options.value("--name") { signal.name = name }
        if let state = options.value("--state") { signal.state = state == "none" ? nil : state }
        if let need = options.value("--waiting-for") { signal.waitingFor = need }
        if let message = options.value("--message") { signal.message = message }
        if let pid = options.value("--pid").flatMap(Int32.init) { signal.pid = pid }
        guard options.isEmpty else {
            context.printError(Self.usage)
            return
        }
        guard signal.group != nil || signal.session != nil || signal.rexBlock != nil else {
            context.printError("spacetap signal: say which agent with --group and --name, or run it from a hook")
            return
        }
        client.send(.signal(signal))
    }

    /// What a hook event says about its agent: busy after a tool or a prompt, done when a turn stops.
    static func state(afterHook event: String?) -> String? {
        switch event {
        case "PostToolUse", "PreToolUse", "UserPromptSubmit", "PostToolUseFailure": "working"
        case "Stop": "done"
        default: nil
        }
    }

    // MARK: ask

    private func ask() {
        // Prints a decision only when the owner answered. Anything else,
        // including no input, leaves the terminal's own prompt in charge.
        guard let data = context.readInput(CommandLimits.hookInput), let input = HookInput(json: data) else { return }
        let (text, complete) = AskWording.bounded(input.requestText)
        let request = AgentAskRequest(
            toolName: input.toolName ?? "", text: text, complete: complete,
            rexBlock: context.environment["REX_BLOCK"].flatMap { $0.isEmpty ? nil : $0 },
            session: input.session, folder: input.folderName, pid: context.hookOwner()
        )
        guard let decision = client.ask(request)?.decision else { return }
        context.print(PermissionHookOutput.json(for: decision))
    }

    // MARK: hooks

    private func hooks(_ arguments: [String]) -> Int32 {
        guard let action = arguments.first else {
            context.printError(Self.usage)
            return 2
        }
        var options = Options(Array(arguments.dropFirst()))
        let settings = options.value("--settings").map(expand)
            ?? AgentSettingsFile.defaultURL(environment: context.environment, home: context.home)
        let command = options.value("--command").map { expand($0).path(percentEncoded: false) } ?? commandPath
        guard options.isEmpty else {
            context.printError(Self.usage)
            return 2
        }
        let file = AgentSettingsFile(url: settings, commandPath: command)
        let path = settings.path(percentEncoded: false)
        do {
            switch action {
            case "install":
                switch try file.install(now: context.now()) {
                case .unchanged:
                    context.print("Space Tap's hooks are already in \(path)")
                case let .written(backup):
                    context.print("Added Space Tap's hooks to \(path)")
                    if let backup { context.print("Kept a copy of the file as it was: \(backup.path(percentEncoded: false))") }
                }
            case "uninstall":
                switch try file.uninstall(now: context.now()) {
                case .unchanged:
                    context.print("No Space Tap hooks in \(path)")
                case let .written(backup):
                    context.print("Removed Space Tap's hooks from \(path)")
                    if let backup { context.print("Kept a copy of the file as it was: \(backup.path(percentEncoded: false))") }
                }
            case "status":
                let installed = try file.status()
                if installed.isEmpty {
                    context.print("No Space Tap hooks in \(path)")
                } else {
                    for entry in AgentHookSettings.entries {
                        let commands = installed[entry.event] ?? []
                        context.print("\(entry.event): \(commands.isEmpty ? "not installed" : commands.joined(separator: ", "))")
                    }
                }
            default:
                context.printError(Self.usage)
                return 2
            }
            return 0
        } catch {
            context.printError("spacetap hooks: \(path) is not a settings file this command can edit safely; nothing was changed")
            return 1
        }
    }

    /// The path hooks run this command by: the one it was started with when
    /// that is a path, else the link the companion makes.
    var commandPath: String {
        if context.invokedAs.contains("/") {
            return expand(context.invokedAs).standardizedFileURL.path(percentEncoded: false)
        }
        return CommandLink.defaultLink(home: context.home).path(percentEncoded: false)
    }

    private func expand(_ path: String) -> URL {
        if path == "~" { return context.home }
        if path.hasPrefix("~/") { return context.home.appending(path: String(path.dropFirst(2))) }
        if path.hasPrefix("/") { return URL(filePath: path) }
        return URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory).appending(path: path)
    }

    /// `--name value` options, taken one at a time; what is left is a mistake.
    struct Options {
        private var words: [String]

        init(_ words: [String]) { self.words = words }

        var isEmpty: Bool { words.isEmpty }

        mutating func flag(_ name: String) -> Bool {
            guard let index = words.firstIndex(of: name) else { return false }
            words.remove(at: index)
            return true
        }

        mutating func value(_ name: String) -> String? {
            if let index = words.firstIndex(where: { $0.hasPrefix(name + "=") }) {
                return String(words.remove(at: index).dropFirst(name.count + 1))
            }
            guard let index = words.firstIndex(of: name), index + 1 < words.count else { return nil }
            let value = words[index + 1]
            words.removeSubrange(index...(index + 1))
            return value
        }
    }
}

/// Where the companion's menu links `spacetap` so a shell and a hook can find it.
public enum CommandLink {
    public static func defaultLink(home: URL) -> URL {
        home.appending(path: ".local/bin/spacetap")
    }

    public enum Outcome: Equatable, Sendable {
        case linked
        case alreadyLinked
        /// Something that is not a link to a `spacetap` already sits there; it is left alone.
        case occupied
    }

    /// Links `link` to `command`, replacing only an older link to a `spacetap`.
    public static func link(_ link: URL, to command: URL) throws -> Outcome {
        let manager = FileManager.default
        let path = link.path(percentEncoded: false)
        if let existing = try? manager.destinationOfSymbolicLink(atPath: path) {
            if URL(filePath: existing).standardizedFileURL == command.standardizedFileURL { return .alreadyLinked }
            guard URL(filePath: existing).lastPathComponent == "spacetap" else { return .occupied }
            try manager.removeItem(atPath: path)
        } else if manager.fileExists(atPath: path) {
            return .occupied
        }
        try manager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: path, withDestinationPath: command.path(percentEncoded: false))
        return .linked
    }
}
