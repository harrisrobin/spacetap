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
        controller.tapsDidChange = { view.showTaps($0); view.layoutIfNeeded() }
        controller.announce = { announcements.record($0) }
        view.onTap = { controller.tap($0) }
        controller.start()
        await sender.waitForRequests(1)
        await clock.waitForSleep(at: .seconds(3))
        await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update))
        await status.waitFor("MacBook · Ready")
        return TapPanel(
            window: window, view: view, controller: controller, clock: clock,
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

    // The 3-second poll waits for the tap, whose reply carries health.
    await panel.clock.advance(to: .seconds(3))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await panel.sender.requestCount == 2)

    await panel.clock.advance(to: .seconds(4))
    await panel.sender.waitForRequests(3)
    #expect(await panel.sender.tap(inRequest: 3) == nil)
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

    // The health check asked at once finds the switch did happen.
    await panel.sender.waitForRequests(3)
    await panel.sender.succeedRequest(3, response: verifiedResponse(requestID: 3, tapUpdate(2, onScreen: "2")))
    await panelCondition { panel.view.cell(forWorkspace: "2")?.headingText == "Workspace 2 · On screen" }
    #expect(await panel.sender.taps.count == 1)
    // A late answer to the abandoned tap changes nothing.
    await panel.sender.succeedRequest(2, response: tapReply(requestID: 2, outcome: .switchFailed, tapUpdate(1, onScreen: "1")))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(panel.status.last == "MacBook · Switch unconfirmed")
}
