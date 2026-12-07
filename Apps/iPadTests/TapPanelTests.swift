import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let session = UUID()

/// Workspace 1 holds Notes and is on screen; Workspace 2 is empty; Workspace 3's
/// tiles are unknown. Per-display rows on a side display are view only.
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

    static func ready(_ update: LiveMapUpdate = tapUpdate(1, onScreen: "1")) async throws -> TapPanel {
        let clock = TestRemoteHealthClock()
        let sender = ControlledHealthSender()
        let status = StatusRecorder()
        let announcements = AnnouncementRecorder()
        let (window, view) = try hostedMapView(width: 600)
        let controller = makeController(clock: clock, sender: sender, recorder: status)
        controller.mapDidChange = { presentation in
            switch presentation {
            case .hidden: view.show(nil)
            case let .shown(map), let .dimmed(map): view.show(LiveMapRows(map: map))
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
        controller.start()
        await sender.waitForRequests(1)
        await clock.waitForSleep(at: .seconds(3))
        await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update))
        await status.waitFor("MacBook · Ready")
        return TapPanel(
            window: window, view: view, previous: previous, controller: controller, clock: clock,
            sender: sender, status: status, announcements: announcements
        )
    }

    func heading(_ label: String, on display: String = "display-main") throws -> LiveMapHeadingControl {
        try #require(view.cell(forWorkspace: label, onDisplay: display)).headingControl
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
@Test("at Ready, a row heading highlights at once, sends one tap, and shows the new marker from the tap's own reply", .timeLimit(.minutes(1)))
func rowTapFromPanel() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    let two = try panel.heading("2")
    #expect(two.isEnabled)
    #expect(two.bounds.height >= 44)
    #expect(two.accessibilityTraits.contains(.button))

    panel.press(two)
    #expect(try panel.heading("2").isPending)
    #expect(try !panel.heading("1").isEnabled)
    #expect(try !panel.heading("2").isEnabled)
    await panel.sender.waitForRequests(2)
    let tap = try #require(await panel.sender.tap(inRequest: 2))
    #expect(tap.target == .workspace(display: "display-main", label: "2"))
    #expect(tap.heldMap == tapUpdate(1, onScreen: "1").version)

    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen" }
    #expect(panel.status.last == "MacBook · Ready")
    #expect(try !panel.heading("2").isPending)
    #expect(try panel.heading("1").isEnabled)
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("empty rows and rows whose tile details are unavailable take a tap the same way", .timeLimit(.minutes(1)))
func emptyAndUnknownRowsTakeTaps() async throws {
    let panel = try await TapPanel.ready()
    defer { panel.close() }
    #expect(panel.view.cell(forWorkspace: "3")?.detailText == "Tile details unavailable")
    #expect(try panel.heading("2").isEnabled)
    #expect(try panel.heading("3").isEnabled)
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
    #expect(try !panel.heading("1").isEnabled)
    #expect(try !panel.heading("2").isEnabled)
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
    #expect(try !panel.heading("2").isEnabled)
}

@MainActor
@Test("view-only rows show the marker, take no press and say so to VoiceOver", .timeLimit(.minutes(1)))
func viewOnlyRowsAreDisabled() async throws {
    let panel = try await TapPanel.ready(tapUpdate(1, onScreen: "1", withSide: true))
    defer { panel.close() }
    let side = try panel.heading("1", on: "display-side")
    #expect(!side.isEnabled)
    #expect(side.accessibilityLabel == "Workspace 1 · On screen · View only")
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
    #expect(try panel.heading("2").isEnabled)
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
        #expect(try panel.heading("2").isEnabled)
        #expect(panel.view.cell(forWorkspace: "1")?.headingText == "Workspace 1 · On screen")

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
    await panelCondition { panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen" }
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
    await panelCondition { panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen" }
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
    let tiles = try #require(panel.view.cell(forWorkspace: "2")).tileViews
    #expect(tiles[0].isEnabled)
    #expect(tiles[0].bounds.width >= 44 && tiles[0].bounds.height >= 44)
    #expect(tiles[0].accessibilityTraits.contains(.button))

    panel.press(tiles[0])
    #expect(tiles[0].isPending)
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .tile(display: "display-main", label: "2", slotID: 21))

    await panel.sender.succeedRequest(2, response: tapReply(
        requestID: 2, outcome: .confirmed, tileUpdate(2, tileMap(onScreen: "2", focusSlot: 21))
    ))
    await panelCondition { panel.view.cell(forWorkspace: "2")?.tileViews.first?.tile.isFocused == true }
    #expect(panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen")
}

@MainActor
@Test("a Window unavailable tile and a tile in a view-only row are never targets; their row headings behave as before", .timeLimit(.minutes(1)))
func unavailableTilesAreNotTargets() async throws {
    var map = tileMap()
    map = WorkspaceMap(displays: map.displays + [.init(id: "display-side", name: "Side", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            .init(slotID: 51, app: nil, frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false),
        ], isOnScreen: true, isFullscreenLayout: false, acceptsTaps: false),
    ])])
    let panel = try await TapPanel.ready(tileUpdate(1, map))
    defer { panel.close() }
    let unavailable = try #require(panel.view.cell(forWorkspace: "2")).tileViews[1]
    #expect(!unavailable.isEnabled)
    #expect(unavailable.accessibilityTraits.contains(.image))
    #expect(try panel.heading("2").isEnabled)
    let viewOnly = try #require(panel.view.cell(forWorkspace: "1", onDisplay: "display-side")).tileViews[0]
    #expect(!viewOnly.isEnabled)
    panel.press(unavailable)
    panel.press(viewOnly)
    #expect(await panel.sender.taps.isEmpty)
}

@MainActor
@Test("two windows of one app are two separate targets", .timeLimit(.minutes(1)))
func sameAppTilesAreSeparateTargets() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap()))
    defer { panel.close() }
    let tiles = try #require(panel.view.cell(forWorkspace: "1")).tileViews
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
    let second = try #require(panel.view.cell(forWorkspace: "1")).tileViews[1]
    second.sendActions(for: .touchDown)
    await panel.clock.advance(to: .seconds(3))
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: verifiedResponse(requestID: 2, tileUpdate(2, tileMap(focusSlot: 11))))
    await panelCondition { panel.view.cell(forWorkspace: "1")?.tileViews.first?.tile.isFocused == true }
    #expect(panel.view.cell(forWorkspace: "1")?.tileViews[1] === second)
    second.sendActions(for: .touchUpInside)
    await panel.sender.waitForRequests(3)
    #expect(await panel.sender.tap(inRequest: 3)?.target == .tile(display: "display-main", label: "1", slotID: 12))
    await panel.sender.succeedRequest(3, response: tapReply(requestID: 3, outcome: .confirmed, tileUpdate(3, tileMap(focusSlot: 12))))
    await panelCondition { try! panel.heading("1").isEnabled }

    // Now another app takes that place while the finger is down: the press is cancelled.
    let replaced = try #require(panel.view.cell(forWorkspace: "1")).tileViews[1]
    replaced.sendActions(for: .touchDown)
    await panel.clock.advance(to: .seconds(6))
    await panel.sender.waitForRequests(4)
    await panel.sender.succeedRequest(4, response: verifiedResponse(requestID: 4, tileUpdate(4, tileMap(focusSlot: 12, secondApp: "Terminal"))))
    await panelCondition { panel.view.cell(forWorkspace: "1")?.tileViews[1].tile.appName == "Terminal" }
    replaced.sendActions(for: .touchUpInside)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await panel.sender.taps.count == 1)
}

@MainActor
@Test("a crowded row still scrolls sideways, and after scrolling the tile under the finger is the one pressed", .timeLimit(.minutes(1)))
func scrolledRowReachesTileUnderFinger() async throws {
    let panel = try await TapPanel.ready(tileUpdate(1, tileMap(crowded: true)))
    defer { panel.close() }
    panel.window.frame.size.width = 320
    panel.window.layoutIfNeeded()
    let row = try #require(panel.view.cell(forWorkspace: "1"))
    row.layoutIfNeeded()
    #expect(row.tilesScroll)

    let strip = row.tileStrip
    strip.contentOffset.x = strip.contentSize.width - strip.bounds.width
    strip.layoutIfNeeded()
    let last = try #require(row.tileViews.last)
    let centre = last.convert(CGPoint(x: last.bounds.midX, y: last.bounds.midY), to: strip)
    let hit = strip.hitTest(centre, with: nil)
    #expect(hit === last)
    panel.press(try #require(hit as? LiveMapTileView))
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == last.tapTarget)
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
    #expect(try !panel.heading("2").isEnabled)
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
@Test("in the narrowest panel with the largest text, Previous Workspace stays in the header, readable and at least 44 points")
func previousWorkspaceInNarrowPanel() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    let panel = WorkspaceViewController()
    window.rootViewController = panel
    window.isHidden = false
    defer { window.isHidden = true }
    panel.statusLabel.text = "MacBook · Switch unconfirmed"
    panel.showMap(.shown(tapMap(onScreen: "1")))
    panel.showTaps(.init(enabled: true, pending: nil))
    window.layoutIfNeeded()

    let button = panel.previousWorkspace
    #expect(!button.isHidden)
    #expect(button.isEnabled)
    let frame = button.convert(button.bounds, to: window)
    let status = panel.statusLabel.convert(panel.statusLabel.bounds, to: window)
    let map = panel.liveMap.convert(panel.liveMap.bounds, to: window)
    #expect(frame.height >= 44)
    #expect(frame.minX >= 0 && frame.maxX <= window.bounds.maxX)
    #expect(status.maxY <= frame.minY)
    #expect(frame.maxY <= map.minY)
    // The largest text keeps the symbol in the header and the title one press away.
    #expect(button.accessibilityLabel == "Previous Workspace")
    #expect(button.showsLargeContentViewer)
    #expect(button.largeContentTitle == "Previous Workspace")
    #expect(map.height > 0)
    #expect(panel.liveMap.cell(forWorkspace: "1") != nil)

    // At a default size the title shows in full.
    window.traitOverrides.preferredContentSizeCategory = .large
    window.layoutIfNeeded()
    button.updateConfiguration()
    window.layoutIfNeeded()
    #expect(button.configuration?.title == "Previous Workspace")
    #expect(button.titleLabel?.isTruncated != true)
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
    await panelCondition { panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen" }
    #expect(panel.status.values.dropFirst(sinceReady).allSatisfy { $0 == "MacBook · Ready" })
}
