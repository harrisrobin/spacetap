import Testing
@testable import SpaceTapCore

@Suite("Pairing connection discovery")
struct PairingDiscoveryTests {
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
    }
}

private struct StubPairingDiscovery: PairingPeerDiscovering {
    let endpoints: [PairingConnectionEndpoint]

    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        endpoints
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
        if endpoint == stalled {
            try await Task.sleep(for: .seconds(60))
        }
        return .authenticated(macID: "mac-1", macName: "Studio Mac")
    }
}
