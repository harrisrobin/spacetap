import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A desk at Ready holding “api · auth”, whose screen the fake Rex can read.
@MainActor
private func linesDesk(lastLines: Bool = true) async -> (AgentDesk, String) {
    var desk = await AgentDesk()
    desk.health.consoleSettings = { ConsoleFeatures(lastLines: lastLines) }
    desk.agents.setScreen("\u{1B}[32m● Reading src/auth/session.ts\u{1B}[0m\n\n● Ran the auth tests\n  41 passed, 0 failed\n", for: "rex-auth")
    await desk.send(AgentDeskFixture.report([sourceAgent("rex-auth", name: "auth", .waiting, message: "Wants to run a command")]))
    let reply = await desk.ask()
    return (desk, reply.agentUpdate?.agents.first?.id ?? "")
}

@MainActor
private func askLines(_ desk: AgentDesk, _ id: String, held: [String]? = nil, observer: String = "ipad") -> Task<LastLinesReply, Never> {
    let request = LastLinesRequest(agentID: id, held: held.map(LastLines.digest))
    return Task { await desk.health.remoteLastLinesRequested(request, observerID: observer) }
}

private let expectedLines = ["● Reading src/auth/session.ts", "● Ran the auth tests", "  41 passed, 0 failed"]

@MainActor
@Suite("Last lines from the Mac", .serialized, .timeLimit(.minutes(1)))
struct LastLinesDeliveryTests {
    @Test("with the setting off the Mac refuses, reads no screen, and says so in its replies")
    func offRefuses() async throws {
        var (desk, id) = await linesDesk(lastLines: false)
        defer { desk.finish() }
        let reply = await askLines(desk, id).value
        #expect(reply == LastLinesReply(state: .off, agentID: id))
        #expect(desk.agents.screenReads.isEmpty)
        #expect(await desk.ask().console == ConsoleFeatures(lastLines: false, answers: false))
    }

    @Test("with it on, a watching iPad at Ready gets the agent's last lines, cleaned")
    func onSends() async throws {
        var (desk, id) = await linesDesk()
        defer { desk.finish() }
        #expect(await desk.ask().console == ConsoleFeatures(lastLines: true))
        let reply = await askLines(desk, id).value
        #expect(reply.state == .lines)
        #expect(reply.lines == expectedLines)
        #expect(desk.agents.screenReads == ["rex-auth"])
    }

    @Test("a request holding the current lines waits, reading once a second, and answers when they change")
    func heldUntilChange() async throws {
        let (desk, id) = await linesDesk()
        defer { desk.finish() }
        let held = askLines(desk, id, held: expectedLines)
        await desk.clock.waitForSleeper(deadline: .seconds(1))
        #expect(desk.agents.screenReads.count == 1)
        // Nothing changed: the second read finds the same lines and waits again.
        await desk.clock.advance(to: .seconds(1))
        await desk.clock.waitForSleeper(deadline: .seconds(2))
        #expect(desk.agents.screenReads.count == 2)
        desk.agents.setScreen("● Ran the auth tests\n  42 passed, 0 failed", for: "rex-auth")
        // The wait ends at 2 seconds whatever happens; this read finds the change.
        await desk.clock.advance(to: .seconds(2))
        let reply = await held.value
        #expect(reply.lines == ["● Ran the auth tests", "  42 passed, 0 failed"])
        #expect(desk.agents.screenReads.count == 3)
    }

    @Test("an iPad that is not watching, a locked Mac or an agent that is gone get nothing, and no screen is read")
    func notNow() async throws {
        let (desk, id) = await linesDesk()
        defer { desk.finish() }
        #expect(await askLines(desk, id, observer: "other-ipad").value.state == .unavailable)
        #expect(await askLines(desk, "agent-unknown").value.state == .unavailable)
        await desk.session.setLocked(true)
        #expect(await askLines(desk, id).value.state == .unavailable)
        #expect(desk.agents.screenReads.isEmpty)
    }

    @Test("when the panel is not Ready, nothing is read or sent")
    func notReady() async throws {
        let (desk, id) = await linesDesk()
        defer { desk.finish() }
        // The map read and the workspace evidence age past 6 seconds.
        await desk.clock.advance(to: .seconds(7))
        #expect(await askLines(desk, id).value.state == .unavailable)
        #expect(desk.agents.screenReads.isEmpty)
    }

    @Test("a source that cannot read the screen answers unavailable")
    func unreadable() async throws {
        let (desk, id) = await linesDesk()
        defer { desk.finish() }
        desk.agents.setScreen(nil, for: "rex-auth")
        #expect(await askLines(desk, id).value.state == .unavailable)
    }
}

@MainActor
@Test("a last lines request and its reply cross pinned TLS, and a revoked iPad gets none")
func lastLinesTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.lines-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, _, _, _, _ in .init(requestID: requestID, sessionID: UUID(), workspace: .checking, mode: .unknown) },
            icon: { _ in nil },
            tap: { _, _ in fatalError("no tap") },
            lines: { request, deviceID in
                LastLinesReply(state: .lines, agentID: request.agentID, lines: ["for \(deviceID)", "held \(request.held ?? "none")"])
            }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }
    let response = try await PairingTLSClient().request(
        .lastLines(deviceID: "ipad-1", credential: credential, request: LastLinesRequest(agentID: "agent-1", held: "abc")),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .lastLines(macID, reply) = response else {
        Issue.record("Expected lines")
        return
    }
    #expect(macID == identity.macID)
    #expect(reply.lines == ["for ipad-1", "held abc"])

    try await authority.revoke(deviceID: "ipad-1")
    let revoked = try await PairingTLSClient().request(
        .lastLines(deviceID: "ipad-1", credential: credential, request: LastLinesRequest(agentID: "agent-1", held: nil)),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case .rejected(.credentialRejected) = revoked else {
        Issue.record("A revoked iPad got \(revoked)")
        return
    }
}
