import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// What the paired iPad's workspace cards say for each capture fixture, from
/// the Mac's decoding of Spaceman's reports to the text and VoiceOver labels.
private func cards(_ input: SpacemanCaptureInput) throws -> LiveMapCards {
    LiveMapCards(map: try WorkspaceMapCapture().capture(input).map)
}

@Test("a hidden nested split reads in order, with two Notes windows told apart")
func nestedSplitCards() throws {
    let cards = try cards(CaptureFixtures.hiddenNestedSplit)
    #expect(cards.transcript == [
        "Studio",
        "Workspace 3: N N M",
        "Empty: 1",
        "Built-in",
        "Empty: D",
    ])
    #expect(cards.cards[0].tiles.map(\.accessibilityLabel) == [
        "Workspace 3, Notes, 1 of 3, left",
        "Workspace 3, Notes, 2 of 3, top right",
        "Workspace 3, Mail, 3 of 3, middle right",
    ])
}

@Test("only the live workspace is on screen, the focused tile is marked, and fullscreen is said")
func savedAndLiveDisagreeCards() throws {
    let cards = try cards(CaptureFixtures.savedAndLiveDisagree)
    #expect(cards.transcript == [
        "Studio",
        "Workspace 1: S",
        "Workspace 3 · On screen · Fullscreen Layout: [L]",
        "Built-in",
        "Workspace 6: S",
        "Workspace 7 · On screen: L",
    ])
    #expect(cards.cards[1].tiles.map(\.accessibilityLabel) == ["Workspace 3, Live Main, 1 of 1, full screen, focused"])
}

@Test("focus that matches no visible tile marks nothing")
func unmatchedFocusCards() throws {
    #expect(try cards(CaptureFixtures.unmatchedLiveFocus).transcript == ["Main", "Workspace 1 · On screen: E"])
}

@Test("an empty workspace and one holding only floating windows both go on the empty line")
func emptyAndFloatingOnlyCards() throws {
    #expect(try cards(CaptureFixtures.emptyAndFloatingOnly).transcript == [
        "Studio",
        "Empty: 1 2",
    ])
}

@Test("one unreadable hidden layout says Tile details unavailable and leaves the other cards intact")
func unreadableLayoutCards() throws {
    #expect(try cards(CaptureFixtures.unreadableHiddenLayout).transcript == [
        "Studio",
        "Workspace 1: Tile details unavailable",
        "Workspace 2: N",
    ])
}

@Test("a window that cannot be identified keeps its position and reads Window unavailable")
func unidentifiedWindowCards() throws {
    let saved = try cards(CaptureFixtures.unidentifiedSavedWindow)
    #expect(saved.transcript == ["Studio", "Workspace 1: – N"])
    #expect(saved.cards[0].tiles.map(\.accessibilityLabel) == [
        "Workspace 1, Window unavailable, 1 of 2, left",
        "Workspace 1, Neighbor, 2 of 2, right",
    ])

    let live = try cards(CaptureFixtures.liveUnidentifiedWindow)
    #expect(live.transcript == ["Main", "Workspace 1 · On screen: –"])
}
