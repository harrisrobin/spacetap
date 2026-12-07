import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let session = UUID()

/// Workspace 1 holds Notes and is on screen; Workspace 2 is empty; Workspace 3's
/// tiles are unknown. Per-display workspaces on a side display are view only.
func tapMap(onScreen: String, withSide: Bool = false) -> WorkspaceMap {
    var displays: [WorkspaceMapDisplay] = [
        .init(id: "display-main", name: "Studio", workspaces: [
            .init(label: "1", tileDetailsAvailable: true, tiles: [
                .init(slotID: 11, app: .init(name: "Notes", iconKey: nil), frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false),
            ], isOnScreen: onScreen == "1", isFullscreenLayout: false),
            .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: onScreen == "2", isFullscreenLayout: false),
            .init(label: "3", tileDetailsAvailable: false, tiles: [], isOnScreen: onScreen == "3", isFullscreenLayout: false),
        ]),
    ]
    if withSide {
        displays.append(.init(id: "display-side", name: "Side", workspaces: [
            .init(label: "1", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false, acceptsTaps: false),
        ]))
    }
    return WorkspaceMap(displays: displays)
}

func tapUpdate(_ revision: UInt64, onScreen: String, withSide: Bool = false) -> LiveMapUpdate {
    .init(version: .init(sessionID: session, revision: revision), map: tapMap(onScreen: onScreen, withSide: withSide))
}

func tapReply(
    requestID: UInt64,
    outcome: TapOutcome,
    _ update: LiveMapUpdate,
    sending: Bool = true
) -> PairingWireResponse {
    guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, update, sending: sending) else {
        fatalError("verifiedResponse returns a health reply")
    }
    return .tap(macID: macID, macName: macName, outcome: outcome, reply: reply)
}

/// The panel's map and the health controller, wired as the panel wires them.
@MainActor
struct TapPanel {
    let window: UIWindow
    let view: LiveMapView
    let previous: PreviousWorkspaceButton
    let controller: RemoteHealthController
    let clock: TestRemoteHealthClock
    let sender: ControlledHealthSender
    let status: StatusRecorder
    let announcements: AnnouncementRecorder
    let statusControl: StatusControl

    static func ready(_ update: LiveMapUpdate = tapUpdate(1, onScreen: "1")) async throws -> TapPanel {
        let clock = TestRemoteHealthClock()
        let sender = ControlledHealthSender()
        let statusRecorder = StatusRecorder()
        let announcements = AnnouncementRecorder()
        let (window, view) = try hostedMapView(width: 600)
        let controller = makeController(clock: clock, sender: sender, recorder: statusRecorder)
        controller.mapDidChange = { presentation in
            switch presentation {
            case .hidden: view.show(nil)
            case let .shown(map), let .dimmed(map): view.show(LiveMapCards(map: map))
            }
            view.layoutIfNeeded()
        }
        let previous = PreviousWorkspaceButton()
        previous.onPress = { controller.tap(.previousWorkspace) }
        controller.tapsDidChange = { taps in
            view.showTaps(taps)
            previous.show(taps)
            view.layoutIfNeeded()
        }
        controller.announce = { announcements.record($0) }
        view.onTap = { controller.tap($0) }
        let status = StatusControl()
        view.onRefusedPress = { status.pulse() }
        view.waitingDidChange = { previous.isWaiting = $0 }
        // The slow-answer dim waits on the test's clock.
        view.sleepFor = { [clock] duration in try await clock.sleep(until: clock.now + duration) }
        controller.start()
        await sender.waitForRequests(1)
        await clock.waitForSleep(at: .seconds(3))
        await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update))
        await statusRecorder.waitFor("MacBook · Ready")
        return TapPanel(
            window: window, view: view, previous: previous, controller: controller, clock: clock,
            sender: sender, status: statusRecorder, announcements: announcements, statusControl: status
        )
    }

    /// The control that selects a workspace: its card's header, or its label on the empty line.
    func heading(_ label: String, on display: String = "display-main") throws -> LiveMapTargetControl {
        try #require(view.workspaceTarget(label, onDisplay: display))
    }

    /// Whether the workspace's card shows it on screen.
    func isOnScreen(_ label: String, on display: String = "display-main") -> Bool {
        view.card(forWorkspace: label, onDisplay: display)?.card?.isOnScreen == true
    }

    /// A finger down and up on a control, as UIKit reports it.
    func press(_ control: UIControl) {
        control.sendActions(for: .touchDown)
        control.sendActions(for: .touchUpInside)
    }

    func close() {
        controller.stop()
        window.isHidden = true
    }
}

@MainActor
final class AnnouncementRecorder {
    private(set) var values: [String] = []
    func record(_ value: String) { values.append(value) }
}

/// Waits for something the panel shows, for at most five seconds.
@MainActor
func panelCondition(_ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for the panel")
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

extension ControlledHealthSender {
    /// The tap a request carried. Which target reached the Mac, and how many
    /// times, is the behaviour under test.
    func tap(inRequest index: Int) -> TapRequest? {
        guard index <= requests.count, case let .tap(_, _, tap) = requests[index - 1] else { return nil }
        return tap
    }

    var taps: [TapRequest] {
        requests.compactMap { if case let .tap(_, _, tap) = $0 { tap } else { nil } }
    }
}

@MainActor
@Test("at Ready, an empty-line label highlights at once, sends one tap, and shows the new marker from the tap's own reply", .timeLimit(.minutes(1)))
func workspaceTapFromPanel() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    let two = try panel.heading("2")
    #expect(two.isAvailable)
    #expect(two.bounds.height >= 44 && two.bounds.width >= 44)
    #expect(two.accessibilityTraits.contains(.button))

    panel.press(two)
    #expect(try panel.heading("2").isPending)
    #expect(try !panel.heading("1").isAvailable)
    #expect(try !panel.heading("2").isAvailable)
    await panel.sender.waitForRequests(2)
    let tap = try #require(await panel.sender.tap(inRequest: 2))
    #expect(tap.target == .workspace(display: "display-main", label: "2"))
    #expect(tap.heldMap == tapUpdate(1, onScreen: "1").version)

    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.isOnScreen("2") }
    #expect(panel.status.last == "MacBook · Ready")
    #expect(try !panel.heading("2").isPending)
    #expect(try panel.heading("1").isAvailable)
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("an empty-line label and a card whose tile details are unavailable take a tap the same way", .timeLimit(.minutes(1)))
func emptyLineAndUnknownCardsTakeTaps() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    #expect(panel.view.card(forWorkspace: "3")?.spokenDetail == "Tile details unavailable")
    // An empty workspace that is not on screen is a button on the empty line.
    #expect(panel.view.card(forWorkspace: "2") == nil)
    #expect(panel.view.emptyLabel(forWorkspace: "2")?.accessibilityTraits.contains(.button) == true)
    #expect(try panel.heading("2").isAvailable)
    #expect(try panel.heading("3").isAvailable)
    panel.press(try panel.heading("3"))
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .workspace(display: "display-main", label: "3"))
}

@MainActor
@Test("every target is disabled unless the status is Ready", .timeLimit(.minutes(1)))
func targetsNeedReady() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    // The Mac goes silent: Mac not responding at six seconds.
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(2)
    await panel.clock.advance(to: .seconds(6))
    await panel.status.waitFor("MacBook · Mac not responding")
    #expect(try !panel.heading("1").isAvailable)
    #expect(try !panel.heading("2").isAvailable)
    panel.press(try panel.heading("2"))
    #expect(await panel.sender.taps.isEmpty)

    // A paused Spaceman keeps an undimmed map, and still takes no taps.
    await panel.sender.succeedRequest(2, response: .health(macID: "mac-1", macName: "MacBook", reply: .init(
        requestID: 2, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000),
        map: .verified(version: tapUpdate(1, onScreen: "1").version, remainingMilliseconds: 6_000)
    )))
    await panel.status.waitFor("MacBook · Spaceman paused")
    #expect(try !panel.heading("2").isAvailable)
}

@MainActor
@Test("view-only cards show the marker, take no press and say so to VoiceOver", .timeLimit(.minutes(1)))
func viewOnlyCardsAreDisabled() async throws {
    let panel = try await TapPanel.ready(tapUpdate(1, onScreen: "1", withSide: true))
    defer { panel.close() }
    let side = try panel.heading("1", on: "display-side")
    #expect(!side.isAvailable)
    #expect(side.accessibilityLabel == "Workspace 1, On screen, View only")
    #expect(side.accessibilityTraits.contains(.notEnabled))
    #expect(!side.accessibilityTraits.contains(.button))
    panel.press(side)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("with no answer in four seconds the highlight clears, nothing is sent again, and health is asked at once", .timeLimit(.minutes(1)))
func unansweredTapAsksForHealth() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    await panel.clock.waitForSleep(at: .seconds(4))

    // The 3-second poll goes on while the tap waits.
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(3)
    await panel.sender.succeedRequest(3, response: verifiedResponse(requestID: 3, tapUpdate(1, onScreen: "1"), sending: false))

    await panel.clock.advance(to: .seconds(4))
    await panel.sender.waitForRequests(4)
    #expect(await panel.sender.tap(inRequest: 4) == nil)
    #expect(try !panel.heading("2").isPending)
    #expect(try panel.heading("2").isAvailable)
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("a tap pending when the panel leaves the foreground is dropped", .timeLimit(.minutes(1)))
func backgroundDropsPendingTap() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    panel.controller.stop()
    #expect(try !panel.heading("2").isPending)
    #expect(panel.status.last == "MacBook · Ready")
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("each outcome label shows from the tap's reply, is announced, and Ready returns at five seconds", .timeLimit(.minutes(1)))
func outcomeLabelsOnThePanel() async throws {
    for (outcome, label) in [
        (TapOutcome.switchFailed, "MacBook · Switch failed"),
        (.targetChanged, "MacBook · Target changed"),
        (.switchUnconfirmed, "MacBook · Switch unconfirmed"),
    ] {
        let panel = try await TapPanel.ready()
        defer { panel.close() }
        panel.press(try panel.heading("2"))
        await panel.sender.waitForRequests(2)
        await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: outcome, tapUpdate(1, onScreen: "1"), sending: false))
        await panel.status.waitFor(label)
        #expect(panel.announcements.values == [label])
        #expect(try panel.heading("2").isAvailable)
        #expect(panel.isOnScreen("1"))

        await panel.clock.advance(to: .milliseconds(4_999))
        #expect(panel.status.last == label)
        await panel.clock.advance(to: .seconds(5))
        await panel.status.waitFor("MacBook · Ready", count: 2)
    }
}

@MainActor
@Test("a confirmed tap shows no label and announces nothing", .timeLimit(.minutes(1)))
func confirmedTapIsQuiet() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.isOnScreen("2") }
    #expect(panel.status.values.allSatisfy { !$0.contains("Switch") && !$0.contains("Target") })
    #expect(panel.announcements.values.isEmpty)
}

@MainActor
@Test("no answer in four seconds shows Switch unconfirmed, and the next health check shows what the Mac did", .timeLimit(.minutes(1)))
func unansweredTapIsUnconfirmedThenReconciled() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)
    await panel.clock.waitForSleep(at: .seconds(4))
    await panel.clock.advance(to: .seconds(4))
    await panel.status.waitFor("MacBook · Switch unconfirmed")
    #expect(panel.announcements.values == ["MacBook · Switch unconfirmed"])

    // The health check that went out meanwhile finds the switch did happen.
    await panel.sender.waitForRequests(3)
    await panel.sender.succeedRequest(3, response: verifiedResponse(requestID: 3, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.isOnScreen("2") }
    #expect(await panel.sender.taps.count == 1)
    // A late answer to the abandoned tap changes nothing.
    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .switchFailed, tapUpdate(1, onScreen: "1")))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(panel.status.last == "MacBook · Switch unconfirmed")
}

/// Workspace 1 on screen with Notes, Notes and Mail; hidden Workspace 2 with
/// Safari and a window Spaceman cannot identify.
private func tileMap(onScreen: String = "1", focusSlot: UInt64? = nil, secondApp: String = "Notes", crowded: Bool = false) -> WorkspaceMap {
    func tile(_ slot: UInt64?, _ app: String?, x: Double, width: Double = 1.0 / 3.0) -> WorkspaceMapTile {
        .init(slotID: slot, app: app.map { .init(name: $0, iconKey: nil) },
              frame: .init(x: x, y: 0, width: width, height: 1), isFocused: slot != nil && slot == focusSlot)
    }
    let extra = crowded ? (0..<10).map { tile(UInt64(30 + $0), "App \($0)", x: 0.9 + Double($0) / 100, width: 0.01) } : []
    return WorkspaceMap(displays: [.init(id: "display-main", name: "Studio", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            tile(11, "Notes", x: 0), tile(12, secondApp, x: 1.0 / 3.0), tile(13, "Mail", x: 2.0 / 3.0, width: crowded ? 0.2 : 1.0 / 3.0),
        ] + extra, isOnScreen: onScreen == "1", isFullscreenLayout: false),
        .init(label: "2", tileDetailsAvailable: true, tiles: [
            tile(21, "Safari", x: 0, width: 0.5), tile(22, nil, x: 0.5, width: 0.5),
        ], isOnScreen: onScreen == "2", isFullscreenLayout: false),
    ])])
}

private func tileUpdate(_ revision: UInt64, _ map: WorkspaceMap) -> LiveMapUpdate {
    .init(version: .init(sessionID: session, revision: revision), map: map)
}

@MainActor
@Test("a tile press sends one tap naming that tile, and its focus outline shows from the reply", .timeLimit(.minutes(1)))
func tileTapFromPanel() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }
    let tiles = try #require(panel.view.card(forWorkspace: "2")).tileViews
    #expect(tiles[0].isAvailable)
    #expect(tiles[0].bounds.width >= 44 && tiles[0].bounds.height >= 44)
    #expect(tiles[0].accessibilityTraits.contains(.button))

    panel.press(tiles[0])
    #expect(tiles[0].isPending)
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .tile(display: "display-main", label: "2", slotID: 21))

    await panel.sender.succeedRequest(2, response: tapReply(
        requestID: 2, outcome: .confirmed, tileUpdate(2, tileMap(onScreen: "2", focusSlot: 21))
    ))
    await panelCondition { panel.view.card(forWorkspace: "2")?.tileViews.first?.tile.isFocused == true }
    #expect(panel.isOnScreen("2"))
}

@MainActor
@Test("a Window unavailable tile and a tile on a view-only card are never targets; their card headers behave as before", .timeLimit(.minutes(1)))
func unavailableTilesAreNotTargets() async throws {
    var map = tileMap()
    map = WorkspaceMap(displays: map.displays + [.init(id: "display-side", name: "Side", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            .init(slotID: 51, app: nil, frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false),
        ], isOnScreen: true, isFullscreenLayout: false, acceptsTaps: false),
    ])])
    let panel = try await TapPanel.ready(tileUpdate(1, map))
    defer { panel.close() }
    let unavailable = try #require(panel.view.card(forWorkspace: "2")).tileViews[1]
    #expect(!unavailable.isAvailable)
    #expect(unavailable.accessibilityTraits.contains(.image))
    #expect(try panel.heading("2").isAvailable)
    let viewOnly = try #require(panel.view.card(forWorkspace: "1", onDisplay: "display-side")).tileViews[0]
    #expect(!viewOnly.isAvailable)
    panel.press(unavailable)
    panel.press(viewOnly)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("two windows of one app are two separate targets", .timeLimit(.minutes(1)))
func sameAppTilesAreSeparateTargets() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }
    let tiles = try #require(panel.view.card(forWorkspace: "1")).tileViews
    #expect(tiles[0].tile.appName == tiles[1].tile.appName)
    #expect(tiles[0].tapTarget != tiles[1].tapTarget)
    #expect(tiles[0].accessibilityLabel != tiles[1].accessibilityLabel)
}

@MainActor
@Test("an update that changes the tile under a finger cancels the press; an update elsewhere does not", .timeLimit(.minutes(1)))
func pressAcrossMapUpdate() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }

    // Focus moves elsewhere in the map while a finger is on the second Notes tile.
    let second = try #require(panel.view.card(forWorkspace: "1")).tileViews[1]
    second.sendActions(for: .touchDown)
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: verifiedResponse(requestID: 2, tileUpdate(2, tileMap(focusSlot: 11))))
    await panelCondition { panel.view.card(forWorkspace: "1")?.tileViews.first?.tile.isFocused == true }
    #expect(panel.view.card(forWorkspace: "1")?.tileViews[1] === second)
    second.sendActions(for: .touchUpInside)
    await panel.sender.waitForRequests(3)
    #expect(await panel.sender.tap(inRequest: 3)?.target == .tile(display: "display-main", label: "1", slotID: 12))
    await panel.sender.succeedRequest(3, response: tapReply(requestID: 3, outcome: .confirmed, tileUpdate(3, tileMap(focusSlot: 12))))
    await panelCondition { try! panel.heading("1").isAvailable }

    // Now another app takes that place while the finger is down: the press is cancelled.
    let replaced = try #require(panel.view.card(forWorkspace: "1")).tileViews[1]
    replaced.sendActions(for: .touchDown)
    await panel.clock.advance(to: .seconds(6))
    await panel.sender.waitForRequests(4)
    await panel.sender.succeedRequest(4, response: verifiedResponse(requestID: 4, tileUpdate(4, tileMap(focusSlot: 12, secondApp: "Terminal"))))
    await panelCondition { panel.view.card(forWorkspace: "1")?.tileViews[1].tile.appName == "Terminal" }
    replaced.sendActions(for: .touchUpInside)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("a crowded card's tiles are no targets; its diagram opens a window list whose entries send the same tap as their tiles", .timeLimit(.minutes(1)))
func crowdedCardOpensWindowList() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap(crowded: true)))
    defer { panel.close() }
    let card = try #require(panel.view.card(forWorkspace: "1"))
    #expect(card.isCrowded)
    #expect(card.tileViews.allSatisfy { $0.tapTarget == nil })
    #expect(card.windowListIsAvailable)
    let button = card.windowListButton
    #expect(button.bounds.width >= 44 && button.bounds.height >= 44)
    #expect(button.accessibilityLabel == "Workspace 1, 13 windows")
    #expect(button.accessibilityTraits.contains(.button))
    #expect(card.headerControl.tapTarget == .workspace(display: "display-main", label: "1"))

    // Every identified window in reading order, with its icon, app name and position.
    let menu = try #require(button.menu)
    let entries = menu.children.compactMap { $0 as? UIAction }
    #expect(entries.count == 13)
    #expect(entries.prefix(3).map(\.title) == ["Notes", "Notes", "Mail"])
    #expect(entries.first?.subtitle == "left")

    // Choosing one sends the same tap its tile would.
    panel.view.chooseFromWindowList(.tile(display: "display-main", label: "1", slotID: 12), app: "Notes")
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .tile(display: "display-main", label: "1", slotID: 12))
    // While it is pending the list is refused like every other target.
    #expect(!card.windowListIsAvailable)
    panel.view.chooseFromWindowList(.tile(display: "display-main", label: "1", slotID: 11), app: "Notes")
    await panel.sender.succeedRequest(2, response: tapReply(
        requestID: 2, outcome: .confirmed, tileUpdate(2, tileMap(focusSlot: 12, crowded: true))
    ))
    await panelCondition { card.windowListIsAvailable }
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("a card stops being crowded as soon as its tiles fit again, and a view-only crowded card opens nothing")
func crowdingFollowsWidthAndWindows() throws {
    let (window, view) = try hostedMapView(width: 375)
    defer { window.isHidden = true }
    // Four side by side windows crowd a 150 point diagram and fit a 235 point one.
    let four = WorkspaceMap(displays: [.init(id: "display-main", name: "Studio", size: .init(width: 2560, height: 1410), workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: (0..<4).map { index in
            .init(slotID: UInt64(index + 1), app: .init(name: "App \(index)", iconKey: nil),
                  frame: .init(x: Double(index) / 4, y: 0, width: 0.25, height: 1), isFocused: false)
        }, isOnScreen: true, isFullscreenLayout: false),
        .init(label: "2", tileDetailsAvailable: true, tiles: (0..<4).map { index in
            .init(slotID: UInt64(index + 11), app: .init(name: "App \(index)", iconKey: nil),
                  frame: .init(x: Double(index) / 4, y: 0, width: 0.25, height: 1), isFocused: false)
        }, isOnScreen: false, isFullscreenLayout: false, acceptsTaps: false),
    ])])
    view.show(LiveMapCards(map: four))
    view.showTaps(.init(enabled: true))
    window.layoutIfNeeded()
    #expect(view.card(forWorkspace: "1")?.isCrowded == true)
    #expect(view.card(forWorkspace: "1")?.windowListIsAvailable == true)
    #expect(view.card(forWorkspace: "2")?.isCrowded == true)
    #expect(view.card(forWorkspace: "2")?.windowListButton.isHidden == true)

    window.frame.size.width = 1194
    window.layoutIfNeeded()
    view.layoutIfNeeded()
    let wide = try #require(view.card(forWorkspace: "1"))
    #expect(!wide.isCrowded)
    #expect(wide.windowListButton.isHidden)
    #expect(wide.tileViews.allSatisfy { $0.tapTarget != nil && $0.bounds.width >= 44 })
}

@MainActor
@Test("Previous Workspace sends one tap, stays highlighted while it is pending, and is enabled only at Ready", .timeLimit(.minutes(1)))
func previousWorkspaceFromPanel() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    #expect(panel.previous.isEnabled)
    #expect(panel.previous.accessibilityLabel == "Previous Workspace")

    panel.previous.sendActions(for: .touchUpInside)
    #expect(panel.previous.isSelected)
    #expect(!panel.previous.isEnabled)
    #expect(try !panel.heading("2").isAvailable)
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .previousWorkspace)
    panel.previous.sendActions(for: .touchUpInside)

    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.previous.isEnabled }
    #expect(!panel.previous.isSelected)
    #expect(await panel.sender.taps.count == 1)

    // Silence: Mac not responding disables it.
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(3)
    await panel.clock.advance(to: .seconds(6))
    await panel.status.waitFor("MacBook · Mac not responding")
    #expect(!panel.previous.isEnabled)
}

@MainActor
@Test("Previous Workspace stays in the top bar at every width: the arrow alone when compact or at accessibility sizes, the capsule otherwise")
func previousWorkspaceInNarrowPanel() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    let panel = WorkspaceViewController()
    window.rootViewController = panel
    window.isHidden = false
    defer { window.isHidden = true }
    panel.showStatus(.init(macName: "MacBook", words: "Switch unconfirmed", tone: .attention))
    panel.showMap(.shown(tapMap(onScreen: "1")))
    panel.showTaps(.init(enabled: true, pending: nil))
    window.layoutIfNeeded()

    let button = panel.previousWorkspace
    #expect(!button.isHidden)
    #expect(button.isEnabled)
    let frame = button.convert(button.bounds, to: window)
    let status = panel.statusControl.convert(panel.statusControl.bounds, to: window)
    let map = panel.liveMap.convert(panel.liveMap.bounds, to: window)
    #expect(frame.height >= 44 && frame.width >= 44)
    #expect(frame.minX >= 0 && frame.maxX <= window.bounds.maxX)
    #expect(status.maxX <= frame.minX)
    #expect(frame.maxY <= map.minY)
    #expect(button.showsArrowOnly)
    #expect(button.configuration?.title == nil)
    // The arrow keeps its name for VoiceOver and the title one press away.
    #expect(button.accessibilityLabel == "Previous Workspace")
    #expect(button.showsLargeContentViewer)
    #expect(button.largeContentTitle == "Previous Workspace")
    #expect(panel.liveMap.card(forWorkspace: "1") != nil)

    // At a regular width and a default size the capsule shows “Previous”.
    window.frame.size.width = 834
    window.traitOverrides.preferredContentSizeCategory = .large
    window.layoutIfNeeded()
    button.updateConfiguration()
    window.layoutIfNeeded()
    #expect(!button.showsArrowOnly)
    #expect(button.configuration?.title == "Previous")
    #expect(button.titleLabel?.isTruncated != true)
    #expect(button.accessibilityLabel == "Previous Workspace")
}

private extension UILabel {
    var isTruncated: Bool {
        guard let text, let font else { return false }
        let needed = (text as NSString).boundingRect(
            with: CGSize(width: bounds.width, height: .greatestFiniteMagnitude),
            options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
        )
        return needed.height > bounds.height + 1
    }
}

@MainActor
@Test("a slow tap near the end of a poll interval never lets the status leave Ready, and its reply still moves the marker", .timeLimit(.minutes(1)))
func slowTapKeepsTheLinkFresh() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    let sinceReady = panel.status.values.count
    await panel.clock.advance(to: .milliseconds(2_900))
    panel.press(try panel.heading("2"))
    await panel.sender.waitForRequests(2)

    // The poll due at three seconds still goes out, and its quick answer keeps the link fresh.
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(3)
    #expect(await panel.sender.tap(inRequest: 3) == nil)
    await panel.sender.succeedRequest(3, response: verifiedResponse(requestID: 3, tapUpdate(1, onScreen: "1"), sending: false))
    await panel.clock.advance(to: .milliseconds(6_500))
    #expect(panel.status.values.dropFirst(sinceReady).allSatisfy { $0 == "MacBook · Ready" })

    // The tap's answer comes after that poll's, and still lands.
    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.isOnScreen("2") }
    #expect(panel.status.values.dropFirst(sinceReady).allSatisfy { $0 == "MacBook · Ready" })
}

@MainActor
@Test("a press on a card's header survives an update to that card, keeps its size, and sends its tap", .timeLimit(.minutes(1)))
func headerPressAcrossItsOwnCardUpdate() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }
    let card = try #require(panel.view.card(forWorkspace: "1"))
    let header = card.headerControl
    let size = header.bounds.size
    header.sendActions(for: .touchDown)
    #expect(header.isPressed)

    // Focus moves to a tile of the same card while the finger is down.
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: verifiedResponse(requestID: 2, tileUpdate(2, tileMap(focusSlot: 12))))
    await panelCondition { panel.view.card(forWorkspace: "1")?.tileViews[1].tile.isFocused == true }
    card.setNeedsLayout()
    card.layoutIfNeeded()
    #expect(header.isPressed)
    #expect(header.bounds.size == size)
    #expect(header.frame.maxY <= card.diagram.frame.minY + 0.5)

    header.sendActions(for: .touchUpInside)
    await panel.sender.waitForRequests(3)
    #expect(await panel.sender.tap(inRequest: 3)?.target == .workspace(display: "display-main", label: "1"))
}

@MainActor
@Test("an empty-line label keeps its size while pressed through a layout pass", .timeLimit(.minutes(1)))
func emptyLabelKeepsSizeWhilePressed() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    let label = try #require(panel.view.emptyLabel(forWorkspace: "2"))
    let line = try #require(panel.view.emptyLine(onDisplay: "display-main"))
    let size = label.bounds.size
    label.sendActions(for: .touchDown)
    line.setNeedsLayout()
    line.layoutIfNeeded()
    #expect(label.isPressed)
    #expect(label.bounds.size == size)
    label.sendActions(for: .touchCancel)
}

@MainActor
@Test("a scroll that starts on a target cancels its press, and nothing is sent", .timeLimit(.minutes(1)))
func scrollCancelsPress() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }
    let collection = panel.view.collectionView
    let tile = try #require(panel.view.card(forWorkspace: "2")).tileViews[0]
    // Touches reach targets at once, and a drag may take them back for the scroll.
    #expect(!collection.delaysContentTouches)
    #expect(collection.touchesShouldCancel(in: tile))
    #expect(collection.touchesShouldCancel(in: try panel.heading("1")))

    tile.sendActions(for: .touchDown)
    #expect(tile.isPressed)
    // What UIKit delivers to the control when the scroll view takes the touch.
    tile.sendActions(for: .touchCancel)
    #expect(!tile.isPressed)
    #expect(panel.view.pressedTarget == nil)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await panel.sender.taps.isEmpty)
}
