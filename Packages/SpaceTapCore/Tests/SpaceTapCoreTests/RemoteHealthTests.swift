import Foundation
import Testing
@testable import SpaceTapCore

@Test("heartbeats preserve independent workspace, mode, and link deadlines")
func independentRemoteHealthDeadlines() {
    var health = RemoteHealthState(macName: "MacBook")
    let session = UUID()

    health.received(.init(requestID: 1,
        sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000)
    ), at: .zero)
    #expect(health.label(at: .milliseconds(5_999)) == "MacBook · Spaceman paused")

    health.received(.init(requestID: 2,
        sessionID: session,
        workspace: .observed(remainingMilliseconds: 3_000),
        mode: .report(name: "paused", remainingMilliseconds: 3_000)
    ), at: .seconds(3))
    #expect(health.label(at: .seconds(6)) == "MacBook · Mac connected · workspace state stale")
    #expect(health.label(at: .milliseconds(8_999)) == "MacBook · Mac connected · workspace state stale")
    #expect(health.label(at: .seconds(9)) == "MacBook · Mac not responding")
}

@Test("mode and workspace evidence expire independently between replies")
func independentModeExpiry() {
    var health = RemoteHealthState(macName: "MacBook")
    health.received(.init(requestID: 1,
        sessionID: UUID(),
        workspace: .observed(remainingMilliseconds: 2_000),
        mode: .report(name: "restarting", remainingMilliseconds: 4_000)
    ), at: .seconds(10))

    #expect(health.label(at: .seconds(12)) == "MacBook · Spaceman restarting")
    #expect(health.label(at: .seconds(14)) == "MacBook · Mac connected · workspace state stale")
}

@Test("an old session reply cannot overwrite a newer companion session")
func oldSessionReplyIsDiscarded() {
    var health = RemoteHealthState(macName: "MacBook")
    let old = UUID()
    let current = UUID()
    health.received(.init(requestID: 8, sessionID: old, workspace: .unavailable, mode: .unknown), at: .zero)
    health.received(.init(requestID: 1, sessionID: current, workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000)), at: .seconds(1))
    health.received(.init(requestID: 9, sessionID: old, workspace: .unavailable, mode: .unknown), at: .seconds(2))

    #expect(health.label(at: .seconds(2)) == "MacBook · Workspace state current")
}

@Test("first connection becomes unresponsive exactly six seconds after the attempt")
func firstConnectionDeadline() {
    var health = RemoteHealthState(macName: "MacBook")
    health.connectionStarted(at: .seconds(4))
    #expect(health.label(at: .milliseconds(9_999)) == "Connecting to MacBook…")
    #expect(health.label(at: .seconds(10)) == "MacBook · Mac not responding")
}

@Test("a delayed heartbeat cannot slide an evidence deadline")
func delayedHeartbeatPreservesEvidenceDeadline() {
    var health = RemoteHealthState(macName: "MacBook")
    health.received(.init(
        requestID: 1,
        sessionID: UUID(),
        workspace: .observed(remainingMilliseconds: 3_000),
        mode: .automatic(remainingMilliseconds: 3_000)
    ), requestStartedAt: .seconds(3), at: .seconds(4))

    #expect(health.label(at: .milliseconds(5_999)) == "MacBook · Workspace state current")
    #expect(health.label(at: .seconds(6)) == "MacBook · Mac connected · workspace state stale")
}

@Test("an explicit disconnect is visible immediately and the next reply recovers")
func explicitDisconnectAndRecovery() {
    var health = RemoteHealthState(macName: "MacBook")
    health.connectionStarted(at: .zero)
    health.connectionFailed()
    #expect(health.label(at: .seconds(1)) == "MacBook · Mac not responding")

    health.received(.init(
        requestID: 1,
        sessionID: UUID(),
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .automatic(remainingMilliseconds: 6_000)
    ), at: .seconds(2))
    #expect(health.label(at: .seconds(2)) == "MacBook · Workspace state current")
}
