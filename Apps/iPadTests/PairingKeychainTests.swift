import Foundation
import SpaceTapCore
import Testing

@Test("the iPad reloads its address pin and credential")
func iPadPairingSurvivesRelaunch() throws {
    let service = "org.spacetap.tests.\(UUID().uuidString)"
    let keychain = KeychainDataStore(service: service)
    defer { try? keychain.removeAll() }
    let store = KeychainSavedPairingStore(keychain: keychain)
    let pairing = SavedPairing(
        macID: "mac-1", macName: "Studio Mac", host: "mac.local", port: 4_321,
        fingerprint: "sha256:abc", deviceID: "ipad-1", credential: .init(value: "credential")
    )

    try store.save(pairing)

    #expect(try KeychainSavedPairingStore(keychain: keychain).load(macID: "mac-1") == pairing)
}
