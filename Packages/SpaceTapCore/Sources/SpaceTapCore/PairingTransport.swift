import CryptoKit
import Foundation
import Network
import Security

public enum PairingWireRequest: Codable, Sendable {
    case redeem(
        device: PairingDevice,
        invitationSecret: String,
        recoveryCredential: PairingCredential
    )
    case authenticate(deviceID: String, credential: PairingCredential)
    /// `heldMap` names the live map version the iPad holds, so the Mac can
    /// leave an unchanged map out of its reply; `agents`, from a panel that
    /// shows agents, does the same for the agent list. With `hold`, a Mac that holds requests answers when its reply
    /// would change the panel or the wait ends; without it, at once.
    case health(
        deviceID: String,
        credential: PairingCredential,
        requestID: UInt64,
        heldMap: SnapshotVersion?,
        hold: HealthHold? = nil,
        agents: AgentListAsk? = nil
    )
    /// One app icon by key. It does not count as watching the map.
    case appIcon(deviceID: String, credential: PairingCredential, iconKey: String)
    /// A **tap**. Its reply carries the outcome and the evidence of a health reply.
    case tap(deviceID: String, credential: PairingCredential, tap: TapRequest)
    /// Names a workspace. Its reply carries the evidence of a health reply and the new map.
    case nameWorkspace(deviceID: String, credential: PairingCredential, request: WorkspaceNameRequest)
    /// One agent's **last lines**, held at the Mac until they change or the
    /// wait ends. It does not count as watching.
    case lastLines(deviceID: String, credential: PairingCredential, request: LastLinesRequest)
    /// Allow or deny one **ask**. Its reply carries the evidence of a health reply.
    case answerAsk(deviceID: String, credential: PairingCredential, request: AskAnswerRequest)
    /// A **move**. Its reply carries the outcome, an Undo token after “Moved”,
    /// and the evidence of a health reply. Sent only to a Mac whose map says
    /// it can move windows.
    case move(deviceID: String, credential: PairingCredential, move: MoveRequest)
}

/// Bounds on one framed message. iPad requests stay small. Mac replies may
/// carry a whole live map, so they get a larger, still bounded, limit.
public enum PairingWireLimits {
    public static let request = 16_384
    public static let reply = 524_288
}

extension PairingWireRequest {
    /// How long the Mac may hold this request: zero for any but a held health request.
    public var holdWait: Duration {
        if case let .health(_, _, _, _, hold?, _) = self { hold.wait } else { .zero }
    }

    /// The same request, answered at once. A request sent on to another
    /// endpoint after a held one was lost goes without its hold.
    public var withoutHold: Self {
        guard case let .health(deviceID, credential, requestID, heldMap, _?, agents) = self else { return self }
        return .health(deviceID: deviceID, credential: credential, requestID: requestID, heldMap: heldMap, agents: agents)
    }
}

public enum PairingWireResponse: Codable, Sendable {
    case paired(macID: String, macName: String, credential: PairingCredential)
    case authenticated(macID: String, macName: String)
    case health(macID: String, macName: String, reply: RemoteHealthReply)
    /// A PNG of `AppIconSize.pixels` square.
    case appIcon(macID: String, iconKey: String, png: Data)
    case tap(macID: String, macName: String, outcome: TapOutcome, reply: RemoteHealthReply)
    /// `named` is false when the Mac could not name it: locked, or the workspace is gone.
    case workspaceNamed(macID: String, macName: String, named: Bool, reply: RemoteHealthReply)
    case lastLines(macID: String, reply: LastLinesReply)
    case askAnswered(macID: String, macName: String, outcome: AskAnswerOutcome, reply: RemoteHealthReply)
    case rejected(PairingWireRejection)
    /// `undo` is set only for “Moved”: the token an Undo sends within `MoveUndo.duration`.
    case moved(macID: String, macName: String, outcome: MoveOutcome, undo: UUID?, reply: RemoteHealthReply)
}

public enum PairingWireRejection: String, Codable, Sendable {
    case invalidRequest
    case invitationExpired
    case invitationReplaced
    case invitationSpent
    case credentialRejected
    /// The key names no app in the Mac's current map.
    case iconUnavailable
}

public enum PairingTransportError: Error, Equatable, Sendable {
    case invalidPeerIdentity
    case invalidMessage
    case messageTooLarge
    case connectionFailed
    case timedOut
    case localNetworkDenied
    case rejected(PairingWireRejection)
}

public enum PairingPublicKeyFingerprint {
    public static func value(for trust: SecTrust) -> String? {
        guard let key = SecTrustCopyKey(trust),
              let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        return "seckey-v1-sha256:" + Data(SHA256.hash(data: data)).base64EncodedString()
    }

    public static func value(for identity: SecIdentity) -> String? {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate,
              let key = SecCertificateCopyKey(certificate),
              let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        return "seckey-v1-sha256:" + Data(SHA256.hash(data: data)).base64EncodedString()
    }
}

public final class PairingTLSListener: @unchecked Sendable {
    public typealias Handler = @Sendable (PairingWireRequest) async -> PairingWireResponse
    private let listener: NWListener
    private let queue = DispatchQueue(label: "org.spacetap.pairing-listener")
    private let handler: Handler
    private let activeConnections = ActivePairingConnections()

    public init(
        identity: SecIdentity,
        port: UInt16 = 0,
        advertisedServiceName: String? = nil,
        handler: @escaping Handler
    ) throws {
        let tls = NWProtocolTLS.Options()
        guard let protocolIdentity = sec_identity_create(identity) else { throw PairingTransportError.connectionFailed }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, protocolIdentity)
        guard let requestedPort = NWEndpoint.Port(rawValue: port) else { throw PairingTransportError.connectionFailed }
        listener = try NWListener(using: NWParameters(tls: tls, tcp: .init()), on: requestedPort)
        if let advertisedServiceName {
            listener.service = .init(name: advertisedServiceName, type: PairingBonjour.serviceType)
        }
        self.handler = handler
    }

    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ContinuationGate<UInt16>(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = self.listener.port { gate.resume(returning: port.rawValue) }
                    else { gate.resume(throwing: PairingTransportError.connectionFailed) }
                case .failed:
                    gate.resume(throwing: PairingTransportError.connectionFailed)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [handler] connection in
                connection.start(queue: self.queue)
                Task {
                    var deviceID: String?
                    do {
                        let request: PairingWireRequest = try await Self.receiveMessage(
                            from: connection, limit: PairingWireLimits.request
                        )
                        deviceID = request.authenticatedDeviceID
                        if let deviceID { self.activeConnections.insert(connection, for: deviceID) }
                        defer {
                            if let deviceID { self.activeConnections.remove(connection, for: deviceID) }
                        }
                        let response = await handler(request)
                        try await Self.sendMessage(response, over: connection, limit: PairingWireLimits.reply)
                    } catch {
                        try? await Self.sendMessage(
                            PairingWireResponse.rejected(.invalidRequest), over: connection, limit: PairingWireLimits.reply
                        )
                    }
                    connection.cancel()
                }
            }
            listener.start(queue: queue)
        }
    }

    public func cancel() { listener.cancel() }

    public func cancelConnections(for deviceID: String) {
        activeConnections.cancel(for: deviceID)
    }

    fileprivate static func sendMessage<T: Encodable>(
        _ value: T,
        over connection: NWConnection,
        limit: Int
    ) async throws {
        let payload = try JSONEncoder().encode(value)
        guard payload.count <= limit else { throw PairingTransportError.messageTooLarge }
        var length = UInt32(payload.count).bigEndian
        let framed = withUnsafeBytes(of: &length) { Data($0) } + payload
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: framed, completion: .contentProcessed { error in
                if error == nil { continuation.resume() }
                else { continuation.resume(throwing: PairingTransportError.connectionFailed) }
            })
        }
    }

    fileprivate static func receiveMessage<T: Decodable>(
        from connection: NWConnection,
        limit: Int
    ) async throws -> T {
        let header = try await receiveExactly(4, from: connection)
        let length = header.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        guard length <= limit else { throw PairingTransportError.messageTooLarge }
        let payload = try await receiveExactly(Int(length), from: connection)
        do { return try JSONDecoder().decode(T.self, from: payload) }
        catch { throw PairingTransportError.invalidMessage }
    }

    private static func receiveExactly(_ count: Int, from connection: NWConnection) async throws -> Data {
        var result = Data()
        while result.count < count {
            let remaining = count - result.count
            let chunk = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, complete, error in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else if complete || error != nil { continuation.resume(throwing: PairingTransportError.connectionFailed) }
                    else { continuation.resume(throwing: PairingTransportError.connectionFailed) }
                }
            }
            result.append(chunk)
        }
        return result
    }
}

private extension PairingWireRequest {
    var authenticatedDeviceID: String? {
        switch self {
        case .redeem: nil
        case let .authenticate(deviceID, _), let .health(deviceID, _, _, _, _, _), let .appIcon(deviceID, _, _),
             let .tap(deviceID, _, _), let .nameWorkspace(deviceID, _, _), let .lastLines(deviceID, _, _),
             let .answerAsk(deviceID, _, _), let .move(deviceID, _, _): deviceID
        }
    }
}

private final class ActivePairingConnections: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [String: [ObjectIdentifier: NWConnection]] = [:]

    func insert(_ connection: NWConnection, for deviceID: String) {
        lock.withLock { connections[deviceID, default: [:]][ObjectIdentifier(connection)] = connection }
    }

    func remove(_ connection: NWConnection, for deviceID: String) {
        lock.withLock {
            connections[deviceID]?[ObjectIdentifier(connection)] = nil
            if connections[deviceID]?.isEmpty == true { connections[deviceID] = nil }
        }
    }

    func cancel(for deviceID: String) {
        let removed = lock.withLock {
            connections.removeValue(forKey: deviceID).map { Array($0.values) } ?? []
        }
        removed.forEach { $0.cancel() }
    }
}

public final class PairingTLSClient: PairingRequestSending, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.spacetap.pairing-client")
    public init() {}

    public func request(
        _ request: PairingWireRequest,
        host: String,
        port: UInt16,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        try await self.request(
            request,
            endpoint: .hostPort(host: host, port: port),
            pinnedFingerprint: pinnedFingerprint
        )
    }

    public func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        try await exchange(request, endpoint: endpoint, pinnedFingerprint: pinnedFingerprint, now: { .zero }).response
    }

    public func exchange(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String,
        now: @Sendable () -> Duration
    ) async throws -> PairingExchange {
        guard pinnedFingerprint.utf8.count <= 128 else { throw PairingTransportError.invalidMessage }
        let nwEndpoint: NWEndpoint
        switch endpoint {
        case let .hostPort(host, port):
            guard !host.isEmpty, host.utf8.count <= 253,
                  let nwPort = NWEndpoint.Port(rawValue: port) else { throw PairingTransportError.invalidMessage }
            nwEndpoint = .hostPort(host: .init(host), port: nwPort)
        case let .bonjour(name, type, domain):
            guard !name.isEmpty, name.utf8.count <= 256,
                  type == PairingBonjour.serviceType,
                  domain == "local." else { throw PairingTransportError.invalidMessage }
            nwEndpoint = .service(name: name, type: type, domain: domain, interface: nil)
        }
        let tls = NWProtocolTLS.Options()
        let identityVerification = PairingTLSIdentityVerification()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            complete(identityVerification.verify(trust: secTrust, pinnedFingerprint: pinnedFingerprint))
        }, queue)
        let connection = NWConnection(to: nwEndpoint, using: NWParameters(tls: tls, tcp: .init()))
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try await waitUntilReady(connection, identityVerification: identityVerification)
            try await PairingTLSListener.sendMessage(request, over: connection, limit: PairingWireLimits.request)
            let sentAt = now()
            let response: PairingWireResponse = try await PairingTLSListener.receiveMessage(
                from: connection, limit: PairingWireLimits.reply
            )
            return PairingExchange(response: response, sentAt: sentAt)
        } onCancel: {
            connection.cancel()
        }
    }

    private func waitUntilReady(
        _ connection: NWConnection,
        identityVerification: PairingTLSIdentityVerification
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ContinuationGate<Void>(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: gate.resume(returning: ())
                    case let .waiting(error), let .failed(error):
                        if Self.isLocalNetworkDenied(error, path: connection.currentPath) {
                            gate.resume(throwing: PairingTransportError.localNetworkDenied)
                        } else {
                            gate.resume(throwing: Self.readinessError(
                                for: error,
                                peerIdentityMismatch: identityVerification.peerIdentityMismatch
                            ))
                        }
                    case .cancelled:
                        gate.resume(throwing: PairingTransportError.connectionFailed)
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    static func readinessError(
        for error: NWError,
        peerIdentityMismatch: Bool
    ) -> PairingTransportError {
        if case .tls = error, peerIdentityMismatch { return .invalidPeerIdentity }
        return .connectionFailed
    }

    private static func isLocalNetworkDenied(_ error: NWError, path: NWPath?) -> Bool {
        if path?.status == .unsatisfied, path?.unsatisfiedReason == .localNetworkDenied { return true }
        return switch error {
        case let .posix(code): code == .EACCES || code == .EPERM
        case let .dns(code): code == -65_570
        default: false
        }
    }
}

private final class PairingTLSIdentityVerification: @unchecked Sendable {
    private let lock = NSLock()
    private var mismatch = false

    var peerIdentityMismatch: Bool { lock.withLock { mismatch } }

    func verify(trust: SecTrust, pinnedFingerprint: String) -> Bool {
        guard let fingerprint = PairingPublicKeyFingerprint.value(for: trust) else { return false }
        let matches = fingerprint == pinnedFingerprint
        if !matches { lock.withLock { mismatch = true } }
        return matches
    }
}

private final class ContinuationGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func resume(returning value: Value) {
        lock.withLock { continuation.take()?.resume(returning: value) }
    }
    func resume(throwing error: Error) {
        lock.withLock { continuation.take()?.resume(throwing: error) }
    }
}

private extension Optional {
    mutating func take() -> Wrapped? { defer { self = nil }; return self }
}
