import Foundation
import Synchronization
@testable import SpaceTapCompanion

/// Stands in for the `rex` command line with output written by hand. No test
/// talks to a running Rex. Every name here is invented.
nonisolated final class FakeRexRunner: RexCommandRunning {
    private struct State {
        var outputs: [String: Data] = [:]
        var calls: [[String]] = []
        var streams: [AsyncThrowingStream<String, Error>.Continuation] = []
        var stopped = 0
        var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    }

    let isInstalled: Bool
    private let state = Mutex(State())

    init(installed: Bool = true, outputs: [String: String] = [:]) {
        isInstalled = installed
        state.withLock { $0.outputs = outputs.mapValues { Data($0.utf8) } }
    }

    var calls: [[String]] { state.withLock { $0.calls } }
    var streamsStarted: Int { state.withLock { $0.streams.count } }
    var streamsStopped: Int { state.withLock { $0.stopped } }

    func setOutput(_ output: String, for command: String) {
        state.withLock { $0.outputs[command] = Data(output.utf8) }
    }

    func removeOutput(for command: String) {
        state.withLock { $0.outputs[command] = nil }
    }

    func run(_ arguments: [String]) async throws -> Data {
        let output = state.withLock { state -> Data? in
            state.calls.append(arguments)
            return state.outputs[arguments.joined(separator: " ")]
        }
        guard let output else { throw RexCLIError.commandFailed }
        return output
    }

    func lines(_ arguments: [String]) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        continuation.onTermination = { _ in self.noteStopped() }
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.calls.append(arguments)
            state.streams.append(continuation)
            let ready = state.waiters.filter { state.streams.count >= $0.0 }.map(\.1)
            state.waiters.removeAll { state.streams.count >= $0.0 }
            return ready
        }
        ready.forEach { $0.resume() }
        return stream
    }

    private func noteStopped() { state.withLock { $0.stopped += 1 } }

    /// Waits until this many event streams have been started.
    func waitForStreams(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Bool in
                if state.streams.count >= count { return true }
                state.waiters.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    /// Prints a line on the latest event stream.
    func send(_ line: String) {
        _ = state.withLock { $0.streams.last }?.yield(line)
    }

    /// Ends the latest event stream, as when the Rex server goes away.
    func endStream() {
        state.withLock { $0.streams.last }?.finish()
    }
}

/// Holds each backoff until the test lets it pass, and records how long it was.
actor TestBackoff {
    private(set) var requested: [Duration] = []
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        let ready = waiters.filter { requested.count >= $0.0 }
        waiters.removeAll { requested.count >= $0.0 }
        ready.forEach { $0.1.resume() }
        await withCheckedContinuation { sleepers.append($0) }
        try Task.checkCancellation()
    }

    func waitForSleeps(_ count: Int) async {
        guard requested.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func release() {
        sleepers.forEach { $0.resume() }
        sleepers = []
    }
}

/// Rex output for an invented desk, built by hand.
nonisolated enum RexFixture {
    static func sessions(_ sessions: [(id: String, label: String)]) -> String {
        json(["sessions": sessions.map { ["session_id": $0.id, "label": $0.label] }])
    }

    static func clients(appPID: Int?, remoteAppPID: Int? = nil) -> String {
        var clients: [[String: Any]] = [
            ["client_id": "client:cli", "info": ["kind": "cli", "name": "rex", "platform": "macos"],
             "principal": ["kind": "peer", "transport": "unix", "pid": 4_001]],
        ]
        if let appPID {
            clients.append(["client_id": "client:app", "info": ["kind": "app", "name": "Rex", "platform": "macos"],
                            "principal": ["kind": "peer", "transport": "unix", "pid": appPID]])
        }
        if let remoteAppPID {
            clients.append(["client_id": "client:far", "info": ["kind": "app", "name": "Rex", "platform": "ios"],
                            "principal": ["kind": "peer", "transport": "tcp", "pid": remoteAppPID]])
        }
        return json(["clients": clients])
    }

    struct Pane {
        let id: String
        var label = ""
        var terminal = true
    }

    struct Tab {
        let id: String
        let label: String
        let panes: [Pane]
    }

    static func view(session: String, label: String, active: String? = nil, tabs: [Tab]) -> String {
        json([
            "revision": 1, "session_id": session, "label": label,
            "active_window_id": active ?? tabs.first?.id ?? "",
            "windows": tabs.map { tab in
                [
                    "window_id": tab.id, "label": tab.label, "focused_block_id": tab.panes.first?.id ?? "",
                    "layers": [[
                        "layer_id": "layer:\(tab.id)", "kind": "tiled", "bounds": [0, 0, 80, 24],
                        "blocks": tab.panes.map { pane in
                            ["block_id": pane.id, "label": pane.label,
                             "creator_name": pane.terminal ? "com.superlogical.terminal" : "com.superlogical.fs",
                             "flavor": "shell", "host_id": "host:1", "owner": "client:app"]
                        },
                    ]],
                ] as [String: Any]
            },
        ])
    }

    static func record(
        _ state: String, id: String? = nil, kind: String? = nil, title: String? = nil, msg: String? = nil,
        at time: String = "2026-12-08T10:00:00.000Z"
    ) -> [String: Any] {
        var record: [String: Any] = ["state": state, "updated_at": time, "app": "assistant", "effective_app": "assistant"]
        if let id { record["id"] = id }
        if let kind { record["kind"] = kind }
        if let title { record["title"] = title }
        if let msg { record["msg"] = msg }
        return record
    }

    static func status(_ records: [[String: Any]]) -> String {
        json(["records": records])
    }

    static func changed(session: String, pane: String, _ record: [String: Any]) -> String {
        json([
            "type": "session_event",
            "payload": ["session_id": session, "event": [
                "type": "block_event",
                "payload": ["block_id": pane, "creator_name": "com.superlogical.terminal", "name": "program_status_changed",
                            "payload": ["id": record["id"] ?? "", "record": record, "reason": "report"]],
            ]],
        ])
    }

    static func removed(session: String, pane: String, ids: [String]) -> String {
        json([
            "type": "session_event",
            "payload": ["session_id": session, "event": [
                "type": "block_event",
                "payload": ["block_id": pane, "creator_name": "com.superlogical.terminal", "name": "program_status_removed",
                            "payload": ["ids": ids, "reason": "exit"]],
            ]],
        ])
    }

    static func viewChanged(session: String) -> String {
        json(["type": "session_event", "payload": ["session_id": session, "event": ["type": "session_view_changed", "payload": ["revision": 2]]]])
    }

    static func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// Two sessions: “api” with two tabs, one of them holding two agents, and
    /// “web” with one agent and a pane that never reported.
    static func desk() -> FakeRexRunner {
        let runner = FakeRexRunner(outputs: [
            "ls --json": sessions([("session:api", "api"), ("session:web", "web")]),
            "client ls --json": clients(appPID: 777, remoteAppPID: 888),
            "api call -s session:api session.view": view(session: "session:api", label: "api", tabs: [
                Tab(id: "window:auth", label: "auth", panes: [Pane(id: "block:a1"), Pane(id: "block:files", terminal: false)]),
                Tab(id: "window:migrate", label: "migrate", panes: [Pane(id: "block:m1", label: "left"), Pane(id: "block:m2", label: "right")]),
            ]),
            "api call -s session:web session.view": view(session: "session:web", label: "web", tabs: [
                Tab(id: "window:checkout", label: "checkout", panes: [Pane(id: "block:w1"), Pane(id: "block:w2")]),
            ]),
            "block call -s session:api -b block:a1 program_status": status([
                record("blocked", kind: "permission", title: "Bash", msg: "Wants to run a command", at: "2026-12-08T10:00:00.000Z"),
            ]),
            "block call -s session:api -b block:m1 program_status": status([record("working", msg: "Running migrations")]),
            "block call -s session:api -b block:m2 program_status": status([record("idle", title: "Waiting for input")]),
            "block call -s session:web -b block:w1 program_status": status([record("done", msg: "Opened pull request 212")]),
            "block call -s session:web -b block:w2 program_status": status([]),
        ])
        return runner
    }
}
