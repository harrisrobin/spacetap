import Foundation
import Testing
@testable import SpaceTapCore

@Suite("Lost pairing confirmation recovery")
struct PairingRecoveryTests {
    @Test("an uncertain redemption keeps its durable proof and later authenticates")
    func uncertainRedemptionRecovers() async throws {
        let authority = PairingAuthority()
        let invitation = await authority.createInvitation(
            host: "mac.local", port: 4_321, fingerprint: "fingerprint"
        )
        let persistence = MemoryPairingRecoveryPersistence()
        let transport = LostConfirmationTransport(authority: authority)
        let coordinator = PairingRedemptionCoordinator(
            connection: .init(
                discovery: RecoveryDiscovery(), sender: transport,
                discoveryTimeout: .milliseconds(1), attemptTimeout: .seconds(1)
            ),
            persistence: persistence
        )

        let first = try await coordinator.begin(
            invitation: invitation,
            device: .init(id: "ipad-1", name: "Desk iPad")
        )

        #expect(first == .uncertain)
        #expect(try persistence.loadPending() != nil)
        #expect(await authority.pairedDevices() == [.init(id: "ipad-1", name: "Desk iPad")])

        let recovered = try await coordinator.resume()

        guard case let .paired(pairing) = recovered else {
            Issue.record("Expected the accepted pairing to recover")
            return
        }
        #expect(try persistence.loadPending() == nil)
        #expect(try persistence.loadSaved() == pairing)
        #expect(await authority.authenticate(deviceID: pairing.deviceID, credential: pairing.credential))
        #expect(await authority.pairedDevices() == [.init(id: "ipad-1", name: "Desk iPad")])
    }

    @Test("a definitive rejection removes the unusable recovery attempt")
    func definitiveRejectionCleansUp() async throws {
        let persistence = MemoryPairingRecoveryPersistence()
        let coordinator = PairingRedemptionCoordinator(
            connection: .init(
                discovery: RecoveryDiscovery(),
                sender: RejectingRecoveryTransport(),
                discoveryTimeout: .milliseconds(1), attemptTimeout: .seconds(1)
            ),
            persistence: persistence
        )
        let invitation = PairingInvitation.fixture()

        let result = try await coordinator.begin(
            invitation: invitation,
            device: .init(id: "ipad-2", name: "Other iPad")
        )

        #expect(result == .rejected(.invitationSpent))
        #expect(try persistence.loadPending() == nil)
        #expect(try persistence.loadSaved() == nil)
    }
}

private struct RecoveryDiscovery: PairingPeerDiscovering {
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] { [] }
}

private actor LostConfirmationTransport: PairingRequestSending {
    let authority: PairingAuthority
    var shouldLoseConfirmation = true

    init(authority: PairingAuthority) { self.authority = authority }

    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        guard case let .redeem(device, secret, recoveryCredential) = request else {
            return .rejected(.invalidRequest)
        }
        let credential = try await authority.redeem(
            invitationSecret: secret,
            device: device,
            recoveryCredential: recoveryCredential
        )
        if shouldLoseConfirmation {
            shouldLoseConfirmation = false
            throw PairingTransportError.connectionFailed
        }
        return .paired(macID: "mac-1", macName: "Studio Mac", credential: credential)
    }
}

private struct RejectingRecoveryTransport: PairingRequestSending {
    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        .rejected(.invitationSpent)
    }
}

private final class MemoryPairingRecoveryPersistence: PairingRecoveryPersisting, @unchecked Sendable {
    private var pending: PendingPairingRedemption?
    private var saved: SavedPairing?

    func savePending(_ value: PendingPairingRedemption) throws { pending = value }
    func loadPending() throws -> PendingPairingRedemption? { pending }
    func removePending() throws { pending = nil }
    func savePairing(_ value: SavedPairing) throws { saved = value }
    func loadSaved() throws -> SavedPairing? { saved }
}

private extension PairingInvitation {
    static func fixture() -> Self {
        try! decode(
            "eyJob3N0IjoibWFjLmxvY2FsIiwicG9ydCI6NDMyMSwiZmluZ2VycHJpbnQiOiJmaW5nZXJwcmludCIsInNlY3JldCI6InNlY3JldCIsImNyZWF0ZWRBdCI6MCwiZ2VuZXJhdGlvbiI6IjAwMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMCJ9"
        )
    }
}
