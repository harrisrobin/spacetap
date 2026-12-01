import Foundation
import Testing
@testable import SpaceTapCore

@Suite("Pairing Keychain persistence", .serialized)
struct PairingKeychainTests {
    @Test("the Mac reloads paired devices and accepts the same credential")
    func macPairingSurvivesRelaunch() async throws {
        let service = "org.spacetap.tests.\(UUID().uuidString)"
        let keychain = KeychainDataStore(service: service, useDataProtectionKeychain: false)
        defer { try? keychain.removeAll() }
        let persistence = KeychainPairingAuthorityPersistence(keychain: keychain)
        let first = PairingAuthority(persistence: persistence)
        let invitation = await first.createInvitation(host: "mac.local", port: 4_321, fingerprint: "fingerprint")
        let credential = try await first.redeem(invitation: invitation, device: .init(id: "ipad-1", name: "Desk iPad"))

        let relaunched = PairingAuthority(state: try persistence.load(), persistence: persistence)

        #expect(await relaunched.pairedDevices() == [.init(id: "ipad-1", name: "Desk iPad")])
        #expect(await relaunched.authenticate(deviceID: "ipad-1", credential: credential))
    }

    @Test("the iPad reloads its address pin and credential")
    func iPadPairingSurvivesRelaunch() throws {
        let service = "org.spacetap.tests.\(UUID().uuidString)"
        let keychain = KeychainDataStore(service: service, useDataProtectionKeychain: false)
        defer { try? keychain.removeAll() }
        let store = KeychainSavedPairingStore(keychain: keychain)
        let pairing = SavedPairing(
            macID: "mac-1", macName: "Studio Mac", host: "mac.local", port: 4_321,
            fingerprint: "sha256:abc", deviceID: "ipad-1", credential: .init(value: "credential")
        )

        try store.save(pairing)

        #expect(try KeychainSavedPairingStore(keychain: keychain).load(macID: "mac-1") == pairing)
    }
}
