import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

private let studioTwo = TapTarget.workspace(display: "Studio", label: "2")

@MainActor
@Test("Spaceman refusing the command is Switch failed, with no confirmation wait and no second send", .timeLimit(.minutes(1)))
func refusedCommandFails() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    await desk.commands.answer(with: .refuse)

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    #expect(await tap.value.0 == .switchFailed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])
}

@MainActor
@Test("an error Spaceman reports while the Mac waits is Switch failed; an error already there before is not", .timeLimit(.minutes(1)))
func reportedErrorFails() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"), lastError: "Hotkeys unavailable")
    await desk.observer.waitForObservation(2)
    // The same error as before the command says nothing about this tap.
    await desk.observer.answer(testMap(onScreen: "1"), lastError: "Hotkeys unavailable")
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(testMap(onScreen: "1"), lastError: "Workspace 2 has no window 61")
    #expect(await tap.value.0 == .switchFailed)
    #expect(await desk.commands.sent.count == 1)
}

@MainActor
@Test("a slow or failed read before the command never holds the command back", .timeLimit(.minutes(1)))
func baselineNeverGatesTheCommand() async throws {
    // The quick read before the command does not answer within its second.
    let slow = try await TapDesk.ready()
    defer { slow.finish() }
    let first = slow.tap(studioTwo)
    await slow.observer.waitForObservation(1)
    await slow.clock.waitForSleeper(deadline: .seconds(1))
    await slow.clock.advance(to: .seconds(1))
    await slow.commands.waitForCommands(1)
    await slow.observer.waitForObservation(2)
    await slow.observer.answer(testMap(onScreen: "1"))
    await slow.observer.answer(testMap(onScreen: "2"))
    #expect(await first.value.0 == .confirmed)
    #expect(await slow.commands.sent == [.switchTarget(workspace: "2")])

    // It fails outright.
    let failing = try await TapDesk.ready()
    defer { failing.finish() }
    let second = failing.tap(studioTwo)
    await failing.observer.waitForObservation(1)
    await failing.observer.fail()
    await failing.commands.waitForCommands(1)
    await failing.observer.waitForObservation(2)
    await failing.observer.answer(testMap(onScreen: "2"))
    #expect(await second.value.0 == .confirmed)
}

@MainActor
@Test("a switch that landed is confirmed even when Spaceman reports some window would not move", .timeLimit(.minutes(1)))
func windowOperationErrorDoesNotFailALandedSwitch() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"), lastError: "1 window operation failed")
    #expect(await tap.value.0 == .confirmed)

    // Not landed yet, and only a window would not move: keep watching.
    let again = desk.tap(.workspace(display: "Studio", label: "1"), requestID: 4)
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(testMap(onScreen: "2"))
    await desk.observer.waitForObservation(4)
    await desk.observer.answer(testMap(onScreen: "2"), lastError: "2 window operations failed")
    await desk.observer.waitForObservation(5)
    await desk.observer.answer(testMap(onScreen: "1"), lastError: "2 window operations failed")
    #expect(await again.value.0 == .confirmed)
    #expect(SpacemanHealthPresentation.isWindowOperationsError("12 window operations failed"))
    #expect(!SpacemanHealthPresentation.isWindowOperationsError("No previous workspace"))
}

@MainActor
@Test("a command Spaceman never answers is Switch unconfirmed, because it may have run", .timeLimit(.minutes(1)))
func stalledCommandIsUnconfirmed() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }
    await desk.commands.answer(with: .stall)

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.commands.waitForCommands(1)
    await desk.clock.waitForSleeper(deadline: .seconds(1))
    await desk.clock.advance(to: .seconds(1))
    #expect(await tap.value.0 == .switchUnconfirmed)
    #expect(await desk.commands.sent.count == 1)
}
