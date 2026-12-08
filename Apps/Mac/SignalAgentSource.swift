import Foundation
import SpaceTapCommand
import SpaceTapCore
import Synchronization

/// Tells the signal source when a process ends.
nonisolated protocol ProcessEndWatching: Sendable {
    /// Calls `ended` once when `pid` ends, at once if it already has. The
    /// returned closure stops watching.
    func watch(_ pid: Int32, ended: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}

/// The kernel's own word that a process exited.
nonisolated struct KernelProcessEnds: ProcessEndWatching {
    func watch(_ pid: Int32, ended: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler {
            source.cancel()
            ended()
        }
        source.resume()
        // A process that ended before the watch began sends no event.
        if !AgentProcesses.isRunning(pid) {
            source.cancel()
            ended()
        }
        return { source.cancel() }
    }
}

/// The **source** fed by `spacetap signal`: anything can report an agent.
/// What it is told lives in memory only and is never logged.
nonisolated final class SignalAgentSource: AgentSource, Sendable {
    /// A working state this old, from an agent with no process, shows no state.
    static let workingLifetime: Duration = .seconds(15 * 60)

    private struct Record {
        var group: String
        var name: String
        var state: Agent.State?
        var waitingFor: Agent.WaitingFor?
        var message: String?
        var stateChangedAt: Date
        var pid: Int32?
        var processIDs: Set<Int>?
        var rexBlock: String?
        /// Made for an **ask** that no signal spoke for: it leaves with its ask.
        var madeForAsk: Bool
        var stopWatching: (@Sendable () -> Void)?
    }

    private struct State {
        var records: [String: Record] = [:]
        var order: [String] = []
        var followers: [UUID: AsyncStream<AgentSourceEvent>.Continuation] = [:]
        var expiry: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let processEnds: any ProcessEndWatching
    private let lineage: @Sendable (Int32) -> [Int32]
    private let wallClock: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        processEnds: any ProcessEndWatching = KernelProcessEnds(),
        lineage: @escaping @Sendable (Int32) -> [Int32] = { AgentProcesses.lineage(of: $0) },
        wallClock: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.processEnds = processEnds
        self.lineage = lineage
        self.wallClock = wallClock
        self.sleep = sleep
    }

    deinit {
        state.withLock { state in
            state.expiry?.cancel()
            state.records.values.forEach { $0.stopWatching?() }
        }
    }

    // MARK: AgentSource

    /// The current agents at once, then every change. It never loses them:
    /// signals arrive through the companion's own socket.
    func follow() -> AsyncStream<AgentSourceEvent> {
        let (stream, continuation) = AsyncStream<AgentSourceEvent>.makeStream()
        let id = UUID()
        state.withLock { state in
            state.followers[id] = continuation
            continuation.yield(.report(report(state)))
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.followers.removeValue(forKey: id) }
        }
        return stream
    }

    /// The source has nothing to bring forward inside a window: showing the
    /// window is all a jump to a signalled agent does.
    func show(agentKey: String, inProcess pid: Int) async throws {}

    // MARK: Signals

    /// The key a signal names its agent by: the hook's session, else its
    /// group and name; nil when it names neither.
    static func key(for signal: AgentSignal) -> String? {
        if let session = signal.session, !session.isEmpty { return "session\u{1F}\(session)" }
        guard let group = signal.group, !group.isEmpty else { return nil }
        return "signal\u{1F}\(group)\u{1F}\(signal.name ?? "")"
    }

    static func key(forSession session: String) -> String { "session\u{1F}\(session)" }

    /// Takes in one signal. A signal for an agent sets everything it says;
    /// `state` nil is no state. Without `adding` it only updates an agent
    /// this source already holds.
    func receive(_ signal: AgentSignal, adding: Bool = true) {
        guard let key = Self.key(for: signal), adding || knows(agentKey: key) else { return }
        let now = wallClock()
        let state: Agent.State? = signal.state.flatMap(Agent.State.init(rawValue:))
        update(key) { record in
            // Checked again under the lock: the agent may have left meanwhile.
            guard record != nil || adding else { return nil }
            var record = record ?? Record(
                group: signal.group ?? "Agent", name: signal.name ?? "agent", state: nil, waitingFor: nil, message: nil,
                stateChangedAt: now, pid: nil, processIDs: nil, rexBlock: nil, madeForAsk: false
            )
            if let group = signal.group, !group.isEmpty { record.group = group }
            if let name = signal.name, !name.isEmpty { record.name = name }
            if record.state != state { record.stateChangedAt = now }
            record.state = state
            record.waitingFor = signal.waitingFor.flatMap(Agent.WaitingFor.init(rawValue:))
            record.message = signal.message
            record.rexBlock = signal.rexBlock ?? record.rexBlock
            record.madeForAsk = false
            if let pid = signal.pid, pid > 0, pid != record.pid { record.pid = pid }
            return record
        }
    }

    /// The agent a hook's **ask** belongs to when no source knows it: its
    /// session, with the folder's name as its group, waiting for permission.
    func askArrived(session: String, folder: String?, pid: Int32?) -> String {
        let key = Self.key(forSession: session)
        let now = wallClock()
        update(key) { record in
            var record = record ?? Record(
                group: folder ?? "Agent", name: "agent", state: nil, waitingFor: nil, message: nil,
                stateChangedAt: now, pid: nil, processIDs: nil, rexBlock: nil, madeForAsk: true
            )
            if record.state != .waiting { record.stateChangedAt = now }
            record.state = .waiting
            record.waitingFor = .permission
            if let pid, pid > 0, record.pid == nil { record.pid = pid }
            return record
        }
        return key
    }

    /// The ask ended: an agent made only for it leaves.
    func askEnded(agentKey key: String) {
        update(key) { record in
            guard let record, !record.madeForAsk else { return nil }
            return record
        }
    }

    /// Whether this source holds the agent.
    func knows(agentKey key: String) -> Bool {
        state.withLock { $0.records[key] != nil }
    }

    // MARK: Changes

    /// Applies one change and tells every follower. Returning nil removes the agent.
    private func update(_ key: String, _ change: (Record?) -> Record?) {
        state.withLock { state in
            let old = state.records[key]
            var new = change(old)
            if var record = new, record.pid != old?.pid {
                old?.stopWatching?()
                record.stopWatching = nil
                record.processIDs = nil
                if let pid = record.pid {
                    record.processIDs = Set(lineage(pid).map(Int.init))
                    // The end can be reported at once, so it is taken in after this change.
                    record.stopWatching = processEnds.watch(pid) { [weak self] in
                        DispatchQueue.global(qos: .utility).async { self?.processEnded(pid, key: key) }
                    }
                }
                new = record
            } else if new == nil {
                old?.stopWatching?()
            }
            state.records[key] = new
            if new == nil {
                state.order.removeAll { $0 == key }
            } else if old == nil {
                state.order.append(key)
            }
            publish(&state)
        }
    }

    /// An agent given with a process leaves when that process ends.
    private func processEnded(_ pid: Int32, key: String) {
        update(key) { record in record?.pid == pid ? nil : record }
    }

    private func publish(_ state: inout State) {
        let event = AgentSourceEvent.report(report(state))
        state.followers.values.forEach { $0.yield(event) }
        scheduleExpiry(&state)
    }

    /// A working state without a process shows no state after 15 minutes: the
    /// report is sent again when the next one passes that age.
    private func scheduleExpiry(_ state: inout State) {
        state.expiry?.cancel()
        state.expiry = nil
        let now = wallClock()
        let lifetime = TimeInterval(Self.workingLifetime.components.seconds)
        let next = state.records.values
            .filter { $0.pid == nil && $0.state == .working }
            .map { $0.stateChangedAt.addingTimeInterval(lifetime) }
            .filter { $0 > now }
            .min()
        guard let next else { return }
        let wait = Duration.milliseconds(Int64((next.timeIntervalSince(now) * 1_000).rounded(.up)))
        state.expiry = Task { @concurrent [weak self, sleep] in
            do { try await sleep(wait) } catch { return }
            guard let self else { return }
            self.state.withLock { state in
                guard !Task.isCancelled else { return }
                self.publish(&state)
            }
        }
    }

    private func report(_ state: State) -> AgentSourceReport {
        let now = wallClock()
        let lifetime = TimeInterval(Self.workingLifetime.components.seconds)
        let agents = state.order.compactMap { key -> SourceAgent? in
            guard let record = state.records[key] else { return nil }
            let expired = record.pid == nil && record.state == .working
                && now.timeIntervalSince(record.stateChangedAt) >= lifetime
            return SourceAgent(
                key: key, group: record.group, name: record.name, state: expired ? nil : record.state,
                waitingFor: expired ? nil : record.waitingFor, message: record.message.map(Agent.oneLine),
                stateChangedAt: record.stateChangedAt, processIDs: record.processIDs ?? [], pane: record.rexBlock
            )
        }
        return AgentSourceReport(agents: agents, processIDs: [], windowTitles: [:])
    }
}

/// Rex and the signal source together, behind the one seam. Rex comes first
/// and wins: a signal for a pane Rex already reports changes nothing in the
/// list. When Rex stops answering, the console says so as before; after 30
/// seconds without it, the signalled agents carry on alone.
nonisolated struct CombinedAgentSource: AgentSource {
    let rex: any AgentSource
    let signals: SignalAgentSource
    let sleep: @Sendable (Duration) async throws -> Void

    init(rex: any AgentSource, signals: SignalAgentSource, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.rex = rex
        self.signals = signals
        self.sleep = sleep
    }

    private enum Input: Sendable {
        case rex(AgentSourceEvent)
        case signals(AgentSourceReport)
        case rexGone(generation: Int)
    }

    func follow() -> AsyncStream<AgentSourceEvent> {
        let (stream, output) = AsyncStream<AgentSourceEvent>.makeStream()
        let (inputs, feed) = AsyncStream<Input>.makeStream()
        let rexEvents = rex.follow()
        let signalEvents = signals.follow()
        let task = Task { @concurrent [sleep] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await event in rexEvents { feed.yield(.rex(event)) }
                }
                group.addTask {
                    for await event in signalEvents { if case let .report(report) = event { feed.yield(.signals(report)) } }
                }
                group.addTask {
                    var rexReport: AgentSourceReport?
                    var rexLost = false
                    var generation = 0
                    var signalReport = AgentSourceReport()
                    var waiting: Task<Void, Never>?
                    for await input in inputs {
                        switch input {
                        case let .rex(.report(report)):
                            rexReport = report
                            rexLost = false
                            generation += 1
                            waiting?.cancel()
                        case .rex(.lost):
                            guard rexReport != nil else { continue }
                            rexLost = true
                            generation += 1
                            let current = generation
                            waiting?.cancel()
                            waiting = Task {
                                do { try await sleep(AgentRoster.absence) } catch { return }
                                feed.yield(.rexGone(generation: current))
                            }
                            output.yield(.lost)
                            continue
                        case let .signals(report):
                            signalReport = report
                            // While Rex is unheard its stale list stays as it was.
                            if rexLost { continue }
                        case let .rexGone(gone):
                            guard gone == generation, rexLost else { continue }
                            rexReport = nil
                            rexLost = false
                        }
                        output.yield(.report(Self.merged(rex: rexReport, signals: signalReport)))
                    }
                    waiting?.cancel()
                }
                // Rex ending, as it does when it is not installed, leaves the signals running.
                await group.waitForAll()
            }
            output.finish()
        }
        output.onTermination = { _ in
            task.cancel()
            feed.finish()
        }
        return stream
    }

    /// Rex's agents first, then the signalled ones Rex does not know.
    static func merged(rex: AgentSourceReport?, signals: AgentSourceReport) -> AgentSourceReport {
        guard let rex else { return signals }
        let panes = Set(rex.agents.compactMap(\.pane))
        let rexAgents = rex.agents.map { agent -> SourceAgent in
            var agent = agent
            agent.processIDs = agent.processIDs ?? rex.processIDs
            return agent
        }
        let others = signals.agents.filter { $0.pane.map { !panes.contains($0) } ?? true }
        return AgentSourceReport(agents: rexAgents + others, processIDs: [], windowTitles: rex.windowTitles)
    }

    func show(agentKey: String, inProcess pid: Int) async throws {
        if signals.knows(agentKey: agentKey) { return try await signals.show(agentKey: agentKey, inProcess: pid) }
        try await rex.show(agentKey: agentKey, inProcess: pid)
    }

    func screenText(agentKey: String) async throws -> String {
        if signals.knows(agentKey: agentKey) { return try await signals.screenText(agentKey: agentKey) }
        return try await rex.screenText(agentKey: agentKey)
    }
}
