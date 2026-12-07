import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// What the paired iPad's rows say for each capture fixture, from the Mac's
/// decoding of Spaceman's reports to the text and VoiceOver labels.
private func rows(_ input: SpacemanCaptureInput) throws -> LiveMapRows {
    LiveMapRows(map: try WorkspaceMapCapture().capture(input).map)
}

@Test("a hidden nested split reads in order, with two Notes windows told apart")
func nestedSplitRows() throws {
    let rows = try rows(CaptureFixtures.hiddenNestedSplit)
    #expect(rows.transcript == [
        "Studio",
        "Workspace 3: N N M",
        "Workspace 1: No tiled windows",
        "Built-in",
        "Workspace D: No tiled windows",
    ])
    #expect(rows.rows[0].tiles.map(\.accessibilityLabel) == [
        "Workspace 3, Notes, 1 of 3, left",
        "Workspace 3, Notes, 2 of 3, top right",
        "Workspace 3, Mail, 3 of 3, middle right",
    ])
}

@Test("only the live workspace is on screen, the focused tile is marked, and fullscreen is said")
func savedAndLiveDisagreeRows() throws {
    let rows = try rows(CaptureFixtures.savedAndLiveDisagree)
    #expect(rows.transcript == [
        "Studio",
        "Workspace 1: S",
        "Workspace 3 · On screen · Fullscreen Layout: [L]",
        "Built-in",
        "Workspace 6: S",
        "Workspace 7 · On screen: L",
    ])
    #expect(rows.rows[1].tiles.map(\.accessibilityLabel) == ["Workspace 3, Live Main, 1 of 1, full screen, focused"])
}

@Test("focus that matches no visible tile marks nothing")
func unmatchedFocusRows() throws {
    #expect(try rows(CaptureFixtures.unmatchedLiveFocus).transcript == ["Main", "Workspace 1 · On screen: E"])
}

@Test("an empty workspace and one holding only floating windows both say No tiled windows")
func emptyAndFloatingOnlyRows() throws {
    #expect(try rows(CaptureFixtures.emptyAndFloatingOnly).transcript == [
        "Studio",
        "Workspace 1: No tiled windows",
        "Workspace 2: No tiled windows",
    ])
}

@Test("one unreadable hidden layout says Tile details unavailable and leaves the other rows intact")
func unreadableLayoutRows() throws {
    #expect(try rows(CaptureFixtures.unreadableHiddenLayout).transcript == [
        "Studio",
        "Workspace 1: Tile details unavailable",
        "Workspace 2: N",
    ])
}

@Test("a window that cannot be identified keeps its position and reads Window unavailable")
func unidentifiedWindowRows() throws {
    let saved = try rows(CaptureFixtures.unidentifiedSavedWindow)
    #expect(saved.transcript == ["Studio", "Workspace 1: – N"])
    #expect(saved.rows[0].tiles.map(\.accessibilityLabel) == [
        "Workspace 1, Window unavailable, 1 of 2, left",
        "Workspace 1, Neighbor, 2 of 2, right",
    ])

    let live = try rows(CaptureFixtures.liveUnidentifiedWindow)
    #expect(live.transcript == ["Main", "Workspace 1 · On screen: –"])
}
