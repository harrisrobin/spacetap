import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("refresh keeps a successful capture across failure and then recovers")
func refreshFailureRecovery() async {
    let first = fixtureSnapshot(at: 100)
    let second = fixtureSnapshot(at: 300)
    let source = CaptureSequence([.success(first), .failure(FixtureError.failed), .success(second)])
    let refresh = WorkspaceMapRefresh(source: source, session: AvailableSession())

    await refresh.capture()
    #expect(refresh.state == .snapshot(first, refreshFailed: false))

    await refresh.capture()
    #expect(refresh.state == .snapshot(first, refreshFailed: true))

    await refresh.capture()
    #expect(refresh.state == .snapshot(second, refreshFailed: false))
}

@MainActor
@Test("a failed first capture is retryable")
func firstCaptureFailureRetries() async {
    let snapshot = fixtureSnapshot(at: 200)
    let source = CaptureSequence([.failure(FixtureError.failed), .success(snapshot)])
    let refresh = WorkspaceMapRefresh(source: source, session: AvailableSession())

    await refresh.capture()
    #expect(refresh.state == .unavailable)

    await refresh.capture()
    #expect(refresh.state == .snapshot(snapshot, refreshFailed: false))
}

@MainActor
@Test("a confirmed unavailable session masks cached content until verification succeeds")
func sessionMasking() async {
    let snapshot = fixtureSnapshot(at: 100)
    let session = SessionSequence([true, true, false, true, true])
    let refresh = WorkspaceMapRefresh(source: CaptureSequence([.success(snapshot), .success(snapshot)]), session: session)

    await refresh.capture()
    refresh.sessionBecameUnavailable()
    #expect(refresh.state == .masked)

    await refresh.capture()
    #expect(refresh.state == .masked)

    await refresh.capture()
    #expect(refresh.state == .snapshot(snapshot, refreshFailed: false))
}

@MainActor
@Test("a failed refresh after the session is verified again keeps the capture from before masking")
func failedRefreshAfterMaskingKeepsCachedCapture() async {
    let snapshot = fixtureSnapshot(at: 100)
    let refresh = WorkspaceMapRefresh(
        source: CaptureSequence([.success(snapshot), .failure(FixtureError.failed)]),
        session: AvailableSession()
    )

    await refresh.capture()
    refresh.sessionBecameUnavailable()
    #expect(refresh.state == .masked)

    await refresh.capture()
    #expect(refresh.state == .snapshot(snapshot, refreshFailed: true))
}

@MainActor
@Test("the session is verified again before a completed capture is revealed")
func sessionChangesDuringCapture() async {
    let refresh = WorkspaceMapRefresh(
        source: CaptureSequence([.success(fixtureSnapshot(at: 100))]),
        session: SessionSequence([true, false])
    )

    await refresh.capture()

    #expect(refresh.state == .masked)
}

@MainActor
@Test("a capture finishing after the session is masked cannot reveal its result")
func staleCaptureCannotRevealMaskedSession() async {
    let source = SuspendedCapture()
    let refresh = WorkspaceMapRefresh(source: source, session: AvailableSession())
    let task = Task { await refresh.capture() }
    await source.waitUntilCaptureStarts()

    refresh.sessionBecameUnavailable()
    await source.finish(with: fixtureSnapshot(at: 100))
    await task.value

    #expect(refresh.state == .masked)
}

@MainActor
@Test("a final session check finishing after masking cannot reveal a capture")
func staleFinalSessionCheckCannotRevealCapture() async {
    let session = SuspendedFinalSessionCheck()
    let refresh = WorkspaceMapRefresh(
        source: CaptureSequence([.success(fixtureSnapshot(at: 100))]),
        session: session
    )
    let task = Task { await refresh.capture() }
    await session.waitUntilFinalCheckStarts()

    refresh.sessionBecameUnavailable()
    await session.finishFinalCheck(available: true)
    await task.value

    #expect(refresh.state == .masked)
}

@MainActor
@Test("a failed capture finishing after masking cannot replace the masked state")
func staleFailureCannotReplaceMaskedSession() async {
    let source = SuspendedCapture()
    let refresh = WorkspaceMapRefresh(source: source, session: AvailableSession())
    let task = Task { await refresh.capture() }
    await source.waitUntilCaptureStarts()

    refresh.sessionBecameUnavailable()
    await source.fail()
    await task.value

    #expect(refresh.state == .masked)
}

@MainActor
@Test("a failed refresh rechecks the session before preserving cached content")
func failedRefreshMasksUnavailableSession() async {
    let snapshot = fixtureSnapshot(at: 100)
    let refresh = WorkspaceMapRefresh(
        source: CaptureSequence([.success(snapshot), .failure(FixtureError.failed)]),
        session: SessionSequence([true, true, true, false])
    )
    await refresh.capture()
    await refresh.capture()
    #expect(refresh.state == .masked)
}

private func fixtureSnapshot(at time: TimeInterval) -> WorkspaceMapSnapshot {
    WorkspaceMapSnapshot(capturedAt: Date(timeIntervalSince1970: time), displays: [])
}

private enum FixtureError: Error { case failed }

private actor CaptureSequence: WorkspaceMapSnapshotSource {
    private var results: [Result<WorkspaceMapSnapshot, Error>]

    init(_ results: [Result<WorkspaceMapSnapshot, Error>]) { self.results = results }

    func capture() async throws -> WorkspaceMapSnapshot {
        try results.removeFirst().get()
    }
}

private actor SessionSequence: WorkspaceMapSessionSource {
    private var results: [Bool]

    init(_ results: [Bool]) { self.results = results }

    func isAvailable() async -> Bool { results.removeFirst() }
}

private struct AvailableSession: WorkspaceMapSessionSource {
    func isAvailable() async -> Bool { true }
}

private actor SuspendedCapture: WorkspaceMapSnapshotSource {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var continuation: CheckedContinuation<WorkspaceMapSnapshot, Error>?

    func capture() async throws -> WorkspaceMapSnapshot {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func waitUntilCaptureStarts() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func finish(with snapshot: WorkspaceMapSnapshot) {
        continuation?.resume(returning: snapshot)
        continuation = nil
    }

    func fail() {
        continuation?.resume(throwing: FixtureError.failed)
        continuation = nil
    }
}

private actor SuspendedFinalSessionCheck: WorkspaceMapSessionSource {
    private var checks = 0
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var continuation: CheckedContinuation<Bool, Never>?

    func isAvailable() async -> Bool {
        checks += 1
        if checks == 1 { return true }
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilFinalCheckStarts() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func finishFinalCheck(available: Bool) {
        continuation?.resume(returning: available)
        continuation = nil
    }
}
