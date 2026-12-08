import Darwin
import Foundation
import Testing
@testable import SpaceTapCommand

/// A socket that stands in for the companion: it records each message and
/// answers an ask with what the test says.
final class TestCompanionSocket: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let received = Received()
    private let answer: CommandReply?
    private var thread: Thread?

    init(answer: CommandReply?) throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(path: "st-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appending(path: "s.sock").path(percentEncoded: false)
        self.answer = answer
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try #require(CommandSocketPath.address(path))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0)
        listen(listener, 4)
        let thread = Thread { [listener, received, answer] in
            while true {
                let connection = accept(listener, nil, nil)
                guard connection >= 0 else {
                    // Closed here, never in deinit, so its number cannot be
                    // reused by another test's socket while this thread still accepts on it.
                    close(listener)
                    return
                }
                var line = Data()
                var byte: UInt8 = 0
                while recv(connection, &byte, 1, 0) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
                if let message = try? CommandCoding.decode(CommandMessage.self, from: line) {
                    received.append(message)
                    if case .ask = message, let answer, let reply = try? CommandCoding.encode(answer) {
                        _ = reply.withUnsafeBytes { send(connection, $0.baseAddress, $0.count, 0) }
                    }
                }
                close(connection)
            }
        }
        thread.start()
        self.thread = thread
    }

    var messages: [CommandMessage] { received.all }

    /// A signal is sent without an answer: wait for the companion side to read it.
    func waitForMessages(_ count: Int) async -> [CommandMessage] {
        let deadline = ContinuousClock.now + .seconds(5)
        while received.all.count < count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return received.all
    }

    deinit {
        shutdown(listener, SHUT_RDWR)
        unlink(path)
    }
}

final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [CommandMessage] = []
    func append(_ message: CommandMessage) { lock.withLock { messages.append(message) } }
    var all: [CommandMessage] { lock.withLock { messages } }
}

/// Runs the command line with fixed input, collecting what it prints.
final class CommandRun: @unchecked Sendable {
    private let lock = NSLock()
    private var printed: [String] = []
    private var errors: [String] = []

    var output: [String] { lock.withLock { printed } }
    var errorOutput: [String] { lock.withLock { errors } }

    func run(
        _ arguments: [String], input: String? = nil, socket: String? = nil, environment: [String: String] = [:],
        home: URL = URL(filePath: "/nonexistent-home"), hookOwner: Int32? = 4242
    ) -> Int32 {
        var environment = environment
        environment[CommandSocketPath.environmentKey] = socket ?? "/nonexistent/s.sock"
        let context = SpaceTapCommandLine.Context(
            environment: environment, home: home, invokedAs: "/opt/tools/spacetap",
            readInput: { _ in input.map { Data($0.utf8) } },
            print: { [self] line in lock.withLock { printed.append(line) } },
            printError: { [self] line in lock.withLock { errors.append(line) } },
            hookOwner: { hookOwner }, now: { Date(timeIntervalSince1970: 0) }
        )
        return SpaceTapCommandLine(context: context).run(arguments)
    }
}

private let permissionRequest = """
{"session_id":"s-1","transcript_path":"/t","cwd":"/Users/someone/code/api","permission_mode":"default",
 "hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf .cache/tokens && bun test","description":"x"}}
"""

@Suite("The spacetap command line")
struct CommandLineTests {
    @Test("with no companion, signal and ask return at once, succeed and print nothing")
    func noCompanion() {
        let run = CommandRun()
        let started = ContinuousClock.now
        #expect(run.run(["signal", "--group", "api", "--name", "auth", "--state", "working"]) == 0)
        #expect(run.run(["ask"], input: permissionRequest) == 0)
        #expect(run.output.isEmpty)
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    @Test("ask prints the hook's decision only when the owner answered")
    func askPrintsTheDecision() throws {
        let allow = try TestCompanionSocket(answer: CommandReply(decision: .allow))
        let run = CommandRun()
        #expect(run.run(["ask"], input: permissionRequest, socket: allow.path, environment: ["REX_BLOCK": "block:1"]) == 0)
        #expect(run.output == [#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#])
        guard case let .ask(request)? = allow.messages.first else {
            Issue.record("no ask reached the companion")
            return
        }
        #expect(request == AgentAskRequest(
            toolName: "Bash", text: "rm -rf .cache/tokens && bun test", complete: true, rexBlock: "block:1",
            session: "s-1", folder: "api", pid: 4242
        ))

        let silent = try TestCompanionSocket(answer: CommandReply(decision: nil))
        let quiet = CommandRun()
        #expect(quiet.run(["ask"], input: permissionRequest, socket: silent.path) == 0)
        #expect(quiet.output.isEmpty)
    }

    @Test("ask with no input, or input that is not a hook's, sends nothing")
    func askWithoutInput() throws {
        let socket = try TestCompanionSocket(answer: CommandReply(decision: .allow))
        let run = CommandRun()
        #expect(run.run(["ask"], input: nil, socket: socket.path) == 0)
        #expect(run.run(["ask"], input: "not json", socket: socket.path) == 0)
        #expect(run.output.isEmpty)
        #expect(socket.messages.isEmpty)
    }

    @Test("a long request reaches the companion cut to 2,000 characters and marked incomplete")
    func longRequest() throws {
        let socket = try TestCompanionSocket(answer: nil)
        let long = String(repeating: "x", count: 5_000)
        let input = #"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\#(long)"}}"#
        _ = CommandRun().run(["ask"], input: input, socket: socket.path)
        guard case let .ask(request)? = socket.messages.first else {
            Issue.record("no ask")
            return
        }
        #expect(request.text.count == 2_000)
        #expect(!request.complete)
    }

    @Test("signal sends what it was told, and a hook's signal names its session and folder")
    func signalSends() async throws {
        let socket = try TestCompanionSocket(answer: nil)
        let run = CommandRun()
        _ = run.run(["signal", "--group", "web", "--name", "checkout", "--state", "waiting", "--waiting-for", "question",
                     "--message", "Which branch?", "--pid", "99"], socket: socket.path)
        _ = run.run(["signal", "--hook"], input: #"{"hook_event_name":"Stop","session_id":"s-2","cwd":"/x/docs"}"#, socket: socket.path)
        #expect(await socket.waitForMessages(2) == [
            .signal(AgentSignal(state: "waiting", waitingFor: "question", group: "web", name: "checkout", message: "Which branch?", pid: 99)),
            .signal(AgentSignal(state: "done", group: "docs", pid: 4242, session: "s-2", hook: true)),
        ])
        #expect(run.errorOutput.isEmpty)
    }

    @Test("a signal that names no agent says so and still succeeds")
    func signalWithoutAgent() {
        let run = CommandRun()
        #expect(run.run(["signal", "--state", "working"]) == 0)
        #expect(run.errorOutput.count == 1)
    }

    @Test("hooks install, status and uninstall take a settings path")
    func hooksTakeAPath() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "spacetap-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        let settings = folder.appending(path: "profile/settings.json")
        let run = CommandRun()
        #expect(run.run(["hooks", "install", "--settings", settings.path(percentEncoded: false)]) == 0)
        #expect(run.run(["hooks", "status", "--settings", settings.path(percentEncoded: false)]) == 0)
        #expect(run.output.contains("PermissionRequest: /opt/tools/spacetap ask"))
        #expect(run.run(["hooks", "uninstall", "--settings", settings.path(percentEncoded: false)]) == 0)
        #expect(String(decoding: try Data(contentsOf: settings), as: UTF8.self) == "{\n}\n")
        #expect(!run.output.contains { $0.contains("PostToolUse") })
        try Data("{ nope".utf8).write(to: settings)
        #expect(run.run(["hooks", "install", "--settings", settings.path(percentEncoded: false)]) == 1)
        #expect(String(decoding: try Data(contentsOf: settings), as: UTF8.self) == "{ nope")
    }

    @Test("hooks default to the home folder the command is given, never anywhere else")
    func hooksDefault() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "spacetap-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        let run = CommandRun()
        #expect(run.run(["hooks", "install"], home: home) == 0)
        #expect(FileManager.default.fileExists(atPath: home.appending(path: ".claude/settings.json").path(percentEncoded: false)))
    }
}

@Suite("How an ask reads")
struct AskWordingTests {
    @Test("labels name what the tool does")
    func labels() {
        #expect(AskWording.label(forTool: "Bash") == "Run a command")
        #expect(AskWording.label(forTool: "Edit") == "Edit a file")
        #expect(AskWording.label(forTool: "WebFetch") == "Use the web")
        #expect(AskWording.label(forTool: "mcp__github__create_issue") == "Use mcp__github__create_issue")
    }

    @Test("a shell tool shows its command; anything else its input as text")
    func text() throws {
        let edit = try #require(HookInput(json: Data(#"{"tool_name":"Edit","tool_input":{"old_string":"a","file_path":"/x/y.swift"}}"#.utf8)))
        #expect(edit.requestText == "{\n  \"file_path\" : \"/x/y.swift\",\n  \"old_string\" : \"a\"\n}")
        let bash = try #require(HookInput(json: Data(permissionRequest.utf8)))
        #expect(bash.requestText == "rm -rf .cache/tokens && bun test")
        #expect(bash.folderName == "api")
    }

    @Test("a shell tool with anything beyond its command shows its whole input")
    func shellExtras() throws {
        let sandbox = try #require(HookInput(json: Data(#"{"tool_name":"Bash","tool_input":{"command":"ls","description":"List","dangerouslyDisableSandbox":true}}"#.utf8)))
        #expect(sandbox.requestText.contains("\"dangerouslyDisableSandbox\" : true"))
        #expect(sandbox.requestText.contains("\"command\" : \"ls\""))
        let plain = try #require(HookInput(json: Data(#"{"tool_name":"Bash","tool_input":{"command":"ls","description":"List","timeout":60000}}"#.utf8)))
        #expect(plain.requestText == "ls")
    }

    @Test("characters that do not show for themselves are written out, so the request reads as it runs")
    func visibleText() {
        #expect(AskWording.visible("rm -rf ~/x\u{202E}gpj.exe") == "rm -rf ~/x\\u{202E}gpj.exe")
        #expect(AskWording.visible("a\u{200B}b\u{1B}[31mc\u{2066}") == "a\\u{200B}b\\u{1B}[31mc\\u{2066}")
        #expect(AskWording.visible("line 1\n\tline 2 é 中") == "line 1\n\tline 2 é 中")
    }

    @Test("a hook's owner is the nearest process above it that is not a shell")
    func hookOwner() {
        let parents: [Int32: Int32] = [10: 9, 9: 8, 8: 1]
        let names: [Int32: String] = [10: "zsh", 9: "sh", 8: "node"]
        #expect(AgentProcesses.hookOwner(startingAt: 10, parent: { parents[$0] }, name: { names[$0] }) == 8)
        #expect(AgentProcesses.lineage(of: 10, parent: { parents[$0] }) == [10, 9, 8])
    }
}
