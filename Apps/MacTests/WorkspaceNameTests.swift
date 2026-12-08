import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A support folder of its own for each test.
private func namesFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "names-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    return folder.appending(path: "Space Tap/workspace-names.json")
}

@MainActor
@Test("a name is trimmed, at most 24 characters, kept by display and label, and survives a restart")
func namesAreKept() throws {
    let file = try namesFile()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
    let names = WorkspaceNames(file: file)
    try names.setName("  Research \n", display: "display-uuid-a", label: "2", perDisplay: true)
    try names.setName(String(repeating: "x", count: 30), display: "display-uuid-b", label: "2", perDisplay: true)
    #expect(names.name(display: "display-uuid-a", label: "2", perDisplay: true) == "Research")
    #expect(names.name(display: "display-uuid-b", label: "2", perDisplay: true)?.count == 24)
    // Another display's Workspace 2 is another workspace.
    #expect(names.name(display: "display-uuid-c", label: "2", perDisplay: true) == nil)

    let restarted = WorkspaceNames(file: file)
    #expect(restarted.name(display: "display-uuid-a", label: "2", perDisplay: true) == "Research")
    try restarted.setName("   ", display: "display-uuid-a", label: "2", perDisplay: true)
    #expect(WorkspaceNames(file: file).name(display: "display-uuid-a", label: "2", perDisplay: true) == nil)

    // With per-display workspaces off, a name belongs to the label alone.
    try restarted.setName("Comms", display: "display-uuid-a", label: "4", perDisplay: false)
    #expect(restarted.name(display: "display-uuid-z", label: "4", perDisplay: false) == "Comms")
}

@Test("the map read records each display's own identity, which outlives the companion, and the workspace mode")
func captureRecordsDurableDisplays() throws {
    let (snapshot, evidence) = try WorkspaceMapCapture().captureWithEvidence(PerDisplayFixtures.input(perDisplay: true))
    #expect(evidence.perDisplayWorkspaces)
    #expect(snapshot.displays.map { evidence.durableDisplays[$0.id] } == ["main-id", "side-id"])
    // A second companion process salts the map's identities differently; the durable ones stay.
    let (other, otherEvidence) = try WorkspaceMapCapture(displaySalt: "another session").captureWithEvidence(PerDisplayFixtures.input(perDisplay: true))
    #expect(other.displays.map(\.id) != snapshot.displays.map(\.id))
    #expect(other.displays.map { otherEvidence.durableDisplays[$0.id] } == ["main-id", "side-id"])
    #expect(try !WorkspaceMapCapture().captureWithEvidence(PerDisplayFixtures.input(perDisplay: false)).evidence.perDisplayWorkspaces)
}

@MainActor
private func namingDesk() async throws -> (AgentDesk, URL) {
    let file = try namesFile()
    var desk = await AgentDesk(names: WorkspaceNames(file: file))
    _ = await desk.ask()
    return (desk, file)
}

@MainActor
@Test("naming a workspace answers with the new map, and taps still name its label", .timeLimit(.minutes(1)))
func namingRidesItsReply() async throws {
    let (desk, file) = try await namingDesk()
    defer {
        desk.finish()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }
    let request = WorkspaceNameRequest(requestID: 20, heldMap: desk.heldMap, display: "display-main", label: "2", name: "Research")
    let (named, reply) = await desk.health.remoteNameRequested(request, observerID: "ipad")
    #expect(named)
    let map = try #require(reply.mapUpdate?.map)
    #expect(map.displays[0].workspaces.map(\.name) == [nil, "Research"])
    #expect(map.displays[0].workspaces.map(\.label) == ["1", "2"])
    #expect(WorkspaceNames(file: file).name(display: nil, label: "2", perDisplay: false) == "Research")

    // A tap on the named workspace still sends its number.
    let tap = TapRequest(requestID: 21, heldMap: reply.mapUpdate?.version, target: .workspace(display: "display-main", label: "2"))
    let outcome = Task { await desk.health.remoteTapRequested(tap, observerID: "ipad") }
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(AgentDeskFixture.map())
    await desk.commands.waitForCommands(1)
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(AgentDeskFixture.map(onScreen: "2"), windows: AgentDeskFixture.evidence().windows)
    #expect(await outcome.value.0 == .confirmed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])

    // Removing the name.
    let removed = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 22, heldMap: reply.mapUpdate?.version, display: "display-main", label: "2", name: nil),
        observerID: "ipad"
    )
    #expect(removed.1.mapUpdate?.map.displays[0].workspaces.map(\.name) == [nil, nil])
}

@MainActor
@Test("a new name wakes every paired iPad's held request", .timeLimit(.minutes(1)))
func namingWakesOtherPanels() async throws {
    let (desk, file) = try await namingDesk()
    defer {
        desk.finish()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }
    var held = desk
    _ = await held.ask()
    let waiting = Task { await held.ask(hold: true) }
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    _ = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 40, heldMap: desk.heldMap, display: "display-main", label: "1", name: "Code"),
        observerID: "other-ipad"
    )
    #expect(await waiting.value.mapUpdate?.map.displays[0].workspaces.first?.name == "Code")
}

@MainActor
@Test("a locked Mac, a map from another session or a workspace that is gone names nothing", .timeLimit(.minutes(1)))
func namingRefused() async throws {
    let (desk, file) = try await namingDesk()
    defer {
        desk.finish()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }
    let gone = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 30, heldMap: desk.heldMap, display: "display-main", label: "9", name: "Nope"), observerID: "ipad"
    )
    #expect(!gone.0)
    let otherSession = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 31, heldMap: .init(sessionID: UUID(), revision: 1), display: "display-main", label: "1", name: "Nope"),
        observerID: "ipad"
    )
    #expect(!otherSession.0)
    await desk.session.setLocked(true)
    let locked = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 32, heldMap: desk.heldMap, display: "display-main", label: "1", name: "Nope"), observerID: "ipad"
    )
    #expect(!locked.0 && locked.1.macLocked && locked.1.mapUpdate == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
}

@MainActor
@Test("a view-only workspace can be named")
func viewOnlyCanBeNamed() async throws {
    let (desk, file) = try await namingDesk()
    defer {
        desk.finish()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }
    let viewOnly = WorkspaceMap(displays: [.init(id: "display-main", name: "Studio", workspaces: AgentDeskFixture.map().displays[0].workspaces + [
        .init(label: "3", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false, acceptsTaps: false),
    ])])
    desk.health.recordMapRead(LiveMapRead(map: viewOnly, evidence: AgentDeskFixture.evidence()), at: .zero, ticket: desk.health.nextMapReadTicket())
    let (named, reply) = await desk.health.remoteNameRequested(
        WorkspaceNameRequest(requestID: 50, heldMap: desk.heldMap, display: "display-main", label: "3", name: "Later"), observerID: "ipad"
    )
    #expect(named)
    #expect(reply.mapUpdate?.map.displays[0].workspaces.last?.name == "Later")
    #expect(reply.mapUpdate?.map.displays[0].workspaces.last?.acceptsTaps == false)
}

@MainActor
@Test("naming crosses pinned TLS through the Mac's own request handling")
func namingTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.name-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    // Made off the main actor: generating a key there would hold up every
    // other test that needs it, the faster link's timing test among them.
    let identity = try await Task.detached {
        try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    }.value
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let sessionID = UUID()
    let named = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false, name: "Research"),
    ])])
    let update = LiveMapUpdate(version: .init(sessionID: sessionID, revision: 3), map: named)
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, _, _, _, _ in .init(requestID: requestID, sessionID: sessionID, workspace: .checking, mode: .unknown) },
            icon: { _ in nil },
            tap: { tap, _ in (.notReady, .init(requestID: tap.requestID, sessionID: sessionID, workspace: .checking, mode: .unknown)) },
            name: { request, deviceID in
                (request.name == "Research" && deviceID == "ipad-1", .init(
                    requestID: request.requestID, sessionID: sessionID, workspace: .checking, mode: .unknown,
                    map: .verified(version: update.version, remainingMilliseconds: 6_000), mapUpdate: update
                ))
            }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }
    let response = try await PairingTLSClient().request(
        .nameWorkspace(deviceID: "ipad-1", credential: credential, request: .init(
            requestID: 12, heldMap: .init(sessionID: sessionID, revision: 2), display: "Studio", label: "2", name: "Research"
        )),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .workspaceNamed(macID, _, wasNamed, reply) = response else {
        Issue.record("Expected a naming reply")
        return
    }
    #expect(macID == identity.macID && wasNamed)
    #expect(reply.mapUpdate?.map.displays.first?.workspaces.first?.name == "Research")
}

@Test("a name from a newer Mac is ignored by an older panel, and a map from an older Mac has no names")
func namesOnTheWire() throws {
    let named = WorkspaceMapWorkspace(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false, name: "Research")
    let earlier = try JSONDecoder().decode(EarlierWorkspace.self, from: try JSONEncoder().encode(named))
    #expect(earlier.label == "2")
    let older = #"{"label":"2","tileDetailsAvailable":true,"tiles":[],"isOnScreen":false,"isFullscreenLayout":false,"acceptsTaps":true}"#
    #expect(try JSONDecoder().decode(WorkspaceMapWorkspace.self, from: Data(older.utf8)).name == nil)
    #expect(WorkspaceName.clean("  \n ") == nil)
    #expect(WorkspaceName.clean(" A very long name that keeps going on ") == "A very long name that ke")
}

private struct EarlierWorkspace: Decodable {
    let label: String
    let tileDetailsAvailable: Bool
    let acceptsTaps: Bool
}
