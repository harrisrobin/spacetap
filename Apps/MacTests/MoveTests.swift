import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

private let movable: Set<String> = [SpacemanCapability.moveWindow, "switch-target-display"]

/// One display, “Studio”: Notes (window 1) and Mail (window 2) on Workspace
/// 1, an empty Workspace 2 and 3. `notesOn` puts Notes somewhere else, in a
/// new slot, as Spaceman does when it moves a window.
private func deskMap(notesOn label: String = "1", onScreen: String = "1") -> WorkspaceMap {
    func tile(_ slot: UInt64, _ app: String, x: Double, width: Double) -> WorkspaceMapTile {
        .init(slotID: slot, app: .init(name: app, iconKey: nil), frame: .init(x: x, y: 0, width: width, height: 1), isFocused: false)
    }
    let notesSlot: UInt64 = label == "1" ? 1 : 9
    var tiles: [String: [WorkspaceMapTile]] = ["1": [], "2": [], "3": []]
    tiles["1"]!.append(tile(2, "Mail", x: label == "1" ? 0.5 : 0, width: label == "1" ? 0.5 : 1))
    tiles[label]!.append(tile(notesSlot, "Notes", x: 0, width: label == "1" ? 0.5 : 1))
    return WorkspaceMap(displays: [
        .init(name: "Studio", workspaces: ["1", "2", "3"].map { workspace in
            .init(label: workspace, tileDetailsAvailable: true, tiles: tiles[workspace]!,
                  isOnScreen: workspace == onScreen, isFullscreenLayout: false)
        }),
    ])
}

private func row(_ label: String, on display: String = "Studio") -> LiveMapRowKey {
    .init(display: display, label: label)
}

/// What the Mac knows behind `deskMap`: Notes is window 1 wherever it is.
private func deskEvidence(notesOn label: String = "1") -> LiveMapEvidence {
    var evidence = LiveMapEvidence()
    let notesSlot: UInt64 = label == "1" ? 1 : 9
    evidence.windows[.init(row: row(label), slotID: notesSlot)] = testWindow(1)
    evidence.windows[.init(row: row("1"), slotID: 2)] = testWindow(2)
    evidence.placements = [testWindow(1): row(label), testWindow(2): row("1")]
    for label in ["1", "2", "3"] { evidence.rowNames[row(label)] = .label }
    return evidence
}

private let notes = MoveTile(display: "Studio", label: "1", slotID: 1)

private func notesTo(_ label: String, on display: String = "Studio") -> MoveSubject {
    .tile(notes, to: MoveDestination(display: display, label: label))
}

@MainActor
private func movableDesk() async throws -> TapDesk {
    try await TapDesk.ready(with: deskMap(), evidence: deskEvidence(), capabilities: movable)
}

@MainActor
@Test("the map says whether Spaceman can move a window by name, and a change in what Spaceman says is a new map version", .timeLimit(.minutes(1)))
func mapSaysWhetherWindowsMove() async throws {
    let older = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence())
    defer { older.finish() }
    let olderMap = try #require(await older.health.remoteHealthRequested(requestID: 3, observerID: "ipad").mapUpdate)
    #expect(!olderMap.map.movesWindows)

    let desk = try await movableDesk()
    defer { desk.finish() }
    let current = try #require(await desk.health.remoteHealthRequested(requestID: 3, observerID: "ipad").mapUpdate)
    #expect(current.map.movesWindows)

    // Spaceman restarts as a build without the command: tiles stop lifting.
    await desk.source.report(capabilities: [])
    await desk.clock.advance(to: .seconds(2))
    await desk.source.waitForModeProbe(count: 2)
    await desk.source.completeHealthProbe()
    await waitUntil("the map stops saying windows move") { desk.health.currentMap?.map.movesWindows == false }
    #expect(desk.health.currentMap?.version != current.version)
}

@MainActor
@Test("a move names its window by identity, switches nothing, and is “Moved” only when that window is seen in the target workspace", .timeLimit(.minutes(1)))
func moveIsConfirmedByTheWindowItself() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }

    let move = desk.move(notesTo("2"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    // Still in Workspace 1: not yet.
    await desk.observer.answer(deskMap(), placements: deskEvidence().placements)
    await desk.observer.waitForObservation(3)
    // Workspace 2 now holds a window in a new slot, and it is window 1.
    await desk.observer.answer(deskMap(notesOn: "2"), windows: deskEvidence(notesOn: "2").windows, placements: deskEvidence(notesOn: "2").placements)
    let (outcome, undo, reply) = await move.value

    #expect(outcome == .moved)
    #expect(undo != nil)
    #expect(await desk.commands.sent == [.moveWindow(window: 1, workspace: "2", display: nil)])
    // The reply carries the map from the read that saw it.
    #expect(reply.mapUpdate?.map.displays == deskMap(notesOn: "2").displays)
}

@MainActor
@Test("the move command has fixed arguments and never follows the window", .timeLimit(.minutes(1)))
func moveCommandArguments() {
    #expect(SpacemanTapCommand.moveWindow(window: 101, workspace: "4", display: nil).arguments
        == ["ctl", "move-window", "--window", "101", "4"])
    #expect(SpacemanTapCommand.moveWindow(window: 202, workspace: "1", display: "display-b").arguments
        == ["ctl", "move-window", "--window", "202", "1", "--display", "display-b"])
}

@MainActor
@Test("a move the Mac does not see land within 2 seconds is “Move unconfirmed”, and nothing is sent again", .timeLimit(.minutes(1)))
func unseenMoveIsUnconfirmed() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }

    let move = desk.move(notesTo("2"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(3)
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.clock.advance(to: .seconds(2))
    let (outcome, undo, _) = await move.value
    #expect(outcome == .moveUnconfirmed)
    #expect(undo == nil)
    #expect(await desk.commands.sent.count == 1)
}

@MainActor
@Test("Spaceman refusing the move, or newly reporting an error while the Mac waits, is “Move failed”", .timeLimit(.minutes(1)))
func refusedOrReportedMoveFails() async throws {
    let refused = try await movableDesk()
    defer { refused.finish() }
    await refused.commands.answer(with: .refuse)
    let first = refused.move(notesTo("2"))
    await refused.observer.waitForObservation(1)
    await refused.observer.answer(deskMap())
    #expect(await first.value.0 == .moveFailed)

    let reported = try await movableDesk()
    defer { reported.finish() }
    let second = reported.move(notesTo("2"))
    await reported.observer.waitForObservation(1)
    await reported.observer.answer(deskMap(), lastError: "Hotkeys unavailable")
    await reported.observer.waitForObservation(2)
    // The error from before the command says nothing about this move.
    await reported.observer.answer(deskMap(), lastError: "Hotkeys unavailable")
    await reported.observer.waitForObservation(3)
    await reported.observer.answer(deskMap(), lastError: "Display X is not connected")
    let (outcome, undo, _) = await second.value
    #expect(outcome == .moveFailed)
    #expect(undo == nil)
    #expect(await reported.commands.sent.count == 1)
}

@MainActor
@Test("a tile that no longer holds its window, a target that is gone or is the tile's own workspace, or a Spaceman without the command is Target changed, with nothing sent", .timeLimit(.minutes(1)))
func staleMoveIsTargetChanged() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }

    let gone = await desk.move(notesTo("7"), requestID: 3).value
    let own = await desk.move(notesTo("1"), requestID: 4).value
    let otherDisplay = await desk.move(notesTo("2", on: "Elsewhere"), requestID: 5).value
    let noSlot = await desk.move(.tile(MoveTile(display: "Studio", label: "1", slotID: 5), to: .init(display: "Studio", label: "2")), requestID: 6).value
    let unknown = await desk.move(notesTo("2"), requestID: 7, held: .init(sessionID: desk.held.sessionID, revision: 99)).value
    #expect([gone.0, own.0, otherDisplay.0, noSlot.0, unknown.0] == Array(repeating: .targetChanged, count: 5))

    // The Mac's next read finds another window behind Notes' tile.
    var replaced = deskEvidence()
    replaced.windows[.init(row: row("1"), slotID: 1)] = testWindow(99)
    await desk.reader.waitForRead(count: 2)
    await desk.reader.finishRead(with: deskMap(), evidence: replaced)
    await waitForFinishedMapReads(2, in: desk.health)
    let swapped = await desk.move(notesTo("2"), requestID: 8).value
    #expect(swapped.0 == .targetChanged)

    let older = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence())
    defer { older.finish() }
    #expect(await older.move(notesTo("2")).value.0 == .targetChanged)

    #expect(await desk.commands.sent.isEmpty)
    #expect(await older.commands.sent.isEmpty)
    #expect(await desk.observer.count == 0)
}

@MainActor
@Test("a repeated move ID gets the first outcome and reaches Spaceman once", .timeLimit(.minutes(1)))
func repeatedMoveRunsOnce() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }
    let id = UUID()

    let first = desk.move(notesTo("2"), id: id)
    await desk.observer.waitForObservation(1)
    // While it runs, a repeat is unconfirmed and sends nothing.
    #expect(await desk.move(notesTo("2"), id: id, requestID: 4).value.0 == .moveUnconfirmed)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(deskMap(notesOn: "2"), windows: deskEvidence(notesOn: "2").windows, placements: deskEvidence(notesOn: "2").placements)
    let (outcome, undo, _) = await first.value
    #expect(outcome == .moved)

    let again = await desk.move(notesTo("3"), id: id, requestID: 5).value
    #expect(again.0 == .moved)
    #expect(again.1 == undo)
    #expect(await desk.commands.sent.count == 1)
}

@MainActor
@Test("a move waits for a tap already running, so one tap or move reaches Spaceman at a time", .timeLimit(.minutes(1)))
func movesShareTheTapQueue() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }

    let tap = desk.tap(.workspace(display: "Studio", label: "2"))
    await desk.observer.waitForObservation(1)
    let move = desk.move(notesTo("3"), requestID: 4)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])
    await desk.observer.answer(deskMap(onScreen: "2"))
    #expect(await tap.value.0 == .confirmed)

    await desk.observer.waitForObservation(3)
    await desk.observer.answer(deskMap(onScreen: "2"))
    await desk.observer.waitForObservation(4)
    var landed = deskEvidence(notesOn: "3")
    landed.placements[testWindow(1)] = row("3")
    await desk.observer.answer(deskMap(notesOn: "3", onScreen: "2"), windows: landed.windows, placements: landed.placements)
    #expect(await move.value.0 == .moved)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2"), .moveWindow(window: 1, workspace: "3", display: nil)])
}

@MainActor
@Test("Undo moves the same window back as a new move, once, for 8 seconds, for the device it was given to", .timeLimit(.minutes(1)))
func undoMovesTheWindowBack() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }

    let move = desk.move(notesTo("2"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(deskMap(notesOn: "2"), windows: deskEvidence(notesOn: "2").windows, placements: deskEvidence(notesOn: "2").placements)
    let token = try #require(await move.value.1)

    // Another device cannot spend it.
    #expect(await desk.move(.undo(token: token), requestID: 4, observerID: "other").value.0 == .targetChanged)

    let undo = desk.move(.undo(token: token), requestID: 5)
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(deskMap(notesOn: "2"))
    await desk.observer.waitForObservation(4)
    await desk.observer.answer(deskMap(), windows: deskEvidence().windows, placements: deskEvidence().placements)
    let (outcome, again, _) = await undo.value
    #expect(outcome == .moved)
    // An Undo offers no Undo of its own.
    #expect(again == nil)
    #expect(await desk.commands.sent == [
        .moveWindow(window: 1, workspace: "2", display: nil),
        .moveWindow(window: 1, workspace: "1", display: nil),
    ])

    // Spent.
    #expect(await desk.move(.undo(token: token), requestID: 6).value.0 == .targetChanged)
    #expect(await desk.commands.sent.count == 2)
}

/// Moves Notes from Workspace 1 to 2 and returns the Undo token.
@MainActor
private func moveNotesToTwo(on desk: TapDesk, observations: Int, requestID: UInt64) async throws -> UUID {
    let move = desk.move(notesTo("2"), requestID: requestID)
    await desk.observer.waitForObservation(observations + 1)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(observations + 2)
    await desk.observer.answer(deskMap(notesOn: "2"), windows: deskEvidence(notesOn: "2").windows, placements: deskEvidence(notesOn: "2").placements)
    return try #require(await move.value.1)
}

/// Sends an Undo and lets it land: Notes back on Workspace 1.
@MainActor
private func undo(_ token: UUID, on desk: TapDesk, observations: Int, requestID: UInt64) async -> MoveOutcome {
    let undo = desk.move(.undo(token: token), requestID: requestID)
    await desk.observer.waitForObservation(observations + 1)
    await desk.observer.answer(deskMap(notesOn: "2"))
    await desk.observer.waitForObservation(observations + 2)
    await desk.observer.answer(deskMap(), windows: deskEvidence().windows, placements: deskEvidence().placements)
    return await undo.value.0
}

@MainActor
@Test("an Undo sent while the capsule shows is honoured: the Mac keeps it a second past the panel's 8, and not after", .timeLimit(.minutes(1)))
func undoOutlastsTheCapsule() async throws {
    // Evidence that stays fresh for a minute keeps the desk Ready while the clock runs.
    let desk = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence(), capabilities: movable, freshness: .seconds(60))
    defer { desk.finish() }

    // The reply reaches the panel a moment after the Mac granted Undo; the
    // panel's last moment is just under 8 seconds after that.
    let first = try await moveNotesToTwo(on: desk, observations: 0, requestID: 3)
    await desk.clock.advance(to: .milliseconds(8_999))
    #expect(await undo(first, on: desk, observations: 2, requestID: 4) == .moved)
    #expect(await desk.commands.sent.count == 2)

    let second = try await moveNotesToTwo(on: desk, observations: 4, requestID: 5)
    await desk.clock.advance(to: .milliseconds(17_999))
    let expired = await desk.move(.undo(token: second), requestID: 6).value.0
    #expect(expired == .targetChanged, "\(expired)")
    #expect(await desk.commands.sent.count == 3)
}

@MainActor
@Test("an Undo that arrives in time is honoured even when a tap holds the queue past its deadline", .timeLimit(.minutes(1)))
func undoAdmittedOnArrival() async throws {
    let desk = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence(), capabilities: movable, freshness: .seconds(60))
    defer { desk.finish() }
    let token = try await moveNotesToTwo(on: desk, observations: 0, requestID: 3)

    await desk.clock.advance(to: .milliseconds(8_500))
    let tap = desk.tap(.workspace(display: "Studio", label: "3"), requestID: 4)
    await desk.observer.waitForObservation(3)
    // The Undo arrives at 8.5 seconds and waits behind the tap.
    let undo = desk.move(.undo(token: token), requestID: 5)
    await waitUntil("the Undo is admitted") { desk.health.undoGrants[token]?.admitted == true }
    await desk.observer.answer(deskMap(notesOn: "2"))
    await desk.observer.waitForObservation(4)
    await desk.clock.advance(to: .milliseconds(9_500))
    let moved = deskEvidence(notesOn: "2")
    await desk.observer.answer(deskMap(notesOn: "2", onScreen: "3"), windows: moved.windows, placements: moved.placements)
    #expect(await tap.value.0 == .confirmed)

    // Its turn comes after the grant's deadline: it still runs.
    await desk.observer.waitForObservation(5)
    await desk.observer.answer(deskMap(notesOn: "2", onScreen: "3"))
    await desk.observer.waitForObservation(6)
    await desk.observer.answer(deskMap(onScreen: "3"), windows: deskEvidence().windows, placements: deskEvidence().placements)
    #expect(await undo.value.0 == .moved)
    #expect(await desk.commands.sent.last == .moveWindow(window: 1, workspace: "1", display: nil))
}

@MainActor
@Test("a repeated move ID gets its first outcome even once the Mac is locked", .timeLimit(.minutes(1)))
func repeatedMoveBeforeTheLock() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }
    let id = UUID()
    #expect(await desk.move(notesTo("7"), id: id).value.0 == .targetChanged)
    await desk.session.setLocked(true)
    #expect(await desk.move(notesTo("7"), id: id, requestID: 4).value.0 == .targetChanged)
    #expect(await desk.move(notesTo("7"), requestID: 5).value.0 == .notReady)
}

@MainActor
@Test("with per-display workspaces, a numbered target on another display is named by Spaceman's own display id; on the window's own display and for a named workspace it is not", .timeLimit(.minutes(1)))
func perDisplayMoveNamesTheDisplay() async throws {
    let map = perDisplayTestMap(mainOnScreen: "1")
    var evidence = map.testEvidence(perDisplay: true)
    evidence.perDisplayWorkspaces = true
    evidence.durableDisplays = ["display-main": "main-spaceman-id", "display-side": "side-spaceman-id"]
    let desk = try await TapDesk.ready(with: map, perDisplay: true, evidence: evidence, capabilities: movable)
    defer { desk.finish() }

    let mail = MoveTile(display: "display-main", label: "1", slotID: 11)
    // The empty Workspace 3 on the other display.
    let across = desk.move(.tile(mail, to: .init(display: "display-side", label: "3")))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(map)
    await desk.observer.waitForObservation(2)
    var landed = evidence
    landed.placements[testWindow(11)] = .init(display: "display-side", label: "3")
    await desk.observer.answer(map, placements: landed.placements)
    #expect(await across.value.0 == .moved)

    let home = desk.move(.tile(mail, to: .init(display: "display-main", label: "3")), requestID: 4)
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(map)
    await desk.observer.waitForObservation(4)
    landed.placements[testWindow(11)] = .init(display: "display-main", label: "3")
    await desk.observer.answer(map, placements: landed.placements)
    #expect(await home.value.0 == .moved)

    #expect(await desk.commands.sent == [
        .moveWindow(window: 11, workspace: "3", display: "side-spaceman-id"),
        .moveWindow(window: 11, workspace: "3", display: nil),
    ])
}

@MainActor
@Test("a move needs Ready and an unlocked Mac, like a tap", .timeLimit(.minutes(1)))
func moveNeedsReady() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }
    await desk.session.setLocked(true)
    let (outcome, _, reply) = await desk.move(notesTo("2")).value
    #expect(outcome == .notReady)
    #expect(reply.macLocked)
    #expect(await desk.commands.sent.isEmpty)
}

@Test("the capture places every identified window in its workspace, slot or no slot")
func captureRecordsPlacements() throws {
    let evidence = try WorkspaceMapCapture().captureWithEvidence(PerDisplayFixtures.input(perDisplay: true)).evidence
    #expect(!evidence.windows.isEmpty)
    for (key, window) in evidence.windows {
        #expect(evidence.placements[window] == key.row)
    }
}

/// Waits for something the presentation does on its own once a fake answers.
@MainActor
private func waitUntil(_ what: String, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting until \(what)")
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

private actor MoveRecorder {
    private(set) var moves: [(MoveRequest, String)] = []
    func record(_ move: MoveRequest, _ deviceID: String) { moves.append((move, deviceID)) }
}

@MainActor
@Test("a move and its reply, Undo token included, cross pinned TLS through the Mac's own request handling; a revoked iPad's move reaches nothing")
func moveTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.move-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let sessionID = UUID()
    let update = LiveMapUpdate(version: .init(sessionID: sessionID, revision: 2), map: deskMap(notesOn: "2").movingWindows(true))
    let token = UUID()
    let received = MoveRecorder()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, _, _, _, _ in .init(requestID: requestID, sessionID: sessionID, workspace: .checking, mode: .unknown) },
            icon: { _ in nil },
            tap: { tap, _ in (.notReady, .init(requestID: tap.requestID, sessionID: sessionID, workspace: .checking, mode: .unknown)) },
            move: { move, deviceID in
                await received.record(move, deviceID)
                return (.moved, token, .init(
                    requestID: move.requestID, sessionID: sessionID,
                    workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
                    map: .verified(version: update.version, remainingMilliseconds: 6_000), mapUpdate: update
                ))
            }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let move = MoveRequest(requestID: 9, heldMap: .init(sessionID: sessionID, revision: 1), subject: notesTo("2"))
    let response = try await PairingTLSClient().request(
        .move(deviceID: "ipad-1", credential: credential, move: move),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .moved(macID, _, outcome, undo, reply) = response else {
        Issue.record("Expected a move reply")
        return
    }
    #expect(macID == identity.macID)
    #expect(outcome == .moved)
    #expect(undo == token)
    #expect(reply.mapUpdate == update)
    #expect(reply.mapUpdate?.map.movesWindows == true)
    #expect(await received.moves.map(\.0) == [move])

    try await authority.revoke(deviceID: "ipad-1")
    let revoked = try? await PairingTLSClient().request(
        .move(deviceID: "ipad-1", credential: credential, move: MoveRequest(requestID: 10, heldMap: nil, subject: .undo(token: token))),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case .rejected(.credentialRejected)? = revoked else {
        Issue.record("Expected the revoked iPad to be rejected, got \(String(describing: revoked))")
        return
    }
    #expect(await received.moves.count == 1)
}

@Test("a map says it moves windows only when it does, and a map without the field reads as one that does not")
func movesWindowsIsOptionalOnTheWire() throws {
    let plain = try JSONEncoder().encode(deskMap())
    #expect(!String(decoding: plain, as: UTF8.self).contains("movesWindows"))
    #expect(try JSONDecoder().decode(WorkspaceMap.self, from: plain).movesWindows == false)
    let moving = try JSONEncoder().encode(deskMap().movingWindows(true))
    #expect(try JSONDecoder().decode(WorkspaceMap.self, from: moving) == deskMap().movingWindows(true))
}

@MainActor
@Test("a move that landed is “Moved” even when Spaceman meanwhile reports that some window would not move", .timeLimit(.minutes(1)))
func windowOperationsErrorDoesNotFailALandedMove() async throws {
    let desk = try await movableDesk()
    defer { desk.finish() }
    let move = desk.move(notesTo("2"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(deskMap())
    await desk.observer.waitForObservation(2)
    // The cycle reports another window would not move before the state shows Notes in its new place.
    await desk.observer.answer(deskMap(), lastError: "2 window operations failed")
    await desk.observer.waitForObservation(3)
    let landed = deskEvidence(notesOn: "2")
    await desk.observer.answer(deskMap(notesOn: "2"), windows: landed.windows, lastError: "2 window operations failed", placements: landed.placements)
    #expect(await move.value.0 == .moved)
    #expect(await desk.commands.sent.count == 1)
}

@MainActor
@Test("an Undo token is used up by every outcome but “not Ready”, so it is never replayed", .timeLimit(.minutes(1)))
func undoTokenIsUsedUp() async throws {
    let desk = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence(), capabilities: movable, freshness: .seconds(60))
    defer { desk.finish() }
    let token = try await moveNotesToTwo(on: desk, observations: 0, requestID: 3)

    // Spaceman restarts without the command: the Undo answers Target changed and is spent.
    desk.health.spacemanCapabilitiesChanged([], at: await desk.clock.now())
    #expect(await desk.move(.undo(token: token), requestID: 4).value.0 == .targetChanged)
    desk.health.spacemanCapabilitiesChanged(movable, at: await desk.clock.now())
    #expect(desk.health.undoGrants[token] == nil)
    #expect(await desk.move(.undo(token: token), requestID: 5).value.0 == .targetChanged)
    #expect(await desk.commands.sent.count == 1)

    // An Undo that finds the Mac not Ready keeps its token for one sent in time.
    let paused = try await TapDesk.ready(with: deskMap(), evidence: deskEvidence(), capabilities: movable, freshness: .seconds(60))
    defer { paused.finish() }
    let second = try await moveNotesToTwo(on: paused, observations: 0, requestID: 3)
    await paused.clock.advance(to: .seconds(2))
    await paused.source.waitForModeProbe(count: 2)
    await paused.source.replyWithMode("paused")
    await waitUntil("Spaceman reads as paused") { paused.health.explicitMode == "paused" }
    #expect(await paused.move(.undo(token: second), requestID: 4).value.0 == .notReady)
    #expect(paused.health.undoGrants[second]?.admitted == false)
    await paused.clock.advance(to: .seconds(5))
    await paused.source.waitForModeProbe(count: 3)
    await paused.source.replyWithAutomaticMode()
    await waitUntil("Spaceman reads as automatic again") { paused.health.explicitMode == nil && paused.health.automaticTilingObserved }
    #expect(await undo(second, on: paused, observations: 2, requestID: 5) == .moved)
    #expect(paused.health.undoGrants[second] == nil)
    #expect(await paused.commands.sent.count == 2)
}

@MainActor
@Test("a move's reply is recorded as it leaves: a map that fits a tap reply but not a move reply is left out of both", .timeLimit(.minutes(1)))
func moveReplyIsRecordedAsItLeaves() async throws {
    // One tile whose app name pads the map to any size.
    func map(padding: Int) -> WorkspaceMap {
        let tile = WorkspaceMapTile(
            slotID: 1, app: .init(name: "Notes" + String(repeating: "x", count: padding), iconKey: nil),
            frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false
        )
        return WorkspaceMap(displays: [
            .init(name: "Studio", workspaces: [
                .init(label: "1", tileDetailsAvailable: true, tiles: [tile], isOnScreen: true, isFullscreenLayout: false),
                .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false),
            ]),
        ])
    }
    func sizes(_ reply: RemoteHealthReply) throws -> (tap: Int, moved: Int) {
        let tap = try JSONEncoder().encode(PairingWireResponse.tap(macID: "mac", macName: "MacBook", outcome: .confirmed, reply: reply))
        let moved = try JSONEncoder().encode(PairingWireResponse.moved(
            macID: "mac", macName: "MacBook", outcome: .targetChanged, undo: nil, reply: reply
        ))
        return (tap.count, moved.count)
    }

    // Pad the map so its reply fits as a tap reply, with room to spare, and not as a move reply.
    let probe = try await TapDesk.ready(with: map(padding: 0))
    let unpadded = try sizes(probe.health.remoteReply(requestID: 3, heldMap: nil, at: await probe.clock.now()))
    probe.finish()
    let gap = unpadded.moved - unpadded.tap
    try #require(gap > 1)
    let desk = try await TapDesk.ready(with: map(padding: PairingWireLimits.reply - unpadded.tap - gap / 2))
    defer { desk.finish() }
    desk.health.replyBound = { reply, outcome in
        MacPairingService.bounded(reply, macID: "mac", macName: "MacBook", outcome: outcome)
    }
    desk.health.moveReplyBound = { reply, outcome, undo in
        MacPairingService.bounded(reply, macID: "mac", macName: "MacBook", move: outcome, undo: undo)
    }
    let padded = try sizes(desk.health.remoteReply(requestID: 3, heldMap: nil, at: await desk.clock.now()))
    try #require(padded.tap <= PairingWireLimits.reply && padded.moved > PairingWireLimits.reply)

    // A move from an iPad that holds no map, of a tile that is not there.
    let move = MoveRequest(
        requestID: 3, heldMap: nil,
        subject: .tile(MoveTile(display: "Studio", label: "1", slotID: 99), to: MoveDestination(display: "Studio", label: "2"))
    )
    let (outcome, _, recorded) = await desk.health.remoteMoveRequested(move, observerID: "ipad")
    try #require(outcome == .targetChanged)
    // What the Mac keeps as this iPad's last reply is what it sends: no map.
    #expect(recorded.mapUpdate == nil)
    #expect(recorded.map == .unavailable)
    // The iPad watches, so the Mac keeps this reply as the one it showed.
    let kept = try #require(desk.health.shownReplies["ipad"]?.reply)
    #expect(kept.requestID == 3)
    #expect(kept.mapUpdate == nil)
    #expect(kept.map == .unavailable)
    let leaving = try JSONEncoder().encode(PairingWireResponse.moved(
        macID: "mac", macName: "MacBook", outcome: outcome, undo: nil, reply: recorded
    ))
    #expect(leaving.count <= PairingWireLimits.reply)
}
