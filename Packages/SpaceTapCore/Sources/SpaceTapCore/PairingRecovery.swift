import Foundation
import Security

public struct PendingPairingRedemption: Codable, Equatable, Sendable {
    public let invitation: PairingInvitation
    public let device: PairingDevice
    public let recoveryCredential: PairingCredential

    public init(
        invitation: PairingInvitation,
        device: PairingDevice,
        recoveryCredential: PairingCredential
    ) {
        self.invitation = invitation
        self.device = device
        self.recoveryCredential = recoveryCredential
    }
}

public protocol PairingRecoveryPersisting: Sendable {
    func savePending(_ value: PendingPairingRedemption) throws
    func loadPending() throws -> PendingPairingRedemption?
    func removePending() throws
    func savePairing(_ value: SavedPairing) throws
    func removePairing() throws
}

public enum SavedPairingConnectionResult: Equatable, Sendable {
    case connected
    case retry
    case pairAgain
    case identityChanged
}

public actor SavedPairingConnectionCoordinator {
    private let connection: PairingConnectionFlow
    private let persistence: any PairingRecoveryPersisting

    public init(connection: PairingConnectionFlow, persistence: any PairingRecoveryPersisting) {
        self.connection = connection
        self.persistence = persistence
    }

    public func connect(_ pairing: SavedPairing) async throws -> SavedPairingConnectionResult {
        do {
            let response = try await connection.request(
                .authenticate(deviceID: pairing.deviceID, credential: pairing.credential),
                fallback: .hostPort(host: pairing.host, port: pairing.port),
                pinnedFingerprint: pairing.fingerprint
            )
            switch response {
            case .authenticated:
                return .connected
            case .rejected(.credentialRejected):
                try clearRevokedPairing()
                return .pairAgain
            case .rejected, .paired, .health, .appIcon, .tap, .workspaceNamed, .lastLines, .askAnswered:
                return .retry
            case .moved:
                return .retry
            }
        } catch PairingTransportError.invalidPeerIdentity {
            return .identityChanged
        } catch PairingTransportError.rejected(.credentialRejected) {
            try clearRevokedPairing()
            return .pairAgain
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .retry
        }
    }

    private func clearRevokedPairing() throws {
        try persistence.removePending()
        try persistence.removePairing()
    }
}

public enum PairingRedemptionResult: Equatable, Sendable {
    case paired(SavedPairing)
    case uncertain
    case localNetworkDenied
    case rejected(PairingWireRejection)
    case identityChanged
    case invalidResponse
    case noPendingAttempt
}

public actor PairingRedemptionCoordinator {
    private let connection: PairingConnectionFlow
    private let persistence: any PairingRecoveryPersisting

    public init(
        connection: PairingConnectionFlow,
        persistence: any PairingRecoveryPersisting
    ) {
        self.connection = connection
        self.persistence = persistence
    }

    public func begin(
        invitation: PairingInvitation,
        device: PairingDevice
    ) async throws -> PairingRedemptionResult {
        let pending = PendingPairingRedemption(
            invitation: invitation,
            device: device,
            recoveryCredential: .init(value: try Self.randomSecret())
        )
        try persistence.savePending(pending)
        return try await redeem(pending)
    }

    public func resume() async throws -> PairingRedemptionResult {
        guard let pending = try persistence.loadPending() else { return .noPendingAttempt }
        return try await redeem(pending)
    }

    private func redeem(_ pending: PendingPairingRedemption) async throws -> PairingRedemptionResult {
        let invitation = pending.invitation
        let response: PairingWireResponse
        do {
            response = try await connection.request(
                .redeem(
                    device: pending.device,
                    invitationSecret: invitation.secret,
                    recoveryCredential: pending.recoveryCredential
                ),
                fallback: .hostPort(host: invitation.host, port: invitation.port),
                pinnedFingerprint: invitation.fingerprint
            )
        } catch PairingTransportError.connectionFailed, PairingTransportError.timedOut {
            return .uncertain
        } catch PairingTransportError.localNetworkDenied {
            return .localNetworkDenied
        } catch is CancellationError {
            return .uncertain
        } catch PairingTransportError.invalidPeerIdentity {
            try persistence.removePending()
            return .identityChanged
        } catch let PairingTransportError.rejected(reason) {
            try persistence.removePending()
            return .rejected(reason)
        } catch {
            try persistence.removePending()
            return .invalidResponse
        }

        switch response {
        case let .paired(macID, macName, credential):
            guard credential == pending.recoveryCredential else {
                try persistence.removePending()
                return .invalidResponse
            }
            let pairing = SavedPairing(
                macID: macID,
                macName: macName,
                host: invitation.host,
                port: invitation.port,
                fingerprint: invitation.fingerprint,
                deviceID: pending.device.id,
                credential: credential
            )
            try persistence.savePairing(pairing)
            try persistence.removePending()
            return .paired(pairing)
        case let .rejected(reason):
            try persistence.removePending()
            return .rejected(reason)
        case .moved:
            try persistence.removePending()
            return .invalidResponse
        case .authenticated, .health, .appIcon, .tap, .workspaceNamed, .lastLines, .askAnswered:
            try persistence.removePending()
            return .invalidResponse
        }
    }

    private static func randomSecret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw PairingTransportError.connectionFailed
        }
        return Data(bytes).base64EncodedString()
    }
}
