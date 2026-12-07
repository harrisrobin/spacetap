import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// The rows the paired iPad shows for a capture, as plain text.
private func transcript(_ input: SpacemanCaptureInput) throws -> [String] {
    LiveMapRows(map: try WorkspaceMapCapture().capture(input).map).transcript
}


@Test("with per-display workspaces on, two displays both showing Workspace 1 keep their own rows, markers and tiles")
func bothDisplaysShowWorkspaceOne() throws {
    let lines = try transcript(PerDisplayFixtures.input(perDisplay: true))
    #expect(lines == ["Studio"] + [
        "Workspace 1 · On screen: M",
        "Workspace 2: No tiled windows",
        "Workspace 3: T",
    ] + (4...10).map { "Workspace \($0): No tiled windows" } + ["Side"] + [
        "Workspace 1 · On screen · View only: [L]",
        "Workspace 2 · View only: S S",
    ] + (3...10).map { "Workspace \($0) · View only: No tiled windows" } + [
        "Workspace D: No tiled windows",
    ])
}

@Test("each display's rows carry that display's identity, so two Workspace 1 rows are told apart")
func rowsAreIdentifiedByDisplay() throws {
    let snapshot = try WorkspaceMapCapture().capture(PerDisplayFixtures.input(perDisplay: true))
    let ids = snapshot.displays.map(\.id)
    #expect(Set(ids).count == 2)
    #expect(!ids.contains("main-id") && !ids.contains("side-id"))

    let rows = LiveMapRows(map: snapshot.map)
    let ones = rows.rows.filter { $0.label == "1" }
    #expect(ones.count == 2)
    #expect(Set(ones.map(\.id)).count == 2)
    #expect(Set(rows.rows.map(\.id)).count == rows.rows.count)
}

@Test("display identities stay the same across reads in one companion session and differ in another")
func displayIdentitiesAreStablePerSession() throws {
    let input = PerDisplayFixtures.input(perDisplay: true)
    let first = try WorkspaceMapCapture(displaySalt: "session-a").capture(input).displays.map(\.id)
    let again = try WorkspaceMapCapture(displaySalt: "session-a").capture(input).displays.map(\.id)
    let other = try WorkspaceMapCapture(displaySalt: "session-b").capture(input).displays.map(\.id)
    #expect(first == again)
    #expect(first != other)
}

@Test("a display with no saved set shows its on-screen workspace and marks the rest Tile details unavailable")
func displayWithoutSavedSet() throws {
    let lines = try transcript(PerDisplayFixtures.input(
        perDisplay: true, state: PerDisplayFixtures.state(withSidePool: false)
    ))
    let side = Array(lines.drop { $0 != "Side" })
    #expect(side == ["Side", "Workspace 1 · On screen · View only: [L]"]
        + (2...10).map { "Workspace \($0) · View only: Tile details unavailable" }
        + ["Workspace D: No tiled windows"])
    // The main display keeps its own saved layouts.
    #expect(lines[3] == "Workspace 3: T")
}

@Test("with the setting off or missing, numbered workspaces group by their assigned display as before")
func settingOffKeepsTodaysMap() throws {
    let expected = ["Studio", "Workspace 1 · On screen: M", "Workspace 2: No tiled windows", "Workspace 3: T"]
        + (4...6).map { "Workspace \($0): No tiled windows" }
        + ["Side", "Workspace 7 · On screen: [L]"]
        + (8...10).map { "Workspace \($0): No tiled windows" }
        + ["Workspace D: No tiled windows"]
    for setting in [false, nil] as [Bool?] {
        let lines = try transcript(PerDisplayFixtures.input(perDisplay: setting, live: PerDisplayFixtures.mainOneSideSeven))
        #expect(lines == expected)
    }
}

@Test("turning the setting on or off regroups the map on the next read")
func settingChangeRegroups() throws {
    let capture = WorkspaceMapCapture(displaySalt: "session")
    let off = try capture.capture(PerDisplayFixtures.input(perDisplay: false, live: PerDisplayFixtures.mainOneSideSeven))
    #expect(off.displays.map { $0.workspaces.count } == [6, 5])
    #expect(off.displays.flatMap(\.workspaces).allSatisfy { $0.acceptsTaps })

    let on = try capture.capture(PerDisplayFixtures.input(perDisplay: true))
    #expect(on.displays.map { $0.workspaces.count } == [10, 11])
    #expect(on.displays.map(\.id) == off.displays.map(\.id))

    let offAgain = try capture.capture(PerDisplayFixtures.input(perDisplay: false, live: PerDisplayFixtures.mainOneSideSeven))
    #expect(offAgain.map == off.map)
}

@Test("an unplugged display leaves the map on the next read, and its named workspace moves to the main display")
func unpluggedDisplay() throws {
    let lines = try transcript(PerDisplayFixtures.input(
        perDisplay: true, displays: PerDisplayFixtures.mainOnly, live: PerDisplayFixtures.mainShowsThree
    ))
    #expect(lines == ["Studio", "Workspace 1: M", "Workspace 2: No tiled windows", "Workspace 3 · On screen: T"]
        + (4...10).map { "Workspace \($0): No tiled windows" }
        + ["Workspace D: No tiled windows"])
}

@Test("view only applies to other displays' numbered rows; the main display's rows and named rows take taps")
func viewOnlyRows() throws {
    let on = try WorkspaceMapCapture().capture(PerDisplayFixtures.input(perDisplay: true))
    #expect(on.displays[0].workspaces.allSatisfy { $0.acceptsTaps })
    let side = on.displays[1].workspaces
    #expect(side.filter(\.acceptsTaps).map(\.label) == ["D"])
}

@Test("the map names apps but carries no window identities, titles or process identifiers")
func mapCarriesNoWindowIdentities() throws {
    let map = try WorkspaceMapCapture().capture(PerDisplayFixtures.input(perDisplay: true)).map
    let json = String(decoding: try JSONEncoder().encode(map), as: UTF8.self)
    for forbidden in ["pid", "window_id", "launched", "main-id", "side-id", "title"] {
        #expect(!json.contains(forbidden), "map JSON contains \(forbidden)")
    }
}

@Test("the Mac remembers the window behind each tile on every display, keyed by display and slot")
func windowsBehindTiles() throws {
    let (snapshot, evidence) = try WorkspaceMapCapture().captureWithEvidence(PerDisplayFixtures.input(perDisplay: true))
    let side = snapshot.displays[1].id
    let main = snapshot.displays[0].id
    #expect(evidence.windows[.init(row: .init(display: side, label: "2"), slotID: 72)]?.windowID == 66)
    #expect(evidence.windows[.init(row: .init(display: side, label: "2"), slotID: 73)]?.windowID == 67)
    #expect(evidence.windows[.init(row: .init(display: side, label: "1"), slotID: 71)]?.windowID == 77)
    #expect(evidence.windows[.init(row: .init(display: main, label: "1"), slotID: 11)]?.windowID == 11)
    #expect(evidence.windows[.init(row: .init(display: main, label: "3"), slotID: 33)]?.windowID == 33)
    #expect(evidence.focusedWindow?.windowID == 77)
}
