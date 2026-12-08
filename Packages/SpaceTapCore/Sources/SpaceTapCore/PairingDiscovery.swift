import Foundation
import Network

public enum PairingBonjour {
    public static let serviceType = "_spacetap._tcp"
}

public enum PairingConnectionEndpoint: Hashable, Sendable {
    case hostPort(host: String, port: UInt16)
    case bonjour(name: String, type: String, domain: String)

    public static func service(
        name: String,
        type: String = PairingBonjour.serviceType,
        domain: String = "local."
    ) -> Self {
        .bonjour(name: name, type: type, domain: domain)
    }
}

public protocol PairingPeerDiscovering: Sendable {
    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint]
}

public protocol PairingRequestSending: Sendable {
    func request(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse

    func exchange(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String,
        now: @Sendable () -> Duration
    ) async throws -> PairingExchange
}

public struct PairingExchange: Sendable {
    public let response: PairingWireResponse
    public let sentAt: Duration

    public init(response: PairingWireResponse, sentAt: Duration) {
        self.response = response
        self.sentAt = sentAt
    }
}

public extension PairingRequestSending {
    func exchange(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String,
        now: @Sendable () -> Duration
    ) async throws -> PairingExchange {
        let sentAt = now()
        let response = try await self.request(request, endpoint: endpoint, pinnedFingerprint: pinnedFingerprint)
        return PairingExchange(response: response, sentAt: sentAt)
    }
}

public struct PairingResolvedResponse: Sendable {
    public let sentAt: Duration
    public let response: PairingWireResponse
    public let endpoint: PairingConnectionEndpoint
}

public final class BonjourPairingDiscovery: PairingPeerDiscovering, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.spacetap.pairing-discovery")

    public init() {}

    public func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjour(type: PairingBonjour.serviceType, domain: "local."),
            using: parameters
        )
        let gate = PairingDiscoveryGate(browser: browser)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                browser.browseResultsChangedHandler = { results, _ in
                    gate.record(results.compactMap(Self.endpoint(from:)))
                }
                browser.stateUpdateHandler = { state in
                    if case .failed = state { gate.finish(throwing: PairingTransportError.connectionFailed) }
                }
                browser.start(queue: queue)
                queue.asyncAfter(deadline: .now() + Self.seconds(in: timeout)) {
                    gate.finish()
                }
            }
        } onCancel: {
            gate.finish(throwing: CancellationError())
        }
    }

    private static func endpoint(from result: NWBrowser.Result) -> PairingConnectionEndpoint? {
        guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
        return .bonjour(name: name, type: type, domain: domain)
    }

    private static func seconds(in duration: Duration) -> Double {
        let components = duration.components
        return max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
    }
}

public struct PairingConnectionFlow: Sendable {
    private let discovery: any PairingPeerDiscovering
    private let sender: any PairingRequestSending
    private let discoveryTimeout: Duration
    private let attemptTimeout: Duration
    /// Sleeps until an instant on the clock `requestResolved` is given. Nil
    /// sleeps on the continuous clock.
    private let sleepUntil: (@Sendable (Duration) async throws -> Void)?

    public init(
        discovery: any PairingPeerDiscovering,
        sender: any PairingRequestSending,
        discoveryTimeout: Duration = .seconds(2),
        attemptTimeout: Duration = .seconds(2),
        sleepUntil: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.discovery = discovery
        self.sender = sender
        self.discoveryTimeout = discoveryTimeout
        self.attemptTimeout = attemptTimeout
        self.sleepUntil = sleepUntil
    }

    public func request(
        _ request: PairingWireRequest,
        fallback: PairingConnectionEndpoint,
        pinnedFingerprint: String
    ) async throws -> PairingWireResponse {
        try await requestResolved(
            request, fallback: fallback, pinnedFingerprint: pinnedFingerprint
        ).response
    }

    public func requestResolved(
        _ request: PairingWireRequest,
        preferred: PairingConnectionEndpoint? = nil,
        fallback: PairingConnectionEndpoint,
        pinnedFingerprint: String,
        now suppliedClock: (@Sendable () -> Duration)? = nil
    ) async throws -> PairingResolvedResponse {
        let origin = ContinuousClock.now
        let now = suppliedClock ?? { origin.duration(to: .now) }
        var lastRetryableError: PairingTransportError = .connectionFailed
        var trustedIdentityMismatch = false
        // Only the endpoint that answered last is asked to hold, and it gets
        // the hold on top of the usual attempt timeout. Once that is lost,
        // recovery runs as for any request, without the hold.
        let held = request
        let request = request.withoutHold
        if let preferred {
            do {
                let exchange = try await requestWithTimeout(
                    held, endpoint: preferred, pinnedFingerprint: pinnedFingerprint,
                    timeout: attemptTimeout + held.holdWait, now: now
                )
                return .init(sentAt: exchange.sentAt, response: exchange.response, endpoint: preferred)
            } catch let error as PairingTransportError {
                try classify(
                    error,
                    trustedEndpoint: true,
                    lastRetryableError: &lastRetryableError,
                    trustedIdentityMismatch: &trustedIdentityMismatch
                )
            }
        }
        let discovered: [PairingConnectionEndpoint]
        do {
            discovered = try await discovery.endpoints(timeout: discoveryTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            discovered = []
        }
        var endpoints = Array(discovered.prefix(8)).filter { $0 != preferred }
        if fallback != preferred, !endpoints.contains(fallback) { endpoints.append(fallback) }

        for endpoint in endpoints {
            do {
                let exchange = try await requestWithTimeout(
                    request, endpoint: endpoint, pinnedFingerprint: pinnedFingerprint,
                    timeout: attemptTimeout, now: now
                )
                return .init(sentAt: exchange.sentAt, response: exchange.response, endpoint: endpoint)
            } catch let error as PairingTransportError {
                try classify(
                    error,
                    trustedEndpoint: endpoint == fallback,
                    lastRetryableError: &lastRetryableError,
                    trustedIdentityMismatch: &trustedIdentityMismatch
                )
            }
        }
        if trustedIdentityMismatch { throw PairingTransportError.invalidPeerIdentity }
        throw lastRetryableError
    }

    private func classify(
        _ error: PairingTransportError,
        trustedEndpoint: Bool,
        lastRetryableError: inout PairingTransportError,
        trustedIdentityMismatch: inout Bool
    ) throws {
        switch error {
        case .invalidPeerIdentity:
            if trustedEndpoint { trustedIdentityMismatch = true }
        case .connectionFailed, .timedOut:
            lastRetryableError = error
        case .invalidMessage, .messageTooLarge, .localNetworkDenied, .rejected:
            throw error
        }
    }

    private func requestWithTimeout(
        _ request: PairingWireRequest,
        endpoint: PairingConnectionEndpoint,
        pinnedFingerprint: String,
        timeout: Duration,
        now: @escaping @Sendable () -> Duration
    ) async throws -> PairingExchange {
        let deadline = now() + timeout
        return try await withThrowingTaskGroup(of: PairingAttemptOutcome.self) { group in
            group.addTask {
                .response(try await sender.exchange(
                    request,
                    endpoint: endpoint,
                    pinnedFingerprint: pinnedFingerprint,
                    now: now
                ))
            }
            group.addTask { [sleepUntil] in
                if let sleepUntil { try await sleepUntil(deadline) }
                else { try await Task.sleep(for: timeout) }
                return .timedOut
            }
            guard let first = try await group.next() else { throw PairingTransportError.connectionFailed }
            group.cancelAll()
            switch first {
            case let .response(response): return response
            case .timedOut: throw PairingTransportError.timedOut
            }
        }
    }
}

private enum PairingAttemptOutcome: Sendable {
    case response(PairingExchange)
    case timedOut
}

private final class PairingDiscoveryGate: @unchecked Sendable {
    private let lock = NSLock()
    private let browser: NWBrowser
    private var continuation: CheckedContinuation<[PairingConnectionEndpoint], Error>?
    private var endpoints: [PairingConnectionEndpoint] = []
    private var result: Result<[PairingConnectionEndpoint], Error>?

    init(browser: NWBrowser) { self.browser = browser }

    func install(_ continuation: CheckedContinuation<[PairingConnectionEndpoint], Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func record(_ newEndpoints: [PairingConnectionEndpoint]) {
        lock.withLock {
            for endpoint in newEndpoints where !endpoints.contains(endpoint) {
                endpoints.append(endpoint)
            }
        }
    }

    func finish(throwing error: Error? = nil) {
        let completion: (CheckedContinuation<[PairingConnectionEndpoint], Error>, Result<[PairingConnectionEndpoint], Error>)? = lock.withLock {
            guard result == nil else { return nil }
            let result: Result<[PairingConnectionEndpoint], Error> = error.map(Result.failure) ?? .success(endpoints)
            self.result = result
            guard let continuation else { return nil }
            self.continuation = nil
            return (continuation, result)
        }
        browser.cancel()
        if let completion { completion.0.resume(with: completion.1) }
    }
}
