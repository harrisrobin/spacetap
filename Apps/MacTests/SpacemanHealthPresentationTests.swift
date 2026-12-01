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

    func replyWithAutomaticMode() {
        modeContinuations.removeFirst().resume(returning: .init(name: "automatic"))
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

private actor ManualHealthPolling: SpacemanHealthClock {
    private var continuations: [AsyncStream<Void>.Continuation] = []
    private(set) var requestedIntervals: [Duration] = []
    private var elapsed: Duration = .zero

    func ticks(every interval: Duration) -> AsyncStream<Void> {
        requestedIntervals.append(interval)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuations.append(continuation)
        return stream
    }

    func now() -> Duration { elapsed }

    func tick() {
        elapsed += .seconds(3)
        continuations.removeAll { continuation in
            if case .terminated = continuation.yield() { return true }
            return false
        }
    }
}
