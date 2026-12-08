import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let session = UUID()
private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

/// `tapMap` with a Spaceman that moves windows by name.
private func moveUpdate(_ revision: UInt64, onScreen: String = "1", notesOn: String = "1") -> LiveMapUpdate {
    let map = tapMap(onScreen: onScreen)
    let moved = WorkspaceMap(displays: map.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            let notes = map.displays[0].workspaces[0].tiles
            if workspace.label == "1" { return workspace.withTiles(notesOn == "1" ? notes : []) }
            if workspace.label == notesOn { return workspace.withTiles(notes) }
            return workspace
        })
    }, movesWindows: true)
    return .init(version: .init(sessionID: session, revision: revision), map: moved)
}

private func movedReply(requestID: UInt64, _ outcome: MoveOutcome, undo: UUID? = nil, _ update: LiveMapUpdate) -> PairingWireResponse {
    guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, update) else {
        fatalError("verifiedResponse returns a health reply")
    }
    return .moved(macID: macID, macName: macName, outcome: outcome, undo: undo, reply: reply)
}

private let notes = MoveTile(display: "display-main", label: "1", slotID: 11)
private let toTwo = MoveDestination(display: "display-main", label: "2")

extension ControlledHealthSender {
    var moves: [MoveRequest] {
        requests.compactMap { if case let .move(_, _, move) = $0 { move } else { nil } }
    }
}

@MainActor
private final class NoticeRecorder {
    private(set) var values: [MovedNotice?] = []
    var last: MovedNotice? { values.last ?? nil }
    func record(_ notice: MovedNotice?) { values.append(notice) }
}

@MainActor
private func movePanel(_ update: LiveMapUpdate = moveUpdate(1)) async throws -> (TapPanel, NoticeRecorder) {
    let panel = try await TapPanel.ready(update)
    let notices = NoticeRecorder()
    panel.controller.movedDidChange = { notices.record($0) }
    panel.view.moves.onMove = { tile, destination, app in panel.controller.move(tile, to: destination, appName: app) }
    return (panel, notices)
}

// MARK: The move on the wire

@MainActor
@Test("a drop sends one move naming the tile and the target; the tile keeps the pending look and every other target waits", .timeLimit(.minutes(1)))
func dropSendsOneMove() async throws {
    let (panel, notices) = try await movePanel()
    defer { panel.close() }
    let tile = try #require(panel.view.card(forWorkspace: "1")?.tileViews.first)
    #expect(panel.view.canLift(tile))

    #expect(panel.view.beginMove(from: tile))
    let two = try #require(panel.view.workspaceTarget("2"))
    #expect(panel.view.updateMove(at: two.convert(CGPoint(x: two.bounds.midX, y: two.bounds.midY), to: panel.view)))
    panel.view.endMove(droppedAt: two.convert(CGPoint(x: two.bounds.midX, y: two.bounds.midY), to: panel.view))
    await panel.sender.waitForRequests(2)
    let move = try #require(await panel.sender.moves.first)
    #expect(move.subject == .tile(notes, to: toTwo))
    #expect(move.heldMap == moveUpdate(1).version)
    await panelCondition { tile.isPending }
    // A tap meanwhile is refused, and so is another lift.
    panel.press(try panel.heading("2"))
    #expect(!panel.view.canLift(tile))

    let token = UUID()
    await panel.sender.succeedRequest(2, response: movedReply(requestID: 2, .moved, undo: token, moveUpdate(2, notesOn: "2")))
    await panelCondition { notices.last != nil }
    #expect(notices.last?.spoken == "Moved Notes to 2")
    #expect(notices.last?.undo == token)
    #expect(panel.announcements.values == ["Moved Notes to 2"])
    // Nothing is drawn in the new place until the Mac has seen the window there: now it has.
    #expect(panel.view.card(forWorkspace: "2")?.tileViews.first?.tile.appName == "Notes")
    #expect(panel.status.last == "MacBook · Ready")
    #expect(await panel.sender.taps.isEmpty)
    #expect(await panel.sender.moves.count == 1)
}

@MainActor
@Test("Undo sends the reply's token as a new move and the capsule goes at once; untouched, it goes at 8 seconds", .timeLimit(.minutes(1)))
func undoAndItsExpiry() async throws {
    let (panel, notices) = try await movePanel()
    defer { panel.close() }
    let token = UUID()
    panel.controller.move(notes, to: toTwo, appName: "Notes")
    await panel.sender.waitForRequests(2)
    await panel.sender.succeedRequest(2, response: movedReply(requestID: 2, .moved, undo: token, moveUpdate(2, notesOn: "2")))
    await panelCondition { notices.last != nil }

    #expect(panel.controller.undoMove())
    await panel.sender.waitForRequests(3)
    // Pending: a second press sends nothing.
    #expect(!panel.controller.undoMove())
    #expect(await panel.sender.moves.last?.subject == .undo(token: token))
    #expect(notices.values.last! == nil)
    await panel.sender.succeedRequest(3, response: movedReply(requestID: 3, .moved, moveUpdate(3)))
    await panelCondition { panel.view.card(forWorkspace: "1")?.tileViews.first?.tile.appName == "Notes" }
    #expect(notices.last == nil)

    // A second move, left alone: the notice lasts 8 seconds on the panel's clock.
    let (later, laterNotices) = try await movePanel()
    defer { later.close() }
    later.controller.move(notes, to: toTwo, appName: "Notes")
    await later.sender.waitForRequests(2)
    await later.sender.succeedRequest(2, response: movedReply(requestID: 2, .moved, undo: token, moveUpdate(2, notesOn: "2")))
    await panelCondition { laterNotices.last != nil }
    let shownAt = later.clock.now
    await later.clock.advance(to: shownAt + .milliseconds(7_999))
    #expect(laterNotices.last != nil)
    await later.clock.advance(to: shownAt + .seconds(8))
    await panelCondition { laterNotices.last == nil }
}

@MainActor
@Test("every other outcome shows its words in the status control for 5 seconds and is announced", .timeLimit(.minutes(1)))
func moveOutcomesOnThePanel() async throws {
    for (outcome, label) in [
        (MoveOutcome.moveFailed, "MacBook · Move failed"),
        (.targetChanged, "MacBook · Target changed"),
        (.moveUnconfirmed, "MacBook · Move unconfirmed"),
    ] {
        let (panel, notices) = try await movePanel()
        defer { panel.close() }
        panel.controller.move(notes, to: toTwo, appName: "Notes")
        await panel.sender.waitForRequests(2)
        await panel.sender.succeedRequest(2, response: movedReply(requestID: 2, outcome, moveUpdate(2)))
        await panel.status.waitFor(label)
        #expect(panel.announcements.values == [label])
        #expect(notices.last == nil)
        let tone = panel.status.statuses.last?.tone
        #expect(tone == (outcome == .moveFailed ? .failure : .attention))
    }
}

@MainActor
@Test("no answer in four seconds is “Move unconfirmed”, nothing is sent again, and health is asked at once", .timeLimit(.minutes(1)))
func unansweredMoveIsUnconfirmed() async throws {
    let (panel, _) = try await movePanel()
    defer { panel.close() }
    panel.controller.move(notes, to: toTwo, appName: "Notes")
    await panel.sender.waitForRequests(2)
    await panel.clock.waitForSleep(at: .seconds(4))
    await panel.clock.advance(to: .seconds(4))
    await panel.status.waitFor("MacBook · Move unconfirmed")
    await panel.sender.waitForRequests(3)
    await panel.sender.succeedRequest(3, response: verifiedResponse(requestID: 3, moveUpdate(2, notesOn: "2")))
    await panelCondition { panel.view.card(forWorkspace: "2")?.tileViews.first != nil }
    #expect(await panel.sender.moves.count == 1)
}

@MainActor
@Test("nothing lifts with a Spaceman that cannot move windows, while the panel is not Ready, or from a window unavailable tile", .timeLimit(.minutes(1)))
func whenTilesDoNotLift() async throws {
    let older = try await TapPanel.ready(tapUpdate(1, onScreen: "1"))
    defer { older.close() }
    let tile = try #require(older.view.card(forWorkspace: "1")?.tileViews.first)
    #expect(!older.view.canLift(tile))
    #expect(!older.view.beginMove(from: tile))
    #expect(tile.accessibilityCustomActions == nil)
    older.controller.move(notes, to: toTwo, appName: "Notes")
    #expect(await older.sender.moves.isEmpty)

    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Spaceman paused", tone: .attention), map: .shown(PanelFixture.desk().movingWindows(true)), taps: .init(enabled: false))
    let paused = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main")?.tileViews.first)
    #expect(!hosted.panel.liveMap.canLift(paused))

    var unavailable = PanelFixture.desk().movingWindows(true)
    unavailable = WorkspaceMap(displays: unavailable.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            workspace.label == "2" ? workspace.withTiles(workspace.tiles.map { .init(slotID: $0.slotID, app: nil, frame: $0.frame, isFocused: false) }) : workspace
        })
    }, movesWindows: true)
    hosted.show(ready, map: .shown(unavailable), taps: .init(enabled: true))
    let dashed = try #require(hosted.panel.liveMap.card(forWorkspace: "2", onDisplay: "display-main")?.tileViews.first)
    #expect(dashed.tile.isWindowUnavailable)
    #expect(!hosted.panel.liveMap.canLift(dashed))
    let live = try #require(hosted.panel.liveMap.card(forWorkspace: "4", onDisplay: "display-main")?.tileViews.first)
    #expect(hosted.panel.liveMap.canLift(live))
}

@MainActor
@Test("a quick touch on a tile that can lift is still a tap, and a lift ends the press without one", .timeLimit(.minutes(1)))
func quickTouchIsStillATap() async throws {
    let (panel, _) = try await movePanel()
    defer { panel.close() }
    let tile = try #require(panel.view.card(forWorkspace: "1")?.tileViews.first)
    #expect(tile.moveInteractions.count == 2)
    #expect(tile.interactions.contains { $0 is UIDragInteraction })
    #expect(tile.interactions.contains { $0 is UIContextMenuInteraction })

    // Held: the lift ends the press, and letting go sends nothing.
    tile.sendActions(for: .touchDown)
    #expect(tile.isPressed)
    panel.view.beginMove(from: tile)
    #expect(!tile.isPressed)
    tile.sendActions(for: .touchUpInside)
    panel.view.endMove(droppedAt: nil)
    // Nothing was sent: a tap or a move would be pending at once.
    #expect(panel.view.moves.source == nil)
    #expect(panel.view.taps.pending == nil)
    #expect(panel.controller.movesEnabled)

    panel.press(tile)
    await panel.sender.waitForRequests(2)
    #expect(await panel.sender.tap(inRequest: 2)?.target == .tile(display: "display-main", label: "1", slotID: 11))
}

// MARK: The drag, drawn

@MainActor
private func hostedMoveDesk(width: CGFloat) throws -> HostedPanel {
    let hosted = try HostedPanel(width: width)
    hosted.show(ready, map: .shown(namedDesk().movingWindows(true)), taps: .init(enabled: true))
    hosted.panel.showAgents(AgentFixture.listed())
    hosted.window.layoutIfNeeded()
    return hosted
}

@MainActor
private func centre(of view: UIView, in map: LiveMapView) -> CGPoint {
    view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: map)
}

@MainActor
@Test("in flight: the held tile leaves a dashed place, other tiles fade to 55% and headers to 75%, empty labels become chips", .timeLimit(.minutes(1)))
func heldTileLook() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    let five = try #require(map.card(forWorkspace: "5", onDisplay: "display-main"))
    let safari = try #require(five.tileViews.last)
    #expect(safari.tile.appName == "Safari")
    #expect(map.beginMove(from: safari))

    #expect(safari.isLiftedAway)
    #expect(safari.backgroundColor == nil)
    #expect(safari.alpha == 1)
    for tile in five.tileViews.dropLast() { #expect(abs(tile.alpha - LiveMapMoveLook.tileDim) < 0.001) }
    let four = try #require(map.card(forWorkspace: "4", onDisplay: "display-main"))
    #expect(four.tileViews.allSatisfy { abs($0.alpha - LiveMapMoveLook.tileDim) < 0.001 })
    #expect(abs(four.headerControl.alpha - LiveMapMoveLook.headerDim) < 0.001)
    let three = try #require(map.emptyLabel(forWorkspace: "3", onDisplay: "display-main"))
    #expect(three.chip == .shown)
    // A view-only label becomes a chip too: a window can start any workspace.
    #expect(map.emptyLine(onDisplay: "display-side")?.controls.allSatisfy { $0.chip == .shown } == true)
}

@MainActor
@Test("under the finger a card turns dark green with a mint ring and Move here, its tiles at 80%; a chip turns mint; the tile's own card shows nothing", .timeLimit(.minutes(1)))
func landingLook() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    let five = try #require(map.card(forWorkspace: "5", onDisplay: "display-main"))
    let safari = try #require(five.tileViews.last)
    map.beginMove(from: safari)

    let four = try #require(map.card(forWorkspace: "4", onDisplay: "display-main"))
    #expect(map.updateMove(at: centre(of: four, in: map)))
    #expect(four.showsLandingRing)
    #expect(four.contentView.backgroundColor == LiveMapMoveLook.landingCard)
    #expect(four.headerControl.showsMoveHereWords)
    #expect(four.headerControl.alpha == 1)
    #expect(four.tileViews.allSatisfy { abs($0.alpha - LiveMapMoveLook.landingTileDim) < 0.001 })
    // “On screen” stays on the card that is on screen.
    let one = try #require(map.card(forWorkspace: "1", onDisplay: "display-main"))
    #expect(one.headerControl.showsOnScreenWords)

    #expect(!map.updateMove(at: centre(of: five, in: map)))
    #expect(!five.showsLandingRing && !four.showsLandingRing)

    let six = try #require(map.emptyLabel(forWorkspace: "6", onDisplay: "display-main"))
    #expect(map.updateMove(at: centre(of: six, in: map)))
    #expect(six.chip == .over)
    #expect(six.label.textColor == PanelTheme.mint)
    // Not colour alone: the chip under the finger wears a ring, as the card does.
    #expect(six.chipRingWidth == 2)
    let seven = try #require(map.emptyLabel(forWorkspace: "7", onDisplay: "display-main"))
    #expect(seven.chipRingWidth == 0)

    // Let go nowhere: the tile goes back and nothing is sent.
    var sent: [(MoveTile, MoveDestination)] = []
    map.moves.onMove = { tile, destination, _ in sent.append((tile, destination)) }
    map.endMove(droppedAt: centre(of: five, in: map))
    #expect(sent.isEmpty)
    #expect(!safari.isLiftedAway)
    #expect(five.tileViews.allSatisfy { $0.alpha == 1 })
    #expect(six.chip == .none)
}

@MainActor
@Test("a drop on a card or an empty number on either display sends the move to that workspace", .timeLimit(.minutes(1)))
func dropTargets() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    var sent: [(MoveTile, MoveDestination, String)] = []
    map.moves.onMove = { sent.append(($0, $1, $2)) }
    let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    let safariTile = MoveTile(display: "display-main", label: "5", slotID: 53)

    for (target, destination) in [
        (try #require(map.card(forWorkspace: "4", onDisplay: "display-main")) as UIView, MoveDestination(display: "display-main", label: "4")),
        (try #require(map.emptyLabel(forWorkspace: "7", onDisplay: "display-main")), MoveDestination(display: "display-main", label: "7")),
        (try #require(map.emptyLabel(forWorkspace: "3", onDisplay: "display-side")), MoveDestination(display: "display-side", label: "3")),
        (try #require(map.card(forWorkspace: "2", onDisplay: "display-side")), MoveDestination(display: "display-side", label: "2")),
    ] {
        map.beginMove(from: safari)
        map.updateMove(at: centre(of: target, in: map))
        map.endMove(droppedAt: centre(of: target, in: map))
        #expect(sent.last?.0 == safariTile)
        #expect(sent.last?.1 == destination)
        #expect(sent.last?.2 == "Safari")
    }
    #expect(sent.count == 4)
}

@MainActor
@Test("the map scrolls while the held tile is within 60 points of its top or bottom edge", .timeLimit(.minutes(1)))
func dragScrollsNearTheEdges() async throws {
    let hosted = try hostedMoveDesk(width: 375)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    // Scrolling steps on the test's command.
    map.sleepFor = { _ in try await Task.sleep(for: .seconds(60)) }
    let tile = try #require(map.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.first)
    map.beginMove(from: tile)
    let height = map.bounds.height
    #expect(map.collectionView.contentSize.height > height)

    map.updateMove(at: CGPoint(x: 100, y: height / 2))
    #expect(map.moves.scrollVelocity == 0)
    map.updateMove(at: CGPoint(x: 100, y: height - 61))
    #expect(map.moves.scrollVelocity == 0)
    map.updateMove(at: CGPoint(x: 100, y: height - 30))
    #expect(map.moves.scrollVelocity > 0)
    let before = map.collectionView.contentOffset.y
    map.scrollStep(seconds: 0.1)
    #expect(map.collectionView.contentOffset.y > before)

    map.updateMove(at: CGPoint(x: 100, y: 20))
    #expect(map.moves.scrollVelocity < 0)
    // Closer to the edge is faster.
    let slow = map.moves.scrollVelocity
    map.updateMove(at: CGPoint(x: 100, y: 2))
    #expect(map.moves.scrollVelocity < slow)
    map.endMove(droppedAt: nil)
    #expect(map.moves.scrollVelocity == 0)
}

@MainActor
@Test("with Reduce Motion the lifted tile keeps its size; otherwise it grows to 106%", .timeLimit(.minutes(1)))
func liftedSize() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    map.motion.reduceMotion = { false }
    #expect(map.liftedTransform == CGAffineTransform(scaleX: 1.06, y: 1.06))
    map.motion.reduceMotion = { true }
    #expect(map.liftedTransform == .identity)

    let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    let lifted = map.liftedPreview(for: safari)
    #expect(lifted.backgroundColor == PanelTheme.tilePressed)
    #expect(lifted.layer.borderWidth == 1)
    #expect(lifted.layer.shadowOffset == CGSize(width: 0, height: 22))
    #expect(lifted.bounds.size == safari.bounds.size)
}

// MARK: Move to

@MainActor
@Test("Move to lists every workspace by display, a named one with its name, the tile's own workspace disabled", .timeLimit(.minutes(1)))
func moveToMenu() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    let menu = try #require(map.moveMenu(for: safari.tile, appName: "Safari"))
    #expect(menu.title == "Move to")
    let groups = menu.children.compactMap { $0 as? UIMenu }
    #expect(groups.map(\.title) == ["Studio Display", "Studio Display"])
    #expect(groups.allSatisfy { $0.options.contains(.displayInline) })
    let main = groups[0].children.compactMap { $0 as? UIAction }
    #expect(main.map(\.title) == ["1 Code", "2 Research", "3", "4 Comms", "5", "6", "7", "8", "9", "10"])
    #expect(main.first { $0.title == "5" }?.attributes.contains(.disabled) == true)
    #expect(main.filter { $0.attributes.contains(.disabled) }.count == 1)
    #expect(main[1].accessibilityLabel == "Workspace 2, Research")
    let side = groups[1].children.compactMap { $0 as? UIAction }
    #expect(side.map(\.title).prefix(2) == ["1 Chat", "2"])
    #expect(side.allSatisfy { !$0.attributes.contains(.disabled) })

    var sent: [MoveDestination] = []
    map.moves.onMove = { _, destination, _ in sent.append(destination) }
    let destination = try #require(map.cards?.groups[1].destinations[1])
    map.chooseMove(MoveTile(display: "display-main", label: "5", slotID: 53), to: destination, appName: "Safari")
    #expect(sent == [MoveDestination(display: "display-side", label: "2")])
}

@MainActor
@Test("VoiceOver has Move to as an action on every tile that can move, opening a sheet of the other workspaces", .timeLimit(.minutes(1)))
func voiceOverMoveTo() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    let action = try #require(safari.accessibilityCustomActions?.first)
    #expect(action.name == "Move to")
    #expect(safari.accessibilityCustomActions?.count == 1)

    var presented: [UIAlertController] = []
    map.moves.presentSheet = { presented.append($0) }
    #expect(action.actionHandler?(action) == true)
    let sheet = try #require(presented.first)
    #expect(sheet.preferredStyle == .actionSheet)
    let titles = sheet.actions.map(\.title)
    #expect(titles.contains("Studio Display · 4 Comms"))
    // Every workspace of both displays but Safari's own, then Cancel.
    #expect(titles.count == 9 + 10 + 1)
    #expect(titles.prefix(4) == ["Studio Display · 1 Code", "Studio Display · 2 Research", "Studio Display · 3", "Studio Display · 4 Comms"])
    #expect(titles.last == "Cancel")

    // Not Ready: no action.
    hosted.show(.init(macName: "MacBook", words: "Spaceman paused", tone: .attention), map: .shown(namedDesk().movingWindows(true)), taps: .init(enabled: false))
    let paused = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    #expect(paused.accessibilityCustomActions == nil)
}

@MainActor
@Test("a crowded card offers Move to for each window in its window list", .timeLimit(.minutes(1)))
func crowdedCardOffersMoveTo() async throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    // Thirteen windows side by side on Workspace 1: no tile keeps 44 points.
    let crowdedMap = WorkspaceMap(displays: [.init(id: "display-main", name: "Studio", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: (0..<13).map { index in
            .init(slotID: UInt64(index + 1), app: .init(name: "App \(index + 1)", iconKey: nil),
                  frame: .init(x: Double(index) / 13, y: 0, width: 1 / 13, height: 1), isFocused: false)
        }, isOnScreen: true, isFullscreenLayout: false),
        .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false),
    ])], movesWindows: true)
    hosted.show(ready, map: .shown(crowdedMap), taps: .init(enabled: true))
    let crowded = try #require(hosted.panel.liveMap.collectionView.visibleCells.compactMap { $0 as? WorkspaceCardCell }.first { $0.isCrowded })
    let card = try #require(crowded.card)
    let menu = try #require(hosted.panel.liveMap.windowList(for: card) as UIMenu?)
    let moves = try #require(menu.children.compactMap { $0 as? UIMenu }.first)
    #expect(moves.title == "Move to")
    #expect(moves.children.count == card.windowList.count)
    #expect((moves.children.first as? UIMenu)?.title == "Move to · \(card.windowList[0].appName)")
}

// MARK: The capsule

@MainActor
@Test("“Moved” shows a 44 point capsule in the middle of the top bar, under it below 500 points, with an Undo target at least 44 points wide", .timeLimit(.minutes(1)))
func movedCapsule() async throws {
    let notice = MovedNotice(appName: "Safari", label: "4", undo: UUID(), until: .seconds(8))
    for width in [1194.0, 375] {
        let hosted = try hostedMoveDesk(width: width)
        defer { hosted.close() }
        let panel = hosted.panel
        panel.showMoved(notice)
        hosted.window.layoutIfNeeded()
        let capsule = panel.movedCapsule
        #expect(!capsule.isHidden)
        #expect(capsule.text == "Moved Safari to 4")
        #expect(capsule.message.accessibilityLabel == "Moved Safari to 4")
        let frame = capsule.convert(capsule.bounds, to: hosted.window)
        let bar = panel.statusControl.convert(panel.statusControl.bounds, to: hosted.window)
        #expect(frame.height == 44)
        #expect(abs(frame.midX - hosted.window.bounds.midX) < 1)
        if width >= 500 {
            #expect(abs(frame.midY - bar.midY) < 1)
            #expect(frame.minX > bar.maxX)
        } else {
            #expect(abs(frame.minY - (bar.maxY + 8)) < 1)
        }
        let undo = capsule.undoButton.convert(capsule.undoButton.bounds, to: hosted.window)
        #expect(undo.height == 44 && undo.width >= 44)
        var undone = 0
        capsule.onUndo = { undone += 1 }
        capsule.undoButton.sendActions(for: .touchUpInside)
        #expect(undone == 1)
        panel.showMoved(nil)
        #expect(capsule.isHidden)
    }
}

@MainActor
@Test("at the largest accessibility size the capsule grows with its text and clips none of it", .timeLimit(.minutes(1)))
func movedCapsuleAtTheLargestTextSize() async throws {
    // The capsule alone in a small window: a whole panel at this size would
    // starve the picture tests running beside it.
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 600, height: 200)
    window.rootViewController = UIViewController()
    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
    window.isHidden = false
    defer { window.isHidden = true }
    let root = try #require(window.rootViewController?.view)
    let capsule = MovedCapsule()
    root.addSubview(capsule)
    NSLayoutConstraint.activate([
        capsule.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
        capsule.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
    ])
    capsule.show(MovedNotice(appName: "Safari", label: "4", undo: UUID(), until: .seconds(8)))
    window.layoutIfNeeded()

    let line = capsule.message.font.lineHeight
    // The line alone is taller than the old fixed 44 points.
    try #require(line > 44)
    #expect(capsule.bounds.height >= line + 16)
    #expect(capsule.layer.cornerRadius == capsule.bounds.height / 2)
    let message = capsule.message.frame
    #expect(message.minY >= 0 && message.maxY <= capsule.bounds.height)
    #expect(message.height >= line)
    // Undo's target is still the whole height, and its title fits inside it.
    let undo = capsule.undoButton.frame
    #expect(undo.height == capsule.bounds.height && undo.width >= 44)
    let title = try #require(capsule.undoButton.titleLabel)
    let titleFrame = title.convert(title.bounds, to: capsule)
    #expect(titleFrame.minY >= 0 && titleFrame.maxY <= capsule.bounds.height)
}

// MARK: Pictures

/// The fixture desk after Safari moved from Workspace 5 into Workspace 4.
private func movedDesk() -> WorkspaceMap {
    let desk = namedDesk()
    return WorkspaceMap(displays: desk.displays.map { display in
        WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
            guard display.id == "display-main" else { return workspace }
            let tiles = workspace.tiles
            switch workspace.label {
            case "4":
                return workspace.withTiles([
                    tiles[0],
                    .init(slotID: 43, app: tiles[1].app, frame: .init(x: 0.5, y: 0, width: 0.5, height: 0.5), isFocused: false),
                    .init(slotID: 44, app: .init(name: "Safari", iconKey: "fixture-Safari"), frame: .init(x: 0.5, y: 0.5, width: 0.5, height: 0.5), isFocused: false),
                ])
            case "5":
                return workspace.withTiles([
                    tiles[0],
                    .init(slotID: 52, app: tiles[1].app, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1), isFocused: false),
                ])
            default:
                return workspace
            }
        })
    }, movesWindows: true)
}

@MainActor
@Test("pictures of a tile held over another card, and of the panel after the drop, at 1194 and 375 points", .timeLimit(.minutes(1)))
func movePictures() async throws {
    for width in [1194.0, 375] {
        let held = try hostedMoveDesk(width: width)
        defer { held.close() }
        let map = held.panel.liveMap
        let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
        let four = try #require(map.card(forWorkspace: "4", onDisplay: "display-main"))
        map.beginMove(from: safari)
        let over = centre(of: four, in: map)
        map.updateMove(at: CGPoint(x: over.x + four.bounds.width * 0.1, y: over.y + 8))
        // The system draws the lifted tile while a finger holds it; the
        // picture places the same view it is given, at the same size.
        let lifted = map.liftedPreview(for: safari)
        lifted.center = map.convert(CGPoint(x: over.x + four.bounds.width * 0.1, y: over.y + 8), to: held.window)
        lifted.transform = map.liftedTransform
        held.window.addSubview(lifted)
        try await held.picture(named: "move-drag-\(Int(width))")
        lifted.removeFromSuperview()
        map.endMove(droppedAt: nil)

        let done = try HostedPanel(width: width)
        defer { done.close() }
        done.show(ready, map: .shown(movedDesk()), taps: .init(enabled: true))
        done.panel.showAgents(AgentFixture.listed())
        done.panel.showMoved(MovedNotice(appName: "Safari", label: "4", undo: UUID(), until: .seconds(8)))
        done.window.layoutIfNeeded()
        try await done.picture(named: "move-done-\(Int(width))")
        expectTargetsFit(done.panel.liveMap, in: done.window)
    }
}

@MainActor
@Test("a drop after the panel stops being Ready mid-drag lands nowhere, sends nothing, and pulses the status", .timeLimit(.minutes(1)))
func dropAfterReadyEndsIsRefused() async throws {
    let hosted = try hostedMoveDesk(width: 1194)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    var sent = 0
    var refused = 0
    map.moves.onMove = { _, _, _ in sent += 1 }
    map.onRefusedPress = { refused += 1 }
    let safari = try #require(map.card(forWorkspace: "5", onDisplay: "display-main")?.tileViews.last)
    let four = try #require(map.card(forWorkspace: "4", onDisplay: "display-main"))
    map.beginMove(from: safari)
    #expect(map.updateMove(at: centre(of: four, in: map)))

    // The Mac stops answering: the panel leaves Ready under the finger.
    hosted.panel.showTaps(.init(enabled: false))
    #expect(!map.updateMove(at: centre(of: four, in: map)))
    #expect(!four.showsLandingRing)
    map.endMove(droppedAt: centre(of: four, in: map))
    #expect(sent == 0)
    #expect(refused == 1)
    #expect(!safari.isLiftedAway)
}

/// The map's scroll steps, released by the test one at a time.
@MainActor
private final class ScrollSteps {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var count: Int { waiting.count }

    func sleep() async { await withCheckedContinuation { waiting.append($0) } }

    /// Lets the oldest waiting step go on.
    func releaseOldest() { if !waiting.isEmpty { waiting.removeFirst().resume() } }

    func releaseAll() { while !waiting.isEmpty { releaseOldest() } }
}

@MainActor
@Test("auto-scroll never runs two loops after a cancel and a quick restart", .timeLimit(.minutes(1)))
func autoScrollRunsOneLoop() async throws {
    let hosted = try hostedMoveDesk(width: 375)
    defer { hosted.close() }
    let map = hosted.panel.liveMap
    let steps = ScrollSteps()
    // Each 16 ms step waits for the test, and a cancelled one still has to be let go.
    map.sleepFor = { _ in await steps.sleep() }
    let tile = try #require(map.card(forWorkspace: "1", onDisplay: "display-main")?.tileViews.first)
    map.beginMove(from: tile)
    let edge = CGPoint(x: 100, y: map.bounds.height - 10)
    let middle = CGPoint(x: 100, y: map.bounds.height / 2)

    // Loop A starts and waits on its step.
    map.updateMove(at: edge)
    await panelCondition { steps.count == 1 }
    // Away from the edge and straight back: A is cancelled, loop B starts.
    map.updateMove(at: middle)
    map.updateMove(at: edge)
    let loopB = try #require(map.moves.scrollTask)
    await panelCondition { steps.count == 2 }
    #expect(map.moves.runningScrollLoops == 2)

    // A's step ends after it was cancelled: it stops, and B stays the loop.
    steps.releaseOldest()
    await panelCondition { map.moves.runningScrollLoops == 1 }
    #expect(map.moves.scrollTask == loopB)
    map.updateMove(at: edge)
    #expect(map.moves.scrollTask == loopB)
    #expect(map.moves.runningScrollLoops == 1)

    map.endMove(droppedAt: nil)
    steps.releaseAll()
    await panelCondition { map.moves.runningScrollLoops == 0 }
}
