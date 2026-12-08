import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTap

@MainActor
func makeController(
    clock: TestRemoteHealthClock,
    sender: any PairingRequestSending,
    recorder: StatusRecorder,
    maps: MapRecorder? = nil,
    icons: AppIconCache? = nil,
    attemptTimeout: Duration = .seconds(2),
    discovery: any PairingPeerDiscovering = EmptyDiscovery()
) -> RemoteHealthController {
    let controller = RemoteHealthController(
        pairing: .init(
            macID: "mac-1", macName: "MacBook", host: "mac.local", port: 7842,
            fingerprint: "fingerprint", deviceID: "ipad-1", credential: .init(value: "credential")
        ),
        sender: sender,
        discovery: discovery,
        now: { clock.now },
        sleepUntil: { try await clock.sleep(until: $0) },
        icons: icons,
        attemptTimeout: attemptTimeout,
        statusDidChange: { recorder.record($0) },
        credentialWasRejected: {},
        identityChanged: {}
    )
    if let maps { controller.mapDidChange = { maps.record($0) } }
    return controller
}

func healthResponse(
    requestID: UInt64,
    remainingMilliseconds: Int64 = 6_000,
    sessionID: UUID = UUID(),
    map: RemoteHealthReply.MapEvidence = .reading,
    mapUpdate: LiveMapUpdate? = nil
) -> PairingWireResponse {
    .health(macID: "mac-1", macName: "MacBook", reply: .init(
        requestID: requestID, sessionID: sessionID,
        workspace: .observed(remainingMilliseconds: remainingMilliseconds),
        mode: .automatic(remainingMilliseconds: remainingMilliseconds),
        map: map,
        mapUpdate: mapUpdate
    ))
}

/// A healthy reply whose map evidence verifies `update`, sending it along.
func verifiedResponse(requestID: UInt64, _ update: LiveMapUpdate, sending: Bool = true) -> PairingWireResponse {
    healthResponse(
        requestID: requestID,
        sessionID: update.version.sessionID,
        map: .verified(version: update.version, remainingMilliseconds: 6_000),
        mapUpdate: sending ? update : nil
    )
}

/// Records the map the panel shows, rendered as the cards a person reads.
@MainActor
final class MapRecorder {
    private(set) var values: [LiveMapPresentation] = []
    private var waiters: [(UUID, (LiveMapPresentation) -> Bool, CheckedContinuation<Void, Never>)] = []

    var last: LiveMapPresentation { values.last ?? .hidden }

    var lastCards: [String] {
        switch last {
        case .hidden: []
        case let .shown(map), let .dimmed(map): LiveMapCards(map: map).transcript
        }
    }

    func record(_ value: LiveMapPresentation) {
        values.append(value)
        let ready = waiters.filter { $0.1(value) }
        waiters.removeAll { $0.1(value) }
        ready.forEach { $0.2.resume() }
    }

    func waitFor(_ predicate: @escaping (LiveMapPresentation) -> Bool) async {
        if let last = values.last, predicate(last) { return }
        await withCheckedContinuation { waiters.append((UUID(), predicate, $0)) }
    }

    func waitFor(_ expected: LiveMapPresentation) async {
        await waitFor { $0 == expected }
    }

    /// Waits for these cards, shown undimmed, as their transcript reads.
    func waitForCards(_ cards: [String]) async {
        await waitFor { value in
            guard case let .shown(map) = value else { return false }
            return LiveMapCards(map: map).transcript == cards
        }
    }
}

@MainActor
final class StatusRecorder {
    var values: [String] = []
    var last: String? { values.last }
    /// Each status as shown, with its words and tone.
    private(set) var statuses: [RemoteStatus] = []
    private var waiters: [(String, CheckedContinuation<Void, Never>)] = []

    func record(_ status: RemoteStatus) {
        statuses.append(status)
        let value = status.label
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

struct EmptyDiscovery: PairingPeerDiscovering {
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] { [] }
}

actor ControlledHealthSender: PairingRequestSending {
    private let cancelsRequests: Bool
    private(set) var requestCount = 0
    private(set) var requests: [PairingWireRequest] = []
    /// Icon requests by key, kept apart from health requests.
    private(set) var iconRequests: [String] = []
    private var iconResponder: (@Sendable (String) async throws -> PairingWireResponse)?
    private var iconWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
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
        if case let .appIcon(_, _, key) = request {
            iconRequests.append(key)
            let ready = iconWaiters.filter { iconRequests.count >= $0.0 }
            iconWaiters.removeAll { iconRequests.count >= $0.0 }
            ready.forEach { $0.1.resume() }
            guard let iconResponder else { throw PairingTransportError.connectionFailed }
            return try await iconResponder(key)
        }
        requestCount += 1
        requests.append(request)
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

    func answerIcons(with responder: @escaping @Sendable (String) async throws -> PairingWireResponse) {
        iconResponder = responder
    }

    func waitForIconRequests(_ expected: Int) async {
        guard iconRequests.count < expected else { return }
        await withCheckedContinuation { iconWaiters.append((expected, $0)) }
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

nonisolated final class TestRemoteHealthClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Duration = .zero
    private var sleepers: [(id: UUID, deadline: Duration, continuation: CheckedContinuation<Void, Error>)] = []
    private var sleeperWaiters: [(deadline: Duration, count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var now: Duration { lock.withLock { instant } }

    func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> [(deadline: Duration, count: Int, continuation: CheckedContinuation<Void, Never>)] in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    guard instant < deadline else {
                        continuation.resume()
                        return []
                    }
                    sleepers.append((id, deadline, continuation))
                    let sleeping = sleepers.count { $0.deadline == deadline }
                    let ready = sleeperWaiters.filter { $0.deadline == deadline && $0.count <= sleeping }
                    sleeperWaiters.removeAll { $0.deadline == deadline && $0.count <= sleeping }
                    return ready
                }
                ready.forEach { $0.continuation.resume() }
            }
        } onCancel: {
            cancelSleep(id: id)
        }
    }

    /// Waits until `count` sleepers wait for `deadline` at once.
    func waitForSleep(at deadline: Duration, count: Int = 1) async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                if sleepers.count(where: { $0.deadline == deadline }) >= count { return true }
                sleeperWaiters.append((deadline, count, continuation))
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
