import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTap

@MainActor
@Test("the visible panel expires on schedule without accumulating blocked requests", .timeLimit(.minutes(1)))
func blockedReplyExpiresWithoutRequestAccumulation() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await clock.waitForSleep(at: .seconds(6))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .milliseconds(5_999))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(recorder.last == "MacBook · Mac not responding")
    #expect(await sender.requestCount == 1)

    controller.stop()
    await sender.waitForCancellations(1)
}

@MainActor
@Test("backgrounding discards timers and reopening requires a fresh authenticated reply", .timeLimit(.minutes(1)))
func backgroundAndReopenStartsFreshSession() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(6))
    controller.stop()
    await clock.advance(to: .seconds(20))
    #expect(recorder.last == "Connecting to MacBook…")

    controller.start()
    await sender.waitForRequests(2)
    await clock.waitForSleep(at: .seconds(23))
    await clock.waitForSleep(at: .seconds(26))
    await clock.advance(to: .milliseconds(25_999))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .seconds(26))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(recorder.last == "MacBook · Mac not responding")
}

@MainActor
@Test("an authenticated reply recovers in place and an old lifecycle cannot overwrite it", .timeLimit(.minutes(1)))
func authenticatedReplyRecoversCurrentLifecycleOnly() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender(cancelsRequests: false)
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    controller.stop()
    controller.start()
    await sender.waitForRequests(2)
    await sender.succeedRequest(1, response: healthResponse(requestID: 1))
    #expect(recorder.last == "Connecting to MacBook…")

    await sender.succeedRequest(2, response: healthResponse(requestID: 2))
    await recorder.waitFor("MacBook · Workspace state current")
    #expect(recorder.last == "MacBook · Workspace state current")
}

@MainActor
@Test("a bounded silent request waits for the six-second link deadline", .timeLimit(.minutes(1)))
func silentRequestTimeoutIsNotExplicitDisconnect() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.waitForCancellations(1)
    #expect(recorder.last == "Connecting to MacBook…")

    await clock.waitForSleep(at: .seconds(6))
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac not responding")
}

@MainActor
@Test("live replies do not extend blocked workspace evidence", .timeLimit(.minutes(1)))
func liveRepliesKeepLinkFreshWhileWorkspaceExpires() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await clock.waitForSleep(at: .seconds(6))
    await sender.succeedRequest(1, response: healthResponse(requestID: 1, remainingMilliseconds: 6_000))
    await recorder.waitFor("MacBook · Workspace state current")

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: healthResponse(requestID: 2, remainingMilliseconds: 3_000))
    await recorder.waitFor("MacBook · Workspace state current", count: 2)

    await clock.advance(to: .milliseconds(5_999))
    #expect(recorder.last == "MacBook · Workspace state current")
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac connected · workspace state stale")
}

@MainActor
@Test("only an OS-reported local network denial replaces the connection status", .timeLimit(.minutes(1)))
func permissionAndOrdinaryFailuresStayDistinct() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.failRequest(1, with: PairingTransportError.connectionFailed)
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(!recorder.values.contains { $0.contains("access denied") })

    let permissionClock = TestRemoteHealthClock()
    let permissionSender = ControlledHealthSender()
    let permissionRecorder = StatusRecorder()
    let permissionController = makeController(
        clock: permissionClock, sender: permissionSender, recorder: permissionRecorder
    )
    permissionController.start()
    defer { permissionController.stop() }
    await permissionSender.waitForRequests(1)
    await permissionSender.failRequest(1, with: PairingTransportError.localNetworkDenied)
    await permissionRecorder.waitFor("Local Network access denied · Enable Space Tap in Settings")
}

@MainActor
@Test("route recovery does not age a workspace observation taken after discovering the Mac", .timeLimit(.minutes(1)))
func discoveryDelayDoesNotExpireFreshObservation() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(
        clock: clock, sender: sender, recorder: recorder,
        discovery: DelayedDiscovery(clock: clock)
    )

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.failRequest(1, with: PairingTransportError.connectionFailed)
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: healthResponse(requestID: 1, remainingMilliseconds: 3_000))
    await recorder.waitFor("MacBook · Workspace state current")
    await clock.advance(to: .milliseconds(7_999))
    #expect(recorder.last == "MacBook · Workspace state current")
    await clock.advance(to: .seconds(8))
    await recorder.waitFor("MacBook · Mac connected · workspace state stale")
}

private struct DelayedDiscovery: PairingPeerDiscovering {
    let clock: TestRemoteHealthClock

    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        await clock.advance(to: .seconds(5))
        return [.service(name: "MacBook")]
    }
}

@MainActor
private func makeController(
    clock: TestRemoteHealthClock,
    sender: any PairingRequestSending,
    recorder: StatusRecorder,
    discovery: any PairingPeerDiscovering = EmptyDiscovery()
) -> RemoteHealthController {
    RemoteHealthController(
        pairing: .init(
            macID: "mac-1", macName: "MacBook", host: "mac.local", port: 7842,
            fingerprint: "fingerprint", deviceID: "ipad-1", credential: .init(value: "credential")
        ),
        sender: sender,
        discovery: discovery,
        now: { clock.now },
        sleepUntil: { try await clock.sleep(until: $0) },
        statusDidChange: { recorder.record($0) },
        credentialWasRejected: {},
        identityChanged: {}
    )
}

private func healthResponse(
    requestID: UInt64,
    remainingMilliseconds: Int64 = 6_000
) -> PairingWireResponse {
    .health(macID: "mac-1", macName: "MacBook", reply: .init(
        requestID: requestID, sessionID: UUID(),
        workspace: .observed(remainingMilliseconds: remainingMilliseconds),
        mode: .automatic(remainingMilliseconds: remainingMilliseconds)
    ))
}

@MainActor
private final class StatusRecorder {
    var values: [String] = []
    var last: String? { values.last }
    private var waiters: [(String, CheckedContinuation<Void, Never>)] = []

    func record(_ value: String) {
        values.append(value)
        let ready = waiters.filter { $0.0 == value }
        waiters.removeAll { $0.0 == value }
        ready.forEach { $0.1.resume() }
    }

    func waitFor(_ value: String, count: Int = 1) async {
        if values.count(where: { $0 == value }) >= count { return }
        await withCheckedContinuation { waiters.append((value, $0)) }
    }
}

private struct EmptyDiscovery: PairingPeerDiscovering {
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] { [] }
}

private actor ControlledHealthSender: PairingRequestSending {
    private let cancelsRequests: Bool
    private(set) var requestCount = 0
    private var cancellationCount = 0
    private var continuations: [Int: CheckedContinuation<PairingWireResponse, Error>] = [:]
    private var requestWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var cancellationWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    init(cancelsRequests: Bool = true) {
        self.cancelsRequests = cancelsRequests
    }

    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        requestCount += 1
        let index = requestCount
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                continuations[index] = $0
                releaseWaiters()
            }
        } onCancel: {
            Task { await self.handleCancellation(index) }
        }
    }

    func waitForRequests(_ expected: Int) async {
        guard requestCount < expected else { return }
        await withCheckedContinuation { requestWaiters.append((expected, $0)) }
    }

    func waitForCancellations(_ expected: Int) async {
        guard cancellationCount < expected else { return }
        await withCheckedContinuation { cancellationWaiters.append((expected, $0)) }
    }

    func succeedRequest(_ index: Int, response: PairingWireResponse) {
        continuations.removeValue(forKey: index)?.resume(returning: response)
    }

    func failRequest(_ index: Int, with error: Error) {
        continuations.removeValue(forKey: index)?.resume(throwing: error)
    }

    private func handleCancellation(_ index: Int) {
        guard cancelsRequests else { return }
        guard let continuation = continuations.removeValue(forKey: index) else { return }
        cancellationCount += 1
        continuation.resume(throwing: CancellationError())
        releaseWaiters()
    }

    private func releaseWaiters() {
        let requestReady = requestWaiters.filter { requestCount >= $0.0 }
        requestWaiters.removeAll { requestCount >= $0.0 }
        requestReady.forEach { $0.1.resume() }
        let cancellationReady = cancellationWaiters.filter { cancellationCount >= $0.0 }
        cancellationWaiters.removeAll { cancellationCount >= $0.0 }
        cancellationReady.forEach { $0.1.resume() }
    }
}

private nonisolated final class TestRemoteHealthClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Duration = .zero
    private var sleepers: [(id: UUID, deadline: Duration, continuation: CheckedContinuation<Void, Error>)] = []
    private var sleeperWaiters: [(Duration, CheckedContinuation<Void, Never>)] = []

    var now: Duration { lock.withLock { instant } }

    func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> [(Duration, CheckedContinuation<Void, Never>)] in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    guard instant < deadline else {
                        continuation.resume()
                        return []
                    }
                    sleepers.append((id, deadline, continuation))
                    let ready = sleeperWaiters.filter { $0.0 == deadline }
                    sleeperWaiters.removeAll { $0.0 == deadline }
                    return ready
                }
                ready.forEach { $0.1.resume() }
            }
        } onCancel: {
            cancelSleep(id: id)
        }
    }

    func waitForSleep(at deadline: Duration) async {
        if lock.withLock({ sleepers.contains { $0.deadline == deadline } }) { return }
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                if sleepers.contains(where: { $0.deadline == deadline }) { return true }
                sleeperWaiters.append((deadline, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func advance(to newInstant: Duration) async {
        let due = lock.withLock {
            instant = newInstant
            let due = sleepers.filter { $0.deadline <= newInstant }
            sleepers.removeAll { $0.deadline <= newInstant }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }

    private func cancelSleep(id: UUID) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
            return sleepers.remove(at: index).continuation
        }
        continuation?.resume(throwing: CancellationError())
    }
}
