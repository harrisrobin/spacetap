import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

private let studioTwo = TapTarget.workspace(display: "Studio", label: "2")

@MainActor
@Test("a row tap passes one switch-target to Spaceman and is confirmed when the workspace is on screen", .timeLimit(.minutes(1)))
func rowTapIsConfirmed() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.commands.waitForCommands(1)
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"))
    let (outcome, reply) = await tap.value

    #expect(outcome == .confirmed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])
    #expect(SpacemanTapCommand.switchTarget(workspace: "2").arguments == ["ctl", "switch-target", "2"])
    // The reply carries the map that showed the switch, so the panel moves its marker at once.
    #expect(reply.mapUpdate?.map == testMap(onScreen: "2"))
    guard case .verified = reply.map else {
        Issue.record("Expected verified map evidence")
        return
    }
    #expect(!reply.macLocked)
}

@MainActor
@Test("the Mac keeps watching until the workspace is on screen, and gives up at two seconds", .timeLimit(.minutes(1)))
func confirmationWindow() async throws {
    // Just before two seconds: confirmed.
    let early = try await TapDesk.ready()
    defer { early.finish() }
    let first = early.tap(studioTwo)
    await early.observer.waitForObservation(1)
    await early.observer.answer(testMap(onScreen: "1"))
    await early.observer.waitForObservation(2)
    await early.observer.answer(testMap(onScreen: "1"))
    await early.observer.waitForObservation(3)
    await early.clock.advance(to: .milliseconds(1_999))
    await early.observer.answer(testMap(onScreen: "2"))
    #expect(await first.value.0 == .confirmed)

    // At two seconds with nothing seen: unconfirmed, and nothing is sent again.
    let late = try await TapDesk.ready()
    defer { late.finish() }
    let second = late.tap(studioTwo)
    await late.observer.waitForObservation(1)
    await late.observer.answer(testMap(onScreen: "1"))
    await late.observer.waitForObservation(2)
    await late.observer.answer(testMap(onScreen: "1"))
    await late.observer.waitForObservation(3)
    await late.clock.waitForSleeper(deadline: .seconds(2))
    await late.clock.advance(to: .seconds(2))
    #expect(await second.value.0 == .switchUnconfirmed)
    #expect(await late.commands.sent == [.switchTarget(workspace: "2")])
}

@MainActor
@Test("nothing reaches Spaceman while the Mac is locked", .timeLimit(.minutes(1)))
func lockedMacSendsNothing() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    await desk.session.setLocked(true)

    let (outcome, reply) = await desk.tap(studioTwo).value
    #expect(outcome == .notReady)
    #expect(reply.macLocked)
    #expect(reply.mapUpdate == nil)
    #expect(await desk.commands.sent.isEmpty)
    #expect(await desk.observer.count == 0)
}

@MainActor
@Test("nothing reaches Spaceman when the Mac's own view is not good enough for Ready", .timeLimit(.minutes(1)))
func notReadySendsNothing() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    // Six seconds on, the workspace observation and tiling mode report have
    // both gone stale and no health check has answered since.
    await desk.clock.advance(to: .seconds(6))
    let (outcome, _) = await desk.tap(studioTwo).value
    #expect(outcome == .notReady)
    #expect(await desk.commands.sent.isEmpty)
}

@MainActor
@Test("a row that is gone, view only, or from another companion session is Target changed, with nothing sent", .timeLimit(.minutes(1)))
func staleRowTargetsSendNothing() async throws {
    let desk = try await TapDesk.ready(with: perDisplayTestMap(mainOnScreen: "1"), perDisplay: true)
    defer { desk.finish() }

    let gone = await desk.tap(.workspace(display: "display-main", label: "7")).value
    let viewOnly = await desk.tap(.workspace(display: "display-side", label: "3")).value
    let otherSession = await desk.tap(
        .workspace(display: "display-main", label: "2"),
        held: SnapshotVersion(sessionID: UUID(), revision: desk.held.revision)
    ).value
    let unknownDisplay = await desk.tap(.workspace(display: "display-gone", label: "2")).value

    #expect([gone.0, viewOnly.0, otherSession.0, unknownDisplay.0] == Array(repeating: .targetChanged, count: 4))
    #expect(await desk.commands.sent.isEmpty)
    #expect(await desk.observer.count == 0)
}

@MainActor
@Test("with per-display workspaces on, a numbered row on any display is named through a window on it, never a bare number", .timeLimit(.minutes(1)))
func perDisplayRowTapsNameAWindow() async throws {
    let desk = try await TapDesk.ready(with: perDisplayTestMap(mainOnScreen: "1"), perDisplay: true)
    defer { desk.finish() }

    let main = desk.tap(.workspace(display: "display-main", label: "2"), requestID: 3)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1"))
    await desk.observer.waitForObservation(2)
    // The side display showing a Workspace 2 is not the main display's.
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "2"))
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "2", sideOnScreen: "2"))
    #expect(await main.value.0 == .confirmed)

    let side = desk.tap(.workspace(display: "display-side", label: "2"), requestID: 4)
    await desk.observer.waitForObservation(4)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "2"))
    await desk.observer.waitForObservation(5)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "2", sideOnScreen: "2"))
    #expect(await side.value.0 == .confirmed)

    #expect(await desk.commands.sent == [
        .switchTargetWindow(workspace: "2", window: 21),
        .switchTargetWindow(workspace: "2", window: 61),
    ])
    #expect(SpacemanTapCommand.switchTargetWindow(workspace: "2", window: 61).arguments
        == ["ctl", "switch-target", "2", "--window", "61"])
}

@MainActor
@Test("a repeated tap ID never runs again: unconfirmed while the first runs, then the first outcome", .timeLimit(.minutes(1)))
func repeatedTapRunsOnce() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    let id = UUID()

    let first = desk.tap(studioTwo, id: id)
    await desk.observer.waitForObservation(1)
    let repeated = await desk.tap(studioTwo, id: id, requestID: 4).value
    #expect(repeated.0 == .switchUnconfirmed)

    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"))
    #expect(await first.value.0 == .confirmed)

    let later = await desk.tap(studioTwo, id: id, requestID: 5).value
    #expect(later.0 == .confirmed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])
    #expect(await desk.observer.count == 2)
}

@MainActor
@Test("two taps run one at a time in arrival order", .timeLimit(.minutes(1)))
func tapsRunInOrder() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }

    let first = desk.tap(studioTwo, requestID: 3)
    await desk.observer.waitForObservation(1)
    let second = desk.tap(.workspace(display: "Studio", label: "1"), requestID: 4)
    // The second waits: no observation or command of its own yet.
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await desk.observer.count == 1)

    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"))
    #expect(await first.value.0 == .confirmed)

    await desk.observer.waitForObservation(3)
    await desk.observer.answer(testMap(onScreen: "2"))
    await desk.observer.waitForObservation(4)
    await desk.observer.answer(testMap(onScreen: "1"))
    #expect(await second.value.0 == .confirmed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2"), .switchTarget(workspace: "1")])
}

@MainActor
@Test("health replies keep flowing to every iPad while a tap waits, and a stalled map read does not hold the tap", .timeLimit(.minutes(1)))
func healthFlowsDuringTap() async throws {
    let desk = try await TapDesk.ready()
    defer {
        desk.finish()
        desk.health.remoteAccessRevoked(observerID: "ipad-2")
    }
    // The health check's own map read, sharing its live state, never answers.
    await desk.reader.waitForRead(count: 2)

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)

    let first = await desk.health.remoteHealthRequested(requestID: 10, observerID: "ipad", heldMap: desk.held)
    let second = await desk.health.remoteHealthRequested(requestID: 1, observerID: "ipad-2")
    #expect(first.requestID == 10)
    #expect(second.mapUpdate?.map == testMap(onScreen: "1"))

    await desk.observer.answer(testMap(onScreen: "2"))
    let (outcome, reply) = await tap.value
    #expect(outcome == .confirmed)
    #expect(reply.mapUpdate?.map == testMap(onScreen: "2"))
}

@MainActor
@Test("the Mac answers a revoked iPad's tap with a rejection and passes nothing on")
func revokedIPadTapReachesNothing() async throws {
    let authority = PairingAuthority()
    let counter = TapCounter()
    let response = await MacPairingService.respond(
        to: .tap(deviceID: "ipad-1", credential: .init(value: "revoked"), tap: .init(
            requestID: 1, heldMap: nil, target: studioTwo
        )),
        authority: authority, macID: "mac", macName: "MacBook",
        health: { _, _, _, _, _ in fatalError("no health request") },
        icon: { _ in nil },
        tap: { tap, _ in
            await counter.record()
            return (.confirmed, RemoteHealthReply(requestID: tap.requestID, sessionID: UUID(), workspace: .checking, mode: .unknown))
        }
    )
    guard case .rejected(.credentialRejected) = response else {
        Issue.record("Expected the tap to be rejected")
        return
    }
    #expect(await counter.count == 0)
}

private actor TapCounter {
    private(set) var count = 0
    func record() { count += 1 }
}

@MainActor
@Test("a scheduled read that started before a tap's read and lands after it never replaces the newer map", .timeLimit(.minutes(1)))
func olderReadLandingLateIsIgnored() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    // The health check's own map read started before the tap and is still out.
    await desk.reader.waitForRead(count: 2)

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"))
    let (outcome, tapReply) = await tap.value
    #expect(outcome == .confirmed)
    let newer = try #require(tapReply.mapUpdate)

    // Now the older read lands, still showing Workspace 1.
    await desk.reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(2, in: desk.health)
    let after = await desk.health.remoteHealthRequested(requestID: 10, observerID: "ipad", heldMap: newer.version)
    #expect(after.mapUpdate == nil)
    #expect(after.map == .verified(version: newer.version, remainingMilliseconds: 6_000))
    let fresh = await desk.health.remoteHealthRequested(requestID: 11, observerID: "ipad", heldMap: nil)
    #expect(fresh.mapUpdate == newer)
}
