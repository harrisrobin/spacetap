import Foundation
import SpaceTapCommand
import SpaceTapCore

/// The **asks** waiting for an answer, each holding its hook's connection.
/// Memory only: no request text is stored or logged.
@MainActor
final class AgentAskBook {
    struct Pending {
        let id: String
        let agentKey: String
        let ask: AgentAsk
        let connection: CommandConnection
        let rexBlock: String?
        let session: String?
        /// The source has shown the agent since the ask began.
        var seenInList = false
        /// The source has said the agent waits since the ask began.
        var seenWaiting = false
        var timeout: Task<Void, Never>?
    }

    private(set) var pending: [String: Pending] = [:]

    func ask(forAgent key: String) -> Pending? {
        pending.values.first { $0.agentKey == key }
    }

    func add(_ ask: Pending) { pending[ask.id] = ask }

    /// Takes the ask out, so it can be answered or withdrawn only once.
    func take(_ id: String) -> Pending? {
        let ask = pending.removeValue(forKey: id)
        ask?.timeout?.cancel()
        return ask
    }

    func update(_ id: String, _ change: (inout Pending) -> Void) {
        guard var ask = pending[id] else { return }
        change(&ask)
        pending[id] = ask
    }
}

extension SpacemanHealthPresentation {
    /// How long an ask waits for the owner.
    static let askLifetime: Duration = .seconds(120)

    /// A permission hook's request. It reaches the iPad only with answers on,
    /// the Mac unlocked and a paired iPad watching at **Ready**; otherwise
    /// `spacetap ask` is told at once that nobody will answer, and the
    /// terminal's own prompt stays in charge.
    func askArrived(_ request: AgentAskRequest, connection: CommandConnection) {
        Task {
            let now = await clock.now()
            await checkSession(at: now)
            guard consoleSettings().answers, !macLocked, hasRemoteWatcher, readyForTaps(at: now),
                  let key = askAgentKey(for: request) else {
                connection.reply(CommandReply(decision: nil))
                return
            }
            // A newer request from the same agent replaces an older one.
            if let older = asks.ask(forAgent: key) { withdrawAsk(older.id) }
            let id = "ask-" + UUID().uuidString.prefix(18).lowercased()
            // What the owner reads is what Allow approves: nothing hidden in it.
            let (text, complete) = AskWording.bounded(AskWording.visible(request.text))
            var pending = AgentAskBook.Pending(
                id: id, agentKey: key,
                ask: AgentAsk(id: id, label: AskWording.label(forTool: request.toolName), text: text, complete: complete && request.complete),
                connection: connection, rexBlock: request.rexBlock, session: request.session
            )
            pending.seenInList = agentRoster.agents.contains { $0.key == key }
            pending.seenWaiting = agentRoster.agents.contains { $0.key == key && $0.state == .waiting }
            pending.timeout = Task { [weak self, clock] in
                do { try await clock.sleep(until: now + Self.askLifetime) } catch { return }
                self?.withdrawAsk(id)
            }
            asks.add(pending)
            // The hook going away, answered at the terminal or stopped, ends the ask.
            connection.watchForHangUp { [weak self] in
                Task { @MainActor in self?.withdrawAsk(id) }
            }
            asksChanged(at: now)
        }
    }

    /// The agent an ask belongs to: the Rex pane the hook ran in, else its
    /// session as an agent of the signal source.
    private func askAgentKey(for request: AgentAskRequest) -> String? {
        if let block = request.rexBlock, let agent = agentRoster.report?.agents.first(where: { $0.pane == block }) {
            return agent.key
        }
        guard let session = request.session, !session.isEmpty, let signalSource else { return nil }
        return signalSource.askArrived(session: session, folder: request.folder, pid: request.pid)
    }

    /// Ends an ask without an answer: `spacetap ask` prints nothing and exits.
    func withdrawAsk(_ id: String) {
        guard let ask = asks.take(id) else { return }
        ask.connection.reply(CommandReply(decision: nil))
        signalSource?.askEnded(agentKey: ask.agentKey)
        Task { asksChanged(at: await clock.now()) }
    }

    /// Ends every ask: the Mac locked, answering was turned off, or nobody watches.
    func withdrawAllAsks() {
        for id in asks.pending.keys { withdrawAsk(id) }
    }

    func asksChanged(at now: Duration) {
        publishAgents(at: now)
        heldReplyStateChanged()
    }

    /// A signal for an agent with an ask means it moved on: the ask ends.
    func signalWithdrawsAsks(_ signal: AgentSignal) {
        let key = SignalAgentSource.key(for: signal)
        for ask in asks.pending.values {
            let samePane = signal.rexBlock != nil && signal.rexBlock == ask.rexBlock
            let sameSession = signal.session != nil && signal.session == ask.session
            if samePane || sameSession || key == ask.agentKey { withdrawAsk(ask.id) }
        }
    }

    /// The source says an agent with an ask no longer waits, so it was
    /// answered at the terminal; or the agent is gone.
    func sourceWithdrawsAsks() {
        for ask in asks.pending.values {
            let agent = agentRoster.agents.first { $0.key == ask.agentKey }
            if let agent {
                asks.update(ask.id) { $0.seenInList = true }
                if agent.state == .waiting {
                    asks.update(ask.id) { $0.seenWaiting = true }
                } else if ask.seenWaiting {
                    withdrawAsk(ask.id)
                }
            } else if ask.seenInList {
                withdrawAsk(ask.id)
            }
        }
    }

    /// The ask on this agent's row, while answering is on.
    func wireAsk(forAgent key: String) -> AgentAsk? {
        guard consoleSettings().answers else { return nil }
        return asks.ask(forAgent: key)?.ask
    }

    /// The owner's answer from a paired iPad. It needs **Ready**, names the
    /// ask, and reaches the hook at most once; an ask that is gone is “Already answered”.
    func remoteAnswerRequested(_ request: AskAnswerRequest, observerID: String) async -> (AskAnswerOutcome, RemoteHealthReply) {
        let now = await clock.now()
        await checkSession(at: now)
        renewRemoteDemand(observerID, at: now)
        let outcome: AskAnswerOutcome
        if macLocked || !readyForTaps(at: now) {
            outcome = .notReady
        } else if request.answer == .allow, let pending = asks.pending[request.askID], !pending.ask.complete {
            // The Mac holds the rule too: Allow never covers what the owner could not read in full.
            outcome = .refused
        } else if consoleSettings().answers, let ask = asks.take(request.askID) {
            ask.connection.reply(CommandReply(decision: request.answer == .allow ? .allow : .deny))
            signalSource?.askEnded(agentKey: ask.agentKey)
            asksChanged(at: now)
            outcome = .passed
        } else {
            outcome = .alreadyAnswered
        }
        let reply = remoteReply(requestID: request.requestID, heldMap: request.heldMap, agents: request.agents, at: now)
        return (outcome, sent(reply, to: observerID, at: now, outcome: .confirmed))
    }
}
