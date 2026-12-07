import Foundation
import SpaceTapCore

@MainActor
final class RemoteHealthController {
    private let pairing: SavedPairing
    private var state: RemoteHealthState
    private var pollingTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var nextRequestID: UInt64 = 1
    private var generation = 0
    private let recovery: PairingConnectionFlow
    private let fallback: PairingConnectionEndpoint
    private var resolvedEndpoint: PairingConnectionEndpoint
    private let nowProvider: @Sendable () -> Duration
    private let sleepUntil: @Sendable (Duration) async throws -> Void
    private var explicitStatus: String?
    private var publishedMap: LiveMapPresentation = .hidden
    var statusDidChange: (String) -> Void
    var mapDidChange: (LiveMapPresentation) -> Void = { _ in }
    var credentialWasRejected: () -> Void
    var identityChanged: () -> Void

    convenience init(
        pairing: SavedPairing,
        statusDidChange: @escaping (String) -> Void,
        credentialWasRejected: @escaping () -> Void,
        identityChanged: @escaping () -> Void
    ) {
        let origin = ContinuousClock.now
        self.init(
            pairing: pairing,
            sender: PairingTLSClient(),
            discovery: BonjourPairingDiscovery(),
            now: { origin.duration(to: .now) },
            sleepUntil: { try await ContinuousClock().sleep(until: origin.advanced(by: $0)) },
            statusDidChange: statusDidChange,
            credentialWasRejected: credentialWasRejected,
            identityChanged: identityChanged
        )
    }

    init(
        pairing: SavedPairing,
        sender: any PairingRequestSending,
        discovery: any PairingPeerDiscovering,
        now: @escaping @Sendable () -> Duration,
        sleepUntil: @escaping @Sendable (Duration) async throws -> Void,
        statusDidChange: @escaping (String) -> Void,
        credentialWasRejected: @escaping () -> Void,
        identityChanged: @escaping () -> Void
    ) {
        self.pairing = pairing
        let fallback = PairingConnectionEndpoint.hostPort(host: pairing.host, port: pairing.port)
        self.fallback = fallback
        resolvedEndpoint = fallback
        recovery = PairingConnectionFlow(discovery: discovery, sender: sender)
        nowProvider = now
        self.sleepUntil = sleepUntil
        state = RemoteHealthState(macName: pairing.macName)
        self.statusDidChange = statusDidChange
        self.credentialWasRejected = credentialWasRejected
        self.identityChanged = identityChanged
    }

    func start() {
        stop()
        generation += 1
        let currentGeneration = generation
        // The live map survives backgrounding within a launch; the link and
        // evidence start over and must be verified by a fresh reply.
        state = RemoteHealthState(macName: pairing.macName, heldMap: state.heldMap)
        explicitStatus = nil
        state.connectionStarted(at: now)
        publishAndScheduleDeadline(generation: currentGeneration)
        pollingTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.generation == currentGeneration {
                self.requestHealth(generation: currentGeneration)
                do { try await self.sleepUntil(self.now + .seconds(3)) }
                catch { return }
            }
        }
    }

    func stop() {
        generation += 1
        pollingTask?.cancel()
        deadlineTask?.cancel()
        requestTask?.cancel()
        pollingTask = nil
        deadlineTask = nil
        requestTask = nil
    }

    private func requestHealth(generation: Int) {
        guard requestTask == nil else { return }
        let requestID = nextRequestID
        nextRequestID += 1
        requestTask = Task { [weak self, pairing] in
            defer { self?.requestFinished(generation: generation) }
            guard let self, self.generation == generation else { return }
            let request = PairingWireRequest.health(
                deviceID: pairing.deviceID,
                credential: pairing.credential,
                requestID: requestID,
                heldMap: self.state.heldMapVersion
            )
            do {
                let result = try await self.recovery.requestResolved(
                    request,
                    preferred: self.resolvedEndpoint,
                    fallback: self.fallback,
                    pinnedFingerprint: pairing.fingerprint,
                    now: self.nowProvider
                )
                guard self.generation == generation else { return }
                self.resolvedEndpoint = result.endpoint
                self.receive(result.response, evidenceAnchor: result.sentAt, generation: generation)
            } catch PairingTransportError.localNetworkDenied {
                guard self.generation == generation else { return }
                let status = "Local Network access denied · Enable Space Tap in Settings"
                self.explicitStatus = status
                self.statusDidChange(status)
            } catch PairingTransportError.invalidPeerIdentity {
                guard self.generation == generation else { return }
                self.stop()
                self.forgetMap()
                self.identityChanged()
            } catch PairingTransportError.connectionFailed {
                guard self.generation == generation else { return }
                self.state.connectionFailed()
                self.publishAndScheduleDeadline(generation: generation)
            } catch {
                // Silence ages the last authenticated reply; the next scheduled request retries.
            }
        }
    }

    private func requestFinished(generation: Int) {
        guard self.generation == generation else { return }
        requestTask = nil
    }

    private func receive(_ response: PairingWireResponse, evidenceAnchor: Duration, generation: Int) {
        guard self.generation == generation else { return }
        switch response {
        case let .health(macID, _, reply) where macID == pairing.macID:
            explicitStatus = nil
            state.received(reply, requestStartedAt: evidenceAnchor, at: now)
            publishAndScheduleDeadline(generation: generation)
        case .rejected(.credentialRejected):
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            break
        }
    }

    private func publishAndScheduleDeadline(generation: Int) {
        let instant = now
        statusDidChange(explicitStatus ?? state.label(at: instant))
        let map = state.map(at: instant)
        if map != publishedMap {
            publishedMap = map
            mapDidChange(map)
        }
        deadlineTask?.cancel()
        guard let deadline = state.nextDeadline(after: instant) else { return }
        deadlineTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) }
            catch { return }
            guard self.generation == generation else { return }
            self.publishAndScheduleDeadline(generation: generation)
        }
    }

    /// Nothing of the Mac's layout outlives revoked access or a changed identity.
    private func forgetMap() {
        state = RemoteHealthState(macName: pairing.macName)
        publishedMap = .hidden
        mapDidChange(.hidden)
    }

    private var now: Duration { nowProvider() }
}
