import Network
import Security
import Testing
@testable import SpaceTapCore

@Suite("Pairing connection discovery")
struct PairingDiscoveryTests {
    @Test("only a verifier-observed pin mismatch is an identity change")
    func tlsFailureClassificationRequiresPinMismatch() {
        let genericTLSFailure = NWError.tls(errSSLProtocol)

        #expect(
            PairingTLSClient.readinessError(
                for: genericTLSFailure, peerIdentityMismatch: false
            ) == .connectionFailed
        )
        #expect(
            PairingTLSClient.readinessError(
                for: genericTLSFailure, peerIdentityMismatch: true
            ) == .invalidPeerIdentity
        )
    }

    @Test("recovery returns the authenticated route for subsequent heartbeats")
    func resolvedRouteIsReturned() async throws {
        let discovered = PairingConnectionEndpoint.service(name: "Studio Mac")
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [discovered]),
            sender: RecordingPairingSender(results: [
                discovered: .success(.authenticated(macID: "mac-1", macName: "Studio Mac")),
            ])
        )

        let result = try await flow.requestResolved(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            fallback: .hostPort(host: "192.0.2.10", port: 58_431),
            pinnedFingerprint: "fingerprint"
        )

        #expect(result.endpoint == discovered)
    }

    @Test("pairing uses the discovered Mac before its invitation address")
    func discoverySuccess() async throws {
        let discovered = PairingConnectionEndpoint.service(name: "Studio Mac")
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            discovered: .success(.authenticated(macID: "mac-1", macName: "Studio Mac")),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [discovered]), sender: sender
        )

        _ = try await flow.request(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            fallback: fallback,
            pinnedFingerprint: "fingerprint"
        )

        #expect(await sender.requestedEndpoints == [discovered])
    }

    @Test("a discovery miss falls back to the invitation or remembered address")
    func discoveryMissUsesFallback() async throws {
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            fallback: .success(.authenticated(macID: "mac-1", macName: "Studio Mac")),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: []), sender: sender
        )

        _ = try await flow.request(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            fallback: fallback,
            pinnedFingerprint: "fingerprint"
        )

        #expect(await sender.requestedEndpoints == [fallback])
    }

    @Test("an unrelated discovered peer cannot prevent the address fallback")
    func unrelatedPeerUsesFallback() async throws {
        let unrelated = PairingConnectionEndpoint.service(name: "Other Mac")
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            unrelated: .failure(.invalidPeerIdentity),
            fallback: .success(.authenticated(macID: "mac-1", macName: "Studio Mac")),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [unrelated]), sender: sender
        )

        _ = try await flow.request(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            fallback: fallback,
            pinnedFingerprint: "fingerprint"
        )

        #expect(await sender.requestedEndpoints == [unrelated, fallback])
    }

    @Test("a changed identity at the fallback address remains a trust error")
    func changedIdentityIsDistinct() async {
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            fallback: .failure(.invalidPeerIdentity),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: []), sender: sender
        )

        await #expect(throws: PairingTransportError.invalidPeerIdentity) {
            try await flow.request(
                .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
                fallback: fallback,
                pinnedFingerprint: "fingerprint"
            )
        }
    }

    @Test("ordinary network failure is not reported as an identity change")
    func networkFailureIsDistinct() async {
        let unrelated = PairingConnectionEndpoint.service(name: "Other Mac")
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            unrelated: .failure(.invalidPeerIdentity),
            fallback: .failure(.connectionFailed),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [unrelated]), sender: sender
        )

        await #expect(throws: PairingTransportError.connectionFailed) {
            try await flow.request(
                .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
                fallback: fallback,
                pinnedFingerprint: "fingerprint"
            )
        }
    }

    @Test("a pin mismatch on the trusted route survives later unreachable routes")
    func trustedRouteMismatchIsPreserved() async {
        let preferred = PairingConnectionEndpoint.service(name: "Studio Mac")
        let unrelated = PairingConnectionEndpoint.service(name: "Other Mac")
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [
            preferred: .failure(.invalidPeerIdentity),
            unrelated: .failure(.connectionFailed),
            fallback: .failure(.timedOut),
        ])
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [unrelated]), sender: sender
        )

        await #expect(throws: PairingTransportError.invalidPeerIdentity) {
            try await flow.requestResolved(
                .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
                preferred: preferred,
                fallback: fallback,
                pinnedFingerprint: "fingerprint"
            )
        }
    }

    @Test("cancelling discovery does not send a secret or credential to the fallback")
    func cancellationStopsBeforeFallback() async {
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = RecordingPairingSender(results: [:])
        let flow = PairingConnectionFlow(
            discovery: CancelledPairingDiscovery(), sender: sender
        )

        do {
            _ = try await flow.request(
                .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
                fallback: fallback,
                pinnedFingerprint: "fingerprint"
            )
            Issue.record("Expected cancellation")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected cancellation, got \(error)")
        }
        #expect(await sender.requestedEndpoints.isEmpty)
    }

    @Test("a stalled discovered peer is bounded before the address fallback")
    func stalledPeerUsesFallback() async throws {
        let stalled = PairingConnectionEndpoint.service(name: "Stalled Mac")
        let fallback = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let sender = StallingPairingSender(stalled: stalled, fallback: fallback)
        let flow = PairingConnectionFlow(
            discovery: StubPairingDiscovery(endpoints: [stalled]),
            sender: sender,
            attemptTimeout: .milliseconds(10)
        )

        _ = try await flow.request(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            fallback: fallback,
            pinnedFingerprint: "fingerprint"
        )

        #expect(await sender.requestedEndpoints == [stalled, fallback])
        #expect(await sender.maximumConcurrentRequests == 1)
    }

    @Test("a confirmed endpoint is tried without another discovery delay")
    func confirmedEndpointSkipsDiscovery() async throws {
        let confirmed = PairingConnectionEndpoint.service(name: "Studio Mac")
        let discovery = CountingPairingDiscovery(endpoints: [])
        let sender = RecordingPairingSender(results: [
            confirmed: .success(.authenticated(macID: "mac-1", macName: "Studio Mac")),
        ])
        let flow = PairingConnectionFlow(discovery: discovery, sender: sender)

        let result = try await flow.requestResolved(
            .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
            preferred: confirmed,
            fallback: .hostPort(host: "192.0.2.10", port: 58_431),
            pinnedFingerprint: "fingerprint"
        )

        #expect(result.endpoint == confirmed)
        #expect(await discovery.requestCount == 0)
        #expect(await sender.requestedEndpoints == [confirmed])
    }

    @Test("a silent preferred route is a timeout after rediscovery, not an explicit disconnect")
    func silentPreferredRouteStaysDistinct() async {
        let preferred = PairingConnectionEndpoint.hostPort(host: "192.0.2.10", port: 58_431)
        let discovery = CountingPairingDiscovery(endpoints: [])
        let sender = StallingPairingSender(stalled: preferred, fallback: preferred)
        let flow = PairingConnectionFlow(
            discovery: discovery, sender: sender,
            discoveryTimeout: .milliseconds(10), attemptTimeout: .milliseconds(10)
        )

        await #expect(throws: PairingTransportError.timedOut) {
            try await flow.requestResolved(
                .authenticate(deviceID: "ipad-1", credential: .init(value: "credential")),
                preferred: preferred, fallback: preferred, pinnedFingerprint: "fingerprint"
            )
        }
        #expect(await discovery.requestCount == 1)
        #expect(await sender.requestedEndpoints == [preferred])
        #expect(await sender.maximumConcurrentRequests == 1)
    }
}

private struct StubPairingDiscovery: PairingPeerDiscovering {
    let endpoints: [PairingConnectionEndpoint]

    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        endpoints
    }
}

private actor CountingPairingDiscovery: PairingPeerDiscovering {
    let result: [PairingConnectionEndpoint]
    private(set) var requestCount = 0

    init(endpoints: [PairingConnectionEndpoint]) { result = endpoints }

    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        requestCount += 1
        return result
    }
}

private struct CancelledPairingDiscovery: PairingPeerDiscovering {
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        throw CancellationError()
    }
}

private actor RecordingPairingSender: PairingRequestSending {
    private let results: [PairingConnectionEndpoint: Result<PairingWireResponse, PairingTransportError>]
    private(set) var requestedEndpoints: [PairingConnectionEndpoint] = []

    init(results: [PairingConnectionEndpoint: Result<PairingWireResponse, PairingTransportError>]) {
        self.results = results
    }

    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        requestedEndpoints.append(endpoint)
        return try results[endpoint, default: .failure(.connectionFailed)].get()
    }
}

private actor StallingPairingSender: PairingRequestSending {
    let stalled: PairingConnectionEndpoint
    let fallback: PairingConnectionEndpoint
    private(set) var requestedEndpoints: [PairingConnectionEndpoint] = []
    private var activeRequests = 0
    private(set) var maximumConcurrentRequests = 0

    init(stalled: PairingConnectionEndpoint, fallback: PairingConnectionEndpoint) {
        self.stalled = stalled
        self.fallback = fallback
    }

    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        requestedEndpoints.append(endpoint)
        activeRequests += 1
        maximumConcurrentRequests = max(maximumConcurrentRequests, activeRequests)
        defer { activeRequests -= 1 }
        if endpoint == stalled {
            try await Task.sleep(for: .seconds(60))
        }
        return .authenticated(macID: "mac-1", macName: "Studio Mac")
    }
}
