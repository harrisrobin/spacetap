import Testing
import SpaceTapCore
@testable import SpaceTapCompanion

@MainActor
@Test("a healthy workspace observation covers the interval between iPad heartbeats")
func healthyRemoteObservationCoversNextHeartbeat() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())
    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.completeHealthProbe()
    await waitForHealthStatus("Workspace state current", from: health)

    await clock.advance(by: .milliseconds(1_500))
    await source.waitForWorkspaceProbe(count: 2)
    let observation = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await observation.waitForNextChange()
    await clock.advance(to: .seconds(3))
    let reply = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
    #expect(reply.workspace == .observed(remainingMilliseconds: 4_500))
    // Drift the heartbeat just ahead of the next scheduled check.
    await clock.advance(to: .milliseconds(4_250))
    let overlapping = Task { await health.remoteHealthRequested(requestID: 3, observerID: "ipad") }
    await clock.waitForSleeper(deadline: .milliseconds(5_250))
    await clock.advance(to: .milliseconds(4_500))
    await source.waitForWorkspaceProbe(count: 3)
    await source.completeHealthProbe()
    #expect(await overlapping.value.workspace == .observed(remainingMilliseconds: 6_250))

    // A held workspace query still gets a bounded Mac response, carrying the
    // same evidence and the same expiry relative to the request.
    await clock.advance(to: .milliseconds(7_250))
    let blocked = Task { await health.remoteHealthRequested(requestID: 4, observerID: "ipad") }
    await clock.waitForSleeper(deadline: .milliseconds(8_250))
    await clock.advance(to: .milliseconds(8_250))
    #expect(await blocked.value.workspace == .observed(remainingMilliseconds: 3_250))
    health.remoteAccessRevoked(observerID: "ipad")
}

@MainActor
@Test("remote demand expires independently and resumes with an immediate probe")
func remoteDemandLifecycle() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, pollingInterval: .seconds(100), session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    let firstCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await firstCompletion.waitForNextChange()
    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad-1")
    _ = await health.remoteHealthRequested(requestID: 2, observerID: "ipad-2")
    #expect(await source.workspaceProbeCount == 1)

    await clock.advance(by: .seconds(3))
    _ = await health.remoteHealthRequested(requestID: 3, observerID: "ipad-2")
    await clock.advance(by: .milliseconds(2_999))
    _ = await health.remoteHealthRequested(requestID: 4, observerID: "ipad-2")
    await clock.advance(by: .milliseconds(1))
    #expect(await source.workspaceProbeCount == 1)

    await clock.advance(by: .milliseconds(5_999))
    #expect(await source.workspaceProbeCount == 1)
    await clock.advance(by: .milliseconds(1))

    await clock.tick()
    await source.waitForWorkspaceProbe(count: 2)
    let secondCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await secondCompletion.waitForNextChange()
    health.surfaceClosed(.menu)

    _ = await health.remoteHealthRequested(requestID: 5, observerID: "ipad-1")
    await source.waitForWorkspaceProbe(count: 3)
}

@MainActor
@Test("a workspace reply and automatic mode share one current presentation")
func sharedCurrentHealthPresentation() async {
    let source = TestHealthSource()
    let health = SpacemanHealthPresentation(source: source, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    #expect(health.status.label == "Checking Spaceman…")

    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
    #expect(health.status.label == "Workspace state current · tiling mode unknown")

    await source.replyWithAutomaticMode()
    await waitForHealthStatus("Workspace state current", from: health)
    #expect(health.status.label == "Workspace state current")
}
@MainActor
@Test("checks immediately and every three seconds while either Mac surface is open")
func visibleSurfacePolling() async {
    let source = TestHealthSource()
    let polling = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: polling, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await polling.waitForTicker()
    #expect(await polling.requestedIntervals == [.seconds(3)])
    let firstCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await firstCompletion.waitForNextChange()

    await polling.tick()
    await source.waitForWorkspaceProbe(count: 2)
    let secondCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await secondCompletion.waitForNextChange()

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 3)
    let thirdCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await thirdCompletion.waitForNextChange()

    health.surfaceClosed(.menu)
    await polling.tick()
    await source.waitForWorkspaceProbe(count: 4)
    let fourthCompletion = HealthStatusRecorder(health: health)
    await source.completeHealthProbe()
    await fourthCompletion.waitForNextChange()

    health.surfaceClosed(.workspaceMap)
    await polling.tick()
    #expect(await source.workspaceProbeCount == 4)

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 5)
    #expect(await polling.requestedIntervals == [.seconds(3), .seconds(3)])
}

@MainActor
@Test("reopening after stalled probes starts a new visibility interval immediately")
func reopeningAfterStalledProbesStartsFreshChecks() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.waitForModeProbe(count: 1)
    await clock.waitForTicker(count: 1)

    health.surfaceClosed(.menu)
    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 2)
    await source.waitForModeProbe(count: 2)
    await clock.waitForTicker(count: 2)

    await source.succeedWorkspaceProbe()
    await source.replyWithAutomaticMode()
    #expect(health.status == .checking)

    await source.succeedWorkspaceProbe()
    await source.replyWithAutomaticMode()
    await waitForHealthStatus("Workspace state current", from: health)
}

@MainActor
@Test("stalled probe types coalesce without blocking the other probe")
func independentCoalescedProbes() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.waitForModeProbe(count: 1)
    await clock.waitForTicker()

    await clock.tick()
    #expect(await source.workspaceProbeCount == 1)
    #expect(await source.modeProbeCount == 1)

    let modeCompletion = HealthStatusRecorder(health: health)
    await source.replyWithAutomaticMode()
    await modeCompletion.waitForNextChange()
    await clock.tick()
    await source.waitForModeProbe(count: 2)
    #expect(await source.workspaceProbeCount == 1)

    await source.succeedWorkspaceProbe()
    await source.replyWithAutomaticMode()
    health.surfaceClosed(.menu)
}

@MainActor
@Test("the first workspace error is unavailable immediately and a later reply recovers")
func initialWorkspaceErrorAndRecovery() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.failWorkspaceProbe()
    await waitForHealthStatus("Workspace state unavailable", from: health)
    #expect(health.status.label == "Workspace state unavailable")

    await clock.tick()
    await source.waitForWorkspaceProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a blocked first workspace query expires exactly six seconds from its first start")
func blockedInitialWorkspaceQueryExpiresAtAbsoluteDeadline() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await clock.waitForSleeper(deadline: .seconds(6))
    await clock.advance(by: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.replyWithAutomaticMode()
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Checking Spaceman…")

    await clock.advance(by: .milliseconds(1))
    await waitForHealthStatus("Workspace state unavailable", from: health)
    #expect(health.status.label == "Workspace state unavailable")
    #expect(await source.workspaceProbeCount == 1)
}

@MainActor
@Test("workspace freshness expires at the last success and a fresh unchanged reply recovers")
func successfulWorkspaceQueryExpiresAndRecovers() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
    await clock.waitForSleeper(deadline: .seconds(6))

    await clock.advance(by: .seconds(3))
    await source.waitForWorkspaceProbe(count: 2)
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Workspace state current · tiling mode unknown")

    await clock.advance(by: .milliseconds(1))
    await waitForHealthStatus("Workspace state stale", from: health)
    #expect(health.status.label == "Workspace state stale")
    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a fresh reply replaces the old deadline and reopening later does not resurrect it")
func oldDeadlineCannotResurrectAfterRecoveryOrReopen() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await clock.advance(by: .seconds(5))
    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
    await clock.waitForSleeper(deadline: .seconds(11))

    health.surfaceClosed(.menu)
    await clock.advance(by: .seconds(1))
    #expect(health.status.label == "Workspace state current · tiling mode unknown")
    await clock.advance(by: .seconds(5))
    await waitForHealthStatus("Workspace state stale", from: health)

    health.surfaceOpened(.workspaceMap)
    #expect(health.status.label == "Workspace state stale")
    await source.waitForWorkspaceProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("an immediate workspace failure stays masked by pause until both six-second deadlines")
func pausedModeExpiresToUnavailableWorkspace() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.failWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    await clock.advance(by: .milliseconds(5_999))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(1))
    await waitForHealthStatus("Workspace state unavailable", from: health)
}

@MainActor
@Test("mode expiry falls back to workspace state that became stale during the override")
func pausedModeExpiresToStaleWorkspace() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithAutomaticMode()
    await waitForHealthStatus("Workspace state current", from: health)

    await clock.tick()
    await source.waitForWorkspaceProbe(count: 2)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(9))

    await clock.advance(by: .seconds(3))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(1))
    await waitForHealthStatus("Workspace state stale", from: health)
}
