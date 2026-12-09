import CoreGraphics
import Foundation
import Testing
@testable import SpaceTapCore

private func tiles(columns: Int, rows: Int = 1) -> [WorkspaceMapTile] {
    (0..<rows).flatMap { row in
        (0..<columns).map { column in
            WorkspaceMapTile(
                slotID: UInt64(row * columns + column + 1),
                app: .init(name: "App \(row)\(column)", iconKey: nil),
                frame: .init(
                    x: Double(column) / Double(columns), y: Double(row) / Double(rows),
                    width: 1 / Double(columns), height: 1 / Double(rows)
                ),
                isFocused: false
            )
        }
    }
}

/// A display with a full-screen window, halves, a 2 by 2 grid, six columns,
/// an on-screen empty workspace and two empty ones.
private func display(_ id: String, width: Double?, height: Double?) -> WorkspaceMapDisplay {
    WorkspaceMapDisplay(
        id: id, name: "Studio",
        size: width.flatMap { width in height.flatMap { WorkspaceMapDisplaySize(width: width, height: $0) } },
        workspaces: [
            .init(label: "1", tileDetailsAvailable: true, tiles: tiles(columns: 1), isOnScreen: false, isFullscreenLayout: false),
            .init(label: "2", tileDetailsAvailable: true, tiles: tiles(columns: 2), isOnScreen: false, isFullscreenLayout: false),
            .init(label: "3", tileDetailsAvailable: true, tiles: tiles(columns: 2, rows: 2), isOnScreen: false, isFullscreenLayout: false),
            .init(label: "4", tileDetailsAvailable: true, tiles: tiles(columns: 6), isOnScreen: false, isFullscreenLayout: false),
            .init(label: "5", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false),
            .init(label: "6", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false),
            .init(label: "7", tileDetailsAvailable: false, tiles: [], isOnScreen: false, isFullscreenLayout: false),
        ]
    )
}

private let desks: [(name: String, map: WorkspaceMap)] = [
    ("one 16 to 10", WorkspaceMap(displays: [display("a", width: 1728, height: 1080)])),
    ("landscape with portrait", WorkspaceMap(displays: [display("a", width: 2560, height: 1410), display("b", width: 1440, height: 2530)])),
    ("two landscape", WorkspaceMap(displays: [display("a", width: 2560, height: 1440), display("b", width: 1920, height: 1080)])),
    ("three displays", WorkspaceMap(displays: [
        display("a", width: 2560, height: 1440), display("b", width: 1440, height: 2560), display("c", width: 1512, height: 982),
    ])),
    ("32 to 9", WorkspaceMap(displays: [display("a", width: 5120, height: 1440), display("b", width: 1512, height: 982)])),
    ("no sizes", WorkspaceMap(displays: [display("a", width: nil, height: nil), display("b", width: nil, height: nil)])),
    ("one size missing", WorkspaceMap(displays: [display("a", width: 1440, height: 2560), display("b", width: nil, height: nil)])),
]

private let widths: [CGFloat] = [320, 375, 590, 834, 1194]

@Test("at every width and on every desk, the layout keeps the design page's rules", arguments: widths)
func layoutRules(width: CGFloat) {
    for desk in desks {
        let cards = LiveMapCards(map: desk.map)
        let layout = LiveMapLayout(width: width, cards: cards)
        let margin = layout.metrics.margin
        let shapes = LiveMapLayout.shapes(for: cards.groups)
        let widest = shapes.map(\.width).max()!
        let context = "\(desk.name) at \(width)"

        // Content never wider than the panel, and never scrolls sideways.
        #expect(layout.contentSize.width == width, "\(context)")
        for group in layout.groups {
            #expect(group.frame.minX >= margin - 0.5, "\(context)")
            #expect(group.frame.maxX <= width - margin + 0.5, "\(context): group \(group.id) is \(group.frame.maxX) wide")
        }
        for card in layout.cards.values {
            #expect(card.frame.maxX <= width - margin + 0.5, "\(context)")
        }

        // One scale for every display, the 94 point floor and the 250 point cap.
        #expect(layout.scale * widest <= 250.001, "\(context)")
        for (group, shape) in zip(layout.groups, shapes) {
            #expect(group.diagramSize.width >= 94 && group.diagramSize.height >= 94, "\(context)")
            #expect(group.diagramSize.width == max(94, (layout.scale * shape.width).rounded(.down)), "\(context)")
            #expect(group.diagramSize.height == max(94, (layout.scale * shape.height).rounded()), "\(context)")
        }

        // Every tile is at least 44 points on a side, or its card is crowded.
        for card in layout.cards.values where !card.isCrowded {
            for tile in card.tileFrames.values {
                #expect(tile.width >= 44 && tile.height >= 44, "\(context): \(card.id) has a \(tile.size) tile")
            }
        }
        for card in layout.cards.values where card.isCrowded {
            #expect(card.tileFrames.values.contains { $0.width < 44 || $0.height < 44 }, "\(context)")
        }

        // Cards in a group never overlap, and every card sits inside its group.
        for (group, model) in zip(layout.groups, cards.groups) {
            let frames = model.cards.compactMap { layout.cards[$0.id]?.frame }
            #expect(frames.count == model.cards.count, "\(context)")
            for (index, frame) in frames.enumerated() {
                #expect(group.frame.contains(frame), "\(context)")
                for other in frames.dropFirst(index + 1) {
                    #expect(!frame.intersects(other), "\(context)")
                }
            }
        }
        #expect(layout.contentSize.height >= layout.groups.map(\.frame.maxY).max()!, "\(context)")
    }
}

@Test("compact under 500 points, regular up to 900 or with one display, wide from 900 with more than one when it fits")
func widthClasses() {
    let two = LiveMapCards(map: desks[1].map)
    let one = LiveMapCards(map: desks[0].map)
    #expect(LiveMapLayout(width: 320, cards: two).widthClass == .compact)
    #expect(LiveMapLayout(width: 499, cards: two).widthClass == .compact)
    #expect(LiveMapLayout(width: 500, cards: two).widthClass == .regular)
    #expect(LiveMapLayout(width: 899, cards: two).widthClass == .regular)
    // At 900 points the portrait display's floor would push the groups past
    // the panel's edge, so they stack; with a little more room they sit side by side.
    #expect(LiveMapLayout(width: 900, cards: two).widthClass == .regular)
    #expect(LiveMapLayout(width: 1000, cards: two).widthClass == .wide)
    #expect(LiveMapLayout(width: 903, cards: two).widthClass == .regular)
    #expect(LiveMapLayout(width: 904, cards: two).widthClass == .wide)
    // Two landscape displays at 900 points would draw under 150 points wide: stacked.
    #expect(LiveMapLayout(width: 900, cards: LiveMapCards(map: desks[2].map)).widthClass == .regular)
    #expect(LiveMapLayout(width: 1194, cards: two).widthClass == .wide)
    #expect(LiveMapLayout(width: 1194, cards: one).widthClass == .regular)
}

@Test("the design page's worked example: 2560 by 1410 beside 1440 by 2530")
func workedExample() throws {
    let cards = LiveMapCards(map: desks[1].map)
    let wide = LiveMapLayout(width: 1194, cards: cards)
    #expect(wide.groups.map(\.diagramSize) == [CGSize(width: 235, height: 130), CGSize(width: 132, height: 232)])
    // Side by side, tops aligned, 40 points apart.
    #expect(wide.groups[0].frame.minY == wide.groups[1].frame.minY)
    #expect(wide.groups[1].frame.minX - wide.groups[0].frame.maxX == 40)

    let narrow = LiveMapLayout(width: 375, cards: cards)
    #expect(narrow.groups.map(\.diagramSize) == [CGSize(width: 150, height: 94), CGSize(width: 94, height: 149)])
    // Stacked, 26 points apart, two landscape cards to a row.
    #expect(narrow.groups[1].frame.minY - narrow.groups[0].frame.maxY == 26)
    let first = try #require(narrow.cards[cards.groups[0].cards[0].id])
    let second = try #require(narrow.cards[cards.groups[0].cards[1].id])
    let third = try #require(narrow.cards[cards.groups[0].cards[2].id])
    #expect(first.frame.minY == second.frame.minY)
    #expect(third.frame.minY > first.frame.maxY)
    #expect(first.frame.width == 166)
}

@Test("a tile is its frame times the diagram, inset 1.5 points, and names show only at regular and wide widths")
func tileRectangles() throws {
    let cards = LiveMapCards(map: desks[1].map)
    let wide = LiveMapLayout(width: 1194, cards: cards)
    let halves = try #require(cards.groups[0].cards.first { $0.label == "2" })
    let layout = try #require(wide.cards[halves.id])
    #expect(layout.diagramFrame.size == CGSize(width: 235, height: 130))
    #expect(layout.headerFrame.height == 44)
    #expect(layout.frame.size == CGSize(width: 255, height: 44 + 130 + 10))
    #expect(halves.tiles.map { layout.tileFrames[$0.id] } == [
        CGRect(x: 1.5, y: 1.5, width: 114.5, height: 127),
        CGRect(x: 119, y: 1.5, width: 114.5, height: 127),
    ])
    #expect(layout.showsTileNames)
    #expect(layout.iconSide(for: CGRect(x: 0, y: 0, width: 114.5, height: 127)) == 48)
    #expect(!LiveMapLayout(width: 375, cards: cards).cards[halves.id]!.showsTileNames)
    #expect(!LiveMapLayout(width: 1194, cards: cards, accessibilityText: true).cards[halves.id]!.showsTileNames)
}

@Test("six side by side windows crowd a card at every width; a 2 by 2 grid never does")
func crowdedCards() {
    let cards = LiveMapCards(map: desks[1].map)
    for width in widths {
        let layout = LiveMapLayout(width: width, cards: cards)
        for group in cards.groups {
            let six = group.cards.first { $0.label == "4" }!
            let grid = group.cards.first { $0.label == "3" }!
            #expect(layout.cards[six.id]!.isCrowded)
            #expect(!layout.cards[grid.id]!.isCrowded, "2 by 2 at \(width)")
        }
    }
}

@Test("a taller header grows the card and keeps its diagram's size")
func headerGrowsWithText() {
    let cards = LiveMapCards(map: desks[1].map)
    let regular = LiveMapLayout(width: 320, cards: cards)
    let large = LiveMapLayout(width: 320, cards: cards, headerHeight: 70, accessibilityText: true)
    #expect(large.groups.map(\.diagramSize) == regular.groups.map(\.diagramSize))
    #expect(large.groups.map { $0.cardSize.height - 26 } == regular.groups.map(\.cardSize.height))
    let slim = large.cards.values.allSatisfy { $0.isSlim }
    #expect(slim)
}

@Test("a display with no size is 16 to 10 as wide as the widest, and every shape stays between 2.4 to 1 and 1 to 2.2")
func missingSizesAndClamps() {
    let shapes = LiveMapLayout.shapes(for: LiveMapCards(map: WorkspaceMap(displays: [
        display("a", width: 2560, height: 1440),
        display("b", width: nil, height: nil),
        display("c", width: 5120, height: 1440),
        display("d", width: 800, height: 4000),
    ])).groups)
    #expect(shapes[1] == CGSize(width: 5120, height: 3200))
    #expect(shapes[2].width / shapes[2].height == 2.4)
    #expect(shapes[3].height / shapes[3].width == 2.2)
}

@Test("the empty line sits below its group's cards at the height the panel measures")
func emptyLinePlacement() throws {
    let cards = LiveMapCards(map: desks[1].map)
    let layout = LiveMapLayout(width: 375, cards: cards) { _, width in width > 300 ? 44 : 88 }
    for (group, model) in zip(layout.groups, cards.groups) {
        let line = try #require(group.emptyLineFrame)
        let lastCard = model.cards.compactMap { layout.cards[$0.id]?.frame.maxY }.max()!
        #expect(line.minY == lastCard + 12)
        #expect(line.height == 44)
        #expect(group.frame.maxY == line.maxY)
    }
}

@Test("a header's tint keeps the side gap above it, lines up with the tiles, sits a tile gap above them and nests its corners in the card's", arguments: widths)
func headerTint(width: CGFloat) {
    let cards = LiveMapCards(map: desks[1].map)
    for headerHeight in [LiveMapLayout.minimumTarget, 70] {
        let layout = LiveMapLayout(width: width, cards: cards, headerHeight: headerHeight, accessibilityText: headerHeight > 44)
        let tileGap = 2 * LiveMapLayout.tileInset
        var tiled = 0
        for card in layout.cards.values {
            let tint = card.headerTintFrame
            let sideGap = card.diagramFrame.minX + LiveMapLayout.tileInset
            #expect(tint.minX == sideGap, "leading edge at \(width)")
            #expect(card.frame.width - tint.maxX == sideGap, "trailing edge at \(width)")
            #expect(tint.minY == sideGap, "top gap at \(width)")
            #expect(card.diagramFrame.minY + LiveMapLayout.tileInset - tint.maxY == tileGap, "gap above the tiles at \(width)")
            #expect(card.headerFrame.contains(tint))
            // Against the real tiles too: every tiled card on this desk spans its diagram.
            if let left = card.tileFrames.values.map(\.minX).min(), let right = card.tileFrames.values.map(\.maxX).max() {
                #expect(abs(tint.minX - (card.diagramFrame.minX + left)) < 0.001, "leading tile edge at \(width)")
                #expect(abs(tint.maxX - (card.diagramFrame.minX + right)) < 0.001, "trailing tile edge at \(width)")
                tiled += 1
            }
            #expect(card.headerTintCornerRadius == layout.metrics.cornerRadius - sideGap)
        }
        #expect(tiled > 0)
    }
    let wide = LiveMapLayout(width: 1194, cards: cards)
    let two = wide.cards[cards.groups[0].cards[1].id]!
    #expect(two.headerTintFrame == CGRect(x: 11.5, y: 11.5, width: 232, height: 31))
    #expect(two.headerTintCornerRadius == 4.5)
    let compact = LiveMapLayout(width: 375, cards: cards)
    #expect(compact.cards[cards.groups[0].cards[1].id]!.headerTintFrame.minY == 9.5)
}
