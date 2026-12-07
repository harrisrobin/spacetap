import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let scaled = CGAffineTransform(scaleX: 0.97, y: 0.97)

@MainActor
@Test("a target shrinks and takes its pressed colour on touch down, and returns on release", .timeLimit(.minutes(1)))
func pressFeedback() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    let header = try panel.heading("1")
    let resting = header.backgroundColor
    header.sendActions(for: .touchDown)
    #expect(header.isPressed)
    #expect(header.transform == scaled)
    #expect(header.backgroundColor != resting)
    header.sendActions(for: .touchUpOutside)
    #expect(!header.isPressed)
    #expect(header.transform == .identity)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("with Reduce Motion on, a press changes colour and nothing shrinks", .timeLimit(.minutes(1)))
func pressWithReduceMotion() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.view.motion.reduceMotion = { true }
    panel.view.showTaps(.init(enabled: false))
    panel.view.showTaps(.init(enabled: true))
    let header = try panel.heading("1")
    let resting = header.backgroundColor
    header.sendActions(for: .touchDown)
    #expect(header.isPressed)
    #expect(header.transform == .identity)
    #expect(header.backgroundColor != resting)
    header.sendActions(for: .touchCancel)
}

@MainActor
@Test("while a tap is pending the others refuse presses at once and look unchanged; only after 400 ms without an answer do they fade, and the answer brings them back", .timeLimit(.minutes(1)))
func slowAnswerDims() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    let other = try panel.heading("1")
    #expect(!other.isEnabled)
    #expect(other.alpha == 1)
    #expect(try panel.heading("2").isPending)
    #expect(panel.previous.alpha == 1)

    await panel.clock.advance(to: .milliseconds(399))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(!panel.view.isWaitingForAnswer)
    #expect(other.alpha == 1)

    await panel.clock.advance(to: .milliseconds(400))
    await panelCondition { panel.view.isWaitingForAnswer }
    #expect(abs(other.alpha - 0.45) < 0.001)
    #expect(try panel.heading("2").alpha == 1)
    #expect(panel.previous.isWaiting)

    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { !panel.view.isWaitingForAnswer }
    #expect(try panel.heading("1").alpha == 1)
    #expect(!panel.previous.isWaiting)
}

@MainActor
@Test("an answer before 400 ms never dims anything", .timeLimit(.minutes(1)))
func quickAnswerNeverDims() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    var waited: [Bool] = []
    panel.view.waitingDidChange = { waited.append($0) }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    await panel.clock.advance(to: .milliseconds(200))
    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.isOnScreen("2") }
    await panel.clock.advance(to: .milliseconds(600))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(waited.isEmpty)
    #expect(try panel.heading("1").alpha == 1)
}

@MainActor
@Test("a press while the status is not Ready pulses the status control once and sends nothing", .timeLimit(.minutes(1)))
func refusedPressPulses() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: .health(macID: "mac-1", macName: "MacBook", reply: .init(
        requestID: 2, sessionID: tapUpdate(1, onScreen: "1").version.sessionID,
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000),
        map: .verified(version: tapUpdate(1, onScreen: "1").version, remainingMilliseconds: 6_000)
    )))
    await panel.status.waitFor("MacBook · Spaceman paused")
    let header = try panel.heading("1")
    // VoiceOver still hears it dimmed.
    #expect(!header.isAvailable)
    #expect(header.accessibilityTraits.contains(.notEnabled))
    header.sendActions(for: .touchDown)
    header.sendActions(for: .touchUpInside)
    #expect(panel.statusControl.pulseCount == 1)
    #expect(!header.isPressed)
    #expect(await panel.sender.taps.isEmpty)
    // A tile and an empty-line label do the same.
    panel.press(try panel.heading("2"))
    #expect(panel.statusControl.pulseCount == 2)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("while a tap is pending, a press elsewhere is refused without a pulse", .timeLimit(.minutes(1)))
func pendingPressDoesNotPulse() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    let other = try panel.heading("1")
    _ = other.accessibilityActivate()
    #expect(panel.statusControl.pulseCount == 0)
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("a keyboard switch on the Mac changes markers in place: nothing travels and every card keeps its place")
func mapChangeDoesNotMove() throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)
    hosted.show(ready, map: .shown(PanelFixture.desk(focus: 11)), taps: .init(enabled: true))
    let map = hosted.panel.liveMap
    let cells = map.cards?.cards.compactMap { card in map.card(forID: card.id).map { (card.id, $0, $0.frame) } } ?? []
    #expect(cells.count == 7)
    hosted.show(ready, map: .shown(PanelFixture.desk(focus: 12)), taps: .init(enabled: true))
    for (id, cell, frame) in cells {
        #expect(map.card(forID: id) === cell)
        #expect(cell.frame == frame)
    }
    let one = try #require(map.card(forWorkspace: "1", onDisplay: "display-main"))
    #expect(one.tileViews.map(\.tile.isFocused) == [false, true])
    // The focus change cross-fades the card it touched.
    #expect(one.contentView.layer.animation(forKey: kCATransition) is CATransition)
}

@MainActor
@Test("when the map appears after being hidden, cards fade in and taps work throughout")
func entranceKeepsTapsWorking() throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Mac locked", tone: .inactive), map: .hidden, taps: .init(enabled: false))
    var tapped: [TapTarget] = []
    hosted.panel.liveMap.onTap = { tapped.append($0) }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    let one = try #require(hosted.panel.liveMap.card(forWorkspace: "1", onDisplay: "display-main"))
    #expect(one.layer.animationKeys()?.isEmpty == false)
    let header = one.headerControl
    #expect(header.isAvailable && header.isUserInteractionEnabled && one.isUserInteractionEnabled)
    header.sendActions(for: .touchDown)
    header.sendActions(for: .touchUpInside)
    #expect(tapped == [.workspace(display: "display-main", label: "1")])
}
