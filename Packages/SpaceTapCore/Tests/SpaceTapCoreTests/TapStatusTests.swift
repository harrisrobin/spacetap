import Foundation
import Testing
@testable import SpaceTapCore

private let session = UUID()
private let deskMap = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
    .init(label: "1", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false),
    .init(label: "2", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false),
])])
private let current = LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: deskMap)
private let two = TapTarget.workspace(display: "Studio", label: "2")

private func reply(
    _ requestID: UInt64,
    mode: RemoteHealthReply.ModeEvidence = .automatic(remainingMilliseconds: 60_000),
    workspace: Int64 = 60_000
) -> RemoteHealthReply {
    .init(
        requestID: requestID, sessionID: session,
        workspace: .observed(remainingMilliseconds: workspace), mode: mode,
        map: .verified(version: current.version, remainingMilliseconds: 60_000), mapUpdate: current
    )
}

private func ready() -> RemoteHealthState {
    var health = RemoteHealthState(macName: "MacBook", linkFreshness: .seconds(60))
    health.received(reply(1), at: .zero)
    return health
}

@Test("taps are enabled only at Ready and one at a time")
func tapsNeedReadyAndNoPendingTap() {
    var health = ready()
    #expect(health.tapsEnabled(at: .zero))
    health.tapBegan(two)
    #expect(health.pendingTap == two)
    #expect(!health.tapsEnabled(at: .zero))
    #expect(health.label(at: .zero) == "MacBook · Ready")
    health.tapEnded(.confirmed, at: .seconds(1))
    #expect(health.tapsEnabled(at: .seconds(1)))

    var paused = RemoteHealthState(macName: "MacBook")
    paused.received(reply(1, mode: .report(name: "paused", remainingMilliseconds: 6_000)), at: .zero)
    #expect(!paused.tapsEnabled(at: .zero))
}

@Test("each outcome label replaces Ready until just before five seconds, and Ready returns at five")
func outcomeLabelsLastFiveSeconds() {
    for (outcome, label) in [
        (TapOutcome.switchUnconfirmed, "MacBook · Switch unconfirmed"),
        (.switchFailed, "MacBook · Switch failed"),
        (.targetChanged, "MacBook · Target changed"),
    ] {
        var health = ready()
        health.tapBegan(two)
        health.tapEnded(outcome, at: .seconds(2))
        #expect(health.label(at: .seconds(2)) == label)
        #expect(health.label(at: .milliseconds(6_999)) == label)
        #expect(health.nextDeadline(after: .seconds(2)) == .seconds(7))
        #expect(health.label(at: .seconds(7)) == "MacBook · Ready")
        // The label never blocks the next tap.
        #expect(health.tapsEnabled(at: .seconds(3)))
    }
}

@Test("a confirmed tap and a refused one that the evidence explains show no label")
func confirmedAndNotReadyShowNoLabel() {
    for outcome in [TapOutcome.confirmed, .notReady] {
        var health = ready()
        health.tapBegan(two)
        health.tapEnded(outcome, at: .seconds(1))
        #expect(health.label(at: .seconds(1)) == "MacBook · Ready")
        #expect(health.outcomeLabel(at: .seconds(1)) == nil)
    }
}

@Test("the next tap clears an outcome label at once")
func nextTapClearsLabel() {
    var health = ready()
    health.tapBegan(two)
    health.tapEnded(.switchFailed, at: .seconds(1))
    #expect(health.label(at: .seconds(2)) == "MacBook · Switch failed")
    health.tapBegan(two)
    #expect(health.label(at: .seconds(2)) == "MacBook · Ready")
}

@Test("any status other than Ready shows as itself over an outcome label")
func otherStatusesWin() {
    var health = ready()
    health.tapBegan(two)
    health.tapEnded(.switchUnconfirmed, at: .seconds(1))
    health.received(reply(2, mode: .report(name: "paused", remainingMilliseconds: 6_000)), at: .seconds(2))
    #expect(health.label(at: .seconds(2)) == "MacBook · Spaceman paused")
    #expect(health.outcomeLabel(at: .seconds(2)) == nil)

    var stale = ready()
    stale.tapBegan(two)
    stale.tapEnded(.switchFailed, at: .seconds(1))
    stale.received(reply(2, workspace: 500), at: .seconds(1))
    #expect(stale.label(at: .milliseconds(1_499)) == "MacBook · Switch failed")
    #expect(stale.label(at: .milliseconds(1_500)) == "MacBook · Mac connected · workspace state stale")
}

@Test("a tap dropped in the background shows no label")
func droppedTapShowsNothing() {
    var health = ready()
    health.tapBegan(two)
    health.tapDropped()
    #expect(health.pendingTap == nil)
    #expect(health.label(at: .zero) == "MacBook · Ready")
}

@Test("a tap survives the wire unchanged")
func tapRoundTrip() throws {
    let tap = TapRequest(requestID: 4, heldMap: current.version, target: two)
    let decoded = try JSONDecoder().decode(TapRequest.self, from: JSONEncoder().encode(tap))
    #expect(decoded == tap)
    #expect(tap.isWellFormed)
    #expect(!TapRequest(requestID: 1, heldMap: nil, target: .workspace(display: "", label: "2")).isWellFormed)
}

@Test("a tap's reply lands even after a health reply to a later request")
func tapReplyIsNotDroppedAsOlder() {
    var health = ready()
    health.tapBegan(two)
    health.received(reply(3), at: .seconds(3))
    let switched = LiveMapUpdate(version: .init(sessionID: session, revision: 2), map: deskMap)
    health.received(.init(
        requestID: 2, sessionID: session,
        workspace: .observed(remainingMilliseconds: 60_000), mode: .automatic(remainingMilliseconds: 60_000),
        map: .verified(version: switched.version, remainingMilliseconds: 60_000), mapUpdate: switched
    ), isTapReply: true, at: .seconds(4))
    health.tapEnded(.confirmed, at: .seconds(4))
    #expect(health.heldMapVersion == switched.version)
    #expect(health.label(at: .seconds(4)) == "MacBook · Ready")
    // An ordinary reply to an older request is still ignored.
    health.received(reply(1), at: .seconds(5))
    #expect(health.heldMapVersion == switched.version)
}
