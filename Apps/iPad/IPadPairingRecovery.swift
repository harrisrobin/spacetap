import SpaceTapCore

@MainActor
final class IPadPairingRecovery {
    enum State {
        case recovering
        case paired(SavedPairing)
        case localNetworkDenied
        case identityChanged
        case rejected
        case unavailable
        case noPendingAttempt
    }

    private let coordinator: PairingRedemptionCoordinator
    private var task: Task<Void, Never>?

    init() {
        let keychain = KeychainDataStore(service: "org.spacetap.panel.pairing")
        coordinator = PairingRedemptionCoordinator(
            connection: .init(
                discovery: BonjourPairingDiscovery(),
                sender: PairingTLSClient()
            ),
            persistence: KeychainPairingRecoveryPersistence(keychain: keychain)
        )
    }

    func begin(
        invitation: PairingInvitation,
        device: PairingDevice,
        update: @escaping @MainActor (State) -> Void
    ) {
        start(update: update) {
            try await self.coordinator.begin(invitation: invitation, device: device)
        }
    }

    func resume(update: @escaping @MainActor (State) -> Void) {
        start(update: update) {
            try await self.coordinator.resume()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func start(
        update: @escaping @MainActor (State) -> Void,
        firstAttempt: @escaping () async throws -> PairingRedemptionResult
    ) {
        task?.cancel()
        task = Task {
            do {
                var result = try await firstAttempt()
                while !Task.isCancelled {
                    switch result {
                    case let .paired(pairing):
                        update(.paired(pairing))
                        return
                    case .uncertain:
                        update(.recovering)
                        try await Task.sleep(for: .seconds(3))
                        result = try await coordinator.resume()
                    case .localNetworkDenied:
                        update(.localNetworkDenied)
                        return
                    case .identityChanged:
                        update(.identityChanged)
                        return
                    case .rejected:
                        update(.rejected)
                        return
                    case .invalidResponse:
                        update(.unavailable)
                        return
                    case .noPendingAttempt:
                        update(.noPendingAttempt)
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                update(.unavailable)
            }
        }
    }
}
