import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("a new watch reads the map at once and an unchanged map is never resent", .timeLimit(.minutes(1)))
func newWatchReadsMapAndSendsItOnce() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    let first = await health.remoteHealthRequested(requestID: 1, observerID: "ipad", heldMap: nil)
    #expect(first.mapUpdate == nil)
    await reader.waitForRead(count: 1)
    #expect(await reader.sharedLiveStates == [false])

    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    let second = await health.remoteHealthRequested(requestID: 2, observerID: "ipad", heldMap: nil)
    let delivered = try #require(second.mapUpdate)
    #expect(delivered.map == testMap(onScreen: "1"))
    #expect(delivered.version.sessionID == second.sessionID)

    let third = await health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: delivered.version)
    #expect(third.mapUpdate == nil)
}

@MainActor
@Test("the map is reread with each health check and its revision moves only when it changes", .timeLimit(.minutes(1)))
func mapRevisionFollowsContent() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad", heldMap: nil)
    await reader.waitForRead(count: 1)
    await clock.waitForTicker()
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    let held = try #require(await health.remoteHealthRequested(requestID: 2, observerID: "ipad", heldMap: nil).mapUpdate)

    // The scheduled health check shares its live state with the next map read.
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 2)
    #expect(await reader.sharedLiveStates == [false, true])
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)
    let unchanged = await health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: held.version)
    #expect(unchanged.mapUpdate == nil)

    // A workspace switch on the Mac keyboard reaches the next reply.
    await clock.advance(to: .milliseconds(1_500))
    await source.waitForWorkspaceProbe(count: 2)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 3)
    await reader.finishRead(with: testMap(onScreen: "2"))
    await waitForFinishedMapReads(3, in: health)
    let switched = try #require(
        await health.remoteHealthRequested(requestID: 4, observerID: "ipad", heldMap: held.version).mapUpdate
    )
    #expect(switched.map == testMap(onScreen: "2"))
    #expect(switched.version != held.version)
}

@MainActor
@Test("map reads stop when the last iPad stops asking and never run for the Mac's own surfaces", .timeLimit(.minutes(1)))
func mapReadsFollowRemoteDemandOnly() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.surfaceClosed(.menu) }

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await waitForHealthStatus("Workspace state current", from: health)
    await expectNoFurtherMapReads(reader, beyond: 0)

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad", heldMap: nil)
    await reader.waitForRead(count: 1)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    await clock.waitForTicker(count: 2)

    await clock.advance(to: .milliseconds(1_500))
    await source.waitForWorkspaceProbe(count: 2)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 2)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)

    await clock.advance(to: .milliseconds(4_500))
    await source.waitForWorkspaceProbe(count: 3)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 3)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(3, in: health)

    // Six seconds after the iPad's last request, only the menu is watching.
    await clock.advance(to: .seconds(6))
    await clock.advance(to: .milliseconds(7_500))
    await source.waitForWorkspaceProbe(count: 4)
    await source.completeHealthProbe()
    await expectNoFurtherMapReads(reader, beyond: 3)
}

@MainActor
@Test("a stalled map read does not hold up a health reply", .timeLimit(.minutes(1)))
func stalledMapReadDoesNotDelayReply() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad", heldMap: nil)
    await reader.waitForRead(count: 1)
    await clock.waitForTicker()
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await waitForHealthStatus("Workspace state current", from: health)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)

    // The next map read never answers.
    await clock.advance(to: .milliseconds(1_500))
    await source.waitForWorkspaceProbe(count: 2)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 2)

    let immediate = await health.remoteHealthRequested(requestID: 2, observerID: "ipad", heldMap: nil)
    #expect(immediate.mapUpdate?.map == testMap(onScreen: "1"))

    // A reply that waits for the imminent health check is released by that
    // check, not by the stalled map read.
    await clock.advance(to: .milliseconds(4_250))
    let waiting = Task { await health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: nil) }
    await clock.waitForSleeper(deadline: .milliseconds(5_250))
    await clock.advance(to: .milliseconds(4_500))
    await source.waitForWorkspaceProbe(count: 3)
    await source.completeHealthProbe()
    let reply = await waiting.value
    #expect(reply.workspace == .observed(remainingMilliseconds: 6_250))
    #expect(reply.mapUpdate?.map == testMap(onScreen: "1"))
    #expect(await reader.readCount == 2)
}

@MainActor
@Test("a second iPad starts its own read and keeps reads going when the first leaves", .timeLimit(.minutes(1)))
func twoIPadsWatchIndependently() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad-2") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad-1", heldMap: nil)
    await reader.waitForRead(count: 1)
    await clock.waitForTicker()
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)

    let second = await health.remoteHealthRequested(requestID: 1, observerID: "ipad-2", heldMap: nil)
    #expect(second.mapUpdate?.map == testMap(onScreen: "1"))
    await reader.waitForRead(count: 2)
    #expect(await reader.sharedLiveStates == [false, false])
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 3)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(3, in: health)

    // Only the second iPad keeps asking; the first falls silent at zero.
    for (index, instant) in [Duration.seconds(3), .seconds(6), .seconds(9)].enumerated() {
        await clock.advance(to: instant - .milliseconds(1_500))
        await source.waitForWorkspaceProbe(count: index + 2)
        await source.completeHealthProbe()
        await reader.waitForRead(count: index + 4)
        await reader.finishRead(with: testMap(onScreen: index == 2 ? "2" : "1"))
        await waitForFinishedMapReads(index + 4, in: health)
        await clock.advance(to: instant)
        _ = await health.remoteHealthRequested(requestID: UInt64(index + 2), observerID: "ipad-2", heldMap: nil)
    }
    let latest = await health.remoteHealthRequested(requestID: 9, observerID: "ipad-2", heldMap: nil)
    #expect(latest.mapUpdate?.map == testMap(onScreen: "2"))
}

/// A read that should not happen can only be ruled out after a moment's grace.
private func expectNoFurtherMapReads(_ reader: TestMapReader, beyond count: Int) async {
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await reader.readCount == count)
}

@MainActor
@Test("the first read of a watch is being read until six seconds from the watch's start, then unavailable", .timeLimit(.minutes(1)))
func firstMapReadExpiresAtWatchDeadline() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    #expect(await health.remoteHealthRequested(requestID: 1, observerID: "ipad").map == .reading)
    await reader.waitForRead(count: 1)
    await clock.advance(to: .seconds(3))
    #expect(await health.remoteHealthRequested(requestID: 2, observerID: "ipad").map == .reading)
    await clock.advance(to: .milliseconds(5_999))
    #expect(await health.remoteHealthRequested(requestID: 3, observerID: "ipad").map == .reading)
    await clock.advance(to: .seconds(6))
    #expect(await health.remoteHealthRequested(requestID: 4, observerID: "ipad").map == .unavailable)
}

@MainActor
@Test("a failed first read is unavailable at once, and a later success is verified for six seconds", .timeLimit(.minutes(1)))
func mapEvidenceAfterFailureAndSuccess() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await clock.waitForTicker()
    await reader.failRead()
    await waitForFinishedMapReads(1, in: health)
    let failed = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
    #expect(failed.map == .unavailable)
    #expect(failed.mapUpdate == nil)

    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await reader.waitForRead(count: 2)
    await clock.advance(to: .seconds(1))
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)

    // Later health checks stall, so no further read runs.
    await clock.advance(to: .seconds(2))
    let verified = await health.remoteHealthRequested(requestID: 3, observerID: "ipad")
    let version = try #require(verified.mapUpdate?.version)
    #expect(verified.map == .verified(version: version, remainingMilliseconds: 5_000))
    await clock.advance(to: .milliseconds(6_999))
    #expect(await health.remoteHealthRequested(requestID: 4, observerID: "ipad", heldMap: version).map
        == .verified(version: version, remainingMilliseconds: 1))
    await clock.advance(to: .seconds(7))
    let expired = await health.remoteHealthRequested(requestID: 5, observerID: "ipad", heldMap: nil)
    #expect(expired.map == .unavailable)
    #expect(expired.mapUpdate == nil)
}

@MainActor
@Test("a reply waiting for a health check goes out when the check finishes, even if the check's own map read stalls", .timeLimit(.minutes(1)))
func waitingReplyIgnoresItsCyclesStalledRead() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: TestSessionSource())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await clock.waitForTicker()
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 2)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)

    await clock.advance(to: .milliseconds(1_500))
    await source.waitForWorkspaceProbe(count: 2)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 3)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(3, in: health)

    // The reply waits for the check due at 4.5 s. That check's map read never
    // answers, and the clock never reaches the 1-second bound at 5.25 s.
    await clock.advance(to: .milliseconds(4_250))
    let waiting = Task { await health.remoteHealthRequested(requestID: 2, observerID: "ipad") }
    await clock.waitForSleeper(deadline: .milliseconds(5_250))
    await clock.advance(to: .milliseconds(4_500))
    await source.waitForWorkspaceProbe(count: 3)
    await source.completeHealthProbe()
    await reader.waitForRead(count: 4)
    let reply = await waiting.value
    #expect(reply.workspace == .observed(remainingMilliseconds: 6_250))
    #expect(reply.mapUpdate?.map == testMap(onScreen: "1"))
}

@Test("a map too large for one reply is left out and reported unavailable")
func oversizedMapIsLeftOut() throws {
    let names = (0..<40).map { "Application with a very long descriptive name number \($0)" }
    let workspace = testMap(onScreen: "1", apps: names).displays[0].workspaces[0]
    let map = WorkspaceMap(displays: (0..<10).map { display in
        .init(name: "Display \(display)", workspaces: Array(repeating: workspace, count: 36))
    })
    let update = LiveMapUpdate(version: .init(sessionID: UUID(), revision: 1), map: map)
    func response(_ update: LiveMapUpdate) -> PairingWireResponse {
        .health(macID: "mac", macName: "MacBook", reply: .init(
            requestID: 1, sessionID: update.version.sessionID,
            workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
            map: .verified(version: update.version, remainingMilliseconds: 6_000), mapUpdate: update
        ))
    }
    #expect(try JSONEncoder().encode(response(update)).count > PairingWireLimits.reply)

    guard case let .health(_, _, stripped) = MacPairingService.bounded(response(update)) else {
        Issue.record("Expected a health reply")
        return
    }
    #expect(stripped.mapUpdate == nil)
    #expect(stripped.map == .unavailable)
    #expect(stripped.workspace == .observed(remainingMilliseconds: 6_000))

    let small = LiveMapUpdate(version: update.version, map: testMap(onScreen: "1"))
    guard case let .health(_, _, kept) = MacPairingService.bounded(response(small)) else {
        Issue.record("Expected a health reply")
        return
    }
    #expect(kept.mapUpdate == small)
}
