/// What the paired iPad draws for a **live map**: a group per display, its
/// **workspace cards** in the Mac's order, and its **empty line**. Identities
/// stay stable across updates, so the panel redraws only what changed.
public struct LiveMapCards: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public let id: String
        public let title: String
        /// The display's size as the Mac sent it; nil when it sent none.
        public let size: WorkspaceMapDisplaySize?
        public let cards: [Card]
        /// The display's workspaces with no tiled windows that are not on screen.
        public let emptyLine: [EmptyLabel]
        /// Every workspace a **move** can put a window in, in the Mac's order.
        public let destinations: [Destination]
    }

    /// A workspace a tile can be moved to, as the “Move to” menu lists it.
    public struct Destination: Equatable, Sendable {
        /// The card or empty-line label it is drawn as.
        public let id: String
        public let displayID: String
        public let label: String
        public let name: String?

        /// “2”, or “2 Research” for a named workspace.
        public var title: String { name.map { "\(label) \($0)" } ?? label }
        /// “Workspace 2, Research”.
        public var spoken: String { (["Workspace \(label)"] + [name].compactMap { $0 }).joined(separator: ", ") }
        public var move: MoveDestination { MoveDestination(display: displayID, label: label) }
    }

    public struct Card: Equatable, Sendable {
        public enum Content: Equatable, Sendable {
            /// Tiles in reading order: top to bottom, then left to right.
            case tiles([Tile])
            /// The workspace is on screen with no tiled windows.
            case empty
            /// Its hidden layout could not be read: its tiles are unknown, not absent.
            case tileDetailsUnavailable
        }

        /// The display's identity plus the label, so two displays can each
        /// show a Workspace 1 and keep their own card.
        public let id: String
        public let displayID: String
        public let label: String
        public let title: String
        public let isOnScreen: Bool
        public let isFullscreenLayout: Bool
        /// False for a **view only** workspace.
        public let acceptsTaps: Bool
        public let content: Content
        /// What a press on the header asks for; nil for a **view only** card.
        public let target: TapTarget?
        /// The **workspace name** beside the label, if it has one.
        public let name: String?

        public var tiles: [Tile] {
            if case let .tiles(tiles) = content { tiles } else { [] }
        }

        /// The markers said after the title, in order.
        public var markers: [String] {
            var markers: [String] = []
            if isOnScreen { markers.append(LiveMapCards.onScreen) }
            if isFullscreenLayout { markers.append(LiveMapCards.fullscreenLayout) }
            if !acceptsTaps { markers.append(LiveMapCards.viewOnly) }
            return markers
        }

        /// What VoiceOver says for the header: “Workspace 2, Research, On screen”.
        public var spokenHeader: String { ([title] + [name].compactMap { $0 } + markers).joined(separator: ", ") }

        /// Tiles a person can pick, in reading order: every identified window
        /// that is a target. A crowded card lists these in its window list.
        public var windowList: [Tile] { tiles.filter { $0.target != nil } }
    }

    public struct Tile: Equatable, Sendable {
        /// Stable within its card across updates: its slot, else its place.
        public let id: String
        /// The app's initial, or nil for a **Window unavailable** tile.
        public let initial: String?
        public let appName: String
        /// The icon to show in place of the initial once the iPad has it.
        public let iconKey: String?
        /// Normalized to its display, 0...1 on both axes.
        public let frame: WorkspaceMapFrame
        public let isFocused: Bool
        /// Where the tile sits, in words: “top left”, “full screen”.
        public let position: String
        public let accessibilityLabel: String
        /// What a press asks for; nil for a **Window unavailable** tile, a tile
        /// with no slot, or a tile on a **view only** card.
        public let target: TapTarget?
        /// The most urgent state among the agents this window shows.
        public let mark: AgentMark?
        /// The window's title, shown in place of the app's name when there is one.
        public let title: String?

        public var isWindowUnavailable: Bool { initial == nil }
    }

    public struct EmptyLabel: Equatable, Sendable {
        public let id: String
        public let displayID: String
        public let label: String
        public let title: String
        /// A button when set; plain text for a **view only** workspace.
        public let target: TapTarget?

        public var acceptsTaps: Bool { target != nil }
    }

    public static let onScreen = "On screen"
    public static let viewOnly = "View only"
    public static let fullscreenLayout = "Fullscreen Layout"
    public static let empty = "Empty"
    public static let tileDetailsUnavailable = "Tile details unavailable"

    public let groups: [Group]
    /// Tiles can lift: the Mac's Spaceman moves a window by name.
    public let movesWindows: Bool

    public init(map: WorkspaceMap) {
        movesWindows = map.movesWindows
        var seenDisplayIDs: [String: Int] = [:]
        groups = map.displays.map { display in
            let occurrence = seenDisplayIDs[display.id, default: 0] + 1
            seenDisplayIDs[display.id] = occurrence
            // The Mac never repeats an identity; should one repeat anyway, the
            // second display still keeps its own group and cards.
            let id = occurrence == 1 ? display.id : "\(display.id) #\(occurrence)"
            var cards: [Card] = []
            var empties: [EmptyLabel] = []
            var destinations: [Destination] = []
            for workspace in display.workspaces {
                destinations.append(Destination(
                    id: Self.cardID(display: id, label: workspace.label), displayID: id, label: workspace.label, name: workspace.name
                ))
                let target: TapTarget? = workspace.acceptsTaps ? .workspace(display: id, label: workspace.label) : nil
                let itemID = Self.cardID(display: id, label: workspace.label)
                if workspace.tiles.isEmpty, workspace.tileDetailsAvailable, !workspace.isOnScreen {
                    empties.append(EmptyLabel(
                        id: itemID, displayID: id, label: workspace.label,
                        title: "Workspace \(workspace.label)", target: target
                    ))
                } else {
                    cards.append(Self.card(workspace, id: itemID, displayID: id, target: target))
                }
            }
            return Group(id: id, title: display.name, size: display.size, cards: cards, emptyLine: empties, destinations: destinations)
        }
    }

    /// The identity of a display's card or empty-line label for a workspace.
    public static func cardID(display: String, label: String) -> String {
        "\(display)\u{1F}\(label)"
    }

    public var cards: [Card] { groups.flatMap(\.cards) }

    /// The tile behind a tap target, as a **move** names it.
    public static func moveTile(_ target: TapTarget?) -> MoveTile? {
        guard case let .tile(display, label, slotID)? = target else { return nil }
        return MoveTile(display: display, label: label, slotID: slotID)
    }
    public var emptyLabels: [EmptyLabel] { groups.flatMap(\.emptyLine) }

    /// Every target the map offers: card headers, tiles and empty-line buttons.
    public var targets: [TapTarget] {
        groups.flatMap { group in
            group.cards.flatMap { card in [card.target].compactMap { $0 } + card.tiles.compactMap(\.target) }
                + group.emptyLine.compactMap(\.target)
        }
    }

    /// Whether these cards still offer the target: the same workspace, or a
    /// tile with the same slot showing the same app.
    public func offers(_ target: TapTarget, asApp appName: String?) -> Bool {
        if case .tile = target {
            guard let appName else { return false }
            return cards.lazy.flatMap(\.tiles).contains { $0.target == target && $0.appName == appName }
        }
        return targets.contains(target)
    }

    private static func card(_ workspace: WorkspaceMapWorkspace, id: String, displayID: String, target: TapTarget?) -> Card {
        let ordered = workspace.tilesInReadingOrder
        let content: Card.Content = if !workspace.tileDetailsAvailable {
            .tileDetailsUnavailable
        } else if ordered.isEmpty {
            .empty
        } else {
            .tiles(ordered.enumerated().map { index, tile in
                Self.tile(tile, at: index, of: ordered.count, in: workspace, displayID: displayID)
            })
        }
        return Card(
            id: id, displayID: displayID, label: workspace.label, title: "Workspace \(workspace.label)",
            isOnScreen: workspace.isOnScreen, isFullscreenLayout: workspace.isFullscreenLayout,
            acceptsTaps: workspace.acceptsTaps, content: content, target: target, name: workspace.name
        )
    }

    private static func tile(
        _ tile: WorkspaceMapTile,
        at index: Int,
        of count: Int,
        in workspace: WorkspaceMapWorkspace,
        displayID: String
    ) -> Tile {
        let position = region(of: tile.frame)
        var spoken = ["Workspace \(workspace.label)", tile.appName] + [tile.title].compactMap { $0 }
            + ["\(index + 1) of \(count)", position]
        if tile.isFocused { spoken.append("focused") }
        if let mark = tile.agentMark { spoken.append(mark.spoken) }
        return Tile(
            id: tile.slotID.map { "slot \($0)" } ?? "place \(index)",
            initial: tile.app.map { initial(of: $0.name) },
            appName: tile.appName,
            iconKey: tile.app?.iconKey,
            frame: tile.frame,
            isFocused: tile.isFocused,
            position: position,
            accessibilityLabel: spoken.joined(separator: ", "),
            target: workspace.acceptsTaps && tile.app != nil
                ? tile.slotID.map { .tile(display: displayID, label: workspace.label, slotID: $0) }
                : nil,
            mark: tile.agentMark,
            title: tile.app == nil ? nil : tile.title
        )
    }

    static func initial(of name: String) -> String {
        name.first.map { String($0).uppercased() } ?? "?"
    }

    /// Where a tile sits on its display, in words a listener can picture.
    public static func region(of frame: WorkspaceMapFrame) -> String {
        func place(_ start: Double, _ length: Double, _ low: String, _ middle: String, _ high: String) -> String? {
            guard length < 0.9 else { return nil }
            let center = start + length / 2
            return center < 0.34 ? low : (center > 0.66 ? high : middle)
        }
        let words = [
            place(frame.y, frame.height, "top", "middle", "bottom"),
            place(frame.x, frame.width, "left", "center", "right"),
        ].compactMap { $0 }
        return words.isEmpty ? "full screen" : words.joined(separator: " ")
    }
}

public extension LiveMapCards {
    /// The cards as plain text: a line per display, per card and per empty
    /// line. A tile reads as its initial, `–` when its window is unavailable,
    /// and in brackets when it has focus. A view-only empty label is in
    /// parentheses.
    var transcript: [String] {
        groups.flatMap { group in
            var lines = [group.title]
            for card in group.cards {
                let body = switch card.content {
                case let .tiles(tiles):
                    tiles.map { tile in
                        let mark = tile.initial ?? "–"
                        return tile.isFocused ? "[\(mark)]" : mark
                    }.joined(separator: " ")
                case .empty: Self.empty
                case .tileDetailsUnavailable: Self.tileDetailsUnavailable
                }
                lines.append("\(([card.title] + card.markers).joined(separator: " · ")): \(body)")
            }
            if !group.emptyLine.isEmpty {
                lines.append("\(Self.empty): " + group.emptyLine.map { $0.acceptsTaps ? $0.label : "(\($0.label))" }.joined(separator: " "))
            }
            return lines
        }
    }
}
