import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTap

/// A healthy reply from a Mac that holds requests, held `heldMilliseconds`.
private func holdingResponse(
    requestID: UInt64,
    _ update: LiveMapUpdate,
    sending: Bool = true,
    heldMilliseconds: Int64? = nil
) -> PairingWireResponse {
    guard case let .health(macID, macName, reply) = verifiedResponse(requestID: requestID, update, sending: sending) else {
        fatalError("verifiedResponse returns a health reply")
    }
    return .health(macID: macID, macName: macName, reply: .init(
        requestID: reply.requestID, sessionID: reply.sessionID, workspace: reply.workspace, mode: reply.mode,
        map: reply.map, mapUpdate: reply.mapUpdate, macLocked: reply.macLocked,
        holdsRequests: true, heldMilliseconds: heldMilliseconds
    ))
}

private extension ControlledHealthSender {
    /// The hold the health request at `index` carried, or nil without one.
    func hold(inRequest index: Int) -> HealthHold? {
        guard index <= requests.count, case let .health(_, _, _, _, hold, _) = requests[index - 1] else { return nil }
        return hold
    }
}

@MainActor
private func holdingPanel() async -> (TestRemoteHealthClock, ControlledHealthSender, StatusRecorder, MapRecorder, RemoteHealthController) {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let status = StatusRecorder()
    let maps = MapRecorder()
    let controller = RemoteHealthController(
        pairing: .init(
            macID: "mac-1", macName: "MacBook", host: "mac.local", port: 7842,
            fingerprint: "fingerprint", deviceID: "ipad-1", credential: .init(value: "credential")
        ),
        sender: sender,
        discovery: EmptyDiscovery(),
        now: { clock.now },
        sleepUntil: { try await clock.sleep(until: $0) },
        attemptsOnClock: true,
        statusDidChange: { status.record($0) },
        credentialWasRejected: {},
        identityChanged: {}
    )
    controller.mapDidChange = { maps.record($0) }
    controller.start()
    await sender.waitForRequests(1)
    #expect(await sender.hold(inRequest: 1) == nil)
    await sender.succeedRequest(1, response: holdingResponse(requestID: 1, tapUpdate(1, onScreen: "1")))
    await status.waitFor("MacBook · Ready")
    return (clock, sender, status, maps, controller)
}

@MainActor
@Test("with a Mac that holds, the iPad asks again 100 ms after each reply and never has two requests out", .timeLimit(.minutes(1)))
func holdingMacIsAskedAgainAfterEachReply() async {
    let (clock, sender, _, _, controller) = await holdingPanel()
    defer { controller.stop() }

    await clock.waitForSleep(at: .milliseconds(100))
    await clock.advance(to: .milliseconds(99))
    #expect(await sender.requestCount == 1)
    await clock.advance(to: .milliseconds(100))
    await sender.waitForRequests(2)
    let hold = await sender.hold(inRequest: 2)
    #expect(hold == HealthHold(wait: .seconds(2), shownReply: 1))

    // The 3-second poll finds the held request out and sends nothing.
    await clock.advance(to: .seconds(2))
    await clock.advance(to: .seconds(3))
    #expect(await sender.requestCount == 2)

    await sender.succeedRequest(2, response: holdingResponse(requestID: 2, tapUpdate(1, onScreen: "1"), sending: false, heldMilliseconds: 2_900))
    await clock.waitForSleep(at: .milliseconds(3_100))
    await clock.advance(to: .milliseconds(3_100))
    await sender.waitForRequests(3)
    #expect(await sender.hold(inRequest: 3)?.shownReply == 2)
}

@MainActor
@Test("a map change the Mac answers a held request with shows at once, its evidence anchored at request plus hold", .timeLimit(.minutes(1)))
func heldReplyShowsItsChangeAtOnce() async {
    let (clock, sender, status, maps, controller) = await holdingPanel()
    defer { controller.stop() }

    await clock.waitForSleep(at: .milliseconds(100))
    await clock.advance(to: .milliseconds(100))
    await sender.waitForRequests(2)
    // The reply was sent 1.5 s into the hold and takes until 2.4 s to arrive.
    await clock.advance(to: .milliseconds(2_400))
    await sender.succeedRequest(2, response: holdingResponse(requestID: 2, tapUpdate(2, onScreen: "2"), heldMilliseconds: 1_500))
    await maps.waitForCards(LiveMapCards(map: tapMap(onScreen: "2")).transcript)

    // Its evidence counts from 1.6 s, request plus hold, not from its arrival.
    await clock.advance(to: .milliseconds(7_599))
    #expect(status.last == "MacBook · Ready")
    await clock.advance(to: .milliseconds(7_600))
    await status.waitFor("MacBook · Mac connected · workspace state stale")
}

@MainActor
@Test("a poll tick in the 100 ms after a reply leaves the next request to the follow-up", .timeLimit(.minutes(1)))
func pollTickWaitsForTheFollowUp() async {
    let (clock, sender, _, _, controller) = await holdingPanel()
    defer { controller.stop() }

    await clock.waitForSleep(at: .milliseconds(100))
    await clock.advance(to: .milliseconds(100))
    await sender.waitForRequests(2)
    await clock.advance(to: .milliseconds(2_950))
    await sender.succeedRequest(2, response: holdingResponse(requestID: 2, tapUpdate(1, onScreen: "1"), sending: false, heldMilliseconds: 2_000))
    await clock.waitForSleep(at: .milliseconds(3_050))

    // The poll's tick at 3 s finds a follow-up due and sends nothing.
    await clock.advance(to: .seconds(3))
    await clock.waitForSleep(at: .seconds(6))
    #expect(await sender.requestCount == 2)
    await clock.advance(to: .milliseconds(3_050))
    await sender.waitForRequests(3)
    #expect(await sender.hold(inRequest: 3)?.shownReply == 2)
}

@MainActor
@Test("a held request is lost 2 seconds after its wait, then the 3-second poll recovers as before", .timeLimit(.minutes(1)))
func lostHeldRequestFallsBackToThePoll() async {
    let (clock, sender, status, _, controller) = await holdingPanel()
    defer { controller.stop() }

    await clock.waitForSleep(at: .milliseconds(100))
    await clock.advance(to: .milliseconds(100))
    await sender.waitForRequests(2)
    await clock.waitForSleep(at: .milliseconds(4_100))
    // The poll at 3 s finds the held request out, and sleeps until 6 s
    // beside the link's own deadline.
    await clock.advance(to: .seconds(3))
    await clock.waitForSleep(at: .seconds(6), count: 2)
    await clock.advance(to: .milliseconds(4_099))
    #expect(await sender.requestCount == 2)
    await clock.advance(to: .milliseconds(4_100))
    await sender.waitForCancellations(1)
    await panelCondition { !controller.isAskingForHealth }

    // The link still counts from the last reply, and the next request goes
    // out on the poll, without a hold.
    await clock.advance(to: .seconds(6))
    await status.waitFor("MacBook · Mac not responding")
    await sender.waitForRequests(3)
    #expect(await sender.hold(inRequest: 3) == nil)
}

@MainActor
@Test("with a Mac that does not hold, the iPad polls every 3 seconds without a hold", .timeLimit(.minutes(1)))
func nonHoldingMacKeepsThePoll() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let status = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: status)
    defer { controller.stop() }

    controller.start()
    await sender.waitForRequests(1)
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, tapUpdate(1, onScreen: "1")))
    await status.waitFor("MacBook · Ready")
    await clock.advance(to: .milliseconds(2_999))
    #expect(await sender.requestCount == 1)
    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    #expect(await sender.hold(inRequest: 2) == nil)
}

@MainActor
@Test("a tap goes out at once while a health request is held, and its reply carries the map", .timeLimit(.minutes(1)))
func tapIsSentWhileARequestIsHeld() async throws {
    let (clock, sender, _, maps, controller) = await holdingPanel()
    defer { controller.stop() }

    await clock.waitForSleep(at: .milliseconds(100))
    await clock.advance(to: .milliseconds(100))
    await sender.waitForRequests(2)

    controller.tap(.workspace(display: "display-main", label: "2"))
    await sender.waitForRequests(3)
    guard case let .tap(_, _, tap) = await sender.requests[2] else {
        Issue.record("Expected a tap")
        return
    }
    #expect(tap.target == .workspace(display: "display-main", label: "2"))
    await sender.succeedRequest(3, response: tapReply(requestID: 3, outcome: .confirmed, tapUpdate(2, onScreen: "2")))
    await maps.waitForCards(LiveMapCards(map: tapMap(onScreen: "2")).transcript)

    // The held request's next hold names the tap's reply as what the panel shows.
    await sender.succeedRequest(2, response: holdingResponse(requestID: 2, tapUpdate(2, onScreen: "2"), sending: false, heldMilliseconds: 100))
    await clock.waitForSleep(at: .milliseconds(200))
    await clock.advance(to: .milliseconds(200))
    await sender.waitForRequests(4)
    #expect(await sender.hold(inRequest: 4)?.shownReply == 3)
}
