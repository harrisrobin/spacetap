import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// The two-display desk with per-display workspaces on: Workspace 3 is empty
/// on both displays, so no window can name it.
@MainActor
private func perDisplayDesk(capabilities: Set<String>) async throws -> TapDesk {
    let map = perDisplayTestMap(mainOnScreen: "1")
    var evidence = map.testEvidence(perDisplay: true)
    evidence.perDisplayWorkspaces = true
    evidence.durableDisplays = ["display-main": "main-spaceman-id", "display-side": "side-spaceman-id"]
    return try await TapDesk.ready(with: map, perDisplay: true, evidence: evidence, capabilities: capabilities)
}

@MainActor
private func acceptsTaps(_ label: String, on display: String, in desk: TapDesk) -> Bool? {
    desk.health.currentMap?.map.workspace(display: display, label: label)?.acceptsTaps
}

@MainActor
@Test("with a Spaceman that names a display, an empty numbered workspace on either display takes a tap, named by that display", .timeLimit(.minutes(1)))
func emptyWorkspaceTakesATapByDisplay() async throws {
    let desk = try await perDisplayDesk(capabilities: [SpacemanCapability.switchTargetDisplay])
    defer { desk.finish() }
    #expect(acceptsTaps("3", on: "display-side", in: desk) == true)
    #expect(acceptsTaps("3", on: "display-main", in: desk) == true)

    let tap = desk.tap(.workspace(display: "display-side", label: "3"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "3"))
    #expect(await tap.value.0 == .confirmed)
    // Rows a window can name keep being named through it.
    let windowNamed = desk.tap(.workspace(display: "display-side", label: "2"), requestID: 4)
    await desk.observer.waitForObservation(3)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "3"))
    await desk.observer.waitForObservation(4)
    await desk.observer.answer(perDisplayTestMap(mainOnScreen: "1", sideOnScreen: "2"))
    #expect(await windowNamed.value.0 == .confirmed)
    #expect(await desk.commands.sent == [
        .switchTargetDisplay(workspace: "3", display: "side-spaceman-id"),
        .switchTargetWindow(workspace: "2", window: 61),
    ])
    #expect(SpacemanTapCommand.switchTargetDisplay(workspace: "3", display: "side-spaceman-id").arguments
        == ["ctl", "switch-target", "3", "--display", "side-spaceman-id"])
}

@MainActor
@Test("with a Spaceman that cannot name a display, such a workspace stays view only and a tap on it sends nothing", .timeLimit(.minutes(1)))
func emptyWorkspaceStaysViewOnlyWithAnOlderSpaceman() async throws {
    let desk = try await perDisplayDesk(capabilities: [])
    defer { desk.finish() }
    #expect(acceptsTaps("3", on: "display-side", in: desk) == false)
    #expect(acceptsTaps("1", on: "display-side", in: desk) == true)
    let (outcome, _) = await desk.tap(.workspace(display: "display-side", label: "3")).value
    #expect(outcome == .targetChanged)
    #expect(await desk.commands.sent.isEmpty)
}

@MainActor
@Test("Spaceman gaining the display argument makes the map's empty workspaces buttons in a new version", .timeLimit(.minutes(1)))
func gainingTheArgumentIsANewMap() async throws {
    let desk = try await perDisplayDesk(capabilities: [])
    defer { desk.finish() }
    let before = try #require(desk.health.currentMap?.version)
    desk.health.spacemanCapabilitiesChanged([SpacemanCapability.switchTargetDisplay], at: await desk.clock.now())
    #expect(desk.health.currentMap?.version != before)
    #expect(acceptsTaps("3", on: "display-side", in: desk) == true)
    let cards = LiveMapCards(map: try #require(desk.health.currentMap?.map))
    #expect(cards.emptyLabels.filter { $0.label == "3" }.allSatisfy { $0.acceptsTaps })
}

@MainActor
@Test("with per-display workspaces off nothing changes: every workspace is named by its label", .timeLimit(.minutes(1)))
func perDisplayOffIsUnchanged() async throws {
    let desk = try await TapDesk.ready(capabilities: [SpacemanCapability.switchTargetDisplay])
    defer { desk.finish() }
    let tap = desk.tap(.workspace(display: "Studio", label: "2"))
    await desk.observer.waitForObservation(1)
    await desk.observer.answer(testMap(onScreen: "1"))
    await desk.observer.waitForObservation(2)
    await desk.observer.answer(testMap(onScreen: "2"))
    #expect(await tap.value.0 == .confirmed)
    #expect(await desk.commands.sent == [.switchTarget(workspace: "2")])
}
