import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

enum AskFixture {
    static let command = "rm -rf .cache/tokens && bun test auth --only integration"
    static let ask = AgentAsk(id: "ask-1", label: "Run a command", text: command, complete: true)

    /// The five agents with “api · auth” asking.
    static func agents(_ ask: AgentAsk? = ask) -> [Agent] {
        var agents = AgentFixture.five()
        agents[1] = Agent(
            id: "agent-auth", group: "api", name: "auth", state: .waiting, waitingFor: .permission,
            message: "Wants to run a command", stateAgeSeconds: 70, jumps: true, ask: ask
        )
        return agents
    }

    /// An edit whose request runs to many lines.
    static let longEdit = AgentAsk(
        id: "ask-2", label: "Edit a file",
        text: (1...14).map { "  \"line \($0)\" : \"replace the token cache with a rotating one\"" }.joined(separator: "\n"),
        complete: true
    )
}

/// Sleeps the test ends by hand: the buttons' 0.6 second wake.
@MainActor
final class HeldSleeps {
    private(set) var waits: [Duration] = []
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async {
        waits.append(duration)
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        let waiting = continuations
        continuations = []
        waiting.forEach { $0.resume() }
    }
}

/// Waits for the card's buttons to finish waking.
@MainActor
func waitUntilAwake(_ card: AgentAskCard) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !card.isAwake, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(card.isAwake)
}

@MainActor
private func frame(of view: UIView, in hosted: HostedPanel) -> CGRect {
    view.convert(view.bounds, to: hosted.window)
}

// One at a time: each test puts a whole panel on screen, and a dozen at once
// leave the panel pictures elsewhere in the run no time to settle.
@MainActor
@Suite("Asks on the panel", .serialized)
struct AskPanelTests {
    @Test("an ask sits at the foot of the detail pane with its label, its whole request, Deny and Allow, as pictured")
    func askInTheCard() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(lastLines: true, answers: true), agents: AskFixture.agents())
        defer { hosted.close() }
        let detail = hosted.panel.agentConsole.detail
        let card = detail.askCard
        #expect(!card.isHidden)
        #expect(card.titleLabel.text == "RUN A COMMAND" && card.titleLabel.textColor == PanelTheme.amber)
        #expect(card.textLabel.text == AskFixture.command)
        #expect(card.offersAllow && !card.allow.isHidden && card.tooLongLabel.isHidden)
        let cardFrame = frame(of: card, in: hosted)
        #expect(abs(cardFrame.maxY - (frame(of: detail, in: hosted).maxY - 14)) < 0.5)
        #expect(frame(of: detail.linesView, in: hosted).maxY <= cardFrame.minY - 12)
        for button in [card.deny, card.allow] {
            let target = frame(of: button, in: hosted)
            #expect(target.height == 44 && target.width >= 44)
            #expect(button.layer.cornerRadius == 14)
        }
        #expect(card.allow.backgroundColor == PanelTheme.mint)
        #expect(frame(of: card.deny, in: hosted).maxX < frame(of: card.allow, in: hosted).minX)
        // VoiceOver hears the label and the whole request before the buttons.
        #expect(card.spokenRequest == "Run a command. \(AskFixture.command)")
        #expect((card.accessibilityElements?.count ?? 0) == 3)
        // The selection follows the agent that asks.
        #expect(hosted.panel.agentConsole.selectedID == "agent-auth")
    }

    @Test("Allow and Deny wake 0.6 seconds after the ask appears; before that a press does nothing")
    func buttonsWake() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(answers: true), agents: AgentFixture.five())
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        let sleeps = HeldSleeps()
        console.sleepFor = { await sleeps.sleep($0) }
        var answers: [String] = []
        console.onAnswer = { id, answer in answers.append("\(id) \(answer.rawValue)") }
        hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents()))
        hosted.window.layoutIfNeeded()
        let card = console.detail.askCard
        #expect(!card.isAwake && card.offersAllow)
        #expect(abs(card.allow.alpha - 0.4) < 0.001 && abs(card.deny.alpha - 0.4) < 0.001)
        card.allow.sendActions(for: .touchUpInside)
        card.deny.sendActions(for: .touchUpInside)
        #expect(answers.isEmpty)
        #expect(card.allow.accessibilityTraits.contains(.notEnabled))
        await eventually { sleeps.waits == [.milliseconds(600)] }
        sleeps.release()
        await waitUntilAwake(card)
        card.allow.sendActions(for: .touchUpInside)
        #expect(answers == ["ask-1 allow"])
    }

    @Test("a request that does not fit in 8 lines, or that the Mac could not send whole, offers no Allow")
    func tooLong() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(answers: true), agents: AskFixture.agents(AskFixture.longEdit))
        defer { hosted.close() }
        let card = hosted.panel.agentConsole.detail.askCard
        #expect(!card.offersAllow && card.allow.isHidden)
        #expect(!card.tooLongLabel.isHidden && card.tooLongLabel.text == "Too long to answer here")
        #expect(!card.deny.isHidden && !card.jump.isHidden)
        await waitUntilAwake(card)
        var answers: [AskAnswer] = []
        hosted.panel.agentConsole.onAnswer = { _, answer in answers.append(answer) }
        card.allow.sendActions(for: .touchUpInside)
        #expect(answers.isEmpty)
        card.deny.sendActions(for: .touchUpInside)
        #expect(answers == [.deny])

        let cut = AgentAsk(id: "ask-3", label: "Run a command", text: "ls", complete: false)
        hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents(cut)))
        hosted.window.layoutIfNeeded()
        #expect(!card.offersAllow && !card.tooLongLabel.isHidden)
    }

    @Test("an answer needs Ready: otherwise a press is refused, to the panel's pulse, and sends nothing")
    func answerNeedsReady() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(answers: true), agents: AskFixture.agents())
        defer { hosted.close() }
        let console = hosted.panel.agentConsole
        await waitUntilAwake(console.detail.askCard)
        var answers: [AskAnswer] = []
        var refused = 0
        console.onAnswer = { _, answer in answers.append(answer) }
        console.onRefusedPress = { refused += 1 }
        hosted.panel.showTaps(.init(enabled: false))
        console.detail.askCard.allow.sendActions(for: .touchUpInside)
        #expect(answers.isEmpty && refused == 1)
        // While one answer is on its way, no other is sent.
        hosted.panel.showTaps(.init(enabled: true))
        console.showAnswering("ask-1")
        console.detail.askCard.deny.sendActions(for: .touchUpInside)
        #expect(answers.isEmpty)
    }

    @Test("in the sheet an opened row shows its ask with Deny, Jump to it and Allow in one row of equal buttons")
    func askInTheSheet() async throws {
        let hosted = try hostedDetail(width: 375, features: .init(lastLines: true, answers: true), agents: AskFixture.agents())
        defer { hosted.close() }
        let sheet = try openSheet(hosted)
        defer { sheet.dismiss(animated: false) }
        try #require(hosted.panel.agentConsole.row(forAgent: "agent-auth")).sendActions(for: .touchUpInside)
        sheet.view.layoutIfNeeded()
        let card = sheet.detail.askCard
        #expect(!card.isHidden && card.offersAllow)
        let frames = [card.deny, card.jump, card.allow].map(\.frame)
        #expect(Set(frames.map(\.width)).count == 1 && Set(frames.map(\.minY)).count == 1)
        #expect(frames[0].maxX < frames[1].minX && frames[1].maxX < frames[2].minX)
        #expect(sheet.detail.jump.isHidden)
        // Ten lines fit in the sheet where eight do not in the card.
        let tenLines = AgentAsk(id: "ask-4", label: "Edit a file", text: (1...9).map { "line \($0)" }.joined(separator: "\n"), complete: true)
        hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents(tenLines)))
        sheet.view.layoutIfNeeded()
        #expect(card.offersAllow)
    }

    @Test("at large text sizes Allow shows only when the whole ask fits below the header", arguments: [
        UIContentSizeCategory.large, .extraExtraExtraLarge,
    ])
    func fitsAtLargeSizes(size: UIContentSizeCategory) async throws {
        for lines in [1, 5, 8] {
            let ask = AgentAsk(id: "ask-\(lines)", label: "Run a command", text: (1...lines).map { "step \($0)" }.joined(separator: "\n"), complete: true)
            let hosted = try HostedPanel(width: 1194)
            defer { hosted.close() }
            hosted.window.traitOverrides.preferredContentSizeCategory = size
            hosted.show(RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(consoleDesk()), taps: .init(enabled: true))
            hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents(ask)))
            hosted.panel.agentConsole.showFeatures(.init(answers: true))
            hosted.window.layoutIfNeeded()
            let detail = hosted.panel.agentConsole.detail
            let card = detail.askCard
            #expect(hosted.panel.agentConsole.isTwoPane)
            if card.offersAllow {
                // Every line of it shows, and none of it sits under the header.
                #expect(card.frame.minY >= AgentConsoleMetrics.headerHeight + 12)
                #expect(card.frame.height == card.height(width: card.frame.width))
                #expect(card.textLabel.frame.maxY <= card.bounds.height)
            } else {
                #expect(!card.tooLongLabel.isHidden)
            }
        }
    }

    @Test("at the largest accessibility size a short request in a short sheet offers no Allow")
    func accessibilitySheet() async throws {
        let ask = AgentAsk(id: "ask-5", label: "Run a command", text: (1...5).map { "step \($0)" }.joined(separator: "\n"), complete: true)
        let hosted = try HostedPanel(width: 834)
        defer { hosted.close() }
        hosted.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        hosted.show(RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(consoleDesk()), taps: .init(enabled: true))
        hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents(ask)))
        hosted.panel.agentConsole.showFeatures(.init(answers: true))
        hosted.window.layoutIfNeeded()
        // At accessibility sizes the console is the bar at any width.
        #expect(!hosted.panel.agentConsole.isCard)
        let sheet = try openSheet(hosted)
        defer { sheet.dismiss(animated: false) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while sheet.view.window == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(hosted.panel.agentConsole.row(forAgent: "agent-auth")).sendActions(for: .touchUpInside)
        sheet.view.frame.size.height = 300
        sheet.view.layoutIfNeeded()
        let card = sheet.detail.askCard
        card.layoutIfNeeded()
        #expect(card.maxHeight < 300)
        #expect(!card.offersAllow && card.allow.isHidden && !card.tooLongLabel.isHidden)
        // Given the room, the same request offers Allow.
        sheet.view.frame.size.height = 2_000
        sheet.view.layoutIfNeeded()
        sheet.view.layoutIfNeeded()
        #expect(card.offersAllow == (card.height(width: card.bounds.width) <= sheet.scrollView.bounds.height))
    }

    @Test("with stage 3: a held tile leaves the two-pane console, its lines and its ask as they were, and the Undo capsule sits clear of it", arguments: [1194.0, 375])
    func withMoves(width: Double) async throws {
        let hosted = try HostedPanel(width: width)
        defer { hosted.close() }
        hosted.show(RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(namedDesk().movingWindows(true)), taps: .init(enabled: true))
        hosted.panel.showAgents(AgentFixture.listed(AskFixture.agents()))
        hosted.panel.agentConsole.showFeatures(.init(lastLines: true, answers: true))
        hosted.panel.agentConsole.showLines(.lines(agentID: "agent-auth", LinesFixture.auth))
        hosted.window.layoutIfNeeded()
        let console = hosted.panel.agentConsole
        let map = hosted.panel.liveMap
        func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: hosted.window) }
        let consoleBefore = frame(console)
        let mapBefore = frame(map)
        let shown = console.isTwoPane ? console.detail.askCard : nil
        let offered = shown?.offersAllow

        // A tile held for a move changes nothing in the console.
        let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
        #expect(map.beginMove(from: safari))
        hosted.window.layoutIfNeeded()
        #expect(frame(console) == consoleBefore && frame(map) == mapBefore)
        #expect(console.alpha == 1)
        if let shown {
            #expect(!shown.isHidden && shown.offersAllow == offered)
            #expect(console.detail.linesView.shownText == LinesFixture.auth.joined(separator: "\n"))
        }
        map.endMove(droppedAt: nil)

        // The Undo capsule after a move overlaps neither the console nor the top bar's controls.
        hosted.panel.showMoved(MovedNotice(appName: "Safari", label: "4", undo: UUID(), until: .seconds(8)))
        hosted.window.layoutIfNeeded()
        let capsule = frame(hosted.panel.movedCapsule)
        #expect(!hosted.panel.movedCapsule.isHidden)
        #expect(!capsule.intersects(frame(console)))
        #expect(!capsule.intersects(frame(hosted.panel.statusControl)))
        #expect(!capsule.intersects(frame(hosted.panel.previousWorkspace)))
        #expect(frame(console) == consoleBefore)
    }

    @Test("an ask that leaves fades out in 200 ms and the lines take its place")
    func askLeaves() async throws {
        let hosted = try hostedDetail(width: 1194, features: .init(lastLines: true, answers: true), agents: AskFixture.agents())
        defer { hosted.close() }
        let detail = hosted.panel.agentConsole.detail
        let sleeps = HeldSleeps()
        hosted.panel.agentConsole.sleepFor = { await sleeps.sleep($0) }
        hosted.panel.showAgents(AgentFixture.listed(AgentFixture.five()))
        await eventually { sleeps.waits == [.milliseconds(200)] }
        #expect(!detail.askCard.isHidden)
        sleeps.release()
        await eventually { detail.askCard.isHidden }
        hosted.window.layoutIfNeeded()
        #expect(abs(detail.linesView.frame.maxY - (detail.bounds.height - 14)) < 0.5)
    }
}

/// Polls, in real time, for something the test expects to happen.
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

@MainActor
@Suite("Answers from the panel", .timeLimit(.minutes(1)))
struct AnswerControllerTests {
    private func ready() async throws -> LinesPanel { try await LinesPanel.ready(.init(answers: true)) }

    private func answered(_ panel: LinesPanel, requestID: UInt64, _ outcome: AskAnswerOutcome) -> PairingWireResponse {
        guard case let .health(macID, macName, reply) = panel.health(requestID: requestID, .init(answers: true), sendingMap: false) else {
            fatalError("health returns a health reply")
        }
        return .askAnswered(macID: macID, macName: macName, outcome: outcome, reply: reply)
    }

    @Test("an answer is sent once, naming the ask, and a gone ask says Already answered for 5 seconds")
    func alreadyAnswered() async throws {
        let panel = try await ready()
        defer { panel.controller.stop() }
        panel.controller.answer("ask-1", .allow)
        panel.controller.answer("ask-1", .allow)
        await panel.sender.waitForRequests(2)
        guard case let .answerAsk(_, _, request)? = await panel.sender.requests.last else {
            Issue.record("no answer was sent")
            return
        }
        #expect(request.askID == "ask-1" && request.answer == .allow)
        await panel.sender.succeedRequest(2, response: answered(panel, requestID: 2, .alreadyAnswered))
        await panel.status.waitFor("MacBook · Already answered")
        #expect(await panel.sender.requests.count { if case .answerAsk = $0 { true } else { false } } == 1)
        await panel.clock.advance(to: .seconds(5))
        await panel.status.waitFor("MacBook · Ready", count: 2)
    }

    @Test("an answer that arrives after the panel stopped waiting changes nothing")
    func lateAnswer() async throws {
        let panel = try await ready()
        defer { panel.controller.stop() }
        var answering: [String?] = []
        panel.controller.answerDidChange = { answering.append($0) }
        panel.controller.answer("ask-1", .deny)
        await panel.sender.waitForRequests(2)
        await panel.clock.advance(to: .seconds(4))
        // At the deadline the panel gives up on the answer's exchange: it is
        // cancelled, so a reply arriving after it has nowhere to land.
        await panel.sender.waitForCancellations(1)
        #expect(answering == ["ask-1", nil])
        await panel.sender.succeedRequest(2, response: answered(panel, requestID: 2, .alreadyAnswered))
        // The next health reply is taken in and shown; the late one never was.
        await panel.sender.waitForRequests(3)
        guard case .health? = await panel.sender.requests.last else {
            Issue.record("the panel sent something other than a health request after giving up")
            return
        }
        let shown = panel.status.values.count { $0 == "MacBook · Ready" }
        await panel.sender.succeedRequest(3, response: panel.health(requestID: 3, .init(answers: true), sendingMap: false))
        await panel.status.waitFor("MacBook · Ready", count: shown + 1)
        #expect(!panel.status.values.contains("MacBook · Already answered"))
        #expect(await panel.sender.requests.count { if case .answerAsk = $0 { true } else { false } } == 1)
    }
}

@MainActor
@Test("pictures of an ask in the detail pane, a request too long to answer, and an ask in the sheet")
func askPictures() async throws {
    // Each panel leaves the screen as soon as its picture is taken.
    do {
        let wide = try hostedDetail(width: 1194, features: .init(lastLines: true, answers: true), agents: AskFixture.agents())
        defer { wide.close() }
        await waitUntilAwake(wide.panel.agentConsole.detail.askCard)
        try await wide.picture(named: "console-detail-1194")
    }
    do {
        let long = try hostedDetail(width: 1194, features: .init(lastLines: true, answers: true), agents: AskFixture.agents(AskFixture.longEdit))
        defer { long.close() }
        try await long.picture(named: "console-ask-too-long-1194")
    }
    do {
        let narrow = try hostedDetail(width: 375, features: .init(lastLines: true, answers: true), agents: AskFixture.agents())
        defer { narrow.close() }
        let console = narrow.panel.agentConsole
        console.bar.sendActions(for: .touchUpInside)
        let sheet = try #require(console.sheet)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while sheet.view.window == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(console.row(forAgent: "agent-auth")).sendActions(for: .touchUpInside)
        await waitUntilAwake(sheet.detail.askCard)
        try await narrow.picture(named: "console-detail-375-sheet")
        sheet.dismiss(animated: false)
    }
    do {
        let longNarrow = try hostedDetail(width: 375, features: .init(lastLines: true, answers: true), agents: AskFixture.agents(AskFixture.longEdit))
        defer { longNarrow.close() }
        let longConsole = longNarrow.panel.agentConsole
        longConsole.bar.sendActions(for: .touchUpInside)
        let longSheet = try #require(longConsole.sheet)
        let longDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while longSheet.view.window == nil, ContinuousClock.now < longDeadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(longConsole.row(forAgent: "agent-auth")).sendActions(for: .touchUpInside)
        try await longNarrow.picture(named: "console-ask-too-long-375-sheet")
        longSheet.dismiss(animated: false)
    }
}
