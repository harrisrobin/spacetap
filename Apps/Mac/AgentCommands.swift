import Foundation
import SpaceTapCommand
import SpaceTapCore

extension SpacemanHealthPresentation {
    /// One message from `spacetap`, as the companion's socket read it.
    func commandArrived(_ message: CommandMessage, connection: CommandConnection) {
        switch message {
        case let .signal(signal):
            connection.close()
            signalArrived(signal)
        case let .ask(request):
            askArrived(request, connection: connection)
        }
    }

    /// A signal reaches the signal source. For a pane Rex already reports it
    /// changes nothing in the list.
    func signalArrived(_ signal: AgentSignal) {
        signalWithdrawsAsks(signal)
        signalSource?.receive(signal)
    }
}

/// Starts the companion's socket and hands each message to the main actor.
@MainActor
enum CompanionCommands {
    static func start(path: String, health: SpacemanHealthPresentation) -> CommandSocketServer? {
        let server = CommandSocketServer(path: path) { [weak health] message, connection in
            Task { @MainActor in
                guard let health else {
                    connection.close()
                    return
                }
                health.commandArrived(message, connection: connection)
            }
        }
        do {
            try server.start()
            return server
        } catch {
            return nil
        }
    }

    /// The `spacetap` inside this app's bundle.
    static var bundledCommand: URL? {
        Bundle.main.url(forAuxiliaryExecutable: "spacetap")
    }
}
