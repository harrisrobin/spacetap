import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("a fresh pause overrides workspace health, then expires after six seconds")
func pauseReportOverridesWorkspaceHealth() async {
    let source = ModeReportSource()
    let clock = ModeReportClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForModeStatus("Spaceman paused", from: health)

    await clock.advance(to: .seconds(6))
    await waitForModeStatus("Workspace state stale", from: health)
}

@MainActor
@Test(
    "fresh transition reports override workspace health",
    arguments: ["restoring", "restarting", "updating", "quitting", "terminating"]
)
func transitionReportOverridesWorkspaceHealth(mode: String) async {
    let source = ModeReportSource()
    let clock = ModeReportClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode(mode)
    await waitForModeStatus("Spaceman \(mode)", from: health)

    #expect(health.status.label == "Spaceman \(mode)")
}

@MainActor
@Test("a successful unknown mode immediately replaces a known mode")
func unknownModeReplacesKnownMode() async {
    let source = ModeReportSource()
    let clock = ModeReportClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForModeStatus("Spaceman paused", from: health)

    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("future-mode")
    await waitForModeStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a mode query error retains the last explicit mode until its receipt deadline")
func queryErrorRetainsLastModeUntilExpiry() async {
    let source = ModeReportSource()
    let clock = ModeReportClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForModeStatus("Spaceman paused", from: health)

    await clock.advance(to: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.failModeProbe()
    for _ in 0..<20 { await Task.yield() }
    #expect(health.status.label == "Spaceman paused")

    await clock.advance(to: .seconds(6))
    await waitForModeStatus("Workspace state stale", from: health)
}

@MainActor
@Test("an old expiry cannot clear a later mode report")
func oldExpiryCannotClearLaterMode() async {
    let source = ModeReportSource()
    let clock = ModeReportClock()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForModeStatus("Spaceman paused", from: health)

    await clock.advance(to: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("restarting")
    await waitForModeStatus("Spaceman restarting", from: health)

    await clock.advance(to: .seconds(6))
    for _ in 0..<20 { await Task.yield() }
    #expect(health.status.label == "Spaceman restarting")

    await clock.advance(to: .seconds(9))
    await waitForModeStatus("Workspace state stale", from: health)
}

@MainActor
private func waitForModeStatus(_ label: String, from health: SpacemanHealthPresentation) async {
    for _ in 0..<100 where health.status.label != label {
        await Task.yield()
    }
    #expect(health.status.label == label)
}

private enum ModeReportError: Error { case failed }

private actor ModeReportSource: SpacemanHealthSource {
    private var workspaceContinuations: [CheckedContinuation<Void, Error>] = []
    private var modeContinuations: [CheckedContinuation<SpacemanTilingModeReport, Error>] = []
    private var workspaceWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var modeWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var workspaceStarts = 0
    private var modeStarts = 0

    func queryWorkspaceState() async throws {
        try await withCheckedThrowingContinuation { continuation in
            workspaceStarts += 1
            workspaceContinuations.append(continuation)
            resumeWorkspaceWaiters()
        }
    }

    func queryTilingMode() async throws -> SpacemanTilingModeReport {
        try await withCheckedThrowingContinuation { continuation in
            modeStarts += 1
            modeContinuations.append(continuation)
            resumeModeWaiters()
        }
    }

    func waitForWorkspaceProbe(count: Int) async {
        if workspaceStarts >= count { return }
        await withCheckedContinuation { workspaceWaiters.append((count, $0)) }
    }

    func waitForModeProbe(count: Int) async {
        if modeStarts >= count { return }
        await withCheckedContinuation { modeWaiters.append((count, $0)) }
    }

    func succeedWorkspaceProbe() {
        workspaceContinuations.removeFirst().resume()
    }

    func replyWithMode(_ name: String) {
        modeContinuations.removeFirst().resume(returning: .init(name: name))
    }

    func failModeProbe() {
        modeContinuations.removeFirst().resume(throwing: ModeReportError.failed)
    }

    private func resumeWorkspaceWaiters() {
        let ready = workspaceWaiters.filter { workspaceStarts >= $0.0 }
        workspaceWaiters.removeAll { workspaceStarts >= $0.0 }
        ready.forEach { $0.1.resume() }
    }

    private func resumeModeWaiters() {
        let ready = modeWaiters.filter { modeStarts >= $0.0 }
        modeWaiters.removeAll { modeStarts >= $0.0 }
        ready.forEach { $0.1.resume() }
    }
}

private actor ModeReportClock: SpacemanHealthClock {
    private struct Sleeper {
        let deadline: Duration
        let continuation: AsyncStream<Void>.Continuation
    }

    private var elapsed: Duration = .zero
    private var sleepers: [Sleeper] = []

    func now() -> Duration { elapsed }

    func ticks(every interval: Duration) -> AsyncStream<Void> {
        AsyncStream { _ in }
    }

    func sleep(until deadline: Duration) async throws {
        if elapsed >= deadline { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        sleepers.append(.init(deadline: deadline, continuation: continuation))
        for await _ in stream {
            return
        }
        try Task.checkCancellation()
    }

    func advance(to instant: Duration) {
        elapsed = instant
        let ready = sleepers.filter { $0.deadline <= instant }
        sleepers.removeAll { $0.deadline <= instant }
        ready.forEach {
            $0.continuation.yield()
            $0.continuation.finish()
        }
    }
}
