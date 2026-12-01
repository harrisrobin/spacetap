import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("a workspace reply and automatic mode share one current presentation")
func sharedCurrentHealthPresentation() async {
    let source = HealthProbeSource()
    let health = SpacemanHealthPresentation(source: source)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    #expect(health.status.label == "Checking Spaceman…")

    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)
    #expect(health.status.label == "Workspace state current · tiling mode unknown")

    await source.replyWithAutomaticMode()
    await waitForStatus("Workspace state current", from: health)
    #expect(health.status.label == "Workspace state current")
}

@MainActor
@Test("checks immediately and every three seconds while either Mac surface is open")
func visibleSurfacePolling() async {
    let source = HealthProbeSource()
    let polling = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: polling)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    #expect(await polling.requestedIntervals == [.seconds(3)])
    await source.completeHealthProbe()
    for _ in 0..<20 { await Task.yield() }

    await polling.tick()
    await source.waitForWorkspaceProbe(count: 2)
    await source.completeHealthProbe()
    for _ in 0..<20 { await Task.yield() }

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 3)
    await source.completeHealthProbe()
    for _ in 0..<20 { await Task.yield() }

    health.surfaceClosed(.menu)
    await polling.tick()
    await source.waitForWorkspaceProbe(count: 4)
    await source.completeHealthProbe()
    for _ in 0..<20 { await Task.yield() }

    health.surfaceClosed(.workspaceMap)
    await polling.tick()
    for _ in 0..<20 { await Task.yield() }
    #expect(await source.workspaceProbeCount == 4)

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 5)
    #expect(await polling.requestedIntervals == [.seconds(3), .seconds(3)])
}

@MainActor
@Test("stalled probe types coalesce without blocking the other probe")
func independentCoalescedProbes() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.waitForModeProbe(count: 1)

    await clock.tick()
    for _ in 0..<20 { await Task.yield() }
    #expect(await source.workspaceProbeCount == 1)
    #expect(await source.modeProbeCount == 1)

    await source.replyWithAutomaticMode()
    for _ in 0..<20 { await Task.yield() }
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
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.failWorkspaceProbe()
    await waitForStatus("Workspace state unavailable", from: health)
    #expect(health.status.label == "Workspace state unavailable")

    await clock.tick()
    await source.waitForWorkspaceProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a blocked first workspace query expires exactly six seconds from its first start")
func blockedInitialWorkspaceQueryExpiresAtAbsoluteDeadline() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.advance(by: .seconds(3))
    health.surfaceOpened(.workspaceMap)
    await source.replyWithAutomaticMode()
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Checking Spaceman…")

    await clock.advance(by: .milliseconds(1))
    await waitForStatus("Workspace state unavailable", from: health)
    #expect(health.status.label == "Workspace state unavailable")
    #expect(await source.workspaceProbeCount == 1)
}

@MainActor
@Test("workspace freshness expires at the last success and a fresh unchanged reply recovers")
func successfulWorkspaceQueryExpiresAndRecovers() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)

    await clock.advance(by: .seconds(3))
    await source.waitForWorkspaceProbe(count: 2)
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Workspace state current · tiling mode unknown")

    await clock.advance(by: .milliseconds(1))
    await waitForStatus("Workspace state stale", from: health)
    #expect(health.status.label == "Workspace state stale")
    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("a fresh reply replaces the old deadline and reopening later does not resurrect it")
func oldDeadlineCannotResurrectAfterRecoveryOrReopen() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await clock.advance(by: .seconds(5))
    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)

    health.surfaceClosed(.menu)
    await clock.advance(by: .seconds(1))
    #expect(health.status.label == "Workspace state current · tiling mode unknown")
    await clock.advance(by: .seconds(5))
    await waitForStatus("Workspace state stale", from: health)

    health.surfaceOpened(.workspaceMap)
    #expect(health.status.label == "Workspace state stale")
    await source.waitForWorkspaceProbe(count: 2)
    await source.succeedWorkspaceProbe()
    await waitForStatus("Workspace state current · tiling mode unknown", from: health)
}

@MainActor
@Test("an immediate workspace failure stays masked by pause until both six-second deadlines")
func pausedModeExpiresToUnavailableWorkspace() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.menu)
    await source.waitForWorkspaceProbe(count: 1)
    await source.failWorkspaceProbe()
    await source.replyWithMode("paused")
    await waitForStatus("Spaceman paused", from: health)

    await clock.advance(by: .milliseconds(5_999))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(1))
    await waitForStatus("Workspace state unavailable", from: health)
}

@MainActor
@Test("mode expiry falls back to workspace state that became stale during the override")
func pausedModeExpiresToStaleWorkspace() async {
    let source = HealthProbeSource()
    let clock = ManualHealthPolling()
    let health = SpacemanHealthPresentation(source: source, clock: clock)

    health.surfaceOpened(.workspaceMap)
    await source.waitForWorkspaceProbe(count: 1)
    await source.succeedWorkspaceProbe()
    await source.replyWithAutomaticMode()
    await waitForStatus("Workspace state current", from: health)

    await clock.tick()
    for _ in 0..<20 { await Task.yield() }
    await source.waitForWorkspaceProbe(count: 2)
    await source.waitForModeProbe(count: 2)
    await source.replyWithMode("paused")
    await waitForStatus("Spaceman paused", from: health)

    await clock.advance(by: .seconds(3))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(2_999))
    #expect(health.status.label == "Spaceman paused")
    await clock.advance(by: .milliseconds(1))
    await waitForStatus("Workspace state stale", from: health)
}

@MainActor
private func waitForStatus(_ label: String, from health: SpacemanHealthPresentation) async {
    for _ in 0..<100 where health.status.label != label {
        await Task.yield()
    }
}

private actor HealthProbeSource: SpacemanHealthSource {
    private var workspaceContinuations: [CheckedContinuation<Void, Error>] = []
    private var modeContinuations: [CheckedContinuation<SpacemanTilingModeReport, Error>] = []
    private var workspaceWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var modeWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var workspaceStarts = 0
    private var modeStarts = 0

    var workspaceProbeCount: Int { workspaceStarts }
    var modeProbeCount: Int { modeStarts }

    func queryWorkspaceState() async throws {
        try await withCheckedThrowingContinuation { continuation in
            workspaceStarts += 1
            workspaceContinuations.append(continuation)
            resumeWorkspaceWaiters()
        }
    }

    func queryTilingMode() async throws -> SpacemanTilingModeReport {
        try await withCheckedThrowingContinuation {
            modeStarts += 1
            modeContinuations.append($0)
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

    func failWorkspaceProbe() {
        workspaceContinuations.removeFirst().resume(throwing: ProbeFailure())
    }

    func replyWithAutomaticMode() {
        modeContinuations.removeFirst().resume(returning: .init(name: "automatic"))
    }

    func replyWithMode(_ name: String) {
        modeContinuations.removeFirst().resume(returning: .init(name: name))
    }

    func completeHealthProbe() {
        workspaceContinuations.removeFirst().resume()
        modeContinuations.removeFirst().resume(returning: .init(name: "automatic"))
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

private struct ProbeFailure: Error {}

private actor ManualHealthPolling: SpacemanHealthClock {
    private struct Sleeper {
        let deadline: Duration
        let continuation: AsyncStream<Void>.Continuation
    }

    private var continuations: [AsyncStream<Void>.Continuation] = []
    private(set) var requestedIntervals: [Duration] = []
    private var elapsed: Duration = .zero
    private var sleepers: [Sleeper] = []

    func ticks(every interval: Duration) -> AsyncStream<Void> {
        requestedIntervals.append(interval)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuations.append(continuation)
        return stream
    }

    func now() -> Duration { elapsed }

    func sleep(until deadline: Duration) async throws {
        if elapsed >= deadline { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        sleepers.append(.init(deadline: deadline, continuation: continuation))
        for await _ in stream {
            return
        }
        try Task.checkCancellation()
    }

    func advance(by duration: Duration) async {
        elapsed += duration
        let due = sleepers.filter { elapsed >= $0.deadline }
        sleepers.removeAll { elapsed >= $0.deadline }
        due.forEach {
            $0.continuation.yield()
            $0.continuation.finish()
        }
        for _ in 0..<20 { await Task.yield() }
    }

    func tick() {
        elapsed += .seconds(3)
        continuations.removeAll { continuation in
            if case .terminated = continuation.yield() { return true }
            return false
        }
        let due = sleepers.filter { elapsed >= $0.deadline }
        sleepers.removeAll { elapsed >= $0.deadline }
        due.forEach {
            $0.continuation.yield()
            $0.continuation.finish()
        }
    }
}
