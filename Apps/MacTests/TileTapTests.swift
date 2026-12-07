import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

private func tile(_ slot: UInt64, label: String = "1") -> TapTarget {
    .tile(display: "Studio", label: label, slotID: slot)
}

@MainActor
@Test("a tile on a hidden workspace is named by its own window and confirmed only when that window has focus", .timeLimit(.minutes(1)))
func hiddenTileTap() async throws {
    // Two Notes windows on hidden Workspace 1: two separate targets.
    let desk = try await TapDesk.ready(with: testMap(onScreen: "2", apps: ["Notes", "Notes"]))
    defer { desk.finish() }

    let tap = desk.tap(tile(2))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "2", apps: ["Notes", "Notes"]))
    await desk.observer.waitForObservation(2)
    // On screen, but the other Notes window has focus: not yet.
    await desk.observer.answer(testMap(onScreen: "1", apps: ["Notes", "Notes"]), focused: testWindow(1))
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(testMap(onScreen: "1", apps: ["Notes", "Notes"]), focused: testWindow(2))
    let (outcome, reply) = await tap.value

    #expect(outcome == .confirmed)
    #expect(await desk.commands.sent == [.switchTargetWindow(workspace: "1", window: 2)])
    #expect(reply.mapUpdate?.map == testMap(onScreen: "1", apps: ["Notes", "Notes"]))
}

@MainActor
@Test("a tile on the visible workspace moves focus to that window", .timeLimit(.minutes(1)))
func visibleTileTap() async throws {
    let desk = try await TapDesk.ready(with: testMap(onScreen: "1", apps: ["Notes", "Mail"]))
    defer { desk.finish() }

    let tap = desk.tap(tile(2))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1", apps: ["Notes", "Mail"]), focused: testWindow(1))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "1", apps: ["Notes", "Mail"]), focused: testWindow(2))
    #expect(await tap.value.0 == .confirmed)
    #expect(await desk.commands.sent == [.switchTargetWindow(workspace: "1", window: 2)])
}

@MainActor
@Test("a slot that now holds a different window, a slot that is gone, or a version never sent is Target changed, with nothing sent", .timeLimit(.minutes(1)))
func replacedWindowIsTargetChanged() async throws {
    let map = testMap(onScreen: "2", apps: ["Notes", "Notes"])
    let desk = try await TapDesk.ready(with: map)
    defer { desk.finish() }

    // The Mac's next read finds another window in slot 1. The map the iPad
    // sees is unchanged, but the version moves.
    var replaced = map.testWindows
    replaced[.init(row: .init(display: "Studio", label: "1"), slotID: 1)] = testWindow(99)
    await desk.reader.waitForRead(count: 2)
    await desk.reader.finishRead(with: map, evidence: .init(windows: replaced, rowNames: map.testEvidence().rowNames))
    await waitForFinishedMapReads(2, in: desk.health)
    let current = try #require(await desk.health.remoteHealthRequested(requestID: 3, observerID: "ipad", heldMap: desk.held).mapUpdate)
    #expect(current.map == map)
    #expect(current.version != desk.held)

    let reused = await desk.tap(tile(1), requestID: 4).value
    let gone = await desk.tap(tile(7), requestID: 5).value
    let unknown = await desk.tap(tile(2), requestID: 6, held: .init(sessionID: desk.held.sessionID, revision: 99)).value
    #expect([reused.0, gone.0, unknown.0] == [.targetChanged, .targetChanged, .targetChanged])
    #expect(await desk.commands.sent.isEmpty)
    #expect(await desk.observer.count == 0)
}

@MainActor
@Test("the Mac remembers the windows of a replaced version for ten seconds, then answers Target changed", .timeLimit(.minutes(1)))
func replacedVersionIsRememberedTenSeconds() async throws {
    let map = testMap(onScreen: "2", apps: ["Notes", "Notes"])
    let desk = try await TapDesk.ready(with: map)
    defer { desk.finish() }
    var replaced = map.testWindows
    replaced[.init(row: .init(display: "Studio", label: "1"), slotID: 1)] = testWindow(99)
    let evidence = LiveMapEvidence(windows: replaced, rowNames: map.testEvidence().rowNames)

    await desk.reader.waitForRead(count: 2)
    await desk.reader.finishRead(with: map, evidence: evidence)
    await waitForFinishedMapReads(2, in: desk.health)

    /// Keeps the Mac at Ready through a scheduled health check.
    func healthCheck(at instant: Duration, probe: Int) async {
        await desk.clock.advance(to: instant)
        await desk.source.waitForWorkspaceProbe(count: probe)
        await desk.source.completeHealthProbe()
        await desk.reader.waitForRead(count: probe + 1)
        await desk.reader.finishRead(with: map, evidence: evidence)
        await waitForFinishedMapReads(probe + 1, in: desk.health)
        // The iPad keeps asking, so the watch stays open.
        _ = await desk.health.remoteHealthRequested(requestID: UInt64(10 + probe), observerID: "ipad", heldMap: desk.held)
    }
    await healthCheck(at: .milliseconds(1_500), probe: 2)
    await healthCheck(at: .milliseconds(4_500), probe: 3)
    await healthCheck(at: .milliseconds(7_500), probe: 4)

    // Seven and a half seconds after the replacement, slot 2 still holds the
    // window the older version showed, so the tap goes ahead.
    let early = desk.tap(tile(2), requestID: 4)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(map, windows: replaced)
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "1", apps: ["Notes", "Notes"]), windows: replaced, focused: testWindow(2))
    #expect(await early.value.0 == .confirmed)

    await healthCheck(at: .milliseconds(10_500), probe: 5)
    let late = await desk.tap(tile(2), requestID: 5).value
    #expect(late.0 == .targetChanged)
    #expect(await desk.commands.sent == [.switchTargetWindow(workspace: "1", window: 2)])
}
