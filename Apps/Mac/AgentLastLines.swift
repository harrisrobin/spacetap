import Foundation
import SpaceTapCore

/// The owner's console settings in the companion's menu, both off until turned on.
nonisolated enum ConsoleSettings {
    static let lastLinesKey = "sendAgentsLastLines"
    static let answersKey = "answerAgentsFromIPad"

    static var current: ConsoleFeatures {
        ConsoleFeatures(
            lastLines: UserDefaults.standard.bool(forKey: lastLinesKey),
            answers: UserDefaults.standard.bool(forKey: answersKey)
        )
    }

    static func setLastLines(_ on: Bool) { UserDefaults.standard.set(on, forKey: lastLinesKey) }
    static func setAnswers(_ on: Bool) { UserDefaults.standard.set(on, forKey: answersKey) }
}

extension SpacemanHealthPresentation {
    /// How often an agent's screen is read while an iPad asks for it.
    static let screenReadInterval: Duration = .seconds(1)

    /// One agent's **last lines** for a paired iPad, held until they differ
    /// from what it shows or its wait ends. Only with the setting on, only
    /// while that iPad is watching, the panel can be **Ready** and the Mac is
    /// unlocked; the screen is read once a second while asked, and not at all otherwise.
    func remoteLastLinesRequested(_ request: LastLinesRequest, observerID: String) async -> LastLinesReply {
        let arrivedAt = await clock.now()
        let holdEnd = arrivedAt + request.wait
        let unavailable = LastLinesReply(state: .unavailable, agentID: request.agentID)
        while true {
            guard consoleSettings().lastLines else { return LastLinesReply(state: .off, agentID: request.agentID) }
            var now = await clock.now()
            await checkSession(at: now)
            guard let key = linesAgentKey(request.agentID, observerID: observerID, at: now),
                  let lines = await screenLines(agentKey: key, at: now) else { return unavailable }
            // The read took time: everything is checked again before a line leaves.
            now = await clock.now()
            await checkSession(at: now)
            guard consoleSettings().lastLines else { return LastLinesReply(state: .off, agentID: request.agentID) }
            guard linesAgentKey(request.agentID, observerID: observerID, at: now) == key else { return unavailable }
            if LastLines.digest(lines) != request.held || now >= holdEnd {
                return LastLinesReply(state: .lines, agentID: request.agentID, lines: lines)
            }
            let readAt = screenReads[key]?.readAt ?? now
            try? await clock.sleep(until: min(holdEnd, readAt + Self.screenReadInterval))
        }
    }

    /// The agent's key when its lines may leave the Mac for this iPad now.
    private func linesAgentKey(_ id: String, observerID: String, at now: Duration) -> String? {
        guard !macLocked, hasRemoteWatcher(observerID), readyForTaps(at: now), agentSource != nil else { return nil }
        return agentRoster.key(forOpaqueID: id)
    }

    /// The agent's lines, read through its source at most once a second.
    private func screenLines(agentKey key: String, at now: Duration) async -> [String]? {
        screenReads = screenReads.filter { now < $0.value.readAt + Self.screenReadInterval * 2 }
        if let read = screenReads[key], now < read.readAt + Self.screenReadInterval { return read.lines }
        guard let agentSource, let text = try? await agentSource.screenText(agentKey: key) else { return nil }
        let lines = LastLines.from(screen: text)
        // A lock during the read drops what it found.
        guard !macLocked else { return nil }
        screenReads[key] = (lines, now)
        return lines
    }

    /// A console setting changed in the menu: held requests answer with it.
    func consoleSettingsChanged() {
        if !consoleSettings().lastLines { screenReads = [:] }
        // Turning answers off stops asks reaching the iPad at once.
        if !consoleSettings().answers { withdrawAllAsks() }
        Task { asksChanged(at: await clock.now()) }
    }
}
