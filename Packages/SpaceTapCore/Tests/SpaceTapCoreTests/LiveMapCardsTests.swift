import Foundation
import Testing
@testable import SpaceTapCore

private func tile(_ name: String?, slot: UInt64? = nil, x: Double, y: Double = 0, width: Double = 0.5, height: Double = 1, focused: Bool = false) -> WorkspaceMapTile {
    WorkspaceMapTile(
        slotID: slot,
        app: name.map { WorkspaceMapApp(name: $0, iconKey: nil) },
        frame: .init(x: x, y: y, width: width, height: height),
        isFocused: focused
    )
}

private func workspace(
    _ label: String, tiles: [WorkspaceMapTile] = [], onScreen: Bool = false,
    details: Bool = true, fullscreen: Bool = false, taps: Bool = true
) -> WorkspaceMapWorkspace {
    WorkspaceMapWorkspace(
        label: label, tileDetailsAvailable: details, tiles: tiles,
        isOnScreen: onScreen, isFullscreenLayout: fullscreen, acceptsTaps: taps
    )
}

/// Per-display workspaces off: every workspace accepts taps.
private func deskMap(onScreen: String = "1", focusSlot: UInt64? = nil) -> WorkspaceMap {
    WorkspaceMap(displays: [
        .init(id: "display-a", name: "Studio", workspaces: [
            workspace("1", tiles: [tile("Helium", slot: 11, x: 0, focused: focusSlot == 11), tile("Rex", slot: 12, x: 0.5)], onScreen: onScreen == "1"),
            workspace("2", onScreen: onScreen == "2"),
            workspace("3", tiles: [tile("Notes", slot: 31, x: 0, width: 1)], fullscreen: true),
            workspace("4", details: false),
            workspace("5"),
        ]),
        .init(id: "display-b", name: "Studio", workspaces: [
            workspace("D", onScreen: true),
            workspace("E"),
        ]),
    ])
}

@Test("a workspace is a card when it has tiles, is on screen, or its tile details are unavailable; the rest are on the empty line")
func cardsAndEmptyLine() {
    let cards = LiveMapCards(map: deskMap())
    #expect(cards.transcript == [
        "Studio",
        "Workspace 1 · On screen: H R",
        "Workspace 3 · Fullscreen Layout: N",
        "Workspace 4: Tile details unavailable",
        "Empty: 2 5",
        "Studio",
        "Workspace D · On screen: Empty",
        "Empty: E",
    ])
    #expect(cards.groups.map(\.id) == ["display-a", "display-b"])
    #expect(cards.emptyLabels.map(\.target) == [
        .workspace(display: "display-a", label: "2"),
        .workspace(display: "display-a", label: "5"),
        .workspace(display: "display-b", label: "E"),
    ])
}

@Test("a workspace that comes on screen leaves the empty line for a card, in the Mac's order")
func onScreenEmptyWorkspaceGetsACard() {
    let cards = LiveMapCards(map: deskMap(onScreen: "2"))
    #expect(cards.groups[0].cards.map(\.label) == ["1", "2", "3", "4"])
    #expect(cards.groups[0].emptyLine.map(\.label) == ["5"])
    #expect(cards.groups[0].cards[1].content == .empty)
}

@Test("with per-display workspaces on, view-only workspaces are cards without a target and plain text on the empty line")
func viewOnlyCardsAndLabels() {
    let map = WorkspaceMap(displays: [
        .init(id: "display-a", name: "Studio", workspaces: [
            workspace("1", tiles: [tile("Mail", slot: 11, x: 0, width: 1)], onScreen: true),
            workspace("2", taps: false),
        ]),
        .init(id: "display-b", name: "Side", workspaces: [
            workspace("1", tiles: [tile("Linear", slot: 71, x: 0, width: 1)], onScreen: true, taps: false),
            workspace("2", details: false, taps: false),
            workspace("3", taps: false),
        ]),
    ])
    let cards = LiveMapCards(map: map)
    #expect(cards.transcript == [
        "Studio", "Workspace 1 · On screen: M", "Empty: (2)",
        "Side", "Workspace 1 · On screen · View only: L", "Workspace 2 · View only: Tile details unavailable", "Empty: (3)",
    ])
    let side = cards.groups[1]
    #expect(side.cards.map(\.target) == [nil, nil])
    #expect(side.cards[0].tiles.map(\.target) == [nil])
    #expect(side.cards[0].spokenHeader == "Workspace 1, On screen, View only")
    #expect(side.emptyLine.map(\.acceptsTaps) == [false])
    #expect(cards.groups[0].emptyLine.map(\.acceptsTaps) == [false])
    // Two displays each keep their own Workspace 1.
    #expect(cards.groups[0].cards[0].id != side.cards[0].id)
}

@Test("tiles keep their frame, target and spoken label in reading order, and a Window unavailable tile is no target")
func tilesKeepFrameTargetAndLabel() {
    let map = WorkspaceMap(displays: [.init(id: "display-a", name: "Studio", workspaces: [
        workspace("3", tiles: [
            tile("Mail", slot: 43, x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75),
            tile("Notes", slot: 41, x: 0, width: 2.0 / 3.0, focused: true),
            tile(nil, slot: 42, x: 2.0 / 3.0, width: 1.0 / 3.0, height: 0.25),
        ], onScreen: true),
    ])])
    let card = LiveMapCards(map: map).cards[0]
    #expect(card.tiles.map(\.frame) == [
        .init(x: 0, y: 0, width: 2.0 / 3.0, height: 1),
        .init(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 0.25),
        .init(x: 2.0 / 3.0, y: 0.25, width: 1.0 / 3.0, height: 0.75),
    ])
    #expect(card.tiles.map(\.accessibilityLabel) == [
        "Workspace 3, Notes, 1 of 3, left, focused",
        "Workspace 3, Window unavailable, 2 of 3, top right",
        "Workspace 3, Mail, 3 of 3, middle right",
    ])
    #expect(card.tiles.map(\.target) == [
        .tile(display: "display-a", label: "3", slotID: 41),
        nil,
        .tile(display: "display-a", label: "3", slotID: 43),
    ])
    #expect(card.windowList.map(\.appName) == ["Notes", "Mail"])
    #expect(card.target == .workspace(display: "display-a", label: "3"))
    #expect(card.spokenHeader == "Workspace 3, On screen")
}

@Test("identities stay the same across updates, so only what changed is redrawn")
func identitiesAreStable() {
    let before = LiveMapCards(map: deskMap(onScreen: "1"))
    let after = LiveMapCards(map: deskMap(onScreen: "1", focusSlot: 11))
    #expect(before.cards.map(\.id) == after.cards.map(\.id))
    #expect(before.cards[0].tiles.map(\.id) == after.cards[0].tiles.map(\.id))
    #expect(before.cards[0] != after.cards[0])
    #expect(before.cards[1] == after.cards[1])
    #expect(before.groups[1] == after.groups[1])
}

@Test("a press survives an update that still offers its target, and never lands on a replacement")
func cardsOfferTargets() {
    let cards = LiveMapCards(map: deskMap())
    #expect(cards.offers(.workspace(display: "display-a", label: "2"), asApp: nil))
    #expect(cards.offers(.tile(display: "display-a", label: "1", slotID: 12), asApp: "Rex"))
    #expect(!cards.offers(.tile(display: "display-a", label: "1", slotID: 12), asApp: "Terminal"))
    #expect(!cards.offers(.workspace(display: "display-a", label: "9"), asApp: nil))
}

@Test("a tile's spoken position names where it sits on its display")
func tileRegions() {
    #expect(LiveMapCards.region(of: .init(x: 0, y: 0, width: 1, height: 1)) == "full screen")
    #expect(LiveMapCards.region(of: .init(x: 0, y: 0, width: 0.5, height: 1)) == "left")
    #expect(LiveMapCards.region(of: .init(x: 0.5, y: 0.5, width: 0.5, height: 0.5)) == "bottom right")
    #expect(LiveMapCards.region(of: .init(x: 0, y: 0, width: 1, height: 0.25)) == "top")
}

@Test("same-named displays keep the Mac's order and their own groups")
func sameNamedDisplays() {
    let cards = LiveMapCards(map: WorkspaceMap(displays: [
        .init(name: "LG", workspaces: [workspace("1", tiles: [tile("Notes", x: 0)], onScreen: true)]),
        .init(name: "LG", workspaces: [workspace("2")]),
    ]))
    #expect(cards.groups.map(\.title) == ["LG", "LG"])
    #expect(Set(cards.groups.map(\.id)).count == 2)
    #expect(cards.transcript == ["LG", "Workspace 1 · On screen: N", "LG", "Empty: 2"])
}
