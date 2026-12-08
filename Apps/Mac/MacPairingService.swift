import Foundation
import SpaceTapCore
import Darwin
import SystemConfiguration

actor MacPairingService {
    /// Request ID, device, the map version the iPad holds, its hold, and what it holds of the agent list.
    typealias HealthProvider = @MainActor @Sendable (UInt64, String, SnapshotVersion?, HealthHold?, AgentListAsk?) async -> RemoteHealthReply
    typealias IconProvider = @MainActor @Sendable (String) async -> Data?
    typealias TapProvider = @MainActor @Sendable (TapRequest, String) async -> (TapOutcome, RemoteHealthReply)
    typealias NameProvider = @MainActor @Sendable (WorkspaceNameRequest, String) async -> (Bool, RemoteHealthReply)
    typealias LinesProvider = @MainActor @Sendable (LastLinesRequest, String) async -> LastLinesReply
    static let noLines: LinesProvider = { request, _ in LastLinesReply(state: .off, agentID: request.agentID) }
    typealias AnswerProvider = @MainActor @Sendable (AskAnswerRequest, String) async -> (AskAnswerOutcome, RemoteHealthReply)
    static let noAnswers: AnswerProvider = { request, _ in
        (.alreadyAnswered, .init(requestID: request.requestID, sessionID: UUID(), workspace: .checking, mode: .unknown))
    }
    typealias MoveProvider = @MainActor @Sendable (MoveRequest, String) async -> (MoveOutcome, UUID?, RemoteHealthReply)
    /// Answers a move when the companion was built without one: nothing reaches Spaceman.
    static let noMoves: MoveProvider = { move, _ in
        (.notReady, nil, .init(requestID: move.requestID, sessionID: UUID(), workspace: .checking, mode: .unknown))
    }
    struct Started: Sendable {
        let invitation: PairingInvitation
        let pairedDevices: [PairingDevice]
    }

    private let identity: MacTLSIdentity
    private let authority: PairingAuthority
    /// Both name this Mac in every reply, so the companion can tell ahead of
    /// time whether a reply fits.
    let macID: String
    let macName: String
    private var listener: PairingTLSListener?
    private var starting: Task<UInt16, Error>?
    private var port: UInt16?
    private let stablePort: UInt16 = 58_431
    private let healthProvider: HealthProvider
    private let iconProvider: IconProvider
    private let tapProvider: TapProvider
    private let nameProvider: NameProvider
    private let linesProvider: LinesProvider
    private let answerProvider: AnswerProvider
    private let moveProvider: MoveProvider
    private let accessRevoked: @MainActor @Sendable (String) -> Void

    init(
        healthProvider: @escaping HealthProvider,
        iconProvider: @escaping IconProvider,
        tapProvider: @escaping TapProvider,
        nameProvider: @escaping NameProvider,
        linesProvider: @escaping LinesProvider = MacPairingService.noLines,
        answerProvider: @escaping AnswerProvider = MacPairingService.noAnswers,
        accessRevoked: @escaping @MainActor @Sendable (String) -> Void,
        moveProvider: @escaping MoveProvider = MacPairingService.noMoves
    ) throws {
        identity = try MacTLSIdentityStore().loadOrCreate()
        let persistence = KeychainPairingAuthorityPersistence(
            keychain: .init(service: "org.spacetap.companion.pairings", useDataProtectionKeychain: false)
        )
        authority = PairingAuthority(state: try persistence.load(), persistence: persistence)
        macName = Host.current().localizedName ?? "Mac"
        macID = identity.macID
        self.healthProvider = healthProvider
        self.iconProvider = iconProvider
        self.tapProvider = tapProvider
        self.nameProvider = nameProvider
        self.linesProvider = linesProvider
        self.answerProvider = answerProvider
        self.moveProvider = moveProvider
        self.accessRevoked = accessRevoked
    }

    func createInvitation() async throws -> Started {
        let port = try await ensureListening()
        guard let host = Self.localIPv4Address() else { throw PairingTransportError.connectionFailed }
        let invitation = await authority.createInvitation(host: host, port: port, fingerprint: identity.fingerprint)
        return .init(invitation: invitation, pairedDevices: await authority.pairedDevices())
    }

    func pairedDevices() async -> [PairingDevice] { await authority.pairedDevices() }

    func revoke(deviceID: String) async throws {
        try await authority.revoke(deviceID: deviceID)
        listener?.cancelConnections(for: deviceID)
        await accessRevoked(deviceID)
    }

    func start() async throws { _ = try await ensureListening() }

    private func ensureListening() async throws -> UInt16 {
        if let port { return port }
        if let starting { return try await starting.value }
        let starting = Task { try await self.startListener() }
        self.starting = starting
        defer { self.starting = nil }
        return try await starting.value
    }

    private func startListener() async throws -> UInt16 {
        let authority = authority
        let identity = identity
        let macName = macName
        let healthProvider = healthProvider
        let iconProvider = iconProvider
        let tapProvider = tapProvider
        let nameProvider = nameProvider
        let linesProvider = linesProvider
        let answerProvider = answerProvider
        let moveProvider = moveProvider
        let listener = try PairingTLSListener(
            identity: identity.identity,
            port: stablePort,
            advertisedServiceName: macName
        ) { request in
            await Self.respond(
                to: request, authority: authority, macID: identity.macID, macName: macName,
                health: healthProvider, icon: iconProvider, tap: tapProvider, name: nameProvider, lines: linesProvider,
                answer: answerProvider, move: moveProvider
            )
        }
        let startedPort = try await listener.start()
        self.listener = listener
        port = startedPort
        return startedPort
    }

    /// Answers one request from an iPad. Every request but a redemption needs
    /// a paired device's credential, checked again before the answer goes out.
    static func respond(
        to request: PairingWireRequest,
        authority: PairingAuthority,
        macID: String,
        macName: String,
        health healthProvider: HealthProvider,
        icon iconProvider: IconProvider,
        tap tapProvider: TapProvider,
        name nameProvider: NameProvider = { request, _ in
            (false, .init(requestID: request.requestID, sessionID: UUID(), workspace: .checking, mode: .unknown))
        },
        lines linesProvider: LinesProvider = MacPairingService.noLines,
        answer answerProvider: AnswerProvider = MacPairingService.noAnswers,
        move moveProvider: MoveProvider = MacPairingService.noMoves
    ) async -> PairingWireResponse {
        switch request {
        case let .redeem(device, invitationSecret, recoveryCredential):
            guard Self.valid(device: device, secret: invitationSecret) else { return .rejected(.invalidRequest) }
            do {
                let credential = try await authority.redeem(
                    invitationSecret: invitationSecret,
                    device: device,
                    recoveryCredential: recoveryCredential
                )
                return .paired(macID: macID, macName: macName, credential: credential)
            } catch let error as PairingError {
                return .rejected(Self.rejection(for: error))
            } catch {
                return .rejected(.invalidRequest)
            }
        case let .authenticate(deviceID, credential):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128 else {
                return .rejected(.invalidRequest)
            }
            return await authority.authenticate(deviceID: deviceID, credential: credential)
                ? .authenticated(macID: macID, macName: macName)
                : .rejected(.credentialRejected)
        case let .health(deviceID, credential, requestID, heldMap, hold, agents):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128 else {
                return .rejected(.invalidRequest)
            }
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let reply = await healthProvider(requestID, deviceID, heldMap, hold, agents)
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return Self.bounded(.health(macID: macID, macName: macName, reply: reply))
        case let .appIcon(deviceID, credential, iconKey):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128,
                  !iconKey.isEmpty, iconKey.utf8.count <= 128 else {
                return .rejected(.invalidRequest)
            }
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            guard let png = await iconProvider(iconKey) else { return .rejected(.iconUnavailable) }
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return .appIcon(macID: macID, iconKey: iconKey, png: png)
        case let .tap(deviceID, credential, tap):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128, tap.isWellFormed else {
                return .rejected(.invalidRequest)
            }
            // A revoked iPad's taps reach nothing.
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let (outcome, reply) = await tapProvider(tap, deviceID)
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return Self.bounded(.tap(macID: macID, macName: macName, outcome: outcome, reply: reply))
        case let .nameWorkspace(deviceID, credential, request):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128, request.isWellFormed else {
                return .rejected(.invalidRequest)
            }
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let (named, reply) = await nameProvider(request, deviceID)
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return Self.bounded(.workspaceNamed(macID: macID, macName: macName, named: named, reply: reply))
        case let .lastLines(deviceID, credential, request):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128, request.isWellFormed else {
                return .rejected(.invalidRequest)
            }
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let reply = await linesProvider(request, deviceID)
            // A device revoked while the request was held is sent no lines.
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return .lastLines(macID: macID, reply: reply)
        case let .answerAsk(deviceID, credential, request):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128, request.isWellFormed else {
                return .rejected(.invalidRequest)
            }
            // A revoked iPad's answers reach no hook.
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let (outcome, reply) = await answerProvider(request, deviceID)
            return Self.bounded(.askAnswered(macID: macID, macName: macName, outcome: outcome, reply: reply))
        case let .move(deviceID, credential, move):
            guard deviceID.utf8.count <= 128, credential.value.utf8.count <= 128, move.isWellFormed else {
                return .rejected(.invalidRequest)
            }
            // A revoked iPad's moves reach nothing.
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            let (outcome, undo, reply) = await moveProvider(move, deviceID)
            guard await authority.authenticate(deviceID: deviceID, credential: credential) else {
                return .rejected(.credentialRejected)
            }
            return Self.bounded(.moved(macID: macID, macName: macName, outcome: outcome, undo: undo, reply: reply))
        }
    }

    private static func localIPv4Address() -> String? {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let preferred = interfaces.compactMap { interface -> (name: String, wifi: Bool)? in
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(interface) else { return nil }
            let wifi = CFEqual(type, kSCNetworkInterfaceTypeIEEE80211)
            guard wifi || CFEqual(type, kSCNetworkInterfaceTypeEthernet) else { return nil }
            return (name, wifi)
        }
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0 else { return nil }
        defer { freeifaddrs(addresses) }
        var hosts: [String: String] = [:]
        var cursor = addresses
        while let interface = cursor?.pointee {
            defer { cursor = interface.ifa_next }
            let active = UInt32(IFF_UP | IFF_RUNNING)
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  interface.ifa_flags & active == active, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            hosts[String(cString: interface.ifa_name)] = String(decoding: bytes, as: UTF8.self)
        }
        // Prefer the Wi-Fi LAN when a dock, VPN or virtual bridge is also active.
        return preferred.first(where: { $0.wifi && hosts[$0.name] != nil }).flatMap { hosts[$0.name] }
            ?? preferred.compactMap { hosts[$0.name] }.first
    }

    /// A map too large for one reply is left out, so health still answers, and
    /// the reply reports the map unavailable.
    static func bounded(_ response: PairingWireResponse) -> PairingWireResponse {
        switch response {
        case let .health(macID, macName, reply):
            .health(macID: macID, macName: macName, reply: bounded(reply, macID: macID, macName: macName, outcome: nil))
        case let .tap(macID, macName, outcome, reply):
            .tap(macID: macID, macName: macName, outcome: outcome, reply: bounded(reply, macID: macID, macName: macName, outcome: outcome))
        case let .askAnswered(macID, macName, outcome, reply):
            .askAnswered(macID: macID, macName: macName, outcome: outcome, reply: bounded(reply, macID: macID, macName: macName, outcome: .confirmed))
        case let .workspaceNamed(macID, macName, named, reply):
            // A naming reply is no larger than a tap reply with the same evidence.
            .workspaceNamed(macID: macID, macName: macName, named: named, reply: bounded(reply, macID: macID, macName: macName, outcome: .confirmed))
        case let .moved(macID, macName, outcome, undo, reply):
            .moved(macID: macID, macName: macName, outcome: outcome, undo: undo, reply: bounded(reply, macID: macID, macName: macName, move: outcome, undo: undo))
        default:
            response
        }
    }

    /// The reply as it will leave this Mac: without its map when the whole
    /// response, health or tap by `outcome`, would pass the reply limit. The
    /// presentation applies it before it compares or records a reply, so a map
    /// that cannot be sent never counts as something the iPad lacks.
    static func bounded(
        _ reply: RemoteHealthReply, macID: String, macName: String, outcome: TapOutcome?
    ) -> RemoteHealthReply {
        guard reply.mapUpdate != nil || reply.agentUpdate != nil else { return reply }
        func fits(_ reply: RemoteHealthReply) -> Bool {
            let response: PairingWireResponse = if let outcome {
                .tap(macID: macID, macName: macName, outcome: outcome, reply: reply)
            } else {
                .health(macID: macID, macName: macName, reply: reply)
            }
            guard let size = try? JSONEncoder().encode(response).count else { return true }
            return size <= PairingWireLimits.reply
        }
        if fits(reply) { return reply }
        let withoutMap = reply.mapUpdate == nil ? reply : reply.withoutMapUpdate()
        // An agent list too large even alone is left out, and the reply says nothing of agents.
        return fits(withoutMap) ? withoutMap : withoutMap.withoutAgents()
    }

    /// A move's reply as it will leave this Mac, in the `.moved` response.
    static func bounded(
        _ reply: RemoteHealthReply, macID: String, macName: String, move outcome: MoveOutcome, undo: UUID?
    ) -> RemoteHealthReply {
        fitting(reply) { .moved(macID: macID, macName: macName, outcome: outcome, undo: undo, reply: $0) }
    }

    /// The reply as it fits in `response`: without its map, then without its
    /// agents, when the whole response would pass the reply limit.
    static func fitting(_ reply: RemoteHealthReply, in response: (RemoteHealthReply) -> PairingWireResponse) -> RemoteHealthReply {
        guard reply.mapUpdate != nil || reply.agentUpdate != nil else { return reply }
        func fits(_ reply: RemoteHealthReply) -> Bool {
            guard let size = try? JSONEncoder().encode(response(reply)).count else { return true }
            return size <= PairingWireLimits.reply
        }
        if fits(reply) { return reply }
        let withoutMap = reply.mapUpdate == nil ? reply : reply.withoutMapUpdate()
        return fits(withoutMap) ? withoutMap : withoutMap.withoutAgents()
    }

    private static func valid(device: PairingDevice, secret: String) -> Bool {
        !device.id.isEmpty && device.id.utf8.count <= 128 &&
            !device.name.isEmpty && device.name.utf8.count <= 256 &&
            !secret.isEmpty && secret.utf8.count <= 128
    }

    private static func rejection(for error: PairingError) -> PairingWireRejection {
        switch error {
        case .invalidInvitation: .invalidRequest
        case .invitationExpired: .invitationExpired
        case .invitationReplaced: .invitationReplaced
        case .invitationSpent: .invitationSpent
        }
    }
}
