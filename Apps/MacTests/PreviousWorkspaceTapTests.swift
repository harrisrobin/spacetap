import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// Workspaces 1 to 3 on one display, with focus on the on-screen workspace's tile.
private func oneDisplay(onScreen: String) -> WorkspaceMap {
    WorkspaceMap(displays: [.init(name: "Studio", workspaces: ["1", "2", "3"].map { label in
        .init(label: label, tileDetailsAvailable: true, tiles: [
            .init(slotID: UInt64(label)! * 10, app: .init(name: "App \(label)", iconKey: nil),
                  frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: label == onScreen),
        ], isOnScreen: label == onScreen, isFullscreenLayout: false)
    })])
}

@MainActor
@Test("after a keyboard switch from 1 to 3, Previous Workspace runs back-and-forth once and returns to 1", .timeLimit(.minutes(1)))
func previousWorkspaceReturns() async throws {
    // The iPad still shows Workspace 1: the keyboard switch to 3 has not reached it.
    let desk = try await TapDesk.ready(with: oneDisplay(onScreen: "1"))
    defer { desk.finish() }

    let tap = desk.tap(.previousWorkspace)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(oneDisplay(onScreen: "3"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(oneDisplay(onScreen: "1"))
    let (outcome, reply) = await tap.value
    #expect(outcome == .confirmed)
    #expect(await desk.commands.sent == [.backAndForth])
    #expect(SpacemanTapCommand.backAndForth.arguments == ["ctl", "back-and-forth"])
    // The map the iPad holds already shows Workspace 1, so none is resent.
    #expect(reply.mapUpdate == nil)
    #expect(reply.map == .verified(version: desk.held, remainingMilliseconds: 6_000))
}

@MainActor
@Test("with per-display workspaces on, focus moving to another display's workspace confirms Previous Workspace", .timeLimit(.minutes(1)))
func previousWorkspaceAcrossDisplays() async throws {
    func focus(on display: String) -> WorkspaceMap {
        let map = perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "1")
        return WorkspaceMap(displays: map.displays.map { shown in
            .init(id: shown.id, name: shown.name, workspaces: shown.workspaces.map { workspace in
                .init(label: workspace.label, tileDetailsAvailable: true, tiles: workspace.tiles.map { tile in
                    .init(slotID: tile.slotID, app: tile.app, frame: tile.frame,
                          isFocused: workspace.isOnScreen && shown.id == display)
                }, isOnScreen: workspace.isOnScreen, isFullscreenLayout: false, acceptsTaps: workspace.acceptsTaps)
            })
        })
    }
    let desk = try await TapDesk.ready(with: focus(on: "display-main"), perDisplay: true)
    defer { desk.finish() }

    // Both displays show a Workspace 1. Going back moves focus to the side display's.
    let tap = desk.tap(.previousWorkspace)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(focus(on: "display-main"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(focus(on: "display-side"))
    #expect(await tap.value.0 == .confirmed)
    #expect(await desk.commands.sent == [.backAndForth])
}

@MainActor
@Test("with no different workspace on screen or in focus within two seconds, Previous Workspace is unconfirmed", .timeLimit(.minutes(1)))
func previousWorkspaceUnconfirmed() async throws {
    let desk = try await TapDesk.ready(with: oneDisplay(onScreen: "1"))
    defer { desk.finish() }

    let tap = desk.tap(.previousWorkspace)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(oneDisplay(onScreen: "3"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(oneDisplay(onScreen: "3"))
    await desk.observer.waitForObservation(3)
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.clock.advance(to: .seconds(2))
    #expect(await tap.value.0 == .switchUnconfirmed)
    #expect(await desk.commands.sent == [.backAndForth])
}

@MainActor
@Test("with per-display workspaces on, a keyboard switch from 1 to 3 on one display is undone by Previous Workspace", .timeLimit(.minutes(1)))
func previousWorkspaceReturnsPerDisplay() async throws {
    let desk = try await TapDesk.ready(with: perDisplayTestMap(mainOnScreen: "1"), perDisplay: true)
    defer { desk.finish() }

    let tap = desk.tap(.previousWorkspace)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "3"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1"))
    let (outcome, reply) = await tap.value
    #expect(outcome == .confirmed)
    #expect(await desk.commands.sent == [.backAndForth])
    #expect(reply.mapUpdate == nil)
    #expect(reply.map == .verified(version: desk.held, remainingMilliseconds: 6_000))
}

@MainActor
@Test("going back to an empty workspace already on screen elsewhere shows in no read, so it ends unconfirmed", .timeLimit(.minutes(1)))
func previousWorkspaceToEmptyVisibleWorkspace() async throws {
    // Spaceman only moves the pointer there: no workspace changes on screen and
    // no window takes focus.
    let desk = try await TapDesk.ready(with: perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "3"), perDisplay: true)
    defer { desk.finish() }
    let tap = desk.tap(.previousWorkspace)
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "3"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "3"))
    await desk.observer.waitForObservation(3)
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.clock.advance(to: .seconds(2))
    #expect(await tap.value.0 == .switchUnconfirmed)
    #expect(await desk.commands.sent == [.backAndForth])
}
