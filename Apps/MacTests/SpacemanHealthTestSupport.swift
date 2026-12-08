import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

enum TestHealthError: Error { case failed }

actor TestHealthSource: SpacemanHealthSource {
    private enum WorkspaceReply { case success, failure }
    private enum ModeReply { case success(String), failure }

    private var workspaceContinuations: [CheckedContinuation<SpacemanLiveState, Error>] = []
    private var modeContinuations: [CheckedContinuation<SpacemanTilingModeReport, Error>] = []
    private var pendingWorkspaceReplies: [WorkspaceReply] = []
    private var pendingModeReplies: [ModeReply] = []
    private var workspaceWaiters: [(UUID, Int, CheckedContinuation<Bool, Never>)] = []
    private var modeWaiters: [(UUID, Int, CheckedContinuation<Bool, Never>)] = []
    private var workspaceStarts = 0
    private var modeStarts = 0

    /// What every `ctl status` lists under `capabilities`.
    private var capabilities: Set<String> = []

    func report(capabilities: Set<String>) { self.capabilities = capabilities }

    var workspaceProbeCount: Int { workspaceStarts }
    var modeProbeCount: Int { modeStarts }

    func queryWorkspaceState() async throws -> SpacemanLiveState {
        try await withCheckedThrowingContinuation { continuation in
            workspaceStarts += 1
            if pendingWorkspaceReplies.isEmpty {
                workspaceContinuations.append(continuation)
            } else {
                resume(continuation, with: pendingWorkspaceReplies.removeFirst())
            }
            resumeWorkspaceWaiters()
        }
    }

    func queryTilingMode() async throws -> SpacemanTilingModeReport {
        try await withCheckedThrowingContinuation { continuation in
            modeStarts += 1
            if pendingModeReplies.isEmpty {
                modeContinuations.append(continuation)
            } else {
                resume(continuation, with: pendingModeReplies.removeFirst())
            }
            resumeModeWaiters()
        }
    }

    func waitForWorkspaceProbe(count: Int) async {
        guard workspaceStarts < count else { return }
        let id = UUID()
        let reached = await withCheckedContinuation { continuation in
            workspaceWaiters.append((id, count, continuation))
            scheduleTimeout { await self.timeoutWorkspaceWaiter(id) }
        }
        #expect(reached, "Timed out waiting for workspace probe \(count)")
    }

    func waitForModeProbe(count: Int) async {
        guard modeStarts < count else { return }
        let id = UUID()
        let reached = await withCheckedContinuation { continuation in
            modeWaiters.append((id, count, continuation))
            scheduleTimeout { await self.timeoutModeWaiter(id) }
        }
        #expect(reached, "Timed out waiting for mode probe \(count)")
    }

    func succeedWorkspaceProbe() {
        sendWorkspace(.success)
    }

    func failWorkspaceProbe() {
        sendWorkspace(.failure)
    }

    func replyWithAutomaticMode() {
        sendMode(.success("automatic"))
    }

    func replyWithMode(_ name: String) {
        sendMode(.success(name))
    }

    func failModeProbe() {
        sendMode(.failure)
    }

    func completeHealthProbe() {
        sendWorkspace(.success)
        sendMode(.success("automatic"))
    }

    private func sendWorkspace(_ reply: WorkspaceReply) {
        guard !workspaceContinuations.isEmpty else {
            pendingWorkspaceReplies.append(reply)
            return
        }
        resume(workspaceContinuations.removeFirst(), with: reply)
    }

    private func sendMode(_ reply: ModeReply) {
        guard !modeContinuations.isEmpty else {
            pendingModeReplies.append(reply)
            return
        }
        resume(modeContinuations.removeFirst(), with: reply)
    }

    private func resume(_ continuation: CheckedContinuation<SpacemanLiveState, Error>, with reply: WorkspaceReply) {
        switch reply {
        case .success: continuation.resume(returning: SpacemanLiveState(debugJSON: Data("{}".utf8)))
        case .failure: continuation.resume(throwing: TestHealthError.failed)
        }
    }

    private func resume(
        _ continuation: CheckedContinuation<SpacemanTilingModeReport, Error>,
        with reply: ModeReply
    ) {
        switch reply {
        case let .success(name): continuation.resume(returning: .init(name: name, capabilities: capabilities))
        case .failure: continuation.resume(throwing: TestHealthError.failed)
        }
    }

    private func resumeWorkspaceWaiters() {
        let ready = workspaceWaiters.filter { workspaceStarts >= $0.1 }
        workspaceWaiters.removeAll { workspaceStarts >= $0.1 }
        ready.forEach { $0.2.resume(returning: true) }
    }

    private func resumeModeWaiters() {
        let ready = modeWaiters.filter { modeStarts >= $0.1 }
        modeWaiters.removeAll { modeStarts >= $0.1 }
        ready.forEach { $0.2.resume(returning: true) }
    }

    private func timeoutWorkspaceWaiter(_ id: UUID) {
        guard let index = workspaceWaiters.firstIndex(where: { $0.0 == id }) else { return }
        workspaceWaiters.remove(at: index).2.resume(returning: false)
    }

    private func timeoutModeWaiter(_ id: UUID) {
        guard let index = modeWaiters.firstIndex(where: { $0.0 == id }) else { return }
        modeWaiters.remove(at: index).2.resume(returning: false)
    }
}

actor TestHealthClock: SpacemanHealthClock {
    private struct Sleeper {
        let deadline: Duration
        let continuation: AsyncStream<Void>.Continuation
    }

    private struct Ticker {
        let interval: Duration
        var nextTick: Duration
        let continuation: AsyncStream<Void>.Continuation
    }

    private var elapsed: Duration = .zero
    private var sleepers: [Sleeper] = []
    private var sleeperWaiters: [(UUID, Duration, Int, CheckedContinuation<Bool, Never>)] = []
    private var tickers: [Ticker] = []
    private var tickerWaiters: [(UUID, Int, CheckedContinuation<Bool, Never>)] = []
    private(set) var requestedIntervals: [Duration] = []

    func now() -> Duration { elapsed }

    func ticks(every interval: Duration, firstAfter delay: Duration) -> AsyncStream<Void> {
        requestedIntervals.append(interval)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        tickers.append(.init(interval: interval, nextTick: elapsed + delay, continuation: continuation))
        resumeTickerWaiters()
        return stream
    }

    func sleep(until deadline: Duration) async throws {
        if elapsed >= deadline { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        sleepers.append(.init(deadline: deadline, continuation: continuation))
        resumeSleeperWaiters()
        for await _ in stream { return }
        try Task.checkCancellation()
    }

    func waitForTicker(count: Int = 1) async {
        guard tickers.count < count else { return }
        let id = UUID()
        let reached = await withCheckedContinuation { continuation in
            tickerWaiters.append((id, count, continuation))
            scheduleTimeout { await self.timeoutTickerWaiter(id) }
        }
        #expect(reached, "Timed out waiting for polling stream \(count)")
    }

    func waitForSleeper(deadline: Duration, count: Int = 1) async {
        guard sleepers.count(where: { $0.deadline == deadline }) < count else { return }
        let id = UUID()
        let reached = await withCheckedContinuation { continuation in
            sleeperWaiters.append((id, deadline, count, continuation))
            scheduleTimeout { await self.timeoutSleeperWaiter(id) }
        }
        #expect(reached, "Timed out waiting for deadline \(deadline)")
    }

    func advance(by duration: Duration) {
        advance(to: elapsed + duration)
    }

    func advance(to instant: Duration) {
        elapsed = instant
        for index in tickers.indices {
            while tickers[index].nextTick <= instant {
                tickers[index].continuation.yield()
                tickers[index].nextTick += tickers[index].interval
            }
        }
        let due = sleepers.filter { $0.deadline <= instant }
        sleepers.removeAll { $0.deadline <= instant }
        due.forEach {
            $0.continuation.yield()
            $0.continuation.finish()
        }
    }

    func tick() {
        guard let nextTick = tickers.map(\.nextTick).min() else { return }
        advance(to: nextTick)
    }

    private func resumeTickerWaiters() {
        let ready = tickerWaiters.filter { tickers.count >= $0.1 }
        tickerWaiters.removeAll { tickers.count >= $0.1 }
        ready.forEach { $0.2.resume(returning: true) }
    }

    private func timeoutTickerWaiter(_ id: UUID) {
        guard let index = tickerWaiters.firstIndex(where: { $0.0 == id }) else { return }
        tickerWaiters.remove(at: index).2.resume(returning: false)
    }

    private func resumeSleeperWaiters() {
        let ready = sleeperWaiters.filter { requested in
            sleepers.count(where: { $0.deadline == requested.1 }) >= requested.2
        }
        sleeperWaiters.removeAll { requested in
            sleepers.count(where: { $0.deadline == requested.1 }) >= requested.2
        }
        ready.forEach { $0.3.resume(returning: true) }
    }

    private func timeoutSleeperWaiter(_ id: UUID) {
        guard let index = sleeperWaiters.firstIndex(where: { $0.0 == id }) else { return }
        sleeperWaiters.remove(at: index).3.resume(returning: false)
    }
}

@MainActor
final class HealthStatusRecorder {
    private var changes: [SpacemanHealthStatus] = []
    private var waiters: [(UUID, CheckedContinuation<Bool, Never>)] = []

    init(health: SpacemanHealthPresentation) {
        health.statusDidChange = { [weak self] status in
            self?.changes.append(status)
            self?.waiters.removeFirstOrNil()?.1.resume(returning: true)
        }
    }

    func waitFor(label: String, from health: SpacemanHealthPresentation) async {
        while health.status.label != label {
            if changes.contains(where: { $0.label == label }) { return }
            let id = UUID()
            let changed = await withCheckedContinuation { continuation in
                waiters.append((id, continuation))
                scheduleTimeout { @MainActor in self.timeoutWaiter(id) }
            }
            guard changed else {
                Issue.record("Timed out waiting for health status \(label)")
                return
            }
        }
    }

    func waitForNextChange() async {
        let id = UUID()
        let changed = await withCheckedContinuation { continuation in
            waiters.append((id, continuation))
            scheduleTimeout { @MainActor in self.timeoutWaiter(id) }
        }
        #expect(changed, "Timed out waiting for health status update")
    }

    private func timeoutWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return }
        waiters.remove(at: index).1.resume(returning: false)
    }
}

@MainActor
func waitForHealthStatus(_ label: String, from health: SpacemanHealthPresentation) async {
    let recorder = HealthStatusRecorder(health: health)
    await recorder.waitFor(label: label, from: health)
    #expect(health.status.label == label)
}

private extension Array {
    mutating func removeFirstOrNil() -> Element? {
        isEmpty ? nil : removeFirst()
    }
}

nonisolated private func scheduleTimeout(_ action: @escaping @Sendable () async -> Void) {
    Task { @concurrent in
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled else { return }
        await action()
    }
}

/// A live map reader the test drives by hand. Each read waits until the test
/// answers it, so a read can be held as long as a stalled Spaceman query.
actor TestMapReader: LiveMapReading {
    private var continuations: [CheckedContinuation<LiveMapRead, Error>] = []
    private var readWaiters: [(UUID, Int, CheckedContinuation<Bool, Never>)] = []
    /// Whether each read reused a health check's `ctl debug` result. The spec
    /// asks for that sharing and the read count alone cannot show it, so a few
    /// tests assert it on purpose despite the rule against asserting subprocess use.
    private(set) var sharedLiveStates: [Bool] = []

    var readCount: Int { sharedLiveStates.count }

    func readMap(sharing liveState: SpacemanLiveState?) async throws -> LiveMapRead {
        try await withCheckedThrowingContinuation { continuation in
            sharedLiveStates.append(liveState != nil)
            continuations.append(continuation)
            let ready = readWaiters.filter { sharedLiveStates.count >= $0.1 }
            readWaiters.removeAll { sharedLiveStates.count >= $0.1 }
            ready.forEach { $0.2.resume(returning: true) }
        }
    }

    func waitForRead(count: Int) async {
        guard sharedLiveStates.count < count else { return }
        let id = UUID()
        let reached = await withCheckedContinuation { continuation in
            readWaiters.append((id, count, continuation))
            scheduleTimeout { await self.timeoutReadWaiter(id) }
        }
        #expect(reached, "Timed out waiting for map read \(count)")
    }

    func finishRead(with map: WorkspaceMap, iconSources: [String: URL] = [:], evidence: LiveMapEvidence? = nil) {
        guard !continuations.isEmpty else {
            Issue.record("No map read is waiting")
            return
        }
        continuations.removeFirst().resume(returning: LiveMapRead(
            map: map, iconSources: iconSources, evidence: evidence ?? map.testEvidence()
        ))
    }

    func failRead() {
        guard !continuations.isEmpty else {
            Issue.record("No map read is waiting")
            return
        }
        continuations.removeFirst().resume(throwing: TestHealthError.failed)
    }

    private func timeoutReadWaiter(_ id: UUID) {
        guard let index = readWaiters.firstIndex(where: { $0.0 == id }) else { return }
        readWaiters.remove(at: index).2.resume(returning: false)
    }
}

/// A one-display map whose on-screen workspace the test chooses.
func testMap(onScreen: String, apps: [String] = ["Notes"]) -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(name: "Studio", workspaces: ["1", "2"].map { label in
            .init(
                label: label,
                tileDetailsAvailable: true,
                tiles: label == "1" ? apps.enumerated().map { index, name in
                    .init(
                        slotID: UInt64(index + 1),
                        app: .init(name: name, iconKey: "icon-\(name)"),
                        frame: .init(x: Double(index) / Double(apps.count), y: 0, width: 1 / Double(apps.count), height: 1),
                        isFocused: false
                    )
                } : [],
                isOnScreen: label == onScreen,
                isFullscreenLayout: false
            )
        }),
    ])
}

/// Waits until the presentation has taken in a number of finished map reads,
/// so the next reply is built from them.
@MainActor
func waitForFinishedMapReads(_ count: Int, in health: SpacemanHealthPresentation) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while health.finishedMapReads < count {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for finished map read \(count)")
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// The Mac's lock and console-session state, set by the test.
actor TestSessionSource: WorkspaceMapSessionSource {
    private var available = true

    func isAvailable() -> Bool { available }

    func setLocked(_ locked: Bool) { available = !locked }
}

/// Renders a stand-in icon and records what it was asked for.
actor TestIconRenderer: AppIconRendering {
    private(set) var rendered: [(bundle: URL, pixels: Int)] = []

    func png(forBundleAt bundleURL: URL, pixels: Int) async -> Data? {
        rendered.append((bundleURL, pixels))
        return Data("icon of \(bundleURL.lastPathComponent)".utf8)
    }
}
