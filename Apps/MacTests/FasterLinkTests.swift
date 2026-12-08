import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A reply the panel would show as **Ready** with the map it holds.
private func isReady(_ reply: RemoteHealthReply, holding held: SnapshotVersion?) -> Bool {
    guard case let .verified(version, _) = reply.map, version == held,
          case .observed = reply.workspace, case .automatic = reply.mode, !reply.macLocked else { return false }
    return true
}

/// Asks for health until the reply would read **Ready**, keeping the map it
/// delivers, as the iPad would. Real time passes; the presentation's clock may not.
@MainActor
private func askUntilReady(
    _ health: SpacemanHealthPresentation,
    from firstID: UInt64 = 1
) async -> (lastID: UInt64, held: SnapshotVersion?) {
    var requestID = firstID
    var held: SnapshotVersion?
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while ContinuousClock.now < deadline {
        let reply = await health.remoteHealthRequested(requestID: requestID, observerID: "ipad", heldMap: held)
        if let update = reply.mapUpdate { held = update.version }
        if isReady(reply, holding: held) { return (requestID, held) }
        requestID += 1
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The fake desk never read Ready")
    return (requestID, held)
}

@MainActor
@Test("with a fake Spaceman, a held request is answered within 250 ms of the state file changing", .timeLimit(.minutes(1)))
func heldReplyFollowsTheStateFile() async throws {
    let desk = try FakeSpacemanDesk()
    defer { desk.stop() }
    let health = SpacemanHealthPresentation(
        source: InstalledSpacemanHealthSource(control: desk.control()),
        // So far apart that only the folder watch can notice the change.
        pollingInterval: .seconds(60),
        mapReader: desk.reader(),
        session: TestSessionSource(),
        stateWatch: SpacemanFolderWatch(folder: desk.socket.folder, files: [desk.stateFile, desk.configFile])
    )
    defer { health.remoteAccessRevoked(observerID: "ipad") }
    let (shown, held) = await askUntilReady(health)

    let waiting = Task {
        await health.remoteHealthRequested(
            requestID: shown + 1, observerID: "ipad", heldMap: held, hold: HealthHold(shownReply: shown)
        )
    }
    // Let the request settle into its hold.
    try await Task.sleep(for: .milliseconds(100))
    let changedAt = ContinuousClock.now
    try desk.showOnScreen(PerDisplayFixtures.bothShowOne)
    let reply = await waiting.value
    let elapsed = changedAt.duration(to: .now)

    #expect(reply.mapUpdate != nil)
    #expect(elapsed < .milliseconds(250), "answered \(elapsed) after the state file changed")
}

@MainActor
@Test("with the panel Ready and nothing changing for 60 seconds, the companion starts at most 2 spaceman processes", .timeLimit(.minutes(1)))
func idleDeskStartsNoSpacemanProcesses() async throws {
    let desk = try FakeSpacemanDesk()
    defer { desk.stop() }
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(
        source: InstalledSpacemanHealthSource(control: desk.control()),
        clock: clock,
        mapReader: desk.reader(),
        session: TestSessionSource(),
        stateWatch: SpacemanFolderWatch(folder: desk.socket.folder, files: [desk.stateFile, desk.configFile])
    )
    defer { health.remoteAccessRevoked(observerID: "ipad") }
    let (readyID, held) = await askUntilReady(health)
    var requestID = readyID
    let started = desk.runner.commands.count

    // Twenty 3-second checks, each with its map read, and the iPad asking throughout.
    for _ in 0..<20 {
        let reads = health.finishedMapReads
        await clock.advance(by: .seconds(3))
        await waitForFinishedMapReads(reads + 1, in: health)
        let checkedAt = await clock.now()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while health.modeReceivedAt != checkedAt, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        requestID += 1
        let reply = await health.remoteHealthRequested(requestID: requestID, observerID: "ipad", heldMap: held)
        #expect(isReady(reply, holding: held))
    }

    #expect(desk.runner.commands.count - started <= 2, "started \(desk.runner.commands)")
    #expect(desk.socket.received.count >= 40)
}
