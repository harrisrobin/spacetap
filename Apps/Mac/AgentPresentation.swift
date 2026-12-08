import AppKit
import Foundation
import SpaceTapCore

/// One row of the agent list as the Mac versions it. The age goes on the
/// wire as seconds, measured as each reply leaves.
nonisolated struct PublishedAgent: Equatable, Sendable {
    let id: String
    let key: String
    let group: String
    let name: String
    let state: Agent.State?
    let waitingFor: Agent.WaitingFor?
    let message: String?
    let stateChangedAt: Date
    let jumps: Bool
    var ask: AgentAsk? = nil
}

nonisolated struct PublishedAgentList: Equatable, Sendable {
    let version: SnapshotVersion
    let agents: [PublishedAgent]
}

/// A lock, an unlock or a user switch, as the system announces it.
nonisolated enum SessionChange: Equatable, Sendable {
    /// The screen locked: nothing more needs checking.
    case locked
    /// Something changed: the session is checked again.
    case changed
}

nonisolated protocol SessionChangeWatching: Sendable {
    func changes() -> AsyncStream<SessionChange>
}

/// The system's own announcements of a screen lock and of fast user switching.
nonisolated struct MacSessionNotifications: SessionChangeWatching {
    func changes() -> AsyncStream<SessionChange> {
        let (stream, continuation) = AsyncStream<SessionChange>.makeStream()
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        let observers: [(NotificationCenter, NSObjectProtocol)] = [
            (distributed, distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: nil) { _ in
                continuation.yield(.locked)
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: nil) { _ in
                continuation.yield(.changed)
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: nil) { _ in
                continuation.yield(.locked)
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: nil) { _ in
                continuation.yield(.changed)
            }),
        ]
        let box = ObserverBox(observers)
        continuation.onTermination = { _ in box.remove() }
        return stream
    }

    private final class ObserverBox: @unchecked Sendable {
        // Written once in init and read once on termination; both centres are thread-safe.
        let observers: [(NotificationCenter, NSObjectProtocol)]
        init(_ observers: [(NotificationCenter, NSObjectProtocol)]) { self.observers = observers }
        func remove() { observers.forEach { $0.0.removeObserver($0.1) } }
    }
}

extension SpacemanHealthPresentation {
    /// Starts following the **source** when an iPad starts watching.
    func startFollowingAgents() {
        guard let agentSource, agentFollowTask == nil else { return }
        let events = agentSource.follow()
        agentFollowTask = Task { [weak self, clock] in
            for await event in events {
                let now = await clock.now()
                guard let self, !Task.isCancelled else { return }
                self.agentEventArrived(event, at: now)
            }
        }
    }

    /// Nobody watches: the source stops, and its agents are forgotten.
    func stopFollowingAgents() {
        agentFollowTask?.cancel()
        agentFollowTask = nil
        agentStaleTask?.cancel()
        agentStaleTask = nil
        agentRoster.forget()
        publishedAgents = nil
    }

    func agentEventArrived(_ event: AgentSourceEvent, at now: Duration) {
        agentRoster.received(event, at: now)
        sourceWithdrawsAsks()
        publishMap(at: now)
        scheduleAgentStaleness()
        heldReplyStateChanged()
    }

    /// When the source stops hearing its agents, their marks leave the
    /// tiles six seconds later.
    /// 30 seconds later, with no restart answering, the source counts as gone:
    /// its agents are forgotten and the console leaves. A report brings them back.
    private func scheduleAgentStaleness() {
        agentStaleTask?.cancel()
        agentStaleTask = nil
        guard let staleAt = agentRoster.staleAt, let goneAt = agentRoster.goneAt else { return }
        agentStaleTask = Task { [weak self, clock] in
            do { try await clock.sleep(until: staleAt) } catch { return }
            guard !Task.isCancelled else { return }
            self?.publishMap(at: staleAt)
            self?.heldReplyStateChanged()
            do { try await clock.sleep(until: goneAt) } catch { return }
            guard let self, !Task.isCancelled, !self.agentRoster.isLive else { return }
            self.agentRoster.forget()
            self.publishMap(at: goneAt)
            self.heldReplyStateChanged()
        }
    }

    /// Versions the agent list: a change in any row, or in whether a row can
    /// jump, is a new revision.
    func publishAgents(at now: Duration) {
        guard agentRoster.report != nil else {
            publishedAgents = nil
            return
        }
        let shown = agentsShownByWindow()
        let agents = agentRoster.agents.map { agent in
            PublishedAgent(
                id: agentRoster.opaqueID(for: agent.key), key: agent.key, group: agent.group, name: agent.name,
                state: agent.state, waitingFor: agent.waitingFor, message: agent.message,
                stateChangedAt: agent.stateChangedAt, jumps: jumpTarget(forAgentKey: agent.key, shown: shown) != nil,
                ask: wireAsk(forAgent: agent.key)
            )
        }
        guard agents != publishedAgents?.agents else { return }
        agentRevision += 1
        publishedAgents = PublishedAgentList(version: SnapshotVersion(sessionID: sessionID, revision: agentRevision), agents: agents)
    }

    /// The list as it leaves the Mac, with each state's age measured now.
    func wireAgents(_ list: PublishedAgentList) -> AgentListUpdate {
        let now = wallClock()
        return AgentListUpdate(version: list.version, agents: list.agents.map { agent in
            Agent(
                id: agent.id, group: agent.group, name: agent.name, state: agent.state, waitingFor: agent.waitingFor,
                message: agent.message, stateAgeSeconds: Int64(max(0, now.timeIntervalSince(agent.stateChangedAt))),
                jumps: agent.jumps, ask: agent.ask
            )
        })
    }

    /// The map the iPad is sent: the last read with each workspace's name and
    /// each tile marked for the agents its window shows. Stale agent data marks nothing.
    func decorated(_ map: WorkspaceMap, at now: Duration) -> WorkspaceMap {
        let shown = agentRoster.isStale(at: now) ? [:] : agentsShownByWindow()
        // Worked out once per map, not per tile: a map can hold thousands of
        // tiles, and this runs on the main actor with every publish.
        let wanting = windowTitles.isEmpty ? [] : windowsWantingTitles
        let perDisplay = currentEvidence.perDisplayWorkspaces
        return WorkspaceMap(displays: map.displays.map { display in
            WorkspaceMapDisplay(id: display.id, name: display.name, size: display.size, workspaces: display.workspaces.map { workspace in
                let name = workspaceNames.name(
                    display: currentEvidence.durableDisplays[display.id], label: workspace.label, perDisplay: perDisplay
                )
                let named = workspace.named(name)
                    .acceptingTaps(rowName(for: .init(display: display.id, label: workspace.label)) != nil || workspace.acceptsTaps)
                return named.withTiles(workspace.tiles.map { tile in
                    guard let slot = tile.slotID,
                          let window = currentEvidence.windows[LiveMapTileKey(row: .init(display: display.id, label: workspace.label), slotID: slot)]
                    else { return tile.marked(nil).titled(nil) }
                    let titled = tile.titled(mapTitle(for: window, appName: tile.app?.name, wanting: wanting))
                    guard let keys = shown[window] else { return titled.marked(nil) }
                    let states = agentRoster.agents.filter { keys.contains($0.key) }.map(\.state)
                    return titled.marked(AgentMark.mostUrgent(among: states))
                })
            })
        }).movingWindows(movesWindows)
    }

    /// The agents each window of the source's processes shows. Without
    /// titles every window of those processes shows every agent. With titles
    /// and several windows of a process, a window shows only the agents the
    /// source says its title shows, and a window it cannot place shows none;
    /// if it can place no window of that process, every window shows them all.
    func agentsShownByWindow() -> [PhysicalWindowIdentity: Set<String>] {
        guard let report = agentRoster.report else { return [:] }
        // An agent shows in its own processes' windows when it names them,
        // else in the report's.
        func shownBy(_ agent: SourceAgent) -> Set<Int> { agent.processIDs ?? report.processIDs }
        let processes = report.agents.reduce(into: report.processIDs) { $0.formUnion(shownBy($1)) }
        var shown: [PhysicalWindowIdentity: Set<String>] = [:]
        let windows = Set(currentEvidence.windows.values).filter { processes.contains($0.app.pid) }
        for (app, appWindows) in Dictionary(grouping: windows, by: \.app) {
            let everyone = Set(report.agents.filter { shownBy($0).contains(app.pid) }.map(\.key))
            let placed = appWindows.count >= 2
                ? appWindows.map { ($0, windowTitles[$0].flatMap(report.agentKeys(shownByWindowTitled:))) }
                : []
            if placed.contains(where: { $0.1 != nil }) {
                for (window, keys) in placed { shown[window] = keys ?? [] }
            } else {
                for window in appWindows { shown[window] = everyone }
            }
        }
        return shown
    }

    /// The tile a jump to this agent switches to: a window that shows it,
    /// on a workspace that takes taps. The focused one first, then one on
    /// screen, then the first in the map's order.
    func jumpTarget(
        forAgentKey key: String, shown known: [PhysicalWindowIdentity: Set<String>]? = nil
    ) -> (tile: LiveMapTileKey, window: PhysicalWindowIdentity)? {
        guard let map = baseMap else { return nil }
        let shown = known ?? agentsShownByWindow()
        var candidates: [(tile: LiveMapTileKey, window: PhysicalWindowIdentity, onScreen: Bool)] = []
        for display in map.displays {
            for workspace in display.workspaces where workspace.acceptsTaps {
                for tile in workspace.tilesInReadingOrder where tile.app != nil {
                    guard let slot = tile.slotID else { continue }
                    let tileKey = LiveMapTileKey(row: .init(display: display.id, label: workspace.label), slotID: slot)
                    guard let window = currentEvidence.windows[tileKey], shown[window]?.contains(key) == true else { continue }
                    candidates.append((tileKey, window, workspace.isOnScreen))
                }
            }
        }
        let pick = candidates.first { $0.window == currentEvidence.focusedWindow }
            ?? candidates.first { $0.onScreen }
            ?? candidates.first
        return pick.map { ($0.tile, $0.window) }
    }
}
