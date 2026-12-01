import Foundation
import SpaceTapCore
import Testing

@Test func snapshotVersionPreservesSessionAndRevisionOnTheWire() throws {
    let version = SnapshotVersion(sessionID: UUID(), revision: 42)
    let data = try JSONEncoder().encode(version)
    #expect(try JSONDecoder().decode(SnapshotVersion.self, from: data) == version)
}
