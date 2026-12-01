import CoreGraphics
import Foundation

nonisolated protocol WorkspaceMapSessionSource: Sendable {
    func isAvailable() async -> Bool
}

enum WorkspaceMapRefreshState: Equatable, Sendable {
    case unavailable
    case snapshot(WorkspaceMapSnapshot, refreshFailed: Bool)
    case masked
}

@MainActor
final class WorkspaceMapRefresh {
    private let source: any WorkspaceMapSnapshotSource
    private let session: any WorkspaceMapSessionSource
    private var generation = 0

    private(set) var state: WorkspaceMapRefreshState = .unavailable {
        didSet { stateDidChange?(state) }
    }
    var stateDidChange: ((WorkspaceMapRefreshState) -> Void)?

    init(source: any WorkspaceMapSnapshotSource, session: any WorkspaceMapSessionSource) {
        self.source = source
        self.session = session
    }

    func capture() async {
        generation += 1
        let captureGeneration = generation

        guard await session.isAvailable() else {
            guard captureGeneration == generation else { return }
            state = .masked
            return
        }

        do {
            let snapshot = try await source.capture()
            guard captureGeneration == generation else { return }
            let sessionIsAvailable = await session.isAvailable()
            guard captureGeneration == generation else { return }
            guard sessionIsAvailable else {
                state = .masked
                return
            }
            state = .snapshot(snapshot, refreshFailed: false)
        } catch {
            guard captureGeneration == generation else { return }
            let sessionIsAvailable = await session.isAvailable()
            guard captureGeneration == generation else { return }
            guard sessionIsAvailable else {
                state = .masked
                return
            }
            if case let .snapshot(snapshot, _) = state {
                state = .snapshot(snapshot, refreshFailed: true)
            } else {
                state = .unavailable
            }
        }
    }

    func sessionBecameUnavailable() {
        generation += 1
        state = .masked
    }
}

actor CurrentMacSessionSource: WorkspaceMapSessionSource {
    func isAvailable() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool ?? false
        let screenLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        return onConsole && !screenLocked
    }
}
