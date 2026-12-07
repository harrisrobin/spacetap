import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()
private let held = LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: WorkspaceMap(displays: []))

private func state(
    workspace: RemoteHealthReply.WorkspaceEvidence = .observed(remainingMilliseconds: 6_000),
    mode: RemoteHealthReply.ModeEvidence = .automatic(remainingMilliseconds: 6_000),
    map: RemoteHealthReply.MapEvidence = .verified(version: held.version, remainingMilliseconds: 6_000),
    locked: Bool = false
) -> RemoteHealthState {
    var health = RemoteHealthState(macName: "MacBook")
    health.connectionStarted(at: .zero)
    health.received(.init(
        requestID: 1, sessionID: session, workspace: workspace, mode: mode, map: map,
        mapUpdate: held, macLocked: locked
    ), at: .zero)
    return health
}

private func expectStatus(
    _ status: RemoteStatus, _ label: String, words: String, tone: RemoteStatus.Tone,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(status.label == label, sourceLocation: sourceLocation)
    #expect(status.macName == "MacBook", sourceLocation: sourceLocation)
    #expect(status.words == words, sourceLocation: sourceLocation)
    #expect(status.tone == tone, sourceLocation: sourceLocation)
}

@Test("every health status has its words and the tone the design page gives it; the joined label is unchanged")
func healthStatusTones() {
    var connecting = RemoteHealthState(macName: "MacBook")
    connecting.connectionStarted(at: .zero)
    expectStatus(connecting.status(at: .zero), "Connecting to MacBook…", words: "Connecting…", tone: .inactive)
    expectStatus(state().status(at: .zero), "MacBook · Ready", words: "Ready", tone: .ready)
    expectStatus(
        state(mode: .report(name: "paused", remainingMilliseconds: 6_000)).status(at: .zero),
        "MacBook · Spaceman paused", words: "Spaceman paused", tone: .attention
    )
    expectStatus(
        state(mode: .report(name: "restarting", remainingMilliseconds: 6_000)).status(at: .zero),
        "MacBook · Spaceman restarting", words: "Spaceman restarting", tone: .attention
    )
    expectStatus(state(locked: true).status(at: .zero), "MacBook · Mac locked", words: "Mac locked", tone: .inactive)
    expectStatus(state(workspace: .checking).status(at: .zero), "MacBook · Checking Spaceman…", words: "Checking Spaceman…", tone: .inactive)
    expectStatus(
        state(workspace: .unavailable).status(at: .zero),
        "MacBook · Workspace state unavailable", words: "Workspace state unavailable", tone: .attention
    )
    expectStatus(
        state(workspace: .observed(remainingMilliseconds: 1_000)).status(at: .seconds(2)),
        "MacBook · Mac connected · workspace state stale", words: "Mac connected · workspace state stale", tone: .attention
    )
    expectStatus(
        state(map: .unavailable).status(at: .zero),
        "MacBook · Workspace map unavailable", words: "Workspace map unavailable", tone: .attention
    )
    expectStatus(
        state(mode: .unknown).status(at: .zero),
        "MacBook · Workspace state current · tiling mode unknown", words: "Workspace state current · tiling mode unknown", tone: .attention
    )
    expectStatus(state(map: .reading).status(at: .zero), "MacBook · Workspace state current", words: "Workspace state current", tone: .inactive)
    expectStatus(state().status(at: .seconds(6)), "MacBook · Mac not responding", words: "Mac not responding", tone: .attention)
    var failed = state()
    failed.connectionFailed()
    expectStatus(failed.status(at: .zero), "MacBook · Mac not responding", words: "Mac not responding", tone: .attention)
}

@Test("every tap outcome label has its tone: Switch failed is a failure, the others need attention")
func outcomeTones() {
    for (outcome, words, tone) in [
        (TapOutcome.switchFailed, "Switch failed", RemoteStatus.Tone.failure),
        (.switchUnconfirmed, "Switch unconfirmed", .attention),
        (.targetChanged, "Target changed", .attention),
    ] {
        var health = state()
        health.tapBegan(.previousWorkspace)
        health.tapEnded(outcome, at: .seconds(1))
        expectStatus(health.status(at: .seconds(1)), "MacBook · \(words)", words: words, tone: tone)
        #expect(health.label(at: .seconds(1)) == "MacBook · \(words)")
        #expect(health.outcomeLabel(at: .seconds(1)) == "MacBook · \(words)")
    }
    var confirmed = state()
    confirmed.tapBegan(.previousWorkspace)
    confirmed.tapEnded(.confirmed, at: .seconds(1))
    expectStatus(confirmed.status(at: .seconds(1)), "MacBook · Ready", words: "Ready", tone: .ready)
}

@Test("a status that names no Mac is its words alone")
func statusWithoutMac() {
    let status = RemoteStatus(macName: nil, words: "Local Network access denied", tone: .attention)
    #expect(status.label == "Local Network access denied")
}
