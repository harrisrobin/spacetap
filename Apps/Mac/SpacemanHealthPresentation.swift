import Foundation

nonisolated protocol SpacemanHealthSource: Sendable {
    func queryWorkspaceState() async throws
    func queryTilingMode() async throws -> SpacemanTilingModeReport
}

nonisolated protocol SpacemanHealthClock: Sendable {
    func now() async -> Duration
    func ticks(every interval: Duration) async -> AsyncStream<Void>
    func sleep(until deadline: Duration) async throws
}

nonisolated struct ContinuousSpacemanHealthClock: SpacemanHealthClock {
    private let origin = ContinuousClock.now

    func now() async -> Duration {
        origin.duration(to: ContinuousClock.now)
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

    func sleep(until deadline: Duration) async throws {
        try await ContinuousClock().sleep(until: origin.advanced(by: deadline))
    }
}

nonisolated extension SpacemanHealthClock {
    func sleep(until deadline: Duration) async throws {
        let remaining = deadline - (await now())
        if remaining > .zero {
            try await Task.sleep(for: remaining)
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
    case workspaceCurrent(automaticTiling: Bool)
    case spacemanMode(String)

    var label: String {
        switch self {
        case .checking:
            "Checking Spaceman…"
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
    private let modeFreshnessBudget: Duration
    private var workspaceObservedAt: Duration?
    private var explicitMode: String?
    private var automaticTilingObserved = false
    private var modeReportGeneration = 0
    private var workspaceProbeInFlight = false
    private var modeProbeInFlight = false
    private var openSurfaces: Set<SpacemanHealthSurface> = []
    private var pollingTask: Task<Void, Never>?
    private var modeExpiryTask: Task<Void, Never>?

    private(set) var status: SpacemanHealthStatus = .checking {
        didSet { statusDidChange?(status) }
    }
    var statusDidChange: ((SpacemanHealthStatus) -> Void)?

    init(
        source: any SpacemanHealthSource,
        clock: any SpacemanHealthClock = ContinuousSpacemanHealthClock(),
        pollingInterval: Duration = .seconds(3),
        modeFreshnessBudget: Duration = .seconds(6)
    ) {
        self.source = source
        self.clock = clock
        self.pollingInterval = pollingInterval
        self.modeFreshnessBudget = modeFreshnessBudget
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
        if !workspaceProbeInFlight {
            workspaceProbeInFlight = true
            Task { [weak self, source, clock] in
                defer { self?.workspaceProbeInFlight = false }
                do {
                    try await source.queryWorkspaceState()
                    self?.workspaceObservedAt = await clock.now()
                    self?.publishStatus()
                } catch {}
            }
        }
        if !modeProbeInFlight {
            modeProbeInFlight = true
            Task { [weak self, source, clock] in
                defer { self?.modeProbeInFlight = false }
                do {
                    let mode = try await source.queryTilingMode()
                    let receivedAt = await clock.now()
                    self?.receive(mode, at: receivedAt)
                } catch {}
            }
        }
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
        } else {
            status = workspaceObservedAt != nil
                ? .workspaceCurrent(automaticTiling: automaticTilingObserved)
                : .checking
        }
    }
}
