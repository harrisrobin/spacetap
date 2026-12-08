import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// Stands in for Spaceman's command line. Records every command a tap sends,
/// so no test ever reaches the installed Spaceman.
actor TestTapCommands: SpacemanTapCommanding {
    enum Reply { case accept, refuse, stall }

    private(set) var sent: [SpacemanTapCommand] = []
    private var reply: Reply = .accept
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var stalled: [CheckedContinuation<Void, Never>] = []

    func answer(with reply: Reply) { self.reply = reply }

    func run(_ command: SpacemanTapCommand) async throws {
        sent.append(command)
        let ready = waiters.filter { sent.count >= $0.0 }
        waiters.removeAll { sent.count >= $0.0 }
        ready.forEach { $0.1.resume() }
        switch reply {
        case .accept: return
        case .refuse: throw SpacemanCLIError.commandFailed("automatic tiling is paused")
        case .stall: await withCheckedContinuation { stalled.append($0) }
        }
    }

    func waitForCommands(_ count: Int) async {
        guard sent.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

/// Spaceman's live state as a tap watches it, answered by the test one read
/// at a time: the quick baseline before the command, then each observation.
actor TestTapObserver: TapObserving {
    private enum Pending {
        case baseline(CheckedContinuation<TapBaseline, Error>)
        case observation(CheckedContinuation<TapObservation, Error>)
    }

    /// Whether numbered rows are named through a window, as with per-display workspaces on.
    private let perDisplay: Bool
    private var pending: [Pending] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var count = 0

    init(perDisplay: Bool = false) { self.perDisplay = perDisplay }

    func baseline() async throws -> TapBaseline {
        try await withCheckedThrowingContinuation { enqueue(.baseline($0)) }
    }

    func observe() async throws -> TapObservation {
        try await withCheckedThrowingContinuation { enqueue(.observation($0)) }
    }

    private func enqueue(_ request: Pending) {
        count += 1
        pending.append(request)
        let ready = waiters.filter { count >= $0.0 }
        waiters.removeAll { count >= $0.0 }
        ready.forEach { $0.1.resume() }
    }

    /// Waits until this many reads, baseline included, have been asked for.
    func waitForObservation(_ expected: Int) async {
        guard count < expected else { return }
        await withCheckedContinuation { waiters.append((expected, $0)) }
    }

    /// Answers the oldest waiting read with this map, its windows and Spaceman's last error.
    func answer(
        _ map: WorkspaceMap,
        windows: [LiveMapTileKey: PhysicalWindowIdentity]? = nil,
        focused: PhysicalWindowIdentity? = nil,
        lastError: String? = nil,
        placements: [PhysicalWindowIdentity: LiveMapRowKey]? = nil
    ) {
        guard !pending.isEmpty else {
            Issue.record("No tap read is waiting")
            return
        }
        switch pending.removeFirst() {
        case let .baseline(continuation):
            continuation.resume(returning: TapBaseline(lastError: lastError, live: TapLiveView(map: map)))
        case let .observation(continuation):
            var evidence = map.testEvidence(perDisplay: perDisplay)
            if let windows { evidence.windows = windows }
            if let placements { evidence.placements = placements }
            evidence.focusedWindow = focused
            continuation.resume(returning: .init(read: LiveMapRead(map: map, evidence: evidence), lastError: lastError))
        }
    }

    /// Fails the oldest waiting read, as an unreachable Spaceman would.
    func fail() {
        guard !pending.isEmpty else {
            Issue.record("No tap read is waiting")
            return
        }
        switch pending.removeFirst() {
        case let .baseline(continuation): continuation.resume(throwing: TestHealthError.failed)
        case let .observation(continuation): continuation.resume(throwing: TestHealthError.failed)
        }
    }
}

/// A window identity a test can name by number.
nonisolated func testWindow(_ number: UInt32) -> PhysicalWindowIdentity {
    PhysicalWindowIdentity(app: AppIncarnation(pid: 1, launchedAt: 1), windowID: number)
}

nonisolated extension WorkspaceMap {
    /// The windows a test map stands for: each tile with a slot holds window
    /// number equal to its slot.
    var testWindows: [LiveMapTileKey: PhysicalWindowIdentity] {
        var windows: [LiveMapTileKey: PhysicalWindowIdentity] = [:]
        for display in displays {
            for workspace in display.workspaces {
                for tile in workspace.tiles where tile.app != nil {
                    guard let slot = tile.slotID else { continue }
                    windows[.init(row: .init(display: display.id, label: workspace.label), slotID: slot)] = testWindow(UInt32(slot))
                }
            }
        }
        return windows
    }

    /// The windows, and how each row that takes taps is named: through its
    /// first window when per-display workspaces name numbered rows that way,
    /// otherwise by its label.
    func testEvidence(perDisplay: Bool = false) -> LiveMapEvidence {
        var evidence = LiveMapEvidence(windows: testWindows)
        for (key, window) in testWindows { evidence.placements[window] = key.row }
        for display in displays {
            for workspace in display.workspaces where workspace.acceptsTaps {
                let key = LiveMapRowKey(display: display.id, label: workspace.label)
                if perDisplay, Int(workspace.label) != nil {
                    guard let slot = workspace.tilesInReadingOrder.first(where: { $0.app != nil })?.slotID else { continue }
                    evidence.rowNames[key] = .window(testWindow(UInt32(slot)))
                } else {
                    evidence.rowNames[key] = .label
                }
            }
        }
        return evidence
    }
}

/// Two displays with per-display workspaces on. Rows with a window take taps
/// through it; the empty Workspace 3 on each display is view only.
nonisolated func perDisplayTestMap(mainOnScreen: String, sideOnScreen: String = "1") -> WorkspaceMap {
    func tile(_ slot: UInt64, _ app: String, x: Double) -> WorkspaceMapTile {
        .init(slotID: slot, app: .init(name: app, iconKey: nil), frame: .init(x: x, y: 0, width: 0.5, height: 1), isFocused: false)
    }
    let main: [String: [WorkspaceMapTile]] = ["1": [tile(11, "Mail", x: 0)], "2": [tile(21, "Notes", x: 0)], "3": []]
    let side: [String: [WorkspaceMapTile]] = ["1": [tile(51, "Linear", x: 0)], "2": [tile(62, "Safari", x: 0.5), tile(61, "Safari", x: 0)], "3": []]
    return WorkspaceMap(displays: [
        .init(id: "display-main", name: "Studio", workspaces: ["1", "2", "3"].map { label in
            .init(label: label, tileDetailsAvailable: true, tiles: main[label]!, isOnScreen: label == mainOnScreen,
                  isFullscreenLayout: false, acceptsTaps: !main[label]!.isEmpty)
        }),
        .init(id: "display-side", name: "Side", workspaces: ["1", "2", "3"].map { label in
            .init(label: label, tileDetailsAvailable: true, tiles: side[label]!, isOnScreen: label == sideOnScreen,
                  isFullscreenLayout: false, acceptsTaps: !side[label]!.isEmpty)
        }),
    ])
}

/// A watched Mac at **Ready**, with the map the iPad holds.
@MainActor
struct TapDesk {
    let health: SpacemanHealthPresentation
    let source: TestHealthSource
    let clock: TestHealthClock
    let reader: TestMapReader
    let session: TestSessionSource
    let commands: TestTapCommands
    let observer: TestTapObserver
    let held: SnapshotVersion

    static func ready(
        with map: WorkspaceMap = testMap(onScreen: "1"),
        perDisplay: Bool = false,
        evidence: LiveMapEvidence? = nil,
        capabilities: Set<String> = [],
        freshness: Duration = .seconds(6)
    ) async throws -> TapDesk {
        let source = TestHealthSource()
        await source.report(capabilities: capabilities)
        let clock = TestHealthClock()
        let reader = TestMapReader()
        let session = TestSessionSource()
        let commands = TestTapCommands()
        let observer = TestTapObserver(perDisplay: perDisplay)
        let health = SpacemanHealthPresentation(
            source: source, clock: clock, workspaceFreshness: freshness, modeFreshnessBudget: freshness, mapFreshness: freshness,
            mapReader: reader, session: session, tapCommands: commands, tapObserver: observer
        )
        _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
        await reader.waitForRead(count: 1)
        await reader.finishRead(with: map, evidence: evidence ?? map.testEvidence(perDisplay: perDisplay))
        await waitForFinishedMapReads(1, in: health)
        await source.waitForWorkspaceProbe(count: 1)
        await source.completeHealthProbe()
        await waitForHealthStatus("Workspace state current", from: health)
        let reply = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
        let held = try #require(reply.mapUpdate?.version)
        return TapDesk(
            health: health, source: source, clock: clock, reader: reader, session: session,
            commands: commands, observer: observer, held: held
        )
    }

    func tap(_ target: TapTarget, id: UUID = UUID(), requestID: UInt64 = 3, held: SnapshotVersion? = nil) -> Task<(TapOutcome, RemoteHealthReply), Never> {
        let request = TapRequest(tapID: id, requestID: requestID, heldMap: held ?? self.held, target: target)
        return Task { await health.remoteTapRequested(request, observerID: "ipad") }
    }

    func move(
        _ subject: MoveSubject, id: UUID = UUID(), requestID: UInt64 = 3, held: SnapshotVersion? = nil, observerID: String = "ipad"
    ) -> Task<(MoveOutcome, UUID?, RemoteHealthReply), Never> {
        let request = MoveRequest(moveID: id, requestID: requestID, heldMap: held ?? self.held, subject: subject)
        return Task { await health.remoteMoveRequested(request, observerID: observerID) }
    }

    func finish() { health.remoteAccessRevoked(observerID: "ipad") }
}
