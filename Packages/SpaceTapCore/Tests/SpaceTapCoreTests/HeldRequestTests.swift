import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()
private let version = SnapshotVersion(sessionID: session, revision: 4)

private func reply(
    requestID: UInt64 = 1,
    workspace: RemoteHealthReply.WorkspaceEvidence = .observed(remainingMilliseconds: 5_000),
    mode: RemoteHealthReply.ModeEvidence = .automatic(remainingMilliseconds: 5_000),
    map: RemoteHealthReply.MapEvidence = .verified(version: version, remainingMilliseconds: 5_000),
    mapUpdate: LiveMapUpdate? = nil,
    macLocked: Bool = false
) -> RemoteHealthReply {
    .init(
        requestID: requestID, sessionID: session, workspace: workspace, mode: mode, map: map,
        mapUpdate: mapUpdate, macLocked: macLocked, holdsRequests: true
    )
}

@Suite("Held health requests")
struct HeldRequestTests {
    @Test("a hold asks for at most 2 seconds")
    func holdIsBounded() {
        #expect(HealthHold(wait: .seconds(5), shownReply: nil).wait == .seconds(2))
        #expect(HealthHold(wait: .milliseconds(1_500), shownReply: nil).wait == .milliseconds(1_500))
        #expect(HealthHold(wait: .seconds(-1), shownReply: nil).wait == .zero)
    }

    @Test("evidence that only grew older does not change the panel")
    func agingIsNoChange() {
        let shown = reply(requestID: 1)
        let now = reply(
            requestID: 2,
            workspace: .observed(remainingMilliseconds: 3_500),
            mode: .automatic(remainingMilliseconds: 3_500),
            map: .verified(version: version, remainingMilliseconds: 3_500)
        )
        #expect(!now.changesPanel(from: shown, shownAge: .milliseconds(1_500)))
    }

    @Test("a new map, a status and the lock each change the panel")
    func panelChanges() {
        let shown = reply(requestID: 1)
        let newer = SnapshotVersion(sessionID: session, revision: 5)
        let update = LiveMapUpdate(version: newer, map: .init(displays: []))
        #expect(reply(map: .verified(version: newer, remainingMilliseconds: 6_000), mapUpdate: update)
            .changesPanel(from: shown, shownAge: .milliseconds(200)))
        #expect(reply(mode: .report(name: "paused", remainingMilliseconds: 6_000))
            .changesPanel(from: shown, shownAge: .milliseconds(200)))
        #expect(reply(workspace: .unavailable).changesPanel(from: shown, shownAge: .milliseconds(200)))
        #expect(reply(map: .unavailable, macLocked: true).changesPanel(from: shown, shownAge: .milliseconds(200)))
    }

    @Test("fresher evidence changes the panel once the shown copy is within a second of running out")
    func runningOutIsAChangeWhenFresherEvidenceExists() {
        let shown = reply(requestID: 1, workspace: .observed(remainingMilliseconds: 2_000))
        let refreshed = reply(requestID: 2, workspace: .observed(remainingMilliseconds: 6_000))
        #expect(!refreshed.changesPanel(from: shown, shownAge: .milliseconds(999)))
        #expect(refreshed.changesPanel(from: shown, shownAge: .seconds(1)))
        #expect(shown.nextFactsChange(after: .milliseconds(200)) == .seconds(1))

        // With nothing fresher, running out is only growing older.
        let unrefreshed = reply(requestID: 2, workspace: .observed(remainingMilliseconds: 500))
        #expect(!unrefreshed.changesPanel(from: shown, shownAge: .milliseconds(1_500)))
    }

    @Test("a held reply's evidence counts from when the Mac sent it")
    func heldReplyIsAnchoredAfterTheHold() {
        var health = RemoteHealthState(macName: "MacBook")
        let held = RemoteHealthReply(
            requestID: 3, sessionID: session,
            workspace: .observed(remainingMilliseconds: 6_000),
            mode: .automatic(remainingMilliseconds: 6_000),
            holdsRequests: true, heldMilliseconds: 2_000
        )
        health.received(held, requestStartedAt: .seconds(10), at: .milliseconds(12_050))
        #expect(health.label(at: .milliseconds(17_999)) == "MacBook · Workspace state current")
        #expect(health.label(at: .seconds(18)) == "MacBook · Mac connected · workspace state stale")
        #expect(health.shownReplyID == 3)
    }

    @Test("a request without a hold reads the same as before held requests")
    func plainRequestKeepsItsWireShape() throws {
        let plain = PairingWireRequest.health(
            deviceID: "ipad-1", credential: .init(value: "credential"), requestID: 7, heldMap: version
        )
        let json = try #require(String(data: try JSONEncoder().encode(plain), encoding: .utf8))
        #expect(!json.contains("hold"))
        guard case let .health(_, _, requestID, heldMap, hold, _) = try JSONDecoder().decode(
            PairingWireRequest.self, from: Data(json.utf8)
        ) else {
            Issue.record("Expected a health request")
            return
        }
        #expect(requestID == 7 && heldMap == version && hold == nil)
    }

    @Test("a Mac from before held requests reads a held request and an iPad from before reads a holding reply")
    func olderPeersReadNewMessages() throws {
        let held = PairingWireRequest.health(
            deviceID: "ipad-1", credential: .init(value: "credential"), requestID: 7, heldMap: nil,
            hold: HealthHold(shownReply: 6)
        )
        let decoded = try JSONDecoder().decode(EarlierWireRequest.self, from: try JSONEncoder().encode(held))
        guard case let .health(_, _, requestID, _) = decoded else {
            Issue.record("Expected a health request")
            return
        }
        #expect(requestID == 7)

        let holding = reply(requestID: 7)
        let earlier = try JSONDecoder().decode(EarlierHealthReply.self, from: try JSONEncoder().encode(holding))
        #expect(earlier.requestID == 7)
    }

    @Test("a reply from a Mac from before held requests says it does not hold")
    func earlierReplyDoesNotHold() throws {
        var object = try #require(
            try JSONSerialization.jsonObject(with: try JSONEncoder().encode(reply(requestID: 2))) as? [String: Any]
        )
        object["holdsRequests"] = nil
        object["heldMilliseconds"] = nil
        let decoded = try JSONDecoder().decode(
            RemoteHealthReply.self, from: try JSONSerialization.data(withJSONObject: object)
        )
        #expect(!decoded.holdsRequests)
        #expect(decoded.heldMilliseconds == nil)
        #expect(decoded.workspace == .observed(remainingMilliseconds: 5_000))
    }

    @Test("a held attempt is lost 2 seconds after its wait, and recovery asks the next endpoint without the hold")
    func heldAttemptTimesOutAfterItsWait() async throws {
        let clock = ManualClock()
        let preferred = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let discovered = PairingConnectionEndpoint.service(name: "Studio Mac")
        let sender = SilentPreferredSender(silent: preferred)
        let flow = PairingConnectionFlow(
            discovery: FixedDiscovery(endpoints: [discovered]), sender: sender,
            sleepUntil: { try await clock.sleep(until: $0) }
        )
        let request = PairingWireRequest.health(
            deviceID: "ipad-1", credential: .init(value: "credential"), requestID: 9, heldMap: nil,
            hold: HealthHold(shownReply: 8)
        )
        let result = Task {
            try await flow.requestResolved(
                request, preferred: preferred, fallback: preferred, pinnedFingerprint: "fingerprint",
                now: { clock.now }
            )
        }
        await clock.waitForSleeper(at: .seconds(4))
        await clock.advance(to: .milliseconds(3_999))
        #expect(await sender.requests.count == 1)
        await clock.advance(to: .seconds(4))

        let resolved = try await result.value
        #expect(resolved.endpoint == discovered)
        let requests = await sender.requests
        #expect(requests.map(\.holdWait) == [.seconds(2), .zero])
    }
}

/// The health request as a Mac from before held requests decodes it.
private enum EarlierWireRequest: Decodable {
    case health(deviceID: String, credential: PairingCredential, requestID: UInt64, heldMap: SnapshotVersion?)
}

/// The health reply as an iPad from before held requests decodes it.
private struct EarlierHealthReply: Decodable {
    let requestID: UInt64
    let sessionID: UUID
    let workspace: RemoteHealthReply.WorkspaceEvidence
    let mode: RemoteHealthReply.ModeEvidence
    let map: RemoteHealthReply.MapEvidence
    let mapUpdate: LiveMapUpdate?
    let macLocked: Bool
}

private struct FixedDiscovery: PairingPeerDiscovering {
    let endpoints: [PairingConnectionEndpoint]
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] { endpoints }
}

/// Never answers `silent`; every other endpoint answers at once.
private actor SilentPreferredSender: PairingRequestSending {
    let silent: PairingConnectionEndpoint
    private(set) var requests: [PairingWireRequest] = []

    init(silent: PairingConnectionEndpoint) { self.silent = silent }

    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        requests.append(request)
        if endpoint == silent { try await Task.sleep(for: .seconds(600)) }
        return .authenticated(macID: "mac-1", macName: "Studio Mac")
    }
}

/// A clock the test moves by hand.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Duration = .zero
    private var sleepers: [(id: UUID, deadline: Duration, continuation: CheckedContinuation<Void, Error>)] = []
    private var sleeperWaiters: [(Duration, CheckedContinuation<Void, Never>)] = []

    var now: Duration { lock.withLock { instant } }

    func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return []
                    }
                    guard instant < deadline else {
                        continuation.resume()
                        return []
                    }
                    sleepers.append((id, deadline, continuation))
                    let ready = sleeperWaiters.filter { $0.0 == deadline }.map(\.1)
                    sleeperWaiters.removeAll { $0.0 == deadline }
                    return ready
                }
                ready.forEach { $0.resume() }
            }
        } onCancel: {
            let cancelled: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    func waitForSleeper(at deadline: Duration) async {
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
        await Task.yield()
    }
}
