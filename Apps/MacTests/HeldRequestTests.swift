import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A watching iPad holding map "1": the watch's first read and the first
/// scheduled check have landed at 0 s, and reply 2 delivered the map.
@MainActor
struct WatchedDesk {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let session = TestSessionSource()
    let health: SpacemanHealthPresentation
    let held: SnapshotVersion
    let observerID: String

    init(observerID: String = "ipad") async throws {
        self.observerID = observerID
        health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: session)
        _ = await health.remoteHealthRequested(requestID: 1, observerID: observerID)
        await reader.waitForRead(count: 1)
        await clock.waitForTicker()
        await reader.finishRead(with: testMap(onScreen: "1"))
        await waitForFinishedMapReads(1, in: health)
        await source.waitForWorkspaceProbe(count: 1)
        await source.completeHealthProbe()
        await reader.waitForRead(count: 2)
        await reader.finishRead(with: testMap(onScreen: "1"))
        await waitForFinishedMapReads(2, in: health)
        let delivered = await health.remoteHealthRequested(requestID: 2, observerID: observerID)
        held = try #require(delivered.mapUpdate).version
    }

    /// Request 3, held for up to 2 seconds against reply 2.
    func holdRequest(shownReply: UInt64 = 2) -> Task<RemoteHealthReply, Never> {
        Task { [health, held, observerID] in
            await health.remoteHealthRequested(
                requestID: 3, observerID: observerID, heldMap: held, hold: HealthHold(shownReply: shownReply)
            )
        }
    }

    /// The scheduled check at 1.5 s starts; the test answers it.
    func startScheduledCheck() async {
        await clock.advance(to: .milliseconds(1_500))
        await source.waitForWorkspaceProbe(count: 2)
        await source.waitForModeProbe(count: 2)
    }
}

@MainActor
@Test("a held request is answered when the map changes, with evidence measured as it is sent", .timeLimit(.minutes(1)))
func heldRequestWokenByMapChange() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = desk.holdRequest()
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.startScheduledCheck()
    await desk.source.completeHealthProbe()
    await desk.reader.waitForRead(count: 3)
    // A fresher observation of the same desk is only evidence growing older: it still waits.
    await desk.clock.waitForSleeper(deadline: .seconds(2), count: 2)

    await desk.reader.finishRead(with: testMap(onScreen: "2"))
    let woken = await reply.value
    #expect(woken.mapUpdate?.map == testMap(onScreen: "2"))
    #expect(woken.heldMilliseconds == 1_500)
    #expect(woken.workspace == .observed(remainingMilliseconds: 6_000))
    #expect(woken.holdsRequests)
}

@MainActor
@Test("a held request is answered when the status changes", .timeLimit(.minutes(1)))
func heldRequestWokenByStatusChange() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = desk.holdRequest()
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.startScheduledCheck()
    await desk.source.replyWithMode("paused")

    let woken = await reply.value
    #expect(woken.mode == .report(name: "paused", remainingMilliseconds: 6_000))
    #expect(woken.heldMilliseconds == 1_500)
}

@MainActor
@Test("a lock during the hold answers at once, without the map", .timeLimit(.minutes(1)))
func heldRequestWokenByLock() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = desk.holdRequest()
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.session.setLocked(true)
    await desk.startScheduledCheck()
    await desk.source.completeHealthProbe()

    let woken = await reply.value
    #expect(woken.macLocked)
    #expect(woken.mapUpdate == nil)
    #expect(woken.map == .unavailable)
}

@MainActor
@Test("a held request on an unchanged desk is answered when its wait ends", .timeLimit(.minutes(1)))
func heldRequestEndedByItsWait() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = desk.holdRequest()
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.clock.advance(to: .seconds(2))

    let ended = await reply.value
    #expect(ended.heldMilliseconds == 2_000)
    #expect(ended.mapUpdate == nil)
    #expect(ended.workspace == .observed(remainingMilliseconds: 4_000))
    #expect(ended.mode == .automatic(remainingMilliseconds: 4_000))
    #expect(ended.map == .verified(version: desk.held, remainingMilliseconds: 4_000))
}

@MainActor
@Test("a request naming a reply the Mac did not send it last is answered at once", .timeLimit(.minutes(1)))
func heldRequestWithoutItsShownReplyIsAnsweredAtOnce() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = await desk.holdRequest(shownReply: 1).value
    #expect(reply.heldMilliseconds == nil)
    #expect(reply.holdsRequests)
    #expect(reply.workspace == .observed(remainingMilliseconds: 6_000))
}

@MainActor
@Test("a panel from before held requests is answered at once and told the Mac holds", .timeLimit(.minutes(1)))
func plainRequestIsAnsweredAtOnce() async throws {
    let desk = try await WatchedDesk()
    defer { desk.health.remoteAccessRevoked(observerID: "ipad") }

    let reply = await desk.health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: desk.held)
    #expect(reply.heldMilliseconds == nil)
    #expect(reply.holdsRequests)
    #expect(reply.map == .verified(version: desk.held, remainingMilliseconds: 6_000))
}

@MainActor
@Test("a map too large to send never wakes a held request: it waits out its hold", .timeLimit(.minutes(1)))
func oversizedMapDoesNotWakeAHeldRequest() async throws {
    let names = (0..<40).map { "Application with a very long descriptive name number \($0)" }
    let workspace = testMap(onScreen: "1", apps: names).displays[0].workspaces[0]
    let oversized = WorkspaceMap(displays: (0..<10).map { display in
        .init(name: "Display \(display)", workspaces: Array(repeating: workspace, count: 36))
    })
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    health.replyBound = { reply, outcome in
        MacPairingService.bounded(reply, macID: "mac", macName: "MacBook", outcome: outcome)
    }
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await reader.finishRead(with: oversized)
    await waitForFinishedMapReads(1, in: health)
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 2)
    await reader.finishRead(with: oversized)
    await waitForFinishedMapReads(2, in: health)
    let shown = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
    #expect(shown.mapUpdate == nil)
    #expect(shown.map == .unavailable)

    // The iPad never got the map, so it still holds none.
    let reply = Task {
        await health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: nil, hold: HealthHold(shownReply: 2))
    }
    await clock.waitForSleeper(deadline: .seconds(2))
    await clock.advance(to: .seconds(2))
    let ended = await reply.value
    #expect(ended.heldMilliseconds == 2_000)
    #expect(ended.mapUpdate == nil)
    #expect(ended.map == .unavailable)
}
