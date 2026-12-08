import Foundation
import SpaceTapCore

/// The **workspace names** the owner gave from a paired iPad, kept by the
/// companion in its own support folder so they outlive a restart and every
/// paired iPad shows them. With **per-display workspaces** on, a name belongs
/// to a display, by the identity Spaceman gives it, and a label; with them
/// off, to the label alone.
@MainActor
final class WorkspaceNames {
    private let file: URL?
    private var names: [String: String]

    /// `file` nil keeps names in memory only.
    init(file: URL?) {
        self.file = file
        names = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static var installedFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Space Tap", directoryHint: .isDirectory)
            .appending(path: "workspace-names.json")
    }

    static func key(display: String?, label: String, perDisplay: Bool) -> String {
        perDisplay ? "display\u{1F}\(display ?? "")\u{1F}\(label)" : "label\u{1F}\(label)"
    }

    func name(display: String?, label: String, perDisplay: Bool) -> String? {
        names[Self.key(display: display, label: label, perDisplay: perDisplay)]
    }

    /// Sets or removes a name. Throws when it could not be kept.
    func setName(_ name: String?, display: String?, label: String, perDisplay: Bool) throws {
        let key = Self.key(display: display, label: label, perDisplay: perDisplay)
        var next = names
        next[key] = name.flatMap(WorkspaceName.clean)
        guard next != names else { return }
        if let file {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
        }
        names = next
    }
}

extension SpacemanHealthPresentation {
    /// Names a workspace for a paired iPad, then answers with health and the
    /// new map. Any workspace the map shows can be named, **view only** ones too.
    func remoteNameRequested(_ request: WorkspaceNameRequest, observerID: String) async -> (Bool, RemoteHealthReply) {
        let now = await clock.now()
        await checkSession(at: now)
        renewRemoteDemand(observerID, at: now)
        func answer(_ named: Bool) -> (Bool, RemoteHealthReply) {
            (named, sent(
                remoteReply(requestID: request.requestID, heldMap: request.heldMap, agents: request.agents, at: now),
                to: observerID, at: now
            ))
        }
        guard !macLocked, request.heldMap?.sessionID == sessionID,
              baseMap?.workspace(display: request.display, label: request.label) != nil else { return answer(false) }
        do {
            try workspaceNames.setName(
                request.name, display: currentEvidence.durableDisplays[request.display], label: request.label,
                perDisplay: currentEvidence.perDisplayWorkspaces
            )
        } catch {
            return answer(false)
        }
        publishMap(at: now)
        heldReplyStateChanged()
        return answer(true)
    }
}
