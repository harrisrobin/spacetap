import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// The five invented agents of the reference pictures.
enum AgentFixture {
    static let session = PanelFixture.session

    static func agent(_ id: String, _ group: String, _ name: String, _ state: Agent.State?, _ message: String, age: Int64 = 0,
                      waitingFor: Agent.WaitingFor? = nil, jumps: Bool = true) -> Agent {
        Agent(id: id, group: group, name: name, state: state, waitingFor: waitingFor, message: message, stateAgeSeconds: age, jumps: jumps)
    }

    static func five(auth: Agent.State = .waiting) -> [Agent] {
        [
            agent("agent-panel", "spacetap", "panel", .working, "Editing LiveMapView.swift"),
            agent("agent-auth", "api", "auth", auth, "Wants to run a command", age: 70, waitingFor: .permission),
            agent("agent-migrate", "api", "migrate", .working, "Running migrations"),
            agent("agent-checkout", "web", "checkout", .done, "Opened pull request 212", age: 245),
            agent("agent-guide", "docs", "guide", .working, "Writing the setup page"),
        ]
    }

    static func listed(_ agents: [Agent] = five(), stale: Bool = false) -> AgentConsoleState {
        .listed(agents: agents, measuredAt: .zero, stale: stale)
    }
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

@MainActor
private func hostedConsole(width: CGFloat, agents: AgentConsoleState = AgentFixture.listed(), map: WorkspaceMap? = nil) throws -> HostedPanel {
    let hosted = try HostedPanel(width: width)
    hosted.show(ready, map: .shown(map ?? consoleDesk()), taps: .init(enabled: true))
    hosted.panel.showAgents(agents)
    hosted.window.layoutIfNeeded()
    return hosted
}

@MainActor
private func frame(of view: UIView, in hosted: HostedPanel) -> CGRect {
    view.convert(view.bounds, to: hosted.window)
}

@MainActor
@Test("at 900 points and wider the console is a card under the map, two columns of 46 point rows, first column first")
func consoleCard() async throws {
    let hosted = try hostedConsole(width: 1194)
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(console.isCard && !console.card.isHidden && console.bar.isHidden)
    let card = frame(of: console, in: hosted)
    #expect(card.height == AgentConsoleMetrics.cardHeight(rows: 3))
    #expect(card.minX == 24 && card.maxX == 1194 - 24)
    // The map ends 12 points above the card.
    #expect(frame(of: hosted.panel.liveMap, in: hosted).maxY == card.minY - 12)
    #expect(card.maxY <= hosted.window.bounds.height - 16)

    let rows = console.rows
    #expect(rows.map(\.row.group) == ["spacetap", "api", "api", "web", "docs"])
    let frames = rows.map { frame(of: $0, in: hosted) }
    #expect(frames.allSatisfy { $0.height == 46 })
    #expect(frames[0].minX == frames[1].minX && frames[1].minX == frames[2].minX)
    #expect(frames[3].minX > frames[0].maxX && frames[3].minY == frames[0].minY)
    #expect(frames[1].minY == frames[0].maxY + 2)
    #expect(console.summaryLabel.attributedText?.string == "1 waiting · 1 done")
    #expect(console.titleLabel.text == "Agents")
    #expect(rows[1].messageColor == PanelTheme.amber && rows[1].dotColor == PanelTheme.amber)
    #expect(rows[3].dotColor == PanelTheme.text && rows[0].messageColor == PanelTheme.secondaryText)
    #expect(rows.map { $0.ageText } == ["now", "1m", "now", "4m", "now"])
}

@MainActor
@Test("under 900 points the console is one 52 point bar, and the bar opens a sheet with the same rows", arguments: [834.0, 375])
func consoleBar(width: Double) async throws {
    let hosted = try hostedConsole(width: width)
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(!console.isCard && console.card.isHidden && !console.bar.isHidden)
    let bar = frame(of: console.bar, in: hosted)
    #expect(bar.height == 52)
    #expect(bar.minX == (width < 500 ? 16 : 24))
    #expect(frame(of: hosted.panel.liveMap, in: hosted).maxY == bar.minY - 12)
    #expect(console.bar.leadText == "1 waiting" && console.bar.leadColor == PanelTheme.amber)
    #expect(console.bar.totalText == "5 agents")
    #expect(console.bar.accessibilityValue == "1 waiting, 5 agents")

    console.bar.sendActions(for: .touchUpInside)
    let sheet = try #require(console.sheet)
    sheet.loadViewIfNeeded()
    sheet.view.frame = CGRect(x: 0, y: 0, width: width, height: 600)
    sheet.view.layoutIfNeeded()
    #expect(sheet.rows.count == 5)
    #expect(sheet.rows.allSatisfy { $0.superview === sheet.scrollView })
    #expect(Set(sheet.rows.map(\.frame.minX)).count == 1)
    sheet.dismiss(animated: false)
}

@MainActor
@Test("at accessibility text sizes the console is a bar at any width")
func consoleBarAtAccessibilitySizes() async throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    hosted.show(ready, map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    hosted.panel.showAgents(AgentFixture.listed())
    hosted.window.layoutIfNeeded()
    #expect(!hosted.panel.agentConsole.isCard)
    #expect(frame(of: hosted.panel.agentConsole.bar, in: hosted).height >= 52)
}

@MainActor
@Test("with no agents, or no source, there is no console and the map takes the whole panel")
func noConsole() async throws {
    let hosted = try hostedConsole(width: 1194, agents: .absent)
    defer { hosted.close() }
    #expect(hosted.panel.agentConsole.isHidden)
    #expect(frame(of: hosted.panel.liveMap, in: hosted).maxY == hosted.window.bounds.height)
    hosted.panel.showAgents(AgentFixture.listed())
    hosted.window.layoutIfNeeded()
    #expect(!hosted.panel.agentConsole.isHidden)
    hosted.panel.showAgents(.absent)
    hosted.window.layoutIfNeeded()
    #expect(frame(of: hosted.panel.liveMap, in: hosted).maxY == hosted.window.bounds.height)
}

@MainActor
@Test("stale agent data dims the console and its summary reads Not updating")
func staleConsole() async throws {
    let hosted = try hostedConsole(width: 1194, agents: AgentFixture.listed(stale: true))
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(abs(console.alpha - PanelTheme.waitingAlpha) < 0.001)
    #expect(console.summaryLabel.attributedText?.string == "Not updating")
    #expect(console.card.accessibilityLabel == "Agents, Not updating")
    hosted.panel.showAgents(AgentFixture.listed())
    #expect(console.summaryLabel.attributedText?.string == "1 waiting · 1 done")
}

@MainActor
@Test("rows keep their order as states change, and a new row fades in")
func rowsKeepTheirOrder() async throws {
    let hosted = try hostedConsole(width: 1194)
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    let before = console.rows.map { frame(of: $0, in: hosted) }
    hosted.panel.showAgents(AgentFixture.listed(AgentFixture.five(auth: .failed)))
    hosted.window.layoutIfNeeded()
    #expect(console.rows.map { frame(of: $0, in: hosted) } == before)
    #expect(console.rows[1].messageColor == PanelTheme.red)
    #expect(console.rows[1].layer.animation(forKey: kCATransition)?.duration == PanelTheme.Duration.agentState)

    let six = AgentFixture.five() + [AgentFixture.agent("agent-search", "web", "search", .working, "Indexing")]
    hosted.panel.showAgents(AgentFixture.listed(six))
    hosted.window.layoutIfNeeded()
    let added = try #require(console.row(forAgent: "agent-search"))
    #expect(added.layer.animationKeys()?.isEmpty == false)
    #expect(console.rows.map(\.row.id).prefix(5) == AgentFixture.five().map(\.id)[...])
}

@MainActor
@Test("more than ten agents scroll inside a card five rows tall")
func manyAgentsScroll() async throws {
    let twelve = (1...12).map { AgentFixture.agent("agent-\($0)", "group", "agent \($0)", .working, "Working") }
    let hosted = try hostedConsole(width: 1194, agents: AgentFixture.listed(twelve))
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(frame(of: console, in: hosted).height == AgentConsoleMetrics.cardHeight(rows: 5))
    #expect(console.scrollView.contentSize.height > console.scrollView.bounds.height)
    #expect(console.rows.filter { $0.frame.minX == 0 }.count == 6)
}

@MainActor
@Test("VoiceOver reads the console as a group with its summary, and each row with name, state, message and age")
func consoleAccessibility() async throws {
    let hosted = try hostedConsole(width: 1194)
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(console.card.accessibilityContainerType == .semanticGroup)
    #expect(console.card.accessibilityLabel == "Agents, 1 waiting, 1 done")
    #expect(console.rows[1].accessibilityLabel == "api, auth. Waiting. Wants to run a command. 1 minute ago")
    #expect(console.rows[0].accessibilityLabel == "spacetap, panel. Working. Editing LiveMapView.swift. just now")
    #expect((console.card.accessibilityElements as? [UIView])?.count == 5)
}

@MainActor
@Test("every console target is at least 44 points on each side")
func consoleTargets() async throws {
    for width in [1194.0, 375] {
        let hosted = try hostedConsole(width: width)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        let targets: [UIView] = console.isCard ? console.rows : [console.bar]
        for target in targets {
            let frame = frame(of: target, in: hosted)
            #expect(frame.width >= 44 && frame.height >= 44)
        }
    }
}

@MainActor
@Test("pictures of the console at 1194 and 375 points, its sheet, and a stale console")
func consolePictures() async throws {
    let wide = try hostedConsole(width: 1194)
    defer { wide.close() }
    try await wide.picture(named: "console-1194")

    let narrow = try hostedConsole(width: 375)
    defer { narrow.close() }
    try await narrow.picture(named: "console-375")

    let stale = try hostedConsole(width: 1194, agents: AgentFixture.listed(stale: true))
    defer { stale.close() }
    try await stale.picture(named: "console-1194-stale")
}

@MainActor
@Test("a picture of the sheet the bar opens at 375 points")
func consoleSheetPicture() async throws {
    let narrow = try hostedConsole(width: 375)
    defer { narrow.close() }
    narrow.panel.agentConsole.bar.sendActions(for: .touchUpInside)
    let sheet = try #require(narrow.panel.agentConsole.sheet)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while sheet.view.window == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try await narrow.picture(named: "console-375-sheet")
    sheet.dismiss(animated: false)
}

@MainActor
@Test("a row says its state in words too: a failed agent with no message reads Failed")
func rowsSayTheirState() async throws {
    var agents = AgentFixture.five()
    agents.append(Agent(id: "agent-silent", group: "ops", name: "deploy", state: .failed, message: nil, stateAgeSeconds: 0, jumps: true))
    let hosted = try hostedConsole(width: 1194, agents: AgentFixture.listed(agents))
    defer { hosted.close() }
    let console = hosted.panel.agentConsole
    #expect(console.row(forAgent: "agent-silent")?.messageText == "Failed")
    #expect(console.row(forAgent: "agent-auth")?.messageText == "Waiting · Wants to run a command")
    #expect(console.row(forAgent: "agent-checkout")?.messageText == "Done · Opened pull request 212")
    // Working shows no colour and needs no word beside its message.
    #expect(console.row(forAgent: "agent-panel")?.messageText == "Editing LiveMapView.swift")
}
