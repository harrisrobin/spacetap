import CryptoKit
import Foundation

public enum PairingInvitationInput: Sendable, Equatable {
    case scanned(String)
    case pasted(String)

    public func decode() throws -> PairingInvitation {
        switch self {
        case let .scanned(encoded), let .pasted(encoded):
            try PairingInvitation.decode(encoded)
        }
    }
}

public struct PairingInvitation: Codable, Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public let fingerprint: String
    public let secret: String
    public let createdAt: Date
    let generation: UUID

    public func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ encoded: String) throws -> Self {
        guard encoded.utf8.count <= 4_096 else { throw PairingError.invalidInvitation }
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
        guard let data = Data(base64Encoded: base64) else { throw PairingError.invalidInvitation }
        do {
            let invitation = try JSONDecoder().decode(Self.self, from: data)
            guard !invitation.host.isEmpty, invitation.host.utf8.count <= 253,
                  invitation.port != 0,
                  !invitation.fingerprint.isEmpty, invitation.fingerprint.utf8.count <= 128,
                  !invitation.secret.isEmpty, invitation.secret.utf8.count <= 128 else {
                throw PairingError.invalidInvitation
            }
            return invitation
        }
        catch { throw PairingError.invalidInvitation }
    }
}

public struct PairingDevice: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct PairingCredential: Codable, Equatable, Sendable {
    public let value: String
    public init(value: String) { self.value = value }
}

public enum PairingError: Error, Equatable, Sendable {
    case invalidInvitation
    case invitationExpired
    case invitationReplaced
    case invitationSpent
}

public protocol PairingClock: Sendable {
    var elapsed: Duration { get }
    var wallTime: Date { get }
}

public struct ContinuousPairingClock: PairingClock {
    private let origin = ContinuousClock.now
    public init() {}
    public var elapsed: Duration { origin.duration(to: .now) }
    public var wallTime: Date { Date() }
}

public struct PairingAuthorityState: Codable, Sendable {
    public struct PairedRecord: Codable, Sendable {
        public let device: PairingDevice
        let credentialDigest: Data
    }
    public var paired: [String: PairedRecord]
    public init(paired: [String: PairedRecord] = [:]) { self.paired = paired }
}

public protocol PairingAuthorityPersisting: Sendable {
    func save(_ state: PairingAuthorityState) throws
}

public struct NoopPairingAuthorityPersistence: PairingAuthorityPersisting {
    public init() {}
    public func save(_ state: PairingAuthorityState) throws {}
}

public actor PairingAuthority {
    private struct ActiveInvitation {
        let invitation: PairingInvitation
        let expiresAt: Duration
        var spent: Bool
    }

    private let clock: any PairingClock
    private let persistence: any PairingAuthorityPersisting
    private var state: PairingAuthorityState
    private var activeInvitation: ActiveInvitation?

    public init(
        clock: any PairingClock = ContinuousPairingClock(),
        state: PairingAuthorityState = .init(),
        persistence: any PairingAuthorityPersisting = NoopPairingAuthorityPersistence()
    ) {
        self.clock = clock
        self.state = state
        self.persistence = persistence
    }

    public func createInvitation(host: String, port: UInt16, fingerprint: String) -> PairingInvitation {
        let invitation = PairingInvitation(
            host: host,
            port: port,
            fingerprint: fingerprint,
            secret: Self.randomSecret(),
            createdAt: clock.wallTime,
            generation: UUID()
        )
        activeInvitation = .init(invitation: invitation, expiresAt: clock.elapsed + .seconds(300), spent: false)
        return invitation
    }

    public func redeem(invitation: PairingInvitation, device: PairingDevice) throws -> PairingCredential {
        try redeem(
            invitation: invitation,
            device: device,
            recoveryCredential: .init(value: Self.randomSecret())
        )
    }

    public func redeem(
        invitation: PairingInvitation,
        device: PairingDevice,
        recoveryCredential: PairingCredential
    ) throws -> PairingCredential {
        if let accepted = state.paired[device.id],
           accepted.device == device,
           accepted.credentialDigest == Self.digest(recoveryCredential.value) {
            return recoveryCredential
        }
        guard var activeInvitation else { throw PairingError.invitationReplaced }
        guard activeInvitation.invitation.generation == invitation.generation,
              activeInvitation.invitation.secret == invitation.secret else {
            throw PairingError.invitationReplaced
        }
        if activeInvitation.spent {
            guard let accepted = state.paired[device.id],
                  accepted.device == device,
                  accepted.credentialDigest == Self.digest(recoveryCredential.value) else {
                throw PairingError.invitationSpent
            }
            return recoveryCredential
        }
        guard clock.elapsed < activeInvitation.expiresAt else { throw PairingError.invitationExpired }

        var prospectiveState = state
        prospectiveState.paired[device.id] = .init(
            device: device,
            credentialDigest: Self.digest(recoveryCredential.value)
        )
        try persistence.save(prospectiveState)
        state = prospectiveState
        activeInvitation.spent = true
        self.activeInvitation = activeInvitation
        return recoveryCredential
    }

    public func redeem(invitationSecret: String, device: PairingDevice) throws -> PairingCredential {
        try redeem(
            invitationSecret: invitationSecret,
            device: device,
            recoveryCredential: .init(value: Self.randomSecret())
        )
    }

    public func redeem(
        invitationSecret: String,
        device: PairingDevice,
        recoveryCredential: PairingCredential
    ) throws -> PairingCredential {
        guard let invitation = activeInvitation?.invitation,
              invitation.secret == invitationSecret else { throw PairingError.invitationReplaced }
        return try redeem(
            invitation: invitation,
            device: device,
            recoveryCredential: recoveryCredential
        )
    }

    public func authenticate(deviceID: String, credential: PairingCredential) -> Bool {
        guard let record = state.paired[deviceID] else { return false }
        return record.credentialDigest == Self.digest(credential.value)
    }

    public func pairedDevices() -> [PairingDevice] {
        state.paired.values.map(\.device).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func revoke(deviceID: String) throws {
        guard state.paired[deviceID] != nil else { return }
        var prospectiveState = state
        prospectiveState.paired.removeValue(forKey: deviceID)
        try persistence.save(prospectiveState)
        state = prospectiveState
    }

    private static func randomSecret() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
    }

    private static func digest(_ value: String) -> Data {
        Data(SHA256.hash(data: Data(value.utf8)))
    }
}
