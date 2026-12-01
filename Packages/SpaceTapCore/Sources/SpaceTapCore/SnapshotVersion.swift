import Foundation

/// Revisions are comparable only within one running companion session.
public struct SnapshotVersion: Codable, Equatable, Sendable {
    public let sessionID: UUID
    public let revision: UInt64

    public init(sessionID: UUID, revision: UInt64) {
        self.sessionID = sessionID
        self.revision = revision
    }
}
