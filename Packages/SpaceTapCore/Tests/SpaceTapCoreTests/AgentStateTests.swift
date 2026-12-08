import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()
private let mapVersion = SnapshotVersion(sessionID: session, revision: 1)

private func agent(_ id: String, _ state: Agent.State?, age: Int64 = 0) -> Agent {
    Agent(id: id, group: "api", name: id, state: state, message: "Doing \(id)", stateAgeSeconds: age, jumps: true)
}

private func markedMap(_ mark: AgentMark?) -> WorkspaceMap {
    WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            .init(slotID: 1, app: .init(name: "Terminal", iconKey: nil), frame: .init(x: 0, y: 0, width: 1, height: 1),
                  isFocused: false, agentMark: mark),
        ], isOnScreen: true, isFullscreenLayout: false),
    ])])
}

private func reply(
    requestID: UInt64,
    agents: RemoteHealthReply.AgentEvidence?,
    agentUpdate: AgentListUpdate? = nil,
    mapUpdate: LiveMapUpdate? = nil,
    macLocked: Bool = false
) -> RemoteHealthReply {
    .init(
        requestID: requestID, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
        map: .verified(version: mapVersion, remainingMilliseconds: 6_000), mapUpdate: mapUpdate,
        macLocked: macLocked, holdsRequests: true, agents: agents, agentUpdate: agentUpdate
    )
}

@Suite("Agents on the panel")
struct AgentStateTests {
    let list = AgentListUpdate(version: .init(sessionID: session, revision: 1), agents: [agent("auth", .waiting, age: 60), agent("migrate", .working)])

    @Test("the panel holds the list a reply carries, asks with its version, and keeps it through replies without one")
    func holdsTheList() {
        var state = RemoteHealthState(macName: "MacBook")
        #expect(state.agentAsk == AgentListAsk(held: nil))
        state.received(reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 6_000), agentUpdate: list),
                       requestStartedAt: .seconds(10), at: .seconds(10))
        #expect(state.agents(at: .seconds(10)) == .listed(agents: list.agents, measuredAt: .seconds(10), stale: false))
        #expect(state.agentAsk == AgentListAsk(held: list.version))
        state.received(reply(requestID: 2, agents: .verified(version: list.version, remainingMilliseconds: 6_000)),
                       requestStartedAt: .seconds(12), at: .seconds(12))
        #expect(state.agents(at: .seconds(12)) == .listed(agents: list.agents, measuredAt: .seconds(10), stale: false))
    }

    @Test("stale agent data dims the console and takes the marks off the tiles at once")
    func staleListLosesMarks() {
        var state = RemoteHealthState(macName: "MacBook")
        let map = LiveMapUpdate(version: mapVersion, map: markedMap(.init(state: .waiting, count: 1)))
        state.received(reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 2_000), agentUpdate: list,
                             mapUpdate: map), requestStartedAt: .zero, at: .zero)
        #expect(state.map(at: .milliseconds(1_999)) == .shown(markedMap(.init(state: .waiting, count: 1))))
        // The Mac stopped hearing its source: the list stays, dimmed, and the marks go.
        #expect(state.agents(at: .seconds(2)) == .listed(agents: list.agents, measuredAt: .zero, stale: true))
        #expect(state.map(at: .seconds(2)) == .shown(markedMap(nil)))
        #expect(state.nextDeadline(after: .seconds(1)) == .seconds(2))
    }

    @Test("a silent Mac makes the list stale with everything else")
    func silenceMakesTheListStale() {
        var state = RemoteHealthState(macName: "MacBook")
        state.received(reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 60_000), agentUpdate: list),
                       requestStartedAt: .zero, at: .zero)
        #expect(state.agents(at: .seconds(6)) == .listed(agents: list.agents, measuredAt: .zero, stale: true))
    }

    @Test("no source, a locked Mac or an empty list means no console")
    func noConsole() {
        var state = RemoteHealthState(macName: "MacBook")
        state.received(reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 6_000), agentUpdate: list),
                       at: .zero)
        state.received(reply(requestID: 2, agents: nil), at: .seconds(1))
        #expect(state.agents(at: .seconds(1)) == .absent)
        #expect(state.agentAsk == AgentListAsk(held: nil))

        state.received(reply(requestID: 3, agents: .verified(version: list.version, remainingMilliseconds: 6_000), agentUpdate: list),
                       at: .seconds(2))
        state.received(reply(requestID: 4, agents: .verified(version: list.version, remainingMilliseconds: 6_000), macLocked: true),
                       at: .seconds(3))
        #expect(state.agents(at: .seconds(3)) == .absent)

        let empty = AgentListUpdate(version: .init(sessionID: session, revision: 2), agents: [])
        state.received(reply(requestID: 5, agents: .verified(version: empty.version, remainingMilliseconds: 6_000), agentUpdate: empty),
                       at: .seconds(4))
        #expect(state.agents(at: .seconds(4)) == .absent)
    }

    @Test("a new agent list wakes a held request, and its going stale does too")
    func agentsChangeThePanel() {
        let shown = reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 6_000))
        let newer = AgentListUpdate(version: .init(sessionID: session, revision: 2), agents: list.agents)
        #expect(reply(requestID: 2, agents: .verified(version: newer.version, remainingMilliseconds: 6_000), agentUpdate: newer)
            .changesPanel(from: shown, shownAge: .zero))
        #expect(!reply(requestID: 2, agents: .verified(version: list.version, remainingMilliseconds: 6_000))
            .changesPanel(from: shown, shownAge: .zero))
        #expect(reply(requestID: 2, agents: .verified(version: list.version, remainingMilliseconds: 0))
            .changesPanel(from: shown, shownAge: .zero))
        #expect(reply(requestID: 2, agents: nil).changesPanel(from: shown, shownAge: .zero))
    }

    @Test("a reply from a Mac before agents reads as no agents, and a panel before agents reads a newer reply")
    func olderPeers() throws {
        let older = """
        {"requestID":1,"sessionID":"\(session.uuidString)","workspace":{"checking":{}},"mode":{"unknown":{}},"map":{"reading":{}},"macLocked":false}
        """
        let decoded = try JSONDecoder().decode(RemoteHealthReply.self, from: Data(older.utf8))
        #expect(decoded.agents == nil && decoded.agentUpdate == nil)

        let newer = reply(requestID: 1, agents: .verified(version: list.version, remainingMilliseconds: 6_000), agentUpdate: list,
                          mapUpdate: .init(version: mapVersion, map: markedMap(.init(state: .failed, count: 2))))
        let earlier = try JSONDecoder().decode(EarlierReply.self, from: try JSONEncoder().encode(newer))
        #expect(earlier.mapUpdate?.map.displays.first?.workspaces.first?.tiles.count == 1)
    }

    @Test("a mark is the most urgent state among a window's agents, with its count, in words")
    func markWords() {
        #expect(AgentMark.mostUrgent(among: [.working, nil]) == nil)
        #expect(AgentMark.mostUrgent(among: [.done, .failed, .waiting, .failed]) == .init(state: .waiting, count: 1))
        #expect(AgentMark.mostUrgent(among: [.done, .failed, .failed])?.words == "2 failed")
        #expect(AgentMark(state: .done, count: 1).words == "1 done")
        #expect(AgentMark(state: .waiting, count: 1).spoken == "1 agent waiting")
        #expect(AgentMark(state: .failed, count: 3).spoken == "3 agents failed")
    }

    @Test("ages read now under a minute, then minutes, hours and days")
    func ages() {
        #expect([0, 59, 60, 3_599, 3_600, 86_399, 86_400 * 3].map(AgentAge.short) == ["now", "now", "1m", "59m", "1h", "23h", "3d"])
        #expect(AgentAge.spoken(61) == "1 minute ago")
        #expect(AgentAge.spoken(7_200) == "2 hours ago")
        #expect(AgentAge.spoken(5) == "just now")
    }

    @Test("a waiting need belongs only to a waiting agent, and a message is one line")
    func agentFields() {
        let working = Agent(id: "a", group: "g", name: "n", state: .working, waitingFor: .permission, message: " one\ntwo ", stateAgeSeconds: -4, jumps: false)
        #expect(working.waitingFor == nil)
        #expect(working.message == "one two")
        #expect(working.stateAgeSeconds == 0)
    }

    @Test("a tile's spoken label adds how many agents wait in it")
    func spokenMark() {
        let cards = LiveMapCards(map: markedMap(.init(state: .waiting, count: 1)))
        #expect(cards.cards.first?.tiles.first?.accessibilityLabel == "Workspace 1, Terminal, 1 of 1, full screen, 1 agent waiting")
        #expect(cards.cards.first?.tiles.first?.mark == .init(state: .waiting, count: 1))
    }
}

/// A reply as a panel from before agents decodes it.
private struct EarlierReply: Decodable {
    let requestID: UInt64
    let mapUpdate: EarlierUpdate?

    struct EarlierUpdate: Decodable {
        let map: EarlierMap
    }

    struct EarlierMap: Decodable {
        let displays: [EarlierDisplay]
    }

    struct EarlierDisplay: Decodable {
        let workspaces: [EarlierWorkspace]
    }

    struct EarlierWorkspace: Decodable {
        let tiles: [EarlierTile]
    }

    struct EarlierTile: Decodable {
        let slotID: UInt64?
        let frame: WorkspaceMapFrame
        let isFocused: Bool
    }
}
