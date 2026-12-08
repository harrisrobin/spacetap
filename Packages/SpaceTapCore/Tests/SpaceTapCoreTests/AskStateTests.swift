import Foundation
import Testing
@testable import SpaceTapCore

@Suite("Asks on the wire and the panel")
struct AskStateTests {
    @Test("an ask carries at most 2,000 characters and says when it was cut")
    func bounded() {
        let whole = AgentAsk(id: "a", label: "Run a command", text: "ls", complete: true)
        #expect(whole.complete && whole.spoken == "Run a command. ls")
        let long = AgentAsk(id: "a", label: "Edit a file", text: String(repeating: "x", count: 2_500), complete: true)
        #expect(long.text.count == 2_000 && !long.complete)
    }

    @Test("an agent from a Mac before asks has none, and an ask decodes whole")
    func decoding() throws {
        let old = try JSONDecoder().decode(Agent.self, from: Data(#"{"id":"a","group":"g","name":"n","stateAgeSeconds":0,"jumps":true}"#.utf8))
        #expect(old.ask == nil)
        let agent = Agent(id: "a", group: "g", name: "n", state: .waiting, message: nil, stateAgeSeconds: 0, jumps: true,
                          ask: AgentAsk(id: "ask-1", label: "Use the web", text: "https://example.com", complete: true))
        #expect(try JSONDecoder().decode(Agent.self, from: try JSONEncoder().encode(agent)) == agent)
    }

    @Test("the detail follows the first agent with an ask before any other")
    func askFirst() {
        let agents = [
            Agent(id: "w", group: "g", name: "w", state: .waiting, message: nil, stateAgeSeconds: 0, jumps: true),
            Agent(id: "a", group: "g", name: "a", state: .working, message: nil, stateAgeSeconds: 0, jumps: true,
                  ask: AgentAsk(id: "ask-1", label: "Run a command", text: "ls", complete: true)),
        ]
        #expect(AgentConsole(agents: agents, elapsedSeconds: 0, isStale: false).mostUrgentRowID == "a")
    }

    @Test("an answer that found its ask gone says Already answered for 5 seconds, over Ready")
    func alreadyAnswered() {
        let session = UUID()
        let version = SnapshotVersion(sessionID: session, revision: 1)
        var state = RemoteHealthState(macName: "MacBook")
        state.received(.init(
            requestID: 1, sessionID: session, workspace: .observed(remainingMilliseconds: 6_000),
            mode: .automatic(remainingMilliseconds: 6_000), map: .verified(version: version, remainingMilliseconds: 6_000),
            mapUpdate: LiveMapUpdate(version: version, map: WorkspaceMap(displays: []))
        ), at: .zero)
        #expect(state.label(at: .zero) == "MacBook · Ready")
        state.answerEnded(.passed, at: .zero)
        #expect(state.label(at: .zero) == "MacBook · Ready")
        state.answerEnded(.alreadyAnswered, at: .zero)
        #expect(state.label(at: .seconds(1)) == "MacBook · Already answered")
        #expect(state.status(at: .seconds(1)).tone == .attention)
        #expect(state.label(at: .milliseconds(5_100)) == "MacBook · Ready")
    }

    @Test("an answer names its ask, briefly")
    func wellFormed() {
        #expect(AskAnswerRequest(requestID: 1, askID: "ask-1", answer: .allow, heldMap: nil, agents: nil).isWellFormed)
        #expect(!AskAnswerRequest(requestID: 1, askID: "", answer: .allow, heldMap: nil, agents: nil).isWellFormed)
    }
}
