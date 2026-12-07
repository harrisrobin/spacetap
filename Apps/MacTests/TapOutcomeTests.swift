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
    #expect(await desk.observer.count == 1)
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
@Test("Spaceman not answering before the command is Switch failed, and nothing is sent", .timeLimit(.minutes(1)))
func unreachableSpacemanFails() async throws {
    let desk = try await TapDesk.ready()
    defer { desk.finish() }

    let tap = desk.tap(studioTwo)
    await desk.observer.waitForObservation(1)
    await desk.clock.waitForSleeper(deadline: .milliseconds(500))
    await desk.clock.advance(to: .milliseconds(500))
    #expect(await tap.value.0 == .switchFailed)
    #expect(await desk.commands.sent.isEmpty)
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
