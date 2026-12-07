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

/// Spaceman's live state as a tap watches it, answered by the test one read at a time.
actor TestTapObserver: TapObserving {
    private var continuations: [CheckedContinuation<TapObservation, Error>] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var count = 0

    func observe() async throws -> TapObservation {
        try await withCheckedThrowingContinuation { continuation in
            count += 1
            continuations.append(continuation)
            let ready = waiters.filter { count >= $0.0 }
            waiters.removeAll { count >= $0.0 }
            ready.forEach { $0.1.resume() }
        }
    }

    func waitForObservation(_ expected: Int) async {
        guard count < expected else { return }
        await withCheckedContinuation { waiters.append((expected, $0)) }
    }

    /// Answers the oldest waiting read with this map, its windows and Spaceman's last error.
    func answer(
        _ map: WorkspaceMap,
        windows: [LiveMapTileKey: PhysicalWindowIdentity]? = nil,
        focused: PhysicalWindowIdentity? = nil,
        lastError: String? = nil
    ) {
        guard !continuations.isEmpty else {
            Issue.record("No tap observation is waiting")
            return
        }
        let evidence = LiveMapEvidence(windows: windows ?? map.testWindows, focusedWindow: focused)
        continuations.removeFirst().resume(returning: .init(read: LiveMapRead(map: map, evidence: evidence), lastError: lastError))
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
}

/// Two displays with per-display workspaces on: the main display's rows take
/// taps, the side display's numbered rows are view only.
func perDisplayTestMap(mainOnScreen: String, sideOnScreen: String = "1") -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(id: "display-main", name: "Studio", workspaces: ["1", "2", "3"].map { label in
            .init(label: label, tileDetailsAvailable: true, tiles: [], isOnScreen: label == mainOnScreen, isFullscreenLayout: false)
        }),
        .init(id: "display-side", name: "Side", workspaces: ["1", "2", "3"].map { label in
            .init(label: label, tileDetailsAvailable: true, tiles: [], isOnScreen: label == sideOnScreen,
                  isFullscreenLayout: false, acceptsTaps: false)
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

    static func ready(with map: WorkspaceMap = testMap(onScreen: "1")) async throws -> TapDesk {
        let source = TestHealthSource()
        let clock = TestHealthClock()
        let reader = TestMapReader()
        let session = TestSessionSource()
        let commands = TestTapCommands()
        let observer = TestTapObserver()
        let health = SpacemanHealthPresentation(
            source: source, clock: clock, mapReader: reader, session: session,
            tapCommands: commands, tapObserver: observer
        )
        _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
        await reader.waitForRead(count: 1)
        await reader.finishRead(with: map, evidence: .init(windows: map.testWindows))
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

    func finish() { health.remoteAccessRevoked(observerID: "ipad") }
}
