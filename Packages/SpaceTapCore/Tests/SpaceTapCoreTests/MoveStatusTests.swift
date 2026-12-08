import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()

private func deskMap(moves: Bool) -> WorkspaceMap {
    WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            .init(slotID: 1, app: .init(name: "Safari", iconKey: nil), frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false),
        ], isOnScreen: true, isFullscreenLayout: false),
        .init(label: "4", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false, name: "Comms"),
    ])], movesWindows: moves)
}

private func ready(moves: Bool = true) -> RemoteHealthState {
    let update = LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: deskMap(moves: moves))
    var health = RemoteHealthState(macName: "MacBook", linkFreshness: .seconds(60))
    health.received(.init(
        requestID: 1, sessionID: session,
        workspace: .observed(remainingMilliseconds: 60_000), mode: .automatic(remainingMilliseconds: 60_000),
        map: .verified(version: update.version, remainingMilliseconds: 60_000), mapUpdate: update
    ), at: .zero)
    return health
}

private let safari = MoveTile(display: "Studio", label: "1", slotID: 1)
private let toFour = MoveSubject.tile(safari, to: .init(display: "Studio", label: "4"))

@Test("tiles lift only at Ready, with nothing pending, and when the Mac's Spaceman moves windows by name")
func movesNeedReadyAndTheCommand() {
    #expect(ready().movesEnabled(at: .zero))
    #expect(!ready(moves: false).movesEnabled(at: .zero))
    #expect(ready(moves: false).tapsEnabled(at: .zero))

    var pending = ready()
    pending.moveBegan(toFour, appName: "Safari")
    #expect(pending.pendingMove?.tile == safari)
    // A pending move holds taps back exactly as a pending tap does.
    #expect(!pending.tapsEnabled(at: .zero))
    #expect(!pending.movesEnabled(at: .zero))
    #expect(pending.label(at: .zero) == "MacBook · Ready")

    var tapping = ready()
    tapping.tapBegan(.previousWorkspace)
    #expect(!tapping.movesEnabled(at: .zero))

    var paused = RemoteHealthState(macName: "MacBook")
    paused.received(.init(
        requestID: 1, sessionID: session, workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000)
    ), at: .zero)
    #expect(!paused.movesEnabled(at: .zero))
}

@Test("“Moved” shows its notice with Undo for 8 seconds, leaves Ready in place, and goes when Undo is pressed")
func movedNoticeLastsEightSeconds() throws {
    var health = ready()
    let token = UUID()
    health.moveBegan(toFour, appName: "Safari")
    health.moveEnded(.moved, undo: token, at: .seconds(2))
    let notice = try #require(health.movedNotice(at: .seconds(2)))
    #expect(notice.spoken == "Moved Safari to 4")
    #expect(notice.undo == token)
    #expect(health.movedNotice(at: .milliseconds(9_999)) != nil)
    #expect(health.nextDeadline(after: .seconds(2)) == .seconds(10))
    #expect(health.movedNotice(at: .seconds(10)) == nil)
    #expect(health.label(at: .seconds(2)) == "MacBook · Ready")
    #expect(health.tapsEnabled(at: .seconds(2)))

    health.dismissMoved()
    #expect(health.movedNotice(at: .seconds(3)) == nil)
}

@Test("an Undo takes the notice away at once and, when it lands, offers no Undo of its own")
func undoEndsTheNotice() {
    var health = ready()
    let token = UUID()
    health.moveBegan(toFour, appName: "Safari")
    health.moveEnded(.moved, undo: token, at: .seconds(1))
    health.moveBegan(.undo(token: token), appName: "Safari")
    #expect(health.movedNotice(at: .seconds(2)) == nil)
    #expect(health.pendingMove?.tile == nil)
    health.moveEnded(.moved, undo: nil, at: .seconds(3))
    #expect(health.movedNotice(at: .seconds(3)) == nil)
    #expect(health.label(at: .seconds(3)) == "MacBook · Ready")
}

@Test("every other outcome replaces Ready for 5 seconds in a tap outcome's tone")
func moveOutcomeLabels() {
    for (outcome, words, tone) in [
        (MoveOutcome.moveUnconfirmed, "Move unconfirmed", RemoteStatus.Tone.attention),
        (.moveFailed, "Move failed", .failure),
        (.targetChanged, "Target changed", .attention),
    ] {
        var health = ready()
        health.moveBegan(toFour, appName: "Safari")
        health.moveEnded(outcome, undo: nil, at: .seconds(2))
        #expect(health.status(at: .seconds(2)) == RemoteStatus(macName: "MacBook", words: words, tone: tone))
        #expect(health.label(at: .milliseconds(6_999)) == "MacBook · \(words)")
        #expect(health.label(at: .seconds(7)) == "MacBook · Ready")
        #expect(health.movedNotice(at: .seconds(2)) == nil)
        #expect(health.movesEnabled(at: .seconds(3)))
    }

    var locked = ready()
    locked.moveBegan(toFour, appName: "Safari")
    locked.moveEnded(.notReady, undo: nil, at: .seconds(1))
    #expect(locked.label(at: .seconds(1)) == "MacBook · Ready")
}

@Test("the move menu lists every workspace of each display in the Mac's order, a named one with its name")
func moveDestinations() {
    let cards = LiveMapCards(map: deskMap(moves: true))
    #expect(cards.movesWindows)
    #expect(cards.groups[0].destinations.map(\.title) == ["1", "4 Comms"])
    #expect(cards.groups[0].destinations.map(\.spoken) == ["Workspace 1", "Workspace 4, Comms"])
    #expect(cards.groups[0].destinations[1].move == MoveDestination(display: "Studio", label: "4"))
    #expect(LiveMapCards.moveTile(cards.cards[0].tiles[0].target) == safari)
    #expect(!LiveMapCards(map: deskMap(moves: false)).movesWindows)
}

@Test("a move request names only display and label identities, and a long one is refused")
func moveRequestIsWellFormed() {
    #expect(MoveRequest(requestID: 1, heldMap: nil, subject: toFour).isWellFormed)
    #expect(MoveRequest(requestID: 1, heldMap: nil, subject: .undo(token: UUID())).isWellFormed)
    let long = MoveSubject.tile(safari, to: .init(display: "Studio", label: "123456789"))
    #expect(!MoveRequest(requestID: 1, heldMap: nil, subject: long).isWellFormed)
}
