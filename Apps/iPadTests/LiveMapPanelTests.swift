import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let session = UUID()

private func app(_ name: String) -> WorkspaceMapApp { .init(name: name, iconKey: nil) }

private func tile(
    _ name: String?, slot: UInt64? = nil,
    x: Double, y: Double, width: Double, height: Double, focused: Bool = false
) -> WorkspaceMapTile {
    .init(slotID: slot, app: name.map(app), frame: .init(x: x, y: y, width: width, height: height), isFocused: focused)
}

/// Two displays in the Mac's order: a nested split with two Notes windows,
/// a hidden workspace, and an empty workspace on the built-in display.
private func deskMap(onScreen: String) -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(name: "Studio", workspaces: [
            .init(label: "3", tileDetailsAvailable: true, tiles: [
                tile("Mail", slot: 43, x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75),
                tile("Notes", slot: 41, x: 0, y: 0, width: 2.0 / 3.0, height: 1),
                tile("Notes", slot: 42, x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 0.25),
            ], isOnScreen: onScreen == "3", isFullscreenLayout: false),
            .init(label: "1", tileDetailsAvailable: true, tiles: [
                tile("Safari", x: 0, y: 0, width: 1, height: 1),
            ], isOnScreen: onScreen == "1", isFullscreenLayout: false),
        ]),
        .init(name: "Built-in", workspaces: [
            .init(label: "D", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false),
        ]),
    ])
}

private func update(_ revision: UInt64, onScreen: String) -> LiveMapUpdate {
    .init(version: .init(sessionID: session, revision: revision), map: deskMap(onScreen: onScreen))
}

@MainActor
@Test("the panel lists the Mac's displays and rows, and a keyboard switch moves the marker on the next reply", .timeLimit(.minutes(1)))
func panelFollowsWorkspaceSwitch() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    #expect(maps.last == .hidden)
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, update(1, onScreen: "3")))
    await maps.waitForRows([
        "Studio",
        "Workspace 3 · On screen: N N M",
        "Workspace 1: S",
        "Built-in",
        "Workspace D · On screen: No tiled windows",
    ])

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    #expect(await sender.heldMap(inRequest: 2) == update(1, onScreen: "3").version)
    await sender.succeedRequest(2, response: verifiedResponse(requestID: 2, update(2, onScreen: "1")))
    await maps.waitForRows([
        "Studio",
        "Workspace 3: N N M",
        "Workspace 1 · On screen: S",
        "Built-in",
        "Workspace D · On screen: No tiled windows",
    ])

    // An unchanged map is not resent, and the panel keeps showing it.
    await clock.advance(to: .seconds(6))
    await sender.waitForRequests(3)
    #expect(await sender.heldMap(inRequest: 3) == update(2, onScreen: "1").version)
    let shown = maps.values.count
    await sender.succeedRequest(3, response: verifiedResponse(requestID: 3, update(2, onScreen: "1"), sending: false))
    await recorder.waitFor("MacBook · Ready", count: 3)
    #expect(maps.values.count == shown)
    #expect(maps.last == .shown(deskMap(onScreen: "1")))
}

@MainActor
@Test("a cold launch names no map and shows none until the Mac sends one", .timeLimit(.minutes(1)))
func coldLaunchStartsWithoutMap() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: StatusRecorder(), maps: maps)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    #expect(await sender.heldMap(inRequest: 1) == nil)
    #expect(maps.last == .hidden)
}

@MainActor
@Test("an unchanged row keeps its cell while another row updates")
func unchangedRowDoesNotRedraw() throws {
    let (window, view) = try hostedMapView(width: 320)
    defer { window.isHidden = true }

    view.show(LiveMapRows(map: deskMap(onScreen: "3")))
    view.layoutIfNeeded()
    let builtIn = try #require(view.cell(forWorkspace: "D"))
    let builtInTiles = builtIn.tileViews
    let studio = try #require(view.cell(forWorkspace: "3"))
    #expect(studio.headingText == "Workspace 3 · On screen")
    #expect(studio.tileViews.map(\.tile.initial) == ["N", "N", "M"])

    view.show(LiveMapRows(map: deskMap(onScreen: "1")))
    view.layoutIfNeeded()
    #expect(view.cell(forWorkspace: "D") === builtIn)
    #expect(view.cell(forWorkspace: "D")?.tileViews == builtInTiles)
    #expect(view.cell(forWorkspace: "3")?.headingText == "Workspace 3")
    #expect(view.cell(forWorkspace: "1")?.headingText == "Workspace 1 · On screen")
}

@MainActor
func hostedMapView(width: CGFloat) throws -> (UIWindow, LiveMapView) {
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
    let host = UIViewController()
    let view = LiveMapView()
    view.frame = host.view.bounds
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.view.addSubview(view)
    window.rootViewController = host
    window.isHidden = false
    window.layoutIfNeeded()
    return (window, view)
}

extension ControlledHealthSender {
    /// The map version a health request named. Naming the held version is the
    /// spec's delivery contract, so tests check it on purpose despite the rule
    /// against asserting wire details.
    func heldMap(inRequest index: Int) -> SnapshotVersion? {
        guard index <= requests.count, case let .health(_, _, _, heldMap) = requests[index - 1] else { return nil }
        return heldMap
    }
}

@MainActor
@Test("each tile tells VoiceOver its workspace, app, position and state")
func tileVoiceOverLabels() throws {
    let (window, view) = try hostedMapView(width: 320)
    defer { window.isHidden = true }
    let map = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(label: "3", tileDetailsAvailable: true, tiles: [
            tile("Notes", x: 0, y: 0, width: 0.5, height: 1, focused: true),
            tile(nil, x: 0.5, y: 0, width: 0.5, height: 1),
        ], isOnScreen: true, isFullscreenLayout: false),
        .init(label: "4", tileDetailsAvailable: false, tiles: [], isOnScreen: false, isFullscreenLayout: false),
    ])])

    view.show(LiveMapRows(map: map))
    view.layoutIfNeeded()
    let row = try #require(view.cell(forWorkspace: "3"))
    #expect(row.tileViews.map(\.accessibilityLabel) == [
        "Workspace 3, Notes, 1 of 2, left, focused",
        "Workspace 3, Window unavailable, 2 of 2, right",
    ])
    #expect(view.cell(forWorkspace: "4")?.detailText == "Tile details unavailable")
}

@MainActor
@Test("in the narrowest window with the largest text, a crowded row scrolls and the status stays above the map")
func narrowPanelWithLargeText() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    let panel = WorkspaceViewController()
    window.rootViewController = panel
    window.isHidden = false
    defer { window.isHidden = true }
    panel.statusLabel.text = "MacBook · Workspace state current · tiling mode unknown"

    let crowded = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(
            label: "1", tileDetailsAvailable: true,
            tiles: (0..<8).map { tile("App \($0)", x: Double($0) / 8, y: 0, width: 1.0 / 8, height: 1) },
            isOnScreen: true, isFullscreenLayout: false
        ),
    ])])
    panel.showMap(.shown(crowded))
    window.layoutIfNeeded()
    panel.liveMap.layoutIfNeeded()

    let status = panel.statusLabel.convert(panel.statusLabel.bounds, to: window)
    let map = panel.liveMap.convert(panel.liveMap.bounds, to: window)
    #expect(status.minY >= window.safeAreaInsets.top)
    #expect(status.maxY <= map.minY)
    #expect(status.maxX <= window.bounds.maxX)
    let row = try #require(panel.liveMap.cell(forWorkspace: "1"))
    #expect(row.tilesScroll)
}

@MainActor
@Test("Ready shows with the current map, the map dims when the Mac goes silent, and recovers in place", .timeLimit(.minutes(1)))
func readyDimsOnSilenceAndRecovers() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender(cancelsRequests: false)
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)
    let current = update(1, onScreen: "3")

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, current))
    await recorder.waitFor("MacBook · Ready")
    #expect(maps.last == .shown(current.map))

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await clock.advance(to: .milliseconds(5_999))
    #expect(recorder.last == "MacBook · Ready")
    #expect(maps.last == .shown(current.map))
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(maps.last == .dimmed(current.map))

    await sender.succeedRequest(2, response: verifiedResponse(requestID: 2, current, sending: false))
    await recorder.waitFor("MacBook · Ready", count: 2)
    #expect(maps.last == .shown(current.map))
}

@MainActor
@Test("reopening the panel shows the last map dimmed until a fresh reply verifies it", .timeLimit(.minutes(1)))
func reopenShowsDimmedMapUntilVerified() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)
    let current = update(1, onScreen: "3")

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, current))
    await recorder.waitFor("MacBook · Ready")

    controller.stop()
    await clock.advance(to: .seconds(60))
    controller.start()
    #expect(recorder.last == "Connecting to MacBook…")
    #expect(maps.last == .dimmed(current.map))
    await sender.waitForRequests(2)
    #expect(await sender.heldMap(inRequest: 2) == current.version)
    await sender.succeedRequest(2, response: verifiedResponse(requestID: 2, current, sending: false))
    await recorder.waitFor("MacBook · Ready", count: 2)
    #expect(maps.last == .shown(current.map))
}

@MainActor
@Test("revoked access clears the map", .timeLimit(.minutes(1)))
func revocationClearsMap() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: StatusRecorder(), maps: maps)
    let current = update(1, onScreen: "3")

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, current))
    await maps.waitFor(.shown(current.map))

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: .rejected(.credentialRejected))
    await maps.waitFor(.hidden)

    // Reopening after revocation cannot bring the old map back.
    controller.start()
    #expect(maps.last == .hidden)
}

@MainActor
@Test("a changed Mac identity clears the map", .timeLimit(.minutes(1)))
func identityChangeClearsMap() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: StatusRecorder(), maps: maps)
    let current = update(1, onScreen: "3")

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, current))
    await maps.waitFor(.shown(current.map))

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.failRequest(2, with: PairingTransportError.invalidPeerIdentity)
    await maps.waitFor(.hidden)
}

@MainActor
@Test("Mac locked hides the map through silence, and only an unlocked reply with the map brings it back", .timeLimit(.minutes(1)))
func lockHidesMapUntilUnlockedDelivery() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender(cancelsRequests: false)
    let recorder = StatusRecorder()
    let maps = MapRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, maps: maps)
    let current = update(1, onScreen: "3")

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, current))
    await recorder.waitFor("MacBook · Ready")

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: .health(macID: "mac-1", macName: "MacBook", reply: .init(
        requestID: 2, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000),
        map: .unavailable, macLocked: true
    )))
    await recorder.waitFor("MacBook · Mac locked")
    #expect(maps.last == .hidden)

    // The Mac sleeps after locking: requests go unanswered.
    await clock.advance(to: .seconds(6))
    await sender.waitForRequests(3)
    #expect(await sender.heldMap(inRequest: 3) == nil)
    await clock.advance(to: .seconds(9))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(maps.last == .hidden)

    await sender.succeedRequest(3, response: healthResponse(requestID: 3, sessionID: session, map: .reading))
    await recorder.waitFor("MacBook · Workspace state current")
    #expect(maps.last == .hidden)

    await clock.advance(to: .seconds(12))
    await sender.waitForRequests(4)
    await sender.succeedRequest(4, response: verifiedResponse(requestID: 4, update(2, onScreen: "1")))
    await recorder.waitFor("MacBook · Ready", count: 2)
    #expect(maps.last == .shown(deskMap(onScreen: "1")))
}

/// Per-display workspaces: two displays both list a Workspace 1, each on screen.
private func perDisplayMap(sideFocus: Bool) -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(id: "display-a", name: "Studio", workspaces: [
            .init(label: "1", tileDetailsAvailable: true, tiles: [tile("Mail", slot: 11, x: 0, y: 0, width: 1, height: 1)],
                  isOnScreen: true, isFullscreenLayout: false),
            .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false),
        ]),
        .init(id: "display-b", name: "Side", workspaces: [
            .init(label: "1", tileDetailsAvailable: true,
                  tiles: [tile("Linear", slot: 71, x: 0, y: 0, width: 1, height: 1, focused: sideFocus)],
                  isOnScreen: true, isFullscreenLayout: false, acceptsTaps: false),
            .init(label: "2", tileDetailsAvailable: false, tiles: [], isOnScreen: false, isFullscreenLayout: false, acceptsTaps: false),
        ]),
    ])
}

@MainActor
@Test("two displays each list their own Workspace 1, and an unchanged row keeps its cell when the other updates")
func sameLabelOnTwoDisplays() throws {
    let (window, view) = try hostedMapView(width: 320)
    defer { window.isHidden = true }

    view.show(LiveMapRows(map: perDisplayMap(sideFocus: false)))
    view.layoutIfNeeded()
    #expect(view.rows?.transcript == [
        "Studio", "Workspace 1 · On screen: M", "Workspace 2: No tiled windows",
        "Side", "Workspace 1 · On screen · View only: L", "Workspace 2 · View only: Tile details unavailable",
    ])
    let studioOne = try #require(view.cell(forWorkspace: "1", onDisplay: "display-a"))
    let sideOne = try #require(view.cell(forWorkspace: "1", onDisplay: "display-b"))
    #expect(studioOne !== sideOne)
    #expect(sideOne.headingText == "Workspace 1 · On screen · View only")
    let studioTiles = studioOne.tileViews

    view.show(LiveMapRows(map: perDisplayMap(sideFocus: true)))
    view.layoutIfNeeded()
    #expect(view.cell(forWorkspace: "1", onDisplay: "display-a") === studioOne)
    #expect(studioOne.tileViews == studioTiles)
    #expect(view.cell(forWorkspace: "1", onDisplay: "display-b")?.tileViews.map(\.tile.isFocused) == [true])
}

@MainActor
@Test("a focus change moves the outline without replacing any tile view")
func focusChangeKeepsTileViews() throws {
    let (window, view) = try hostedMapView(width: 600)
    defer { window.isHidden = true }
    func map(focus: Int) -> WorkspaceMap {
        WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
            .init(label: "1", tileDetailsAvailable: true, tiles: [
                tile("Notes", slot: 1, x: 0, y: 0, width: 0.5, height: 1, focused: focus == 0),
                tile("Mail", slot: 2, x: 0.5, y: 0, width: 0.5, height: 1, focused: focus == 1),
            ], isOnScreen: true, isFullscreenLayout: false),
        ])])
    }

    view.show(LiveMapRows(map: map(focus: 0)))
    view.layoutIfNeeded()
    let row = try #require(view.cell(forWorkspace: "1"))
    let before = row.tileViews
    #expect(before.map(\.tile.isFocused) == [true, false])

    view.show(LiveMapRows(map: map(focus: 1)))
    view.layoutIfNeeded()
    let after = try #require(view.cell(forWorkspace: "1")).tileViews
    #expect(after.count == 2)
    #expect(zip(before, after).allSatisfy { $0 === $1 })
    #expect(after.map(\.tile.isFocused) == [false, true])
    #expect(after.map(\.accessibilityLabel) == [
        "Workspace 1, Notes, 1 of 2, left",
        "Workspace 1, Mail, 2 of 2, right, focused",
    ])
}

@MainActor
@Test("when the map dims or recovers, every row says so to VoiceOver, including rows prepared off screen")
func dimmingReachesEveryRow() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 300)
    let host = UIViewController()
    let view = LiveMapView(frame: host.view.bounds)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.view.addSubview(view)
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    let tall = WorkspaceMap(displays: [.init(name: "Studio", workspaces: (1...10).map { number in
        .init(label: "\(number)", tileDetailsAvailable: true,
              tiles: [tile("App", slot: UInt64(number), x: 0, y: 0, width: 1, height: 1)],
              isOnScreen: number == 1, isFullscreenLayout: false)
    })])
    view.show(LiveMapRows(map: tall))
    window.layoutIfNeeded()
    // Scroll in steps and let the collection view prepare rows ahead of the
    // visible ones, as it does while someone scrolls.
    for offset in stride(from: 0.0, through: 150, by: 30) {
        view.collectionView.contentOffset.y = offset
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
    }

    func prepared() -> [LiveMapRowCell] {
        view.collectionView.subviews.compactMap { $0 as? LiveMapRowCell }.filter { !$0.isHidden }
    }
    func spoken() -> [String?] { prepared().map(\.headingAccessibilityValue) }
    view.isDimmed = true
    window.layoutIfNeeded()
    #expect(!spoken().isEmpty)
    #expect(spoken().allSatisfy { $0 == "Out of date" })

    // Rows that come into view, prepared before or after the change, read the same.
    let bottom = view.collectionView.contentSize.height - view.collectionView.bounds.height
    for offset in stride(from: 150.0, through: bottom, by: 40) {
        view.collectionView.contentOffset.y = offset
        window.layoutIfNeeded()
        #expect(view.collectionView.visibleCells.compactMap { ($0 as? LiveMapRowCell)?.headingAccessibilityValue }
            .allSatisfy { $0 == "Out of date" })
    }

    view.isDimmed = false
    window.layoutIfNeeded()
    #expect(spoken().allSatisfy { $0 == nil })
}
