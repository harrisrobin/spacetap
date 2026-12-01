import Foundation
import Security
import SpaceTapCore

nonisolated struct MacTLSIdentity: @unchecked Sendable {
    let identity: SecIdentity
    let fingerprint: String
    let macID: String
}

nonisolated struct MacTLSIdentityStore {
    private struct StoredIdentity: Codable {
        let pkcs12: Data
        let password: String
        let macID: String
    }

    private let keychain: KeychainDataStore
    // v1 used an EC PKCS#12 that Security cannot safely import on supported macOS.
    // Keep that record untouched and create a validated RSA identity under a new account.
    private let account = "tls-identity-rsa-v2"

    init(service: String = "org.spacetap.companion.identity", useDataProtectionKeychain: Bool = false) {
        keychain = KeychainDataStore(service: service, useDataProtectionKeychain: useDataProtectionKeychain)
    }

    func loadOrCreate() throws -> MacTLSIdentity {
        let stored: StoredIdentity
        if let data = try keychain.load(account: account) {
            stored = try JSONDecoder().decode(StoredIdentity.self, from: data)
        } else {
            stored = try generate()
            _ = try validatedIdentity(stored)
            try keychain.save(try JSONEncoder().encode(stored), account: account)
        }
        return try validatedIdentity(stored)
    }

    private func generate() throws -> StoredIdentity {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SpaceTapIdentity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = directory.appendingPathComponent("key.pem")
        let certificate = directory.appendingPathComponent("certificate.pem")
        let archive = directory.appendingPathComponent("identity.p12")
        let password = UUID().uuidString + UUID().uuidString
        try runOpenSSL([
            "req", "-x509", "-newkey", "rsa:2048",
            "-nodes", "-days", "3650", "-subj", "/CN=Space Tap Companion",
            "-keyout", key.path, "-out", certificate.path,
        ])
        try runOpenSSL([
            "pkcs12", "-export", "-out", archive.path, "-inkey", key.path,
            "-in", certificate.path, "-passout", "stdin",
        ], standardInput: password)
        return try .init(pkcs12: Data(contentsOf: archive), password: password, macID: UUID().uuidString)
    }

    private func runOpenSSL(_ arguments: [String], standardInput: String? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let inputPipe = Pipe()
        if standardInput != nil { process.standardInput = inputPipe }
        try process.run()
        if let standardInput {
            inputPipe.fileHandleForWriting.write(Data((standardInput + "\n").utf8))
            try? inputPipe.fileHandleForWriting.close()
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PairingTransportError.connectionFailed }
    }

    private func importIdentity(_ stored: StoredIdentity) throws -> SecIdentity {
        var result: CFArray?
        let options: [CFString: Any] = [
            kSecImportExportPassphrase: stored.password,
            kSecImportToMemoryOnly: true,
        ]
        let status = SecPKCS12Import(stored.pkcs12 as CFData, options as CFDictionary, &result)
        guard status == errSecSuccess,
              let items = result as? [[CFString: Any]],
              let identity = items.first?[kSecImportItemIdentity] as! SecIdentity? else {
            throw KeychainError(status: status)
        }
        return identity
    }

    private func validatedIdentity(_ stored: StoredIdentity) throws -> MacTLSIdentity {
        let identity = try importIdentity(stored)
        guard let fingerprint = PairingPublicKeyFingerprint.value(for: identity) else {
            throw PairingTransportError.invalidPeerIdentity
        }
        return .init(identity: identity, fingerprint: fingerprint, macID: stored.macID)
    }
}
