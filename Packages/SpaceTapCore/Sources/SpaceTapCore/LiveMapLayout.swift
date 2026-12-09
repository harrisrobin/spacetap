import CoreGraphics

/// Where everything on the panel's map goes, from the panel's own width and
/// the displays' sizes and tiles: the layout rule on the panel design page.
/// Card sizes depend only on the width, so cards never resize or reorder on
/// their own. Frames are in the map's content coordinates.
public struct LiveMapLayout: Equatable, Sendable {
    public enum WidthClass: Equatable, Sendable {
        /// Under 500 points: two cards to a row, icons alone.
        case compact
        /// Groups stacked, three cards to a row across the widest display.
        case regular
        /// 900 points and up with more than one display: groups side by side.
        case wide
    }

    public struct Metrics: Equatable, Sendable {
        public let margin: CGFloat
        public let cardPadding: CGFloat
        public let cardGap: CGFloat
        public let cornerRadius: CGFloat
        public var tileCornerRadius: CGFloat { cornerRadius - cardPadding + 1 }

        static func `for`(_ widthClass: WidthClass) -> Metrics {
            widthClass == .compact
                ? Metrics(margin: 16, cardPadding: 8, cardGap: 10, cornerRadius: 14)
                : Metrics(margin: 24, cardPadding: 10, cardGap: 12, cornerRadius: 16)
        }
    }

    public struct Group: Equatable, Sendable {
        public let id: String
        public let frame: CGRect
        /// The display's name and its small outline.
        public let headingFrame: CGRect
        /// The display's shape, width over height, as its outline draws it.
        public let aspectRatio: CGFloat
        public let cardSize: CGSize
        public let diagramSize: CGSize
        public let emptyLineFrame: CGRect?
    }

    public struct Card: Equatable, Sendable {
        public let id: String
        public let frame: CGRect
        /// Relative to the card.
        public let headerFrame: CGRect
        /// Where the header's pressed and pending tint is drawn, relative to
        /// the card: inside the header, as far from the card's top as from its
        /// sides, lined up with the tiles' outer edges, and a tile gap above them.
        public let headerTintFrame: CGRect
        /// The tint's corners: the card's minus the gap around the tint, so
        /// they sit inside the card's.
        public let headerTintCornerRadius: CGFloat
        /// Relative to the card.
        public let diagramFrame: CGRect
        /// Each tile's rectangle relative to the diagram, by tile identity.
        public let tileFrames: [String: CGRect]
        /// Some tile would be under 44 points on a side: no tile is a target,
        /// and the diagram opens the card's window list.
        public let isCrowded: Bool
        /// Too narrow for the words “On screen” and “View only”.
        public let isSlim: Bool
        public let showsTileNames: Bool

        /// The icon's side for a tile of this size: 0.42 of its smaller side
        /// with a name under it, 0.56 without, kept between 28 and 54 points.
        public func iconSide(for tile: CGRect) -> CGFloat {
            let showsName = showsName(on: tile)
            return min(54, max(28, (showsName ? 0.42 : 0.56) * min(tile.width, tile.height))).rounded()
        }

        /// Names show at regular and wide widths on tiles at least 66 by 74 points.
        public func showsName(on tile: CGRect) -> Bool {
            showsTileNames && tile.width >= 66 && tile.height >= 74
        }
    }

    public static let minimumTarget: CGFloat = 44
    public static let headingHeight: CGFloat = 24
    static let headingGap: CGFloat = 10
    static let emptyLineGap: CGFloat = 12
    static let wideGroupGap: CGFloat = 40
    static let stackedGroupGap: CGFloat = 26
    static let topInset: CGFloat = 6
    static let bottomInset: CGFloat = 28
    static let diagramFloor: CGFloat = 94
    static let diagramCap: CGFloat = 250
    static let tileInset: CGFloat = 1.5
    static let slimCardWidth: CGFloat = 132

    public let width: CGFloat
    public let widthClass: WidthClass
    public let metrics: Metrics
    /// Points on the panel per point on the Mac, the same for every display.
    public let scale: CGFloat
    public let groups: [Group]
    public let cards: [String: Card]
    public let contentSize: CGSize

    /// - Parameters:
    ///   - headerHeight: a card header's height, at least 44 points; it grows with the text size.
    ///   - accessibilityText: an accessibility text size is on: tile names hide and
    ///     the on-screen words become the dot.
    ///   - emptyLineHeight: the height of a group's empty line laid out at a width.
    public init(
        width: CGFloat,
        cards model: LiveMapCards,
        headerHeight: CGFloat = minimumTarget,
        accessibilityText: Bool = false,
        emptyLineHeight: (LiveMapCards.Group, CGFloat) -> CGFloat = { _, _ in minimumTarget }
    ) {
        self.width = width
        let headerHeight = max(Self.minimumTarget, headerHeight)
        let shapes = Self.shapes(for: model.groups)
        let widest = shapes.map(\.width).max() ?? 1
        let columns = shapes.map { $0.width >= $0.height ? 3 : 2 }

        func scaleFor(_ widthClass: WidthClass) -> CGFloat {
            let metrics = Metrics.for(widthClass)
            let content = width - 2 * metrics.margin
            let p = metrics.cardPadding, g = metrics.cardGap
            let s: CGFloat
            if widthClass == .wide {
                let fixed = columns.reduce(0) { $0 + CGFloat($1) * 2 * p + CGFloat($1 - 1) * g }
                    + CGFloat(shapes.count - 1) * Self.wideGroupGap
                let units = zip(columns, shapes).reduce(0) { $0 + CGFloat($1.0) * $1.1.width }
                s = (content - fixed) / units
            } else {
                let k: CGFloat = widthClass == .compact ? 2 : 3
                s = ((content - (k - 1) * g) / k - 2 * p) / widest
            }
            return max(0, min(s, Self.diagramCap / widest))
        }

        func diagramSize(_ shape: CGSize, scale s: CGFloat) -> CGSize {
            CGSize(
                width: max(Self.diagramFloor, (s * shape.width).rounded(.down)),
                height: max(Self.diagramFloor, (s * shape.height).rounded())
            )
        }

        var widthClass: WidthClass = width < 500 ? .compact : (width >= 900 && model.groups.count > 1 ? .wide : .regular)
        var s = scaleFor(widthClass)
        if widthClass == .wide {
            // Side by side only while the widest diagram keeps room for its
            // icons and the floor on a small display still fits the panel.
            let metrics = Metrics.for(.wide)
            let groupsWidth = zip(columns, shapes).reduce(0) { total, item in
                let card = diagramSize(item.1, scale: s).width + 2 * metrics.cardPadding
                return total + CGFloat(item.0) * card + CGFloat(item.0 - 1) * metrics.cardGap
            } + CGFloat(shapes.count - 1) * Self.wideGroupGap
            if (s * widest).rounded(.down) < 150 || groupsWidth > width - 2 * metrics.margin + 0.5 {
                widthClass = .regular
                s = scaleFor(.regular)
            }
        }
        self.widthClass = widthClass
        scale = s
        let metrics = Metrics.for(widthClass)
        self.metrics = metrics
        let p = metrics.cardPadding, g = metrics.cardGap
        let content = width - 2 * metrics.margin
        let showsTileNames = widthClass != .compact && !accessibilityText

        var groups: [Group] = []
        var cards: [String: Card] = [:]
        var x = metrics.margin, y = Self.topInset
        var bottom = y
        for (index, group) in model.groups.enumerated() {
            let shape = shapes[index]
            let diagram = diagramSize(shape, scale: s)
            let card = CGSize(width: diagram.width + 2 * p, height: headerHeight + diagram.height + p)
            let groupWidth = widthClass == .wide
                ? CGFloat(columns[index]) * card.width + CGFloat(columns[index] - 1) * g
                : content
            let perRow = max(1, Int(((groupWidth + g) / (card.width + g)).rounded(.down)))
            let heading = CGRect(x: x, y: y, width: groupWidth, height: Self.headingHeight)
            var cursorY = heading.maxY + Self.headingGap
            for (position, item) in group.cards.enumerated() {
                let column = position % perRow, row = position / perRow
                let frame = CGRect(
                    x: x + CGFloat(column) * (card.width + g),
                    y: cursorY + CGFloat(row) * (card.height + g),
                    width: card.width, height: card.height
                )
                cards[item.id] = Self.card(
                    item, frame: frame, header: headerHeight, diagram: diagram, padding: p,
                    cornerRadius: metrics.cornerRadius,
                    showsTileNames: showsTileNames, slim: accessibilityText || card.width < Self.slimCardWidth
                )
            }
            let rows = (group.cards.count + perRow - 1) / perRow
            if rows > 0 { cursorY += CGFloat(rows) * card.height + CGFloat(rows - 1) * g }
            var emptyLine: CGRect?
            if !group.emptyLine.isEmpty {
                let top = rows > 0 ? cursorY + Self.emptyLineGap : cursorY
                let frame = CGRect(x: x, y: top, width: groupWidth, height: max(Self.minimumTarget, emptyLineHeight(group, groupWidth)))
                emptyLine = frame
                cursorY = frame.maxY
            } else if rows == 0 {
                cursorY = heading.maxY
            }
            let frame = CGRect(x: x, y: y, width: groupWidth, height: cursorY - y)
            groups.append(Group(
                id: group.id, frame: frame, headingFrame: heading, aspectRatio: shape.width / shape.height,
                cardSize: card, diagramSize: diagram, emptyLineFrame: emptyLine
            ))
            bottom = max(bottom, frame.maxY)
            if widthClass == .wide {
                x = frame.maxX + Self.wideGroupGap
            } else {
                y = frame.maxY + Self.stackedGroupGap
            }
        }
        self.groups = groups
        self.cards = cards
        contentSize = CGSize(width: width, height: groups.isEmpty ? 0 : bottom + Self.bottomInset)
    }

    /// Every display's shape in the Mac's points. A display with no size is
    /// 16 to 10 at the width of the widest one; every shape is kept between
    /// 2.4 to 1 and 1 to 2.2.
    static func shapes(for groups: [LiveMapCards.Group]) -> [CGSize] {
        let widestKnown = groups.compactMap { $0.size.map { CGFloat($0.width) } }.max() ?? 1_600
        return groups.map { group in
            let width = group.size.map { CGFloat($0.width) } ?? widestKnown
            let height = group.size.map { CGFloat($0.height) } ?? widestKnown / 1.6
            return CGSize(width: width, height: min(max(height, width / 2.4), width * 2.2))
        }
    }

    private static func card(
        _ card: LiveMapCards.Card,
        frame: CGRect,
        header: CGFloat,
        diagram: CGSize,
        padding: CGFloat,
        cornerRadius: CGFloat,
        showsTileNames: Bool,
        slim: Bool
    ) -> Card {
        var tiles: [String: CGRect] = [:]
        for tile in card.tiles {
            tiles[tile.id] = CGRect(
                x: tile.frame.x * diagram.width,
                y: tile.frame.y * diagram.height,
                width: tile.frame.width * diagram.width,
                height: tile.frame.height * diagram.height
            ).insetBy(dx: tileInset, dy: tileInset)
        }
        let crowded = tiles.values.contains { $0.width < minimumTarget - 0.001 || $0.height < minimumTarget - 0.001 }
        // A tile's outer edge is the padding and its inset from the card's
        // side; the tint keeps that gap above it too, and two tile insets,
        // the gap between two tiles, above the diagram's tiles.
        let gap = padding + tileInset
        let tint = CGRect(x: gap, y: gap, width: diagram.width - 2 * tileInset, height: header - tileInset - gap)
        return Card(
            id: card.id, frame: frame,
            headerFrame: CGRect(x: padding, y: 0, width: diagram.width, height: header),
            headerTintFrame: tint,
            headerTintCornerRadius: max(0, cornerRadius - gap),
            diagramFrame: CGRect(x: padding, y: header, width: diagram.width, height: diagram.height),
            tileFrames: tiles, isCrowded: crowded, isSlim: slim, showsTileNames: showsTileNames
        )
    }
}
