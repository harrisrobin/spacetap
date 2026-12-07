import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("a locked Mac sends no map and skips map reads, then reads afresh once unlocked", .timeLimit(.minutes(1)))
func lockedMacSendsNoMap() async throws {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let session = TestSessionSource()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: session)
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    let before = try #require(await health.remoteHealthRequested(requestID: 2, observerID: "ipad").mapUpdate)

    await session.setLocked(true)
    let locked = await health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: before.version)
    #expect(locked.macLocked)
    #expect(locked.mapUpdate == nil)
    #expect(locked.map == .unavailable)
    #expect(await health.remoteHealthRequested(requestID: 4, observerID: "ipad", heldMap: nil).mapUpdate == nil)

    // A health check while locked leads to no map read.
    await source.waitForWorkspaceProbe(count: 1)
    await source.completeHealthProbe()
    await waitForHealthStatus("Workspace state current", from: health)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await reader.readCount == 1)

    await session.setLocked(false)
    let unlocked = await health.remoteHealthRequested(requestID: 5, observerID: "ipad", heldMap: nil)
    #expect(!unlocked.macLocked)
    #expect(unlocked.map == .reading)
    #expect(unlocked.mapUpdate == nil)
    await reader.waitForRead(count: 2)
    #expect(await reader.sharedLiveStates == [false, false])
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: health)
    let after = try #require(await health.remoteHealthRequested(requestID: 6, observerID: "ipad", heldMap: nil).mapUpdate)
    #expect(after.map == before.map)
    #expect(after.version != before.version)
}

@MainActor
@Test("a map read that overlaps a lock cannot reveal what it read", .timeLimit(.minutes(1)))
func readOverlappingLockIsDiscarded() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let session = TestSessionSource()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: session)
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await session.setLocked(true)
    #expect(await health.remoteHealthRequested(requestID: 2, observerID: "ipad").macLocked)
    await session.setLocked(false)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)

    let unlocked = await health.remoteHealthRequested(requestID: 3, observerID: "ipad")
    #expect(unlocked.mapUpdate == nil)
    #expect(unlocked.map == .reading)
}

@MainActor
@Test("a lock reported after a read finishes keeps that read's map unsent", .timeLimit(.minutes(1)))
func lockDuringReadHidesResult() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let reader = TestMapReader()
    let session = TestSessionSource()
    let health = SpacemanHealthPresentation(source: source, clock: clock, mapReader: reader, session: session)
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await session.setLocked(true)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)
    let locked = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
    #expect(locked.macLocked)
    #expect(locked.mapUpdate == nil)
}
