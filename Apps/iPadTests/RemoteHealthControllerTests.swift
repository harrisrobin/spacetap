import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTap

@MainActor
@Test("the visible panel expires on schedule without accumulating blocked requests", .timeLimit(.minutes(1)))
func blockedReplyExpiresWithoutRequestAccumulation() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await clock.waitForSleep(at: .seconds(6))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .milliseconds(5_999))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(recorder.last == "MacBook · Mac not responding")
    #expect(await sender.requestCount == 1)

    controller.stop()
    await sender.waitForCancellations(1)
}

@MainActor
@Test("backgrounding discards timers and reopening requires a fresh authenticated reply", .timeLimit(.minutes(1)))
func backgroundAndReopenStartsFreshSession() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(6))
    controller.stop()
    await clock.advance(to: .seconds(20))
    #expect(recorder.last == "Connecting to MacBook…")

    controller.start()
    await sender.waitForRequests(2)
    await clock.waitForSleep(at: .seconds(23))
    await clock.waitForSleep(at: .seconds(26))
    await clock.advance(to: .milliseconds(25_999))
    #expect(recorder.last == "Connecting to MacBook…")
    await clock.advance(to: .seconds(26))
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(recorder.last == "MacBook · Mac not responding")
}

@MainActor
@Test("an authenticated reply recovers in place and an old lifecycle cannot overwrite it", .timeLimit(.minutes(1)))
func authenticatedReplyRecoversCurrentLifecycleOnly() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender(cancelsRequests: false)
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    controller.stop()
    controller.start()
    await sender.waitForRequests(2)
    await sender.succeedRequest(1, response: healthResponse(requestID: 1))
    #expect(recorder.last == "Connecting to MacBook…")

    await sender.succeedRequest(2, response: healthResponse(requestID: 2))
    await recorder.waitFor("MacBook · Workspace state current")
    #expect(recorder.last == "MacBook · Workspace state current")
}

@MainActor
@Test("a bounded silent request waits for the six-second link deadline", .timeLimit(.minutes(1)))
func silentRequestTimeoutIsNotExplicitDisconnect() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.waitForCancellations(1)
    #expect(recorder.last == "Connecting to MacBook…")

    await clock.waitForSleep(at: .seconds(6))
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac not responding")
}

@MainActor
@Test("live replies do not extend blocked workspace evidence", .timeLimit(.minutes(1)))
func liveRepliesKeepLinkFreshWhileWorkspaceExpires() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await clock.waitForSleep(at: .seconds(6))
    await sender.succeedRequest(1, response: healthResponse(requestID: 1, remainingMilliseconds: 6_000))
    await recorder.waitFor("MacBook · Workspace state current")

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: healthResponse(requestID: 2, remainingMilliseconds: 3_000))
    await recorder.waitFor("MacBook · Workspace state current", count: 2)

    await clock.advance(to: .milliseconds(5_999))
    #expect(recorder.last == "MacBook · Workspace state current")
    await clock.advance(to: .seconds(6))
    await recorder.waitFor("MacBook · Mac connected · workspace state stale")
}

@MainActor
@Test("only an OS-reported local network denial replaces the connection status", .timeLimit(.minutes(1)))
func permissionAndOrdinaryFailuresStayDistinct() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder)

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.failRequest(1, with: PairingTransportError.connectionFailed)
    await recorder.waitFor("MacBook · Mac not responding")
    #expect(!recorder.values.contains { $0.contains("access denied") })

    let permissionClock = TestRemoteHealthClock()
    let permissionSender = ControlledHealthSender()
    let permissionRecorder = StatusRecorder()
    let permissionController = makeController(
        clock: permissionClock, sender: permissionSender, recorder: permissionRecorder
    )
    permissionController.start()
    defer { permissionController.stop() }
    await permissionSender.waitForRequests(1)
    await permissionSender.failRequest(1, with: PairingTransportError.localNetworkDenied)
    await permissionRecorder.waitFor("Local Network access denied · Enable Space Tap in Settings")
}

@MainActor
@Test("route recovery does not age a workspace observation taken after discovering the Mac", .timeLimit(.minutes(1)))
func discoveryDelayDoesNotExpireFreshObservation() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let recorder = StatusRecorder()
    let controller = makeController(
        clock: clock, sender: sender, recorder: recorder,
        discovery: DelayedDiscovery(clock: clock)
    )

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await sender.failRequest(1, with: PairingTransportError.connectionFailed)
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: healthResponse(requestID: 1, remainingMilliseconds: 3_000))
    await recorder.waitFor("MacBook · Workspace state current")
    await clock.advance(to: .milliseconds(7_999))
    #expect(recorder.last == "MacBook · Workspace state current")
    await clock.advance(to: .seconds(8))
    await recorder.waitFor("MacBook · Mac connected · workspace state stale")
}

private struct DelayedDiscovery: PairingPeerDiscovering {
    let clock: TestRemoteHealthClock

    func endpoints(timeout: Duration) async throws -> [PairingConnectionEndpoint] {
        await clock.advance(to: .seconds(5))
        return [.service(name: "MacBook")]
    }
}
