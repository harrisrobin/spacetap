import Darwin
import Foundation
import SpaceTapCore
import Synchronization

/// Runs the `rex` command line. Every call passes `--autostart=false`, so the
/// companion never starts a Rex server. Output travels through pipes only:
/// what Rex prints names sessions and carries messages, and none of it is
/// written to disk or logged.
nonisolated protocol RexCommandRunning: Sendable {
    /// Whether `rex` is installed where the companion looks for it.
    var isInstalled: Bool { get }
    /// Runs one command and returns what it printed. Throws on a nonzero exit.
    func run(_ arguments: [String]) async throws -> Data
    /// Starts one long-lived command and yields each line it prints. Dropping
    /// the stream kills the process.
    func lines(_ arguments: [String]) -> AsyncThrowingStream<String, Error>
    /// Runs one command and returns only the last `bytes` it printed, so a
    /// long scrollback never sits in memory whole.
    func tail(_ arguments: [String], bytes: Int) async throws -> Data
}

extension RexCommandRunning {
    func tail(_ arguments: [String], bytes: Int) async throws -> Data {
        Data(try await run(arguments).suffix(bytes))
    }
}

nonisolated enum RexCLIError: Error, Equatable {
    case notInstalled
    case commandFailed
}

/// The installed `rex`, found the way the Spaceman command line is found:
/// in a short list of fixed places, since a menu-bar app has no shell path.
nonisolated struct RexCLI: RexCommandRunning {
    static let autostartOff = "--autostart=false"
    /// Bounds connecting and every request that is not a stream.
    static let timeout = "--timeout=3s"

    let executable: URL?

    init(executable: URL? = RexCLI.installedExecutable()) {
        self.executable = executable
    }

    static func installedExecutable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let candidates = [
            home.appending(path: "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"),
            URL(filePath: "/opt/homebrew/bin/rex"),
            URL(filePath: "/usr/local/bin/rex"),
            home.appending(path: ".local/bin/rex"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    var isInstalled: Bool { executable != nil }

    @concurrent
    func run(_ arguments: [String]) async throws -> Data {
        // Read to the end before waiting, so a large answer cannot fill the pipe and stall.
        try collect([Self.autostartOff, Self.timeout] + arguments) { $0.readDataToEndOfFile() }
    }

    @concurrent
    func tail(_ arguments: [String], bytes: Int) async throws -> Data {
        try collect([Self.autostartOff, Self.timeout] + arguments) { handle in
            var kept = Data()
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                kept.append(chunk)
                if kept.count > bytes * 2 { kept = Data(kept.suffix(bytes)) }
            }
            return Data(kept.suffix(bytes))
        }
    }

    /// Runs `rex` once and returns what `read` took from its output.
    ///
    /// A pipe's handle closes its descriptor only when it is freed, and
    /// Foundation hands it out autoreleased. The follower makes these calls
    /// back to back in one long task, on a thread whose autorelease pool is
    /// not drained between them, so each call used to leave its pipe open
    /// until the companion ran out of descriptors (#87). The pool frees what
    /// the call made, and both ends are closed outright as well. Tests pass
    /// their own `output` to see that it was closed.
    func collect(_ arguments: [String], through given: RexOutput? = nil, read: (FileHandle) throws -> Data) throws -> Data {
        guard let executable else { throw RexCLIError.notInstalled }
        return try autoreleasepool {
            let output = given ?? .pipe()
            defer { output.close() }
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = output.writing
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            // Only the child writes, so the output ends when it exits.
            try? output.writing.close()
            let data = try read(output.reading)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw RexCLIError.commandFailed }
            return data
        }
    }

    func lines(_ arguments: [String]) -> AsyncThrowingStream<String, Error> {
        lines(arguments, through: nil)
    }

    /// `lines`, reading from `given` when there is one. Tests pass their own
    /// to see that it was closed.
    func lines(_ arguments: [String], through given: RexOutput?) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        guard let executable else {
            continuation.finish(throwing: RexCLIError.notInstalled)
            return stream
        }
        // Each restart of `rex events` would otherwise leave its pipe open, as
        // `collect` explains.
        autoreleasepool {
            follow(executable, [Self.autostartOff] + arguments, through: given ?? .pipe(), into: continuation)
        }
        return stream
    }

    private func follow(
        _ executable: URL,
        _ arguments: [String],
        through output: RexOutput,
        into continuation: AsyncThrowingStream<String, Error>.Continuation
    ) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output.writing
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let buffer = Mutex(Data())
        // The handler alone reads and closes the read end, so the handle is
        // never closed under a read in progress. Ending the stream early kills
        // `rex`, and the end of its output still arrives here. The handler
        // holds the handle, which nothing else keeps, until it clears itself.
        output.reading.readabilityHandler = { _ in
            let handle = output.reading
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                try? handle.close()
                continuation.finish()
                return
            }
            let lines: [String] = buffer.withLock { pending in
                pending.append(chunk)
                var lines: [String] = []
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...newline)
                }
                return lines
            }
            lines.forEach { continuation.yield($0) }
        }
        // The stream ends at the end of the output, not when the process exits:
        // an exit can be seen before the last lines have been read from the pipe.
        continuation.onTermination = { _ in
            // `rex events` ignores an alarm, so it is killed outright.
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        do {
            try process.run()
            // Only the child writes, so the output ends when it exits.
            try? output.writing.close()
        } catch {
            // No output will ever arrive, so nothing else closes the pipe.
            output.reading.readabilityHandler = nil
            output.close()
            continuation.finish(throwing: error)
        }
    }
}

/// The two ends of the pipe a `rex` call writes its output to.
nonisolated struct RexOutput: Sendable {
    let reading: FileHandle
    let writing: FileHandle

    static func pipe() -> RexOutput {
        let pipe = Pipe()
        return RexOutput(reading: pipe.fileHandleForReading, writing: pipe.fileHandleForWriting)
    }

    /// Closes both ends. Closing an end already closed does nothing.
    func close() {
        try? reading.close()
        try? writing.close()
    }
}

/// What the companion knows of Rex: sessions, their tabs and panes, each
/// pane's program status records, and the connected apps. Built from Rex's
/// JSON, kept in memory only.
nonisolated struct RexDesk: Equatable, Sendable {
    struct Session: Equatable, Sendable {
        let id: String
        let label: String
    }

    struct Pane: Equatable, Sendable {
        let id: String
        let label: String
        let isTerminal: Bool
    }

    struct Tab: Equatable, Sendable {
        let id: String
        let label: String
        let panes: [Pane]
    }

    struct View: Equatable, Sendable {
        let activeTab: String?
        let tabs: [Tab]
    }

    struct Record: Equatable, Sendable {
        let state: String
        let kind: String?
        let title: String?
        let message: String?
        let updatedAt: Date
    }

    struct PaneKey: Hashable, Sendable {
        let session: String
        let pane: String

        var agentKey: String { "rex\u{1F}\(session)\u{1F}\(pane)" }
    }

    /// Where an agent lives, for a jump.
    struct Location: Equatable, Sendable {
        let session: String
        let tab: String
        let pane: String
    }

    static let terminalCreator = "com.superlogical.terminal"

    var sessions: [Session] = []
    var views: [String: View] = [:]
    /// Each pane's records by record ID; the root record's ID is empty.
    var records: [PaneKey: [String: Record]] = [:]
    /// The Rex apps on this Mac: each one's client ID by its process.
    var appClients: [Int: String] = [:]
    /// The processes of the Rex apps on this Mac.
    var appProcessIDs: Set<Int> { Set(appClients.keys) }
    /// Each pane's state and when it last changed, to say how long ago.
    var stateSince: [PaneKey: (state: String, since: Date)] = [:]

    static func == (left: RexDesk, right: RexDesk) -> Bool {
        left.sessions == right.sessions && left.views == right.views && left.records == right.records
            && left.appClients == right.appClients
            && left.stateSince.mapValues(\.state) == right.stateSince.mapValues(\.state)
            && left.stateSince.mapValues(\.since) == right.stateSince.mapValues(\.since)
    }

    // MARK: Reading Rex's JSON

    /// `rex ls --json`.
    static func sessions(from data: Data) -> [Session]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessions = object["sessions"] as? [[String: Any]] else { return nil }
        return sessions.compactMap { raw in
            guard let id = raw["session_id"] as? String else { return nil }
            return Session(id: id, label: raw["label"] as? String ?? "")
        }
    }

    /// `rex client ls --json`: the app clients connected from this Mac, each
    /// one's client ID by its process.
    static func appClients(from data: Data) -> [Int: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clients = object["clients"] as? [[String: Any]] else { return nil }
        var result: [Int: String] = [:]
        for raw in clients {
            guard (raw["info"] as? [String: Any])?["kind"] as? String == "app",
                  let principal = raw["principal"] as? [String: Any],
                  principal["transport"] as? String == "unix",
                  let pid = (principal["pid"] as? NSNumber)?.intValue, pid > 0,
                  let client = raw["client_id"] as? String else { continue }
            if result[pid] == nil { result[pid] = client }
        }
        return result
    }

    /// `rex api call -s S session.view`.
    static func view(from data: Data) -> View? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let windows = object["windows"] as? [[String: Any]] else { return nil }
        let tabs = windows.compactMap { window -> Tab? in
            guard let id = window["window_id"] as? String else { return nil }
            let panes = (window["layers"] as? [[String: Any]] ?? []).flatMap { layer in
                (layer["blocks"] as? [[String: Any]] ?? []).compactMap { block -> Pane? in
                    guard let id = block["block_id"] as? String else { return nil }
                    return Pane(
                        id: id, label: block["label"] as? String ?? "",
                        isTerminal: block["creator_name"] as? String == terminalCreator
                    )
                }
            }
            return Tab(id: id, label: window["label"] as? String ?? "", panes: panes)
        }
        return View(activeTab: object["active_window_id"] as? String, tabs: tabs)
    }

    /// `program_status`'s records by ID.
    static func records(from data: Data) -> [String: Record]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = object["records"] as? [[String: Any]] else { return nil }
        var result: [String: Record] = [:]
        for raw in records {
            guard let record = record(raw) else { continue }
            result[raw["id"] as? String ?? ""] = record
        }
        return result
    }

    static func record(_ raw: [String: Any]) -> Record? {
        guard let state = raw["state"] as? String,
              let updatedAt = (raw["updated_at"] as? String).flatMap(date) else { return nil }
        return Record(
            state: state, kind: raw["kind"] as? String,
            title: raw["title"] as? String, message: raw["msg"] as? String, updatedAt: updatedAt
        )
    }

    static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    // MARK: Changes

    mutating func setRecords(_ records: [String: Record], for key: PaneKey) {
        self.records[key] = records.isEmpty ? nil : records
        noteState(for: key)
    }

    /// A newer record replaces the one with its ID; an older one is ignored,
    /// so an event read before a fresh list cannot roll it back.
    mutating func update(_ record: Record, id: String, for key: PaneKey) {
        if let known = records[key]?[id], known.updatedAt > record.updatedAt { return }
        records[key, default: [:]][id] = record
        noteState(for: key)
    }

    mutating func remove(ids: [String], for key: PaneKey) {
        ids.forEach { records[key]?[$0] = nil }
        if records[key]?.isEmpty == true { records[key] = nil }
        noteState(for: key)
    }

    private mutating func noteState(for key: PaneKey) {
        guard let newest = newestRecord(for: key) else {
            stateSince[key] = nil
            return
        }
        if stateSince[key]?.state != newest.state {
            stateSince[key] = (newest.state, newest.updatedAt)
        }
    }

    /// The pane's newest record: what the program last said about itself.
    func newestRecord(for key: PaneKey) -> Record? {
        records[key]?.values.max { $0.updatedAt < $1.updatedAt }
    }

    /// Terminal panes of a session that a list of records should be read for.
    func terminalPanes(in session: String) -> [PaneKey] {
        (views[session]?.tabs ?? []).flatMap(\.panes).filter(\.isTerminal).map { PaneKey(session: session, pane: $0.id) }
    }

    /// Forgets records of panes no longer in any view.
    mutating func prune() {
        let known = Set(sessions.flatMap { session in
            (views[session.id]?.tabs ?? []).flatMap(\.panes).map { PaneKey(session: session.id, pane: $0.id) }
        })
        records = records.filter { known.contains($0.key) }
        stateSince = stateSince.filter { known.contains($0.key) }
        views = views.filter { id, _ in sessions.contains { $0.id == id } }
    }

    // MARK: The report

    /// Every pane that reports a program status is an agent. Group is the
    /// session's label and name the tab's, with the pane's label added only
    /// where two agents would read the same.
    var report: AgentSourceReport {
        struct Draft {
            let key: PaneKey
            let session: Session
            let tab: Tab
            let pane: Pane
            let record: Record
        }
        var drafts: [Draft] = []
        for session in sessions {
            for tab in views[session.id]?.tabs ?? [] {
                for pane in tab.panes {
                    let key = PaneKey(session: session.id, pane: pane.id)
                    guard let record = newestRecord(for: key) else { continue }
                    drafts.append(Draft(key: key, session: session, tab: tab, pane: pane, record: record))
                }
            }
        }
        func group(_ draft: Draft) -> String { draft.session.label.isEmpty ? "Rex" : draft.session.label }
        func tabName(_ draft: Draft) -> String { draft.tab.label.isEmpty ? "Tab" : draft.tab.label }
        var names = drafts.map(tabName)
        let readings = zip(drafts, names).map { "\(group($0))\u{1F}\($1)" }
        for index in drafts.indices where readings.filter({ $0 == readings[index] }).count > 1 {
            let pane = drafts[index].pane.label
            if !pane.isEmpty { names[index] += " · \(pane)" }
        }
        // Whatever still reads the same is numbered, so no two agents ever do.
        var seen: [String: Int] = [:]
        for index in drafts.indices {
            let reading = "\(group(drafts[index]))\u{1F}\(names[index])"
            let count = seen[reading, default: 0] + 1
            seen[reading] = count
            if count > 1 { names[index] += " \(count)" }
        }
        let agents = zip(drafts, names).map { draft, name in
            let record = draft.record
            let state: Agent.State? = switch record.state {
            case "blocked": .waiting
            case "error": .failed
            case "done": .done
            case "working": .working
            default: nil
            }
            let waitingFor: Agent.WaitingFor? = switch record.kind {
            case "permission": .permission
            case "question": .question
            case "auth": .login
            default: nil
            }
            let message = [record.message, record.title]
                .compactMap { $0.map(Agent.oneLine) }.first { !$0.isEmpty }
            return SourceAgent(
                key: draft.key.agentKey, group: group(draft), name: name, state: state, waitingFor: waitingFor,
                message: message, stateChangedAt: stateSince[draft.key]?.since ?? record.updatedAt, pane: draft.pane.id
            )
        }
        // Rex's one window shows the selected session's active tab and calls
        // itself “<tab> - <session>”. A title two sessions would share places nothing.
        var titles: [String: Set<String>] = [:]
        var ambiguous: Set<String> = []
        for session in sessions {
            guard let view = views[session.id], let active = view.tabs.first(where: { $0.id == view.activeTab }) else { continue }
            let title = "\(active.label) - \(session.label)"
            if titles[title] != nil { ambiguous.insert(title) }
            titles[title] = Set(drafts.filter { $0.session.id == session.id }.map(\.key.agentKey))
        }
        ambiguous.forEach { titles[$0] = nil }
        return AgentSourceReport(agents: agents, processIDs: appProcessIDs, windowTitles: titles)
    }

    func location(ofAgent key: String) -> Location? {
        for session in sessions {
            for tab in views[session.id]?.tabs ?? [] {
                for pane in tab.panes where PaneKey(session: session.id, pane: pane.id).agentKey == key {
                    return Location(session: session.id, tab: tab.id, pane: pane.id)
                }
            }
        }
        return nil
    }
}

/// What one line of `rex events --all --json` asks the source to do.
nonisolated enum RexEvent: Equatable, Sendable {
    case records(RexDesk.PaneKey, [String: RexDesk.Record])
    case recordChanged(RexDesk.PaneKey, id: String, RexDesk.Record)
    case recordsRemoved(RexDesk.PaneKey, ids: [String])
    /// A session's tabs, panes or labels may have changed.
    case viewChanged(session: String)
    /// Sessions came, went or moved.
    case sessionsChanged
    /// Apps connected or left.
    case clientsChanged
    case ignored

    init(line: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = object["type"] as? String else {
            self = .ignored
            return
        }
        let payload = object["payload"] as? [String: Any] ?? [:]
        switch type {
        case "session_created", "session_destroyed", "session_moved":
            self = .sessionsChanged
        case "client_joined", "client_left", "client_changed":
            self = .clientsChanged
        case "session_event":
            guard let session = payload["session_id"] as? String,
                  let event = payload["event"] as? [String: Any],
                  let eventType = event["type"] as? String else {
                self = .ignored
                return
            }
            switch eventType {
            case "block_event":
                self = Self.blockEvent(event["payload"] as? [String: Any] ?? [:], session: session)
            case "client_connected", "client_disconnected":
                self = .ignored
            default:
                self = .viewChanged(session: session)
            }
        default:
            self = .ignored
        }
    }

    private static func blockEvent(_ payload: [String: Any], session: String) -> RexEvent {
        guard let pane = payload["block_id"] as? String, let name = payload["name"] as? String,
              name.hasPrefix("program_status") else { return .ignored }
        let key = RexDesk.PaneKey(session: session, pane: pane)
        let body = payload["payload"] as? [String: Any] ?? [:]
        switch name {
        case "program_status_changed":
            guard let raw = body["record"] as? [String: Any], let record = RexDesk.record(raw) else { return .ignored }
            return .recordChanged(key, id: body["id"] as? String ?? raw["id"] as? String ?? "", record)
        case "program_status_removed":
            return .recordsRemoved(key, ids: body["ids"] as? [String] ?? [])
        default:
            // Any other status event that lists every record replaces them all.
            guard let raws = body["records"] as? [[String: Any]] else { return .ignored }
            var records: [String: RexDesk.Record] = [:]
            for raw in raws { if let record = RexDesk.record(raw) { records[raw["id"] as? String ?? ""] = record } }
            return .records(key, records)
        }
    }
}

/// The Rex **source**. It lists once, then follows `rex events --all --json`
/// in one long-lived process, restarted after 1 second and then up to 30 when
/// it ends, until nobody follows it. It never starts a Rex server, and does
/// nothing when `rex` is not installed.
nonisolated struct RexAgentSource: AgentSource {
    static let shortestBackoff: Duration = .seconds(1)
    static let longestBackoff: Duration = .seconds(30)

    let runner: any RexCommandRunning
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> ContinuousClock.Instant
    /// The latest desk, for a jump. In memory only.
    private let latest = LatestRexDesk()

    init(
        runner: any RexCommandRunning = RexCLI(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.runner = runner
        self.sleep = sleep
        self.now = now
    }

    func follow() -> AsyncStream<AgentSourceEvent> {
        let (stream, continuation) = AsyncStream<AgentSourceEvent>.makeStream()
        guard runner.isInstalled else {
            continuation.finish()
            return stream
        }
        let task = Task { @concurrent [runner, sleep, now, latest] in
            await RexFollower(runner: runner, sleep: sleep, now: now, latest: latest).run(continuation)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Shows the agent in the Rex app on this Mac: selects its session and
    /// tab in the app whose process is `pid`, then focuses its pane. Selecting
    /// needs Rex's Remote Control setting; without it this throws. The app's
    /// client is the one the follower knows, so a jump makes two calls inside
    /// its 2 seconds; only a process it does not know yet is looked up. A
    /// known client that is refused may be stale, as when the app reconnected
    /// before the follower heard: it is looked up once and, if it changed,
    /// selected again, inside the same jump.
    @concurrent
    func show(agentKey: String, inProcess pid: Int) async throws {
        guard let desk = latest.desk, let location = desk.location(ofAgent: agentKey) else { throw RexCLIError.commandFailed }
        func lookUp() async throws -> String? {
            RexDesk.appClients(from: try await runner.run(["client", "ls", "--json"]))?[pid]
        }
        func select(in client: String) async throws {
            _ = try await runner.run([
                "-C", client, "do", "session.select", "session_id=\(location.session)", "window_id=\(location.tab)",
            ])
        }
        if let known = desk.appClients[pid] {
            do {
                try await select(in: known)
            } catch {
                guard let fresh = try await lookUp(), fresh != known else { throw error }
                try await select(in: fresh)
            }
        } else {
            guard let fresh = try await lookUp() else { throw RexCLIError.commandFailed }
            try await select(in: fresh)
        }
        _ = try await runner.run(["focus", "-s", location.session, location.pane])
    }

    /// The most a screen read keeps: the end of the scrollback, where the last lines are.
    static let screenTail = 32_768

    /// The agent's pane as text: `rex capture` with soft-wrapped lines joined
    /// and trailing blank lines dropped. Read through a pipe, never kept.
    @concurrent
    func screenText(agentKey: String) async throws -> String {
        guard let location = latest.desk?.location(ofAgent: agentKey) else { throw RexCLIError.commandFailed }
        let data = try await runner.tail(
            ["capture", "-s", location.session, "-b", location.pane, "--trim", "--unwrap"], bytes: Self.screenTail
        )
        return String(decoding: data, as: UTF8.self)
    }
}

nonisolated final class LatestRexDesk: Sendable {
    private let value = Mutex<RexDesk?>(nil)

    var desk: RexDesk? { value.withLock { $0 } }

    func set(_ desk: RexDesk?) { value.withLock { $0 = desk } }
}

/// One run of following Rex: list, then apply each event, restarting the
/// event stream with a backoff whenever it ends.
nonisolated struct RexFollower {
    let runner: any RexCommandRunning
    let sleep: @Sendable (Duration) async throws -> Void
    let now: @Sendable () -> ContinuousClock.Instant
    let latest: LatestRexDesk

    /// A stream that ran this long earns the next restart the shortest wait.
    static let settled: Duration = .seconds(30)

    func run(_ output: AsyncStream<AgentSourceEvent>.Continuation) async {
        var backoff = RexAgentSource.shortestBackoff
        var reported = false
        while !Task.isCancelled {
            let startedAt = now()
            // Follow first, then list, so nothing that happens in between is
            // missed. The reader owns the process: cancelling it kills `rex`.
            let (events, feed) = AsyncStream<String>.makeStream()
            let lines = runner.lines(["events", "--all", "--json"])
            let reader = Task {
                do { for try await line in lines { feed.yield(line) } } catch {}
                feed.finish()
            }
            do {
                var desk = try await list()
                latest.set(desk)
                output.yield(.report(desk.report))
                reported = true
                for await line in events {
                    guard !Task.isCancelled else { break }
                    let before = desk.report
                    await apply(RexEvent(line: line), to: &desk)
                    latest.set(desk)
                    let after = desk.report
                    if after != before { output.yield(.report(after)) }
                }
            } catch {}
            reader.cancel()
            guard !Task.isCancelled else {
                latest.set(nil)
                return
            }
            if reported {
                output.yield(.lost)
                reported = false
            }
            if now() - startedAt >= Self.settled { backoff = RexAgentSource.shortestBackoff }
            do { try await sleep(backoff) } catch { return }
            backoff = min(RexAgentSource.longestBackoff, backoff * 2)
        }
    }

    /// Sessions, the app clients, each session's tabs and panes, and every
    /// terminal pane's program status.
    func list() async throws -> RexDesk {
        var desk = RexDesk()
        guard let sessions = RexDesk.sessions(from: try await runner.run(["ls", "--json"])) else {
            throw RexCLIError.commandFailed
        }
        desk.sessions = sessions
        desk.appClients = RexDesk.appClients(from: try await runner.run(["client", "ls", "--json"])) ?? [:]
        for session in sessions { await review(session.id, in: &desk) }
        return desk
    }

    /// Reads one session's tabs and panes. When the read fails, the session
    /// is dropped only if Rex no longer lists it; a session that was only slow
    /// to answer keeps what was known of it. Either way the stream goes on, so
    /// closing a session never makes the list stale.
    private func review(_ session: String, in desk: inout RexDesk) async {
        guard let data = try? await runner.run(["api", "call", "-s", session, "session.view"]),
              let view = RexDesk.view(from: data) else {
            if let listed = try? await runner.run(["ls", "--json"]), let sessions = RexDesk.sessions(from: listed),
               !sessions.contains(where: { $0.id == session }) {
                desk.sessions = sessions
                desk.prune()
            }
            return
        }
        let known = Set(desk.terminalPanes(in: session))
        desk.views[session] = view
        // Panes already followed keep their records; new ones are read once.
        for key in desk.terminalPanes(in: session) where !known.contains(key) {
            await readRecords(key, into: &desk)
        }
        desk.prune()
    }

    /// Reads one pane's records. A pane that closed, or does not answer,
    /// reports nothing until an event says otherwise.
    private func readRecords(_ key: RexDesk.PaneKey, into desk: inout RexDesk) async {
        let data = try? await runner.run(["block", "call", "-s", key.session, "-b", key.pane, "program_status"])
        desk.setRecords(data.flatMap(RexDesk.records(from:)) ?? [:], for: key)
    }

    private func apply(_ event: RexEvent, to desk: inout RexDesk) async {
        switch event {
        case let .records(key, records):
            desk.setRecords(records, for: key)
        case let .recordChanged(key, id, record):
            desk.update(record, id: id, for: key)
        case let .recordsRemoved(key, ids):
            desk.remove(ids: ids, for: key)
        case let .viewChanged(session):
            if desk.sessions.contains(where: { $0.id == session }) {
                await review(session, in: &desk)
            } else {
                // A session the desk does not know yet: list the sessions again.
                await apply(.sessionsChanged, to: &desk)
            }
        case .sessionsChanged:
            // A failed list keeps the sessions known; the next event lists again.
            guard let data = try? await runner.run(["ls", "--json"]), let sessions = RexDesk.sessions(from: data) else { return }
            let known = Set(desk.sessions.map(\.id))
            desk.sessions = sessions
            for session in sessions where !known.contains(session.id) { await review(session.id, in: &desk) }
            desk.prune()
        case .clientsChanged:
            if let data = try? await runner.run(["client", "ls", "--json"]), let clients = RexDesk.appClients(from: data) {
                desk.appClients = clients
            }
        case .ignored:
            break
        }
    }
}
