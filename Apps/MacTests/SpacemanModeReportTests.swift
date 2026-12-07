import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("a fresh pause overrides workspace health, then expires after six seconds")
func pauseReportOverridesWorkspaceHealth() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    await clock.advance(to: .seconds(6))
    await waitForHealthStatus("Workspace state stale", from: health)
}
@MainActor
@Test("a repeated pause report renews its six-second receipt deadline")
func repeatedPauseReportRenewsDeadline() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    await clock.advance(to: .seconds(3))
    await source.waitForWorkspaceProbe(count: 2)
    await source.waitForModeProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await clock.waitForSleeper(deadline: .seconds(9), count: 2)

    await clock.advance(to: .seconds(6))
    #expect(health.status == .spacemanMode("paused"))
    await clock.advance(to: .seconds(9))
    await waitForHealthStatus("Workspace state stale", from: health)
}
@MainActor
@Test("workspace replies stay fresh after an explicit mode expires")
func workspaceRepliesContinueAfterModeExpires() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    await clock.advance(to: .seconds(3))
    await source.waitForWorkspaceProbe(count: 2)
    await source.waitForModeProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await source.failModeProbe()
    await clock.waitForSleeper(deadline: .seconds(9))

    await clock.advance(to: .seconds(6))
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test(
    "fresh transition reports override workspace health",
    arguments: ["restoring", "restarting", "updating", "quitting", "terminating"]
)
func transitionReportOverridesWorkspaceHealth(mode: String) async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode(mode)
    await waitForHealthStatus("Spaceman \(mode)", from: health)

    #expect(health.status.label == "Spaceman \(mode)")
}

@MainActor
@Test("a successful unknown mode immediately replaces a known mode")
func unknownModeReplacesKnownMode() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("future-mode")
    await waitForHealthStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a mode query error retains the last explicit mode until its receipt deadline")
func queryErrorRetainsLastModeUntilExpiry() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)
    await clock.waitForSleeper(deadline: .seconds(6), count: 2)

    await clock.advance(to: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.failModeProbe()
    #expect(health.status.label == "Spaceman paused")

    await clock.advance(to: .seconds(6))
    await waitForHealthStatus("Workspace state stale", from: health)
}
@MainActor
@Test("an old expiry cannot clear a later mode report")
func oldExpiryCannotClearLaterMode() async {
    let source = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock, session: TestSessionSource())

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForHealthStatus("Spaceman paused", from: health)

    await clock.advance(to: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("restarting")
    await waitForHealthStatus("Spaceman restarting", from: health)
    await clock.waitForSleeper(deadline: .seconds(9))

    await clock.advance(to: .seconds(6))
    #expect(health.status.label == "Spaceman restarting")

    await clock.advance(to: .seconds(9))
    await waitForHealthStatus("Workspace state stale", from: health)
}
