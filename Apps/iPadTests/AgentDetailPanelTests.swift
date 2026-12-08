import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// Invented last lines for the reference picture's “api · auth”.
enum LinesFixture {
    static let auth = [
        "● Reading src/auth/session.ts and its tests",
        "● The refresh path never rotates the token.",
        "  Fixing rotate() and adding a test for it.",
        "● Edited src/auth/session.ts  (+18 -4)",
        "● Ran the auth tests",
        "  41 passed, 0 failed",
        "● The token cache is stale. I need to clear it",
        "  before the integration check.",
    ]
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

/// The panel with the five agents and the Mac's console settings.
@MainActor
func hostedDetail(
    width: CGFloat, features: ConsoleFeatures = .init(lastLines: true), agents: [Agent] = AgentFixture.five(),
    lines: AgentLinesState = .lines(agentID: "agent-auth", LinesFixture.auth)
) throws -> HostedPanel {
    let hosted = try HostedPanel(width: width)
    hosted.show(ready, map: .shown(consoleDesk()), taps: .init(enabled: true))
    hosted.panel.showAgents(AgentFixture.listed(agents))
    hosted.panel.agentConsole.showFeatures(features)
    hosted.panel.agentConsole.showLines(lines)
    hosted.window.layoutIfNeeded()
    return hosted
}

@MainActor
private func frame(of view: UIView, in hosted: HostedPanel) -> CGRect {
    view.convert(view.bounds, to: hosted.window)
}

/// Opens the sheet the bar shows and lays it out at the panel's width.
@MainActor
func openSheet(_ hosted: HostedPanel) throws -> AgentSheetViewController {
    hosted.panel.agentConsole.bar.sendActions(for: .touchUpInside)
    let sheet = try #require(hosted.panel.agentConsole.sheet)
    sheet.loadViewIfNeeded()
    sheet.view.frame = CGRect(x: 0, y: 0, width: hosted.window.bounds.width, height: 700)
    sheet.view.layoutIfNeeded()
    return sheet
}

// One at a time: each test puts a whole panel on screen, and a dozen at once
// leave the panel pictures elsewhere in the run no time to settle.
@MainActor
@Suite("The console's detail pane and last lines", .serialized)
struct AgentDetailPanelTests {
    @Test("with last lines on, the wide console is two panes 292 points tall: a 400 point list and the detail 12 points beside it")
    func twoPanes() async throws {
        let hosted = try hostedDetail(width: 1194)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        #expect(console.isTwoPane)
        let whole = frame(of: console, in: hosted)
        #expect(whole.height == 292)
        #expect(frame(of: hosted.panel.liveMap, in: hosted).maxY == whole.minY - 12)
        let list = frame(of: console.card, in: hosted)
        let detail = frame(of: console.detail, in: hosted)
        #expect(list.width == 400 && list.height == 292)
        #expect(detail.minX == list.maxX + 12 && detail.maxX == whole.maxX)
        // The list is one column of 46 point rows.
        let rows = console.rows.map { frame(of: $0, in: hosted) }
        #expect(Set(rows.map(\.minX)).count == 1)
        #expect(rows.allSatisfy { $0.height == 46 })
    }

    @Test("until the owner picks a row the selection follows the most urgent agent, and its lines show newest at the bottom")
    func followsTheMostUrgent() async throws {
        let hosted = try hostedDetail(width: 1194)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        #expect(console.selectedID == "agent-auth")
        #expect(console.detail.groupLabel.text == "api" && console.detail.nameLabel.text == "auth")
        #expect(console.row(forAgent: "agent-auth")?.isSelectedRow == true)
        #expect(console.row(forAgent: "agent-auth")?.backgroundColor == PanelTheme.tile)
        #expect(console.detail.linesView.shownText == LinesFixture.auth.joined(separator: "\n"))
        #expect(console.detail.linesView.label.font == PanelTheme.linesFont(console.traitCollection))
        // With nobody waiting, a failure takes the selection.
        var agents = AgentFixture.five(auth: .done)
        agents[4] = AgentFixture.agent("agent-guide", "docs", "guide", .failed, "Build failed")
        hosted.panel.showAgents(AgentFixture.listed(agents))
        #expect(console.selectedID == "agent-guide")
    }

    @Test("a tap on a row selects it, never jumps, and the selection then stays")
    func tapSelects() async throws {
        let hosted = try hostedDetail(width: 1194)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        var jumped: [TapTarget] = []
        console.onTap = { jumped.append($0) }
        var followed: [String?] = []
        console.followLines = { followed.append($0) }
        let row = try #require(console.row(forAgent: "agent-checkout"))
        row.sendActions(for: .touchUpInside)
        #expect(console.selectedID == "agent-checkout")
        #expect(jumped.isEmpty)
        #expect(followed == ["agent-checkout"])
        // Lines of the agent that was shown before are not shown for this one.
        #expect(console.detail.linesView.shownText == "Done · Opened pull request 212")
        hosted.panel.showAgents(AgentFixture.listed(AgentFixture.five(auth: .failed)))
        #expect(console.selectedID == "agent-checkout")
        #expect(row.accessibilityTraits.contains(.selected))
    }

    @Test("Jump to it is a jump to the selected agent, at Ready, and a 44 point target")
    func jumpToIt() async throws {
        let hosted = try hostedDetail(width: 1194)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        var jumped: [TapTarget] = []
        console.onTap = { jumped.append($0) }
        let jump = console.detail.jump
        #expect(jump.accessibilityLabel == "Jump to it")
        let target = frame(of: jump, in: hosted)
        #expect(target.height >= 44 && target.width >= 44)
        #expect(jump.accessibilityActivate())
        #expect(jumped == [.agent(id: "agent-auth")])
        // An agent with no tile that takes taps cannot be jumped to.
        var agents = AgentFixture.five()
        agents[1] = AgentFixture.agent("agent-auth", "api", "auth", .waiting, "Wants to run a command", jumps: false)
        hosted.panel.showAgents(AgentFixture.listed(agents))
        #expect(!jump.accessibilityActivate())
    }

    @Test("with last lines off but answers on, the agent's message sits where the lines would be")
    func messageInPlaceOfLines() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(answers: true), lines: .none)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        #expect(console.isTwoPane)
        #expect(console.detail.linesView.shownText == "Waiting · Wants to run a command")
        // Lines that arrive anyway are not shown.
        console.showLines(.lines(agentID: "agent-auth", ["secret"]))
        #expect(console.detail.linesView.shownText == "Waiting · Wants to run a command")
    }

    @Test("with both settings off the console keeps its list form, and rows jump as before")
    func bothOff() async throws {
        let hosted = try hostedDetail(width: 1194, features: .off)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        #expect(!console.isTwoPane && console.detail.isHidden)
        #expect(frame(of: console, in: hosted).height == AgentConsoleMetrics.cardHeight(rows: 3))
        var jumped: [TapTarget] = []
        console.onTap = { jumped.append($0) }
        #expect(console.rows[1].accessibilityActivate())
        #expect(jumped == [.agent(id: "agent-auth")])
        // Turning it on gives the detail pane; off again, the list.
        console.showFeatures(.init(lastLines: true))
        hosted.window.layoutIfNeeded()
        #expect(console.isTwoPane && frame(of: console, in: hosted).height == 292)
        console.showFeatures(.off)
        hosted.window.layoutIfNeeded()
        #expect(!console.isTwoPane)
    }

    @Test("in the sheet a tap opens the row in place with its lines and Jump to it")
    func sheetOpensInPlace() async throws {
        let hosted = try hostedDetail(width: 375)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        #expect(!console.isTwoPane)
        var followed: [String?] = []
        console.followLines = { followed.append($0) }
        let sheet = try openSheet(hosted)
        defer { sheet.dismiss(animated: false) }
        #expect(sheet.detail.isHidden)
        let row = try #require(console.row(forAgent: "agent-auth"))
        row.sendActions(for: .touchUpInside)
        sheet.view.layoutIfNeeded()
        #expect(!sheet.detail.isHidden)
        #expect(followed == ["agent-auth"])
        console.showLines(.lines(agentID: "agent-auth", LinesFixture.auth))
        sheet.view.layoutIfNeeded()
        #expect(sheet.detail.linesView.shownText == LinesFixture.auth.joined(separator: "\n"))
        #expect(sheet.detail.frame.minY >= row.frame.maxY)
        let next = try #require(console.row(forAgent: "agent-migrate"))
        #expect(next.frame.minY >= sheet.detail.frame.maxY)
        #expect(sheet.detail.jump.frame.height == 44)
        // Every line shows in the sheet: none is cut off.
        #expect(sheet.detail.linesView.label.frame.minY == 0)
        // Tapping it again closes it.
        row.sendActions(for: .touchUpInside)
        #expect(sheet.detail.isHidden)
        #expect(followed == ["agent-auth", nil])
    }

    @Test("the panel forgets lines when its console goes, and asks for none")
    func forgetsLines() async throws {
        let hosted = try hostedDetail(width: 1194)
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        var followed: [String?] = []
        console.followLines = { followed.append($0) }
        hosted.panel.showAgents(.absent)
        #expect(console.linesState == .none)
        #expect(followed == [nil])
    }

    @Test("pictures of the detail pane at 1194 points and a row opened in the sheet at 375")
    func detailPictures() async throws {
        // Each panel leaves the screen as soon as its picture is taken.
        do {
            let wide = try hostedDetail(width: 1194)
            defer { wide.close() }
            try await wide.picture(named: "console-lines-1194")
        }
        do {
            let narrow = try hostedDetail(width: 375)
            defer { narrow.close() }
            let console = narrow.panel.agentConsole
            console.bar.sendActions(for: .touchUpInside)
            let sheet = try #require(console.sheet)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while sheet.view.window == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(console.row(forAgent: "agent-auth")).sendActions(for: .touchUpInside)
            try await narrow.picture(named: "console-lines-375-sheet")
            sheet.dismiss(animated: false)
        }
    }
}
