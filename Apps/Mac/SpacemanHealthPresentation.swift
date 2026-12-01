import Foundation

nonisolated protocol SpacemanHealthSource: Sendable {
    func queryWorkspaceState() async throws
    func queryTilingMode() async throws -> SpacemanTilingModeReport
}

nonisolated protocol SpacemanHealthClock: Sendable {
    func now() async -> Duration
    func sleep(until deadline: Duration) async throws
    func ticks(every interval: Duration) async -> AsyncStream<Void>
}

nonisolated struct ContinuousSpacemanHealthClock: SpacemanHealthClock {
    private let origin = ContinuousClock.now

    func now() async -> Duration {
        origin.duration(to: ContinuousClock.now)
    }

    func sleep(until deadline: Duration) async throws {
        try await ContinuousClock().sleep(until: origin.advanced(by: deadline))
    }

    func ticks(every interval: Duration) async -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { @concurrent in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}

nonisolated struct SpacemanTilingModeReport: Equatable, Sendable {
    let name: String
}

enum SpacemanHealthSurface: Hashable, Sendable {
    case menu
    case workspaceMap
}

nonisolated enum SpacemanHealthStatus: Equatable, Sendable {
    case checking
    case workspaceUnavailable
    case workspaceStale
    case workspaceCurrent(automaticTiling: Bool)
    case spacemanMode(String)

    var label: String {
        switch self {
        case .checking:
            "Checking Spaceman…"
        case .workspaceUnavailable:
            "Workspace state unavailable"
        case .workspaceStale:
            "Workspace state stale"
        case .workspaceCurrent(automaticTiling: true):
            "Workspace state current"
        case .workspaceCurrent(automaticTiling: false):
            "Workspace state current · tiling mode unknown"
        case let .spacemanMode(name):
            "Spaceman \(name)"
        }
    }
}

@MainActor
final class SpacemanHealthPresentation {
    private let source: any SpacemanHealthSource
    private let clock: any SpacemanHealthClock
    private let pollingInterval: Duration
    private let workspaceFreshness: Duration
    private let modeFreshnessBudget: Duration
    private var firstWorkspaceProbeStartedAt: Duration?
    private var workspaceObservedAt: Duration?
    private var initialWorkspaceProbeFailed = false
    private var workspaceEvidenceExpired = false
    private var explicitMode: String?
    private var automaticTilingObserved = false
    private var modeReportGeneration = 0
    private var openSurfaces: Set<SpacemanHealthSurface> = []
    private var pollingTask: Task<Void, Never>?
    private var workspaceProbeTask: Task<Void, Never>?
    private var modeProbeTask: Task<Void, Never>?
    private var visibilityGeneration = 0
    private var workspaceDeadlineTask: Task<Void, Never>?
    private var workspaceDeadlineGeneration = 0
    private var modeExpiryTask: Task<Void, Never>?

    private(set) var status: SpacemanHealthStatus = .checking {
        didSet { statusDidChange?(status) }
    }
    var statusDidChange: ((SpacemanHealthStatus) -> Void)?

    init(
        source: any SpacemanHealthSource,
        clock: any SpacemanHealthClock = ContinuousSpacemanHealthClock(),
        pollingInterval: Duration = .seconds(3),
        workspaceFreshness: Duration = .seconds(6),
        modeFreshnessBudget: Duration = .seconds(6)
    ) {
        self.source = source
        self.clock = clock
        self.pollingInterval = pollingInterval
        self.workspaceFreshness = workspaceFreshness
        self.modeFreshnessBudget = modeFreshnessBudget
    }

    deinit {
        pollingTask?.cancel()
        workspaceDeadlineTask?.cancel()
        modeExpiryTask?.cancel()
    }

    func surfaceOpened(_ surface: SpacemanHealthSurface) {
        let shouldStartPolling = openSurfaces.isEmpty
        openSurfaces.insert(surface)
        probe()
        if shouldStartPolling { startPolling() }
    }

    func surfaceClosed(_ surface: SpacemanHealthSurface) {
        openSurfaces.remove(surface)
        if openSurfaces.isEmpty {
            pollingTask?.cancel()
            pollingTask = nil
            visibilityGeneration += 1
            workspaceProbeTask?.cancel()
            workspaceProbeTask = nil
            modeProbeTask?.cancel()
            modeProbeTask = nil
        }
    }

    private func startPolling() {
        let clock = clock
        let interval = pollingInterval
        pollingTask = Task { [weak self] in
            let ticks = await clock.ticks(every: interval)
            for await _ in ticks {
                guard !Task.isCancelled else { return }
                self?.probe()
            }
        }
    }

    private func probe() {
        let generation = visibilityGeneration
        if workspaceProbeTask == nil {
            workspaceProbeTask = Task { [weak self, source, clock] in
                let startedAt = await clock.now()
                guard self?.visibilityGeneration == generation else { return }
                self?.workspaceProbeStarted(at: startedAt)
                do {
                    try await source.queryWorkspaceState()
                    let observedAt = await clock.now()
                    guard self?.visibilityGeneration == generation else { return }
                    self?.workspaceProbeFinished(generation: generation)
                    self?.workspaceProbeSucceeded(at: observedAt)
                } catch {
                    guard self?.visibilityGeneration == generation else { return }
                    self?.workspaceProbeFinished(generation: generation)
                    self?.workspaceProbeFailed()
                }
            }
        }
        if modeProbeTask == nil {
            modeProbeTask = Task { [weak self, source, clock] in
                do {
                    let mode = try await source.queryTilingMode()
                    let receivedAt = await clock.now()
                    guard self?.visibilityGeneration == generation else { return }
                    self?.modeProbeFinished(generation: generation)
                    self?.receive(mode, at: receivedAt)
                } catch {
                    self?.modeProbeFinished(generation: generation)
                }
            }
        }
    }

    private func workspaceProbeFinished(generation: Int) {
        guard visibilityGeneration == generation else { return }
        workspaceProbeTask = nil
    }

    private func modeProbeFinished(generation: Int) {
        guard visibilityGeneration == generation else { return }
        modeProbeTask = nil
    }

    private func workspaceProbeStarted(at startedAt: Duration) {
        guard firstWorkspaceProbeStartedAt == nil else { return }
        firstWorkspaceProbeStartedAt = startedAt
        scheduleWorkspaceDeadline(from: startedAt)
    }

    private func workspaceProbeSucceeded(at observedAt: Duration) {
        workspaceObservedAt = observedAt
        initialWorkspaceProbeFailed = false
        scheduleWorkspaceDeadline(from: observedAt)
        publishStatus()
    }

    private func workspaceProbeFailed() {
        if workspaceObservedAt == nil {
            initialWorkspaceProbeFailed = true
            publishStatus()
        }
    }

    private func scheduleWorkspaceDeadline(from observedAt: Duration) {
        workspaceEvidenceExpired = false
        workspaceDeadlineGeneration += 1
        let generation = workspaceDeadlineGeneration
        let deadline = observedAt + workspaceFreshness
        workspaceDeadlineTask?.cancel()
        workspaceDeadlineTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.workspaceDeadlineReached(generation: generation)
        }
    }

    private func workspaceDeadlineReached(generation: Int) {
        guard generation == workspaceDeadlineGeneration else { return }
        workspaceEvidenceExpired = true
        publishStatus()
    }

    private func receive(_ report: SpacemanTilingModeReport, at receivedAt: Duration) {
        modeReportGeneration += 1
        let generation = modeReportGeneration
        explicitMode = switch report.name {
        case "paused", "restoring", "restarting", "updating", "quitting", "terminating":
            report.name
        default:
            nil
        }
        automaticTilingObserved = report.name == "automatic"
        publishStatus()

        modeExpiryTask?.cancel()
        let deadline = receivedAt + modeFreshnessBudget
        modeExpiryTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, self.modeReportGeneration == generation else { return }
            self.expireModeReport()
        }
    }

    private func expireModeReport() {
        explicitMode = nil
        automaticTilingObserved = false
        publishStatus()
    }

    private func publishStatus() {
        if let explicitMode {
            status = .spacemanMode(explicitMode)
        } else if workspaceObservedAt != nil {
            if workspaceEvidenceExpired {
                status = .workspaceStale
            } else {
                status = .workspaceCurrent(automaticTiling: automaticTilingObserved)
            }
        } else {
            status = initialWorkspaceProbeFailed || workspaceEvidenceExpired
                ? .workspaceUnavailable
                : .checking
        }
    }
}
