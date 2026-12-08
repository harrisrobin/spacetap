import Foundation
import SpaceTapCommand
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// An invented permission hook's request.
private func hookInput(_ command: String = "rm -rf .cache/tokens && bun test auth --only integration", session: String = "s-1") -> String {
    let input: [String: Any] = [
        "session_id": session, "cwd": "/Users/someone/code/api", "hook_event_name": "PermissionRequest",
        "tool_name": "Bash", "tool_input": ["command": command],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: input), as: UTF8.self)
}

private let allowJSON = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#

/// A watching desk at Ready with answering on, a Rex agent in pane
/// `block:auth`, and the companion's socket in a temporary folder.
@MainActor
private struct AskDesk {
    var desk: AgentDesk
    let server: CommandSocketServer
    let path: String
    let command: BundledCommand
    let signals: SignalAgentSource

    static func make(answers: Bool = true, rexAgent: Bool = true) async throws -> AskDesk {
        let signals = SignalAgentSource(processEnds: TestProcessEnds(), lineage: { [$0] })
        var desk = await AgentDesk(signals: signals)
        desk.health.consoleSettings = { ConsoleFeatures(answers: answers) }
        if rexAgent {
            var agent = sourceAgent("rex-auth", name: "auth", .waiting, waitingFor: .permission, message: "Wants to run a command")
            agent.pane = "block:auth"
            await desk.send(AgentDeskFixture.report([agent]))
        }
        _ = await desk.ask()
        let path = try temporarySocketPath()
        let server = try #require(CompanionCommands.start(path: path, health: desk.health))
        return AskDesk(desk: desk, server: server, path: path, command: try BundledCommand(), signals: signals)
    }

    /// Starts `spacetap ask` as a hook in the Rex pane would.
    func ask(_ input: String = hookInput(), block: String? = "block:auth") throws -> (Process, Pipe) {
        try command.start(["ask"], socket: path, input: input, environment: block.map { ["REX_BLOCK": $0] } ?? [:])
    }

    /// Waits for the hook to end and returns what it printed.
    func finished(_ hook: (Process, Pipe)) async -> String {
        let (process, pipe) = hook
        let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        await Task.detached { process.waitUntilExit() }.value
        #expect(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func waitForAsk() async {
        await eventually("the ask reached the companion") { desk.health.asks.pending.count == 1 }
    }

    /// The ask as the iPad sees it on the agent's row.
    mutating func shownAsk() async -> (agent: Agent, ask: AgentAsk)? {
        let reply = await desk.ask()
        guard let agent = reply.agentUpdate?.agents.first(where: { $0.ask != nil }), let ask = agent.ask else { return nil }
        return (agent, ask)
    }

    func answer(_ id: String, _ answer: AskAnswer) async -> AskAnswerOutcome {
        let request = AskAnswerRequest(requestID: 90, askID: id, answer: answer, heldMap: desk.heldMap, agents: AgentListAsk(held: desk.heldAgents))
        return await desk.health.remoteAnswerRequested(request, observerID: "ipad").0
    }

    /// Moves the clock on while the iPad keeps watching, as its requests would.
    func advance(to instant: Duration) async {
        var now = await desk.clock.now()
        while now < instant {
            desk.health.renewRemoteDemand("ipad", at: now)
            now = min(instant, now + .seconds(5))
            await desk.clock.advance(to: now)
        }
    }

    func close() {
        server.stop()
        desk.finish()
    }
}

@MainActor
@Suite("Asks answered from the panel", .serialized, .timeLimit(.minutes(1)))
struct AskTests {
    @Test("an ask sits on its Rex agent's row with its label and text, and Allow reaches the hook once")
    func allowReachesTheHook() async throws {
        var desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        let (agent, ask) = try #require(await desk.shownAsk())
        #expect(agent.name == "auth")
        #expect(ask.label == "Run a command")
        #expect(ask.text == "rm -rf .cache/tokens && bun test auth --only integration")
        #expect(ask.complete)
        #expect(await desk.answer(ask.id, .allow) == .passed)
        #expect(await desk.finished(hook) == allowJSON)
        // A second answer to the same ask reaches nothing.
        #expect(await desk.answer(ask.id, .deny) == .alreadyAnswered)
        #expect(await desk.shownAsk()?.ask == nil)
    }

    @Test("Deny prints the hook's deny decision and nothing else")
    func denyReachesTheHook() async throws {
        var desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        let ask = try #require(await desk.shownAsk()).ask
        #expect(await desk.answer(ask.id, .deny) == .passed)
        #expect(await desk.finished(hook) == #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}"#)
    }

    @Test("with answering off, ask returns at once and prints nothing")
    func answeringOff() async throws {
        let desk = try await AskDesk.make(answers: false)
        defer { desk.close() }
        let started = ContinuousClock.now
        #expect(await desk.finished(try desk.ask()).isEmpty)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(desk.desk.health.asks.pending.isEmpty)
    }

    @Test("with the Mac locked, or no iPad watching, ask returns at once and prints nothing")
    func nobodyToAnswer() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        await desk.desk.session.setLocked(true)
        #expect(await desk.finished(try desk.ask()).isEmpty)
        await desk.desk.session.setLocked(false)
        desk.desk.finish()
        #expect(await desk.finished(try desk.ask()).isEmpty)
        #expect(desk.desk.health.asks.pending.isEmpty)
    }

    @Test("when the panel cannot be Ready, ask returns at once")
    func notReady() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        await desk.advance(to: .seconds(7))
        #expect(desk.desk.health.hasRemoteWatcher("ipad"))
        #expect(await desk.finished(try desk.ask()).isEmpty)
    }

    @Test("an answer that is not at Ready reaches nothing, and the ask stays")
    func answerNeedsReady() async throws {
        var desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        let ask = try #require(await desk.shownAsk()).ask
        await desk.advance(to: .seconds(7))
        #expect(await desk.answer(ask.id, .allow) == .notReady)
        #expect(desk.desk.health.asks.pending.count == 1)
        desk.desk.health.withdrawAsk(ask.id)
        #expect(await desk.finished(hook).isEmpty)
    }

    @Test("the hook going away withdraws its ask")
    func hookClosed() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        kill(hook.0.processIdentifier, SIGKILL)
        await Task.detached { hook.0.waitUntilExit() }.value
        await eventually("the ask was withdrawn") { desk.desk.health.asks.pending.isEmpty }
    }

    @Test("the source saying the agent no longer waits withdraws the ask, and spacetap exits printing nothing")
    func answeredAtTheTerminal() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        var working = sourceAgent("rex-auth", name: "auth", .working, message: "Running the tests")
        working.pane = "block:auth"
        await desk.desk.send(AgentDeskFixture.report([working]))
        #expect(await desk.finished(hook).isEmpty)
        #expect(desk.desk.health.asks.pending.isEmpty)
    }

    @Test("a later signal from the agent's pane withdraws its ask")
    func laterSignalFromThePane() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask(hookInput(session: "s-1"))
        await desk.waitForAsk()
        let signal = try await desk.command.run(
            ["signal", "--hook"], socket: desk.path,
            input: #"{"hook_event_name":"PostToolUse","session_id":"another-session","cwd":"/Users/someone/code/api"}"#,
            environment: ["REX_BLOCK": "block:auth"]
        )
        #expect(signal.status == 0)
        #expect(await desk.finished(hook).isEmpty)
    }

    @Test("a later signal from the agent's session withdraws its ask")
    func laterSignalFromTheSession() async throws {
        let desk = try await AskDesk.make(rexAgent: false)
        defer { desk.close() }
        let hook = try desk.ask(hookInput(session: "s-7"), block: nil)
        await desk.waitForAsk()
        let signal = try await desk.command.run(
            ["signal", "--hook"], socket: desk.path,
            input: #"{"hook_event_name":"Stop","session_id":"s-7","cwd":"/Users/someone/code/api"}"#
        )
        #expect(signal.status == 0)
        #expect(await desk.finished(hook).isEmpty)
    }

    @Test("an ask nobody answers ends at 120 seconds and leaves the terminal's prompt in charge")
    func timesOut() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        await desk.desk.clock.waitForSleeper(deadline: .seconds(120))
        await desk.advance(to: .seconds(119))
        #expect(desk.desk.health.asks.pending.count == 1)
        await desk.advance(to: .seconds(120))
        #expect(await desk.finished(hook).isEmpty)
    }

    @Test("locking the Mac withdraws every ask")
    func lockWithdraws() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        desk.desk.health.sessionLocked()
        #expect(await desk.finished(hook).isEmpty)
        #expect(desk.desk.health.asks.pending.isEmpty)
    }

    @Test("turning answering off withdraws every ask at once")
    func offWithdraws() async throws {
        let desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask()
        await desk.waitForAsk()
        desk.desk.health.consoleSettings = { .off }
        desk.desk.health.consoleSettingsChanged()
        #expect(await desk.finished(hook).isEmpty)
    }

    @Test("an ask from outside Rex is its session's own agent, grouped by its folder, and leaves with its ask")
    func askOutsideRex() async throws {
        var desk = try await AskDesk.make(rexAgent: false)
        defer { desk.close() }
        let hook = try desk.ask(hookInput(session: "s-9"), block: nil)
        await desk.waitForAsk()
        await eventually("the session's agent arrived") { desk.desk.health.agentRoster.agents.count == 1 }
        let (agent, ask) = try #require(await desk.shownAsk())
        #expect(agent.group == "api" && agent.name == "agent" && agent.state == .waiting && agent.waitingFor == .permission)
        #expect(await desk.answer(ask.id, .allow) == .passed)
        #expect(await desk.finished(hook) == allowJSON)
        await eventually("the agent left with its ask") { desk.desk.health.agentRoster.agents.isEmpty }
    }

    @Test("a request too long to send whole is cut to 2,000 characters and says so")
    func longRequest() async throws {
        var desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask(hookInput(String(repeating: "echo x; ", count: 600)))
        await desk.waitForAsk()
        let ask = try #require(await desk.shownAsk()).ask
        #expect(ask.text.count == 2_000 && !ask.complete)
        // Allow for it is refused by the Mac too, whatever a panel sends; Deny still works.
        #expect(await desk.answer(ask.id, .allow) == .refused)
        #expect(desk.desk.health.asks.pending.count == 1)
        #expect(await desk.answer(ask.id, .deny) == .passed)
        #expect(await desk.finished(hook) == #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}"#)
    }

    @Test("hidden characters in a request reach the panel written out")
    func hiddenCharacters() async throws {
        var desk = try await AskDesk.make()
        defer { desk.close() }
        let hook = try desk.ask(hookInput("cat notes\u{202E}txt.sh"))
        await desk.waitForAsk()
        let ask = try #require(await desk.shownAsk()).ask
        #expect(ask.text == "cat notes\\u{202E}txt.sh")
        desk.desk.health.withdrawAsk(ask.id)
        #expect(await desk.finished(hook).isEmpty)
    }
}

@MainActor
@Test("an answer crosses pinned TLS, and a revoked iPad's answer reaches nothing")
func answerTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.answer-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let answered = AnswerRecorder()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, _, _, _, _ in .init(requestID: requestID, sessionID: UUID(), workspace: .checking, mode: .unknown) },
            icon: { _ in nil },
            tap: { _, _ in fatalError("no tap") },
            answer: { request, _ in
                await answered.record(request)
                return (.passed, .init(requestID: request.requestID, sessionID: UUID(), workspace: .checking, mode: .unknown))
            }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }
    let request = AskAnswerRequest(requestID: 4, askID: "ask-1", answer: .allow, heldMap: nil, agents: nil)
    let response = try await PairingTLSClient().request(
        .answerAsk(deviceID: "ipad-1", credential: credential, request: request),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .askAnswered(_, _, outcome, reply) = response else {
        Issue.record("Expected an answer's reply")
        return
    }
    #expect(outcome == .passed && reply.requestID == 4)
    try await authority.revoke(deviceID: "ipad-1")
    _ = try await PairingTLSClient().request(
        .answerAsk(deviceID: "ipad-1", credential: credential, request: request),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    #expect(await answered.requests == [request])
}

actor AnswerRecorder {
    private(set) var requests: [AskAnswerRequest] = []
    func record(_ request: AskAnswerRequest) { requests.append(request) }
}
