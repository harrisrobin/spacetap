import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()
private let deskMap = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
    .init(label: "1", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false),
])])
private let current = LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: deskMap)

private func reply(
    _ requestID: UInt64,
    session: UUID = session,
    workspace: RemoteHealthReply.WorkspaceEvidence = .observed(remainingMilliseconds: 6_000),
    mode: RemoteHealthReply.ModeEvidence = .automatic(remainingMilliseconds: 6_000),
    map: RemoteHealthReply.MapEvidence = .verified(version: current.version, remainingMilliseconds: 6_000),
    update: LiveMapUpdate? = current
) -> RemoteHealthReply {
    .init(requestID: requestID, sessionID: session, workspace: workspace, mode: mode, map: map, mapUpdate: update)
}

private func ready(at now: Duration = .zero) -> RemoteHealthState {
    var health = RemoteHealthState(macName: "MacBook")
    health.connectionStarted(at: now)
    health.received(reply(1), at: now)
    return health
}

@Test("Ready needs current health, a fresh map read and that map from this session, and survives heartbeats")
func readyNeedsTheWholePanel() {
    var health = ready()
    #expect(health.label(at: .zero) == "MacBook · Ready")
    #expect(health.map(at: .zero) == .shown(deskMap))

    for beat in 1...4 {
        let instant = Duration.seconds(3 * beat)
        health.received(reply(UInt64(beat + 1), update: nil), at: instant)
        #expect(health.label(at: instant + .milliseconds(2_999)) == "MacBook · Ready")
        #expect(health.map(at: instant + .milliseconds(2_999)) == .shown(deskMap))
    }
}

@Test("the map read budget runs out on its own: Ready just before six seconds, map unavailable at six")
func mapBudgetExpiresIndependently() {
    var health = RemoteHealthState(macName: "MacBook")
    health.received(reply(1), at: .zero)
    // The heartbeat keeps the link and workspace state fresh, but the Mac's
    // last map read is 3 seconds old and gets no fresher.
    health.received(reply(2, map: .verified(version: current.version, remainingMilliseconds: 3_000), update: nil), at: .seconds(3))
    #expect(health.nextDeadline(after: .seconds(3)) == .seconds(6))
    #expect(health.label(at: .milliseconds(5_999)) == "MacBook · Ready")
    #expect(health.map(at: .milliseconds(5_999)) == .shown(deskMap))
    #expect(health.label(at: .seconds(6)) == "MacBook · Workspace map unavailable")
    #expect(health.map(at: .seconds(6)) == .dimmed(deskMap))
}

@Test("workspace state going stale dims the map at its own six-second deadline")
func staleWorkspaceDimsMap() {
    var health = RemoteHealthState(macName: "MacBook")
    health.received(reply(1, workspace: .observed(remainingMilliseconds: 3_000)), at: .seconds(3))
    #expect(health.map(at: .milliseconds(5_999)) == .shown(deskMap))
    #expect(health.label(at: .seconds(6)) == "MacBook · Mac connected · workspace state stale")
    #expect(health.map(at: .seconds(6)) == .dimmed(deskMap))

    var unavailable = RemoteHealthState(macName: "MacBook")
    unavailable.received(reply(1, workspace: .unavailable), at: .zero)
    #expect(unavailable.label(at: .zero) == "MacBook · Workspace state unavailable")
    #expect(unavailable.map(at: .zero) == .dimmed(deskMap))
}

@Test("silence dims the map at six seconds and the next reply recovers it in place")
func silenceDimsAndRecovers() {
    var health = ready()
    #expect(health.map(at: .milliseconds(5_999)) == .shown(deskMap))
    #expect(health.label(at: .seconds(6)) == "MacBook · Mac not responding")
    #expect(health.map(at: .seconds(6)) == .dimmed(deskMap))

    health.connectionFailed()
    #expect(health.map(at: .seconds(7)) == .dimmed(deskMap))
    health.received(reply(2, update: nil), at: .seconds(8))
    #expect(health.label(at: .seconds(8)) == "MacBook · Ready")
    #expect(health.map(at: .seconds(8)) == .shown(deskMap))
}

@Test("a pause, a named transition and an unknown tiling mode keep their labels over an undimmed map")
func modeLabelsLeaveVerifiedMapUndimmed() {
    for (mode, label) in [
        (RemoteHealthReply.ModeEvidence.report(name: "paused", remainingMilliseconds: 6_000), "MacBook · Spaceman paused"),
        (.report(name: "restarting", remainingMilliseconds: 6_000), "MacBook · Spaceman restarting"),
        (.unknown, "MacBook · Workspace state current · tiling mode unknown"),
    ] {
        var health = RemoteHealthState(macName: "MacBook")
        health.received(reply(1, mode: mode), at: .zero)
        #expect(health.label(at: .zero) == label)
        #expect(health.map(at: .zero) == .shown(deskMap))
    }
}

@Test("the first map read keeps the health label, and a failed read says Workspace map unavailable")
func mapReadingAndUnavailable() {
    var reading = RemoteHealthState(macName: "MacBook")
    reading.received(reply(1, map: .reading, update: nil), at: .zero)
    #expect(reading.label(at: .zero) == "MacBook · Workspace state current")
    #expect(reading.map(at: .zero) == .hidden)

    var failed = RemoteHealthState(macName: "MacBook", heldMap: current)
    failed.received(reply(1, map: .unavailable, update: nil), at: .zero)
    #expect(failed.label(at: .zero) == "MacBook · Workspace map unavailable")
    #expect(failed.map(at: .zero) == .dimmed(deskMap))

    // Map unavailable outranks an unknown tiling mode.
    var unknownMode = RemoteHealthState(macName: "MacBook")
    unknownMode.received(reply(1, mode: .unknown, map: .unavailable, update: nil), at: .zero)
    #expect(unknownMode.label(at: .zero) == "MacBook · Workspace map unavailable")
}

@Test("a map from an earlier companion session stays dimmed until the new session's map arrives")
func mapFromEarlierSessionIsDimmed() {
    var health = ready()
    let restarted = UUID()
    let replacement = LiveMapUpdate(version: .init(sessionID: restarted, revision: 1), map: deskMap)

    health.received(reply(1, session: restarted, map: .reading, update: nil), at: .seconds(1))
    #expect(health.label(at: .seconds(1)) == "MacBook · Workspace state current")
    #expect(health.map(at: .seconds(1)) == .dimmed(deskMap))
    #expect(health.heldMapVersion == current.version)

    health.received(reply(
        2, session: restarted,
        map: .verified(version: replacement.version, remainingMilliseconds: 6_000), update: replacement
    ), at: .seconds(4))
    #expect(health.label(at: .seconds(4)) == "MacBook · Ready")
    #expect(health.map(at: .seconds(4)) == .shown(deskMap))
}

@Test("a held map that is not the Mac's verified version never reads Ready")
func olderHeldVersionIsNotReady() {
    var health = RemoteHealthState(macName: "MacBook")
    let newer = SnapshotVersion(sessionID: session, revision: 2)
    health.received(reply(1, map: .verified(version: newer, remainingMilliseconds: 6_000)), at: .zero)
    #expect(health.label(at: .zero) == "MacBook · Workspace state current")
    #expect(health.map(at: .zero) == .dimmed(deskMap))
}

@Test("a locked Mac hides the map ahead of any Spaceman label, through silence, until an unlocked reply delivers it")
func lockedMacHidesMap() {
    var health = ready()
    #expect(health.map(at: .zero) == .shown(deskMap))

    health.received(.init(
        requestID: 2, sessionID: session,
        workspace: .observed(remainingMilliseconds: 6_000),
        mode: .report(name: "paused", remainingMilliseconds: 6_000),
        map: .unavailable, macLocked: true
    ), at: .seconds(3))
    #expect(health.label(at: .seconds(3)) == "MacBook · Mac locked")
    #expect(health.map(at: .seconds(3)) == .hidden)
    #expect(health.heldMapVersion == nil)

    // Silence after the lock: the label follows the link and the map stays hidden.
    #expect(health.label(at: .milliseconds(8_999)) == "MacBook · Mac locked")
    #expect(health.label(at: .seconds(9)) == "MacBook · Mac not responding")
    #expect(health.map(at: .seconds(9)) == .hidden)

    // Unlocked, but the map is still being read: nothing cached comes back.
    health.received(reply(3, map: .reading, update: nil), at: .seconds(10))
    #expect(health.label(at: .seconds(10)) == "MacBook · Workspace state current")
    #expect(health.map(at: .seconds(10)) == .hidden)

    health.received(reply(4), at: .seconds(13))
    #expect(health.label(at: .seconds(13)) == "MacBook · Ready")
    #expect(health.map(at: .seconds(13)) == .shown(deskMap))
}
