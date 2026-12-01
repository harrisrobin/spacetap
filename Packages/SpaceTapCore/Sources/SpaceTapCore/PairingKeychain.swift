import Foundation
import Security

public struct KeychainDataStore: Sendable {
    public let service: String
    private let useDataProtectionKeychain: Bool
    public init(service: String, useDataProtectionKeychain: Bool = true) {
        self.service = service
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    public func save(_ data: Data, account: String) throws {
        let query = baseQuery(account: account)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable: false,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0] = $1 }
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    public func load(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    public func removeAll() throws {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        if useDataProtectionKeychain { query[kSecUseDataProtectionKeychain] = true }
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    public func remove(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func baseQuery(account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false,
        ]
        if useDataProtectionKeychain { query[kSecUseDataProtectionKeychain] = true }
        return query
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
}

public struct KeychainPairingAuthorityPersistence: PairingAuthorityPersisting {
    private let keychain: KeychainDataStore
    private let account = "paired-devices"
    public init(keychain: KeychainDataStore) { self.keychain = keychain }

    public func save(_ state: PairingAuthorityState) throws {
        try keychain.save(try JSONEncoder().encode(state), account: account)
    }

    public func load() throws -> PairingAuthorityState {
        guard let data = try keychain.load(account: account) else { return .init() }
        return try JSONDecoder().decode(PairingAuthorityState.self, from: data)
    }
}

public struct SavedPairing: Codable, Equatable, Sendable {
    public let macID: String
    public let macName: String
    public let host: String
    public let port: UInt16
    public let fingerprint: String
    public let deviceID: String
    public let credential: PairingCredential

    public init(
        macID: String, macName: String, host: String, port: UInt16,
        fingerprint: String, deviceID: String, credential: PairingCredential
    ) {
        self.macID = macID
        self.macName = macName
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
        self.deviceID = deviceID
        self.credential = credential
    }
}

public struct KeychainSavedPairingStore: Sendable {
    private let keychain: KeychainDataStore
    public init(keychain: KeychainDataStore) { self.keychain = keychain }

    public func save(_ pairing: SavedPairing) throws {
        try keychain.save(try JSONEncoder().encode(pairing), account: "current-pairing")
    }

    public func load(macID: String) throws -> SavedPairing? {
        guard let pairing = try loadLast(), pairing.macID == macID else { return nil }
        return pairing
    }

    public func loadLast() throws -> SavedPairing? {
        guard let data = try keychain.load(account: "current-pairing") else { return nil }
        return try JSONDecoder().decode(SavedPairing.self, from: data)
    }

    public func remove() throws {
        try keychain.remove(account: "current-pairing")
    }
}

public struct KeychainPairingRecoveryPersistence: PairingRecoveryPersisting {
    private let keychain: KeychainDataStore
    private let pendingAccount = "pending-redemption"
    private let pairingAccount = "current-pairing"

    public init(keychain: KeychainDataStore) { self.keychain = keychain }

    public func savePending(_ value: PendingPairingRedemption) throws {
        try keychain.save(try JSONEncoder().encode(value), account: pendingAccount)
    }

    public func loadPending() throws -> PendingPairingRedemption? {
        guard let data = try keychain.load(account: pendingAccount) else { return nil }
        return try JSONDecoder().decode(PendingPairingRedemption.self, from: data)
    }

    public func removePending() throws {
        try keychain.remove(account: pendingAccount)
    }

    public func savePairing(_ value: SavedPairing) throws {
        try keychain.save(try JSONEncoder().encode(value), account: pairingAccount)
    }

    public func removePairing() throws {
        try keychain.remove(account: pairingAccount)
    }
}

public struct KeychainDeviceIdentityStore: Sendable {
    private let keychain: KeychainDataStore
    public init(keychain: KeychainDataStore) { self.keychain = keychain }

    public func loadOrCreate() throws -> String {
        if let data = try keychain.load(account: "device-id"),
           let id = String(data: data, encoding: .utf8) { return id }
        let id = UUID().uuidString
        try keychain.save(Data(id.utf8), account: "device-id")
        return id
    }
}
