import Foundation
import Testing
@testable import SpaceTapCore

@Suite("Last lines")
struct LastLinesTests {
    @Test("the last 12 lines that are not blank, oldest first")
    func lastTwelve() {
        let screen = (1...20).map { "line \($0)" }.joined(separator: "\n\n   \n") + "\n\n"
        #expect(LastLines.from(screen: screen) == (9...20).map { "line \($0)" })
    }

    @Test("each line is cut to 200 characters")
    func cutTo200() {
        let long = String(repeating: "x", count: 450)
        #expect(LastLines.from(screen: long).first?.count == 200)
    }

    @Test("colour, cursor and title sequences and other controls are removed")
    func controlsRemoved() {
        let screen = "\u{1B}[1;32m✓\u{1B}[0m built\u{1B}]0;title\u{07} ok\r\nnext\u{1B}[2K\u{08}\u{00} line\u{202E}evil\tend"
        #expect(LastLines.from(screen: screen) == ["✓ built ok", "next lineevil    end"])
    }

    @Test("character-set choices, a lone ESC, eight-bit strings and invisible marks leave nothing behind")
    func moreControls() {
        let screen = "\u{1B}(Bplain\u{1B}\nnext\u{9D}0;secret title\u{07}shown\u{90}q\u{9C}\u{FEFF}x\u{2060}y"
        #expect(LastLines.from(screen: screen) == ["plain", "nextshownxy"])
    }

    @Test("a long line is cut at 200 characters as people count them, never inside one")
    func cutKeepsCharacters() {
        let line = String(repeating: "é", count: 150) + String(repeating: "👩‍👩‍👧", count: 100)
        let cut = LastLines.from(screen: line).first ?? ""
        #expect(cut.count == 200)
        #expect(cut.hasSuffix("👩‍👩‍👧"))
    }

    @Test("a reply carries lines only when it says it has them, at most 12")
    func replyShape() throws {
        let off = LastLinesReply(state: .off, agentID: "a", lines: ["leak"])
        #expect(off.lines.isEmpty && off.digest == nil)
        let many = LastLinesReply(state: .lines, agentID: "a", lines: (1...20).map(String.init))
        #expect(many.lines.count == 12)
        let decoded = try JSONDecoder().decode(LastLinesReply.self, from: try JSONEncoder().encode(many))
        #expect(decoded == many)
        // A state this panel does not know reads as unavailable.
        let future = try JSONDecoder().decode(LastLinesReply.self, from: Data(#"{"state":"later","agentID":"a","lines":["x"]}"#.utf8))
        #expect(future.state == .unavailable && future.lines.isEmpty)
    }

    @Test("a request never waits longer than a health hold")
    func requestWait() {
        #expect(LastLinesRequest(agentID: "a", held: nil, wait: .seconds(30)).wait == .seconds(2))
        #expect(!LastLinesRequest(agentID: String(repeating: "a", count: 65), held: nil).isWellFormed)
    }
}

@Suite("Console settings on the wire")
struct ConsoleFeaturesTests {
    private let session = UUID()

    private func reply(_ console: ConsoleFeatures?, locked: Bool = false, agents: Bool = true) -> RemoteHealthReply {
        let version = SnapshotVersion(sessionID: session, revision: 1)
        return RemoteHealthReply(
            requestID: 1, sessionID: session, workspace: .observed(remainingMilliseconds: 6_000),
            mode: .automatic(remainingMilliseconds: 6_000), macLocked: locked, holdsRequests: true,
            agents: agents ? .verified(version: version, remainingMilliseconds: 6_000) : nil,
            agentUpdate: agents ? AgentListUpdate(version: version, agents: [
                Agent(id: "a", group: "api", name: "auth", state: .working, message: nil, stateAgeSeconds: 0, jumps: true),
            ]) : nil,
            console: console
        )
    }

    @Test("settings ride with the agents, and never from a locked Mac or without agents")
    func ridesWithAgents() {
        #expect(reply(.init(lastLines: true)).console == .init(lastLines: true))
        #expect(reply(.init(lastLines: true), locked: true).console == nil)
        #expect(reply(.init(lastLines: true), agents: false).console == nil)
    }

    @Test("a reply from a Mac before last lines reads as both off")
    func olderMac() throws {
        var json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(reply(.init(lastLines: true)))) as! [String: Any]
        json["console"] = nil
        let decoded = try JSONDecoder().decode(RemoteHealthReply.self, from: try JSONSerialization.data(withJSONObject: json))
        #expect(decoded.console == nil)
        var state = RemoteHealthState(macName: "MacBook")
        state.received(decoded, at: .zero)
        #expect(state.consoleFeatures(at: .zero) == .off)
    }

    @Test("turning a setting on wakes a held request")
    func wakesHeld() {
        #expect(reply(.init(lastLines: true)).panelFacts(age: .zero) != reply(.off).panelFacts(age: .zero))
        #expect(reply(.off).panelFacts(age: .zero) != reply(.init(answers: true)).panelFacts(age: .zero))
        #expect(reply(.off).panelFacts(age: .zero) == reply(.off).panelFacts(age: .seconds(1)))
    }

    @Test("the panel shows the settings only while it lists agents")
    func panelFollows() {
        var state = RemoteHealthState(macName: "MacBook")
        state.received(reply(.init(lastLines: true, answers: true)), at: .zero)
        #expect(state.consoleFeatures(at: .zero) == .init(lastLines: true, answers: true))
        var locked = reply(nil, locked: true)
        locked = RemoteHealthReply(requestID: 2, sessionID: session, workspace: locked.workspace, mode: locked.mode, macLocked: true)
        state.received(locked, at: .seconds(1))
        #expect(state.consoleFeatures(at: .seconds(1)) == .off)
    }
}
