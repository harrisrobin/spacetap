import Foundation
import Testing
@testable import SpaceTapCore

@Suite("Pairing invitation authority")
struct PairingAuthorityTests {
    @Test("scan and paste decode the same pairing invitation")
    func invitationInputsShareDecoding() throws {
        let invitation = PairingInvitation(
            host: "desk-mac.local",
            port: 4_321,
            fingerprint: "fingerprint",
            secret: "secret",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            generation: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )
        let encoded = try invitation.encoded()

        #expect(try PairingInvitationInput.scanned(encoded).decode() == invitation)
        #expect(try PairingInvitationInput.pasted(encoded).decode() == invitation)
    }

    @Test("an invitation works immediately before five minutes and expires at the boundary")
    func invitationExpiryBoundary() async throws {
        let clock = AdjustablePairingClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let authority = PairingAuthority(clock: clock)
        let invitation = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")

        clock.elapsed = .seconds(300) - .milliseconds(1)
        _ = try await authority.redeem(invitation: invitation, device: .init(id: "ipad-1", name: "Desk iPad"))

        let expired = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        clock.elapsed += .seconds(300)
        await #expect(throws: PairingError.invitationExpired) {
            try await authority.redeem(invitation: expired, device: .init(id: "ipad-2", name: "Other iPad"))
        }
    }

    @Test("creating a new invitation invalidates the previous invitation without removing pairings")
    func replacementPreservesPairings() async throws {
        let clock = AdjustablePairingClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let authority = PairingAuthority(clock: clock)
        let first = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        let credential = try await authority.redeem(invitation: first, device: .init(id: "ipad-1", name: "Desk iPad"))
        let replaced = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        _ = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")

        #expect(await authority.authenticate(deviceID: "ipad-1", credential: credential))
        await #expect(throws: PairingError.invitationReplaced) {
            try await authority.redeem(invitation: replaced, device: .init(id: "ipad-2", name: "Other iPad"))
        }
    }

    @Test("two concurrent redemptions produce one pairing")
    func concurrentRedemptionHasOneWinner() async {
        let authority = PairingAuthority(clock: AdjustablePairingClock(now: Date(timeIntervalSince1970: 1_800_000_000)))
        let invitation = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")

        let results = await withTaskGroup(of: Result<PairingCredential, Error>.self) { group in
            for index in 1...2 {
                group.addTask {
                    do {
                        return .success(try await authority.redeem(
                            invitation: invitation,
                            device: .init(id: "ipad-\(index)", name: "iPad \(index)")
                        ))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }

        #expect(results.count(where: { if case .success = $0 { true } else { false } }) == 1)
        #expect(await authority.pairedDevices().count == 1)
    }

    @Test("the accepted iPad can recover a lost confirmation without reopening the invitation")
    func acceptedIPadRecoversLostConfirmation() async throws {
        let authority = PairingAuthority()
        let invitation = await authority.createInvitation(
            host: "mac.local", port: 4_321, fingerprint: "fingerprint"
        )
        let acceptedDevice = PairingDevice(id: "ipad-1", name: "Desk iPad")
        let durableProof = PairingCredential(value: "prepared-before-redemption")

        _ = try await authority.redeem(
            invitation: invitation, device: acceptedDevice, recoveryCredential: durableProof
        )
        let recovered = try await authority.redeem(
            invitation: invitation, device: acceptedDevice, recoveryCredential: durableProof
        )
        let recoveredAgain = try await authority.redeem(
            invitation: invitation, device: acceptedDevice, recoveryCredential: durableProof
        )

        #expect(recovered == durableProof)
        #expect(recoveredAgain == durableProof)
        #expect(await authority.pairedDevices() == [acceptedDevice])
        #expect(await authority.authenticate(deviceID: acceptedDevice.id, credential: recovered))
        await #expect(throws: PairingError.invitationSpent) {
            try await authority.redeem(
                invitation: invitation,
                device: .init(id: "ipad-2", name: "Other iPad"),
                recoveryCredential: .init(value: "different-proof")
            )
        }
    }

    @Test("the accepted iPad can recover after the companion restarts or replaces its invitation")
    func acceptedIPadRecoversAfterRestartAndReplacement() async throws {
        let persistence = RecordingPersistence()
        let authority = PairingAuthority(persistence: persistence)
        let invitation = await authority.createInvitation(
            host: "mac.local", port: 4_321, fingerprint: "fingerprint"
        )
        let acceptedDevice = PairingDevice(id: "ipad-1", name: "Desk iPad")
        let durableProof = PairingCredential(value: "prepared-before-redemption")
        _ = try await authority.redeem(
            invitation: invitation, device: acceptedDevice, recoveryCredential: durableProof
        )
        _ = await authority.createInvitation(
            host: "mac.local", port: 4_321, fingerprint: "fingerprint"
        )

        let restarted = PairingAuthority(state: try #require(persistence.savedState))
        let recovered = try await restarted.redeem(
            invitation: invitation, device: acceptedDevice, recoveryCredential: durableProof
        )

        #expect(recovered == durableProof)
        await #expect(throws: PairingError.invitationReplaced) {
            try await restarted.redeem(
                invitation: invitation,
                device: .init(id: "ipad-2", name: "Other iPad"),
                recoveryCredential: durableProof
            )
        }
    }

    @Test("a failed durable write preserves the old pairing and leaves the invitation usable")
    func persistenceFailureIsAtomic() async throws {
        let persistence = AdjustablePersistence()
        let authority = PairingAuthority(persistence: persistence)
        let first = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        let original = try await authority.redeem(
            invitation: first, device: .init(id: "ipad-1", name: "Desk iPad")
        )
        let replacement = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        persistence.shouldFail = true

        await #expect(throws: PersistenceError.failed) {
            try await authority.redeem(
                invitation: replacement, device: .init(id: "ipad-1", name: "Renamed iPad")
            )
        }
        #expect(await authority.authenticate(deviceID: "ipad-1", credential: original))

        persistence.shouldFail = false
        _ = try await authority.redeem(
            invitation: replacement, device: .init(id: "ipad-1", name: "Renamed iPad")
        )
    }

    @Test("revoking one iPad immediately rejects it while another paired iPad keeps access")
    func revocationIsPerDevice() async throws {
        let authority = PairingAuthority()
        let firstInvitation = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        let first = try await authority.redeem(
            invitation: firstInvitation, device: .init(id: "ipad-1", name: "Desk iPad")
        )
        let secondInvitation = await authority.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        let second = try await authority.redeem(
            invitation: secondInvitation, device: .init(id: "ipad-2", name: "Kitchen iPad")
        )

        try await authority.revoke(deviceID: "ipad-1")

        #expect(!(await authority.authenticate(deviceID: "ipad-1", credential: first)))
        #expect(await authority.authenticate(deviceID: "ipad-2", credential: second))
        #expect(await authority.pairedDevices() == [.init(id: "ipad-2", name: "Kitchen iPad")])
    }
}

private final class AdjustablePairingClock: PairingClock, @unchecked Sendable {
    var elapsed: Duration = .zero
    var wallTime: Date
    init(now: Date) { wallTime = now }
}

private enum PersistenceError: Error { case failed }

private final class AdjustablePersistence: PairingAuthorityPersisting, @unchecked Sendable {
    var shouldFail = false
    func save(_ state: PairingAuthorityState) throws {
        if shouldFail { throw PersistenceError.failed }
    }
}

private final class RecordingPersistence: PairingAuthorityPersisting, @unchecked Sendable {
    private(set) var savedState: PairingAuthorityState?
    func save(_ state: PairingAuthorityState) throws { savedState = state }
}
