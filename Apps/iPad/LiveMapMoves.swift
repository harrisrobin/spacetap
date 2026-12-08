import SpaceTapCore
import UIKit

/// How the map looks while a tile is held for a **move**, from the panel
/// design's “Moving a tile”.
struct LiveMapMoveLook: Equatable {
    struct Lifted: Equatable {
        let cardID: String
        let tileID: String
    }

    enum Chip: Equatable {
        /// Nothing is held: the label is its usual button or plain text.
        case none
        /// A tile is held: the label is a chip it can land on.
        case shown
        /// The held tile is over this chip.
        case over
    }

    /// The tile being held, if any.
    var lifted: Lifted?
    /// The card or empty-line label it would land on: their ids share one scheme.
    var over: String?

    var isHolding: Bool { lifted != nil }

    static let moveHere = "Move here"
    static let moveTo = "Move to"

    static let landingCard = UIColor(hex: 0x0F211C)
    static let chipShown = UIColor.white.withAlphaComponent(0.06)
    static let chipOver = PanelTheme.mint.withAlphaComponent(0.2)
    static let chipRadius: CGFloat = 10
    /// The 2 point mint ring the chip under the finger takes, so colour is
    /// not its only signal; the card under the finger has its ring and words.
    static let chipRing: CGFloat = 2
    /// The dashed outline a held tile leaves in its place.
    static let liftedPlace = UIColor.white.withAlphaComponent(0.2)
    /// The lifted tile's 1 point edge.
    static let liftedEdge = UIColor.white.withAlphaComponent(0.14)
    static let liftedScale: CGFloat = 1.06
    static let tileDim: CGFloat = 0.55
    static let headerDim: CGFloat = 0.75
    static let landingTileDim: CGFloat = 0.8
    /// The map scrolls while the finger is this close to its top or bottom edge.
    static let scrollEdge: CGFloat = 60
    /// The fastest the map scrolls, at the very edge, in points a second.
    static let scrollSpeed: CGFloat = 900
}

/// What the map keeps about a held tile. Memory only.
@MainActor
final class LiveMapMoveState {
    struct Source {
        let tile: MoveTile
        let appName: String
        let lifted: LiveMapMoveLook.Lifted
    }

    fileprivate(set) var look = LiveMapMoveLook()
    fileprivate(set) var source: Source?
    /// Points a second the map scrolls at right now: negative up, positive down.
    fileprivate(set) var scrollVelocity: CGFloat = 0
    fileprivate(set) var scrollTask: Task<Void, Never>?
    /// Bumped for every scroll loop, so a cancelled loop that ends late
    /// never forgets the one that replaced it.
    fileprivate var scrollGeneration = 0
    /// Scroll loops still running, for tests: never more than one.
    fileprivate(set) var runningScrollLoops = 0
    /// A drop, or a choice in “Move to”: the tile, where it goes, and its app.
    var onMove: (MoveTile, MoveDestination, String) -> Void = { _, _, _ in }
    /// Shows the action sheet VoiceOver's “Move to” opens.
    var presentSheet: (UIAlertController) -> Void = { _ in }
}

/// Lifts tiles. The map is the one mover; each card installs it on its tiles.
@MainActor
protocol LiveMapMoving: AnyObject {
    func installMoves(on tile: LiveMapTileView)
    func canLift(_ tile: LiveMapTileView) -> Bool
    func moveByVoiceOver(_ tile: LiveMapTileView)
}

extension LiveMapView: LiveMapMoving {
    /// The system drag and the system menu, once per tile view. A quick
    /// touch stays a **tap**: both begin only after the system's hold, or at
    /// once with a pointer.
    func installMoves(on tile: LiveMapTileView) {
        guard tile.moveInteractions.isEmpty else { return }
        let drag = UIDragInteraction(delegate: self)
        drag.isEnabled = true
        let menu = UIContextMenuInteraction(delegate: self)
        for interaction in [drag, menu] as [any UIInteraction] { tile.addInteraction(interaction) }
        tile.moveInteractions = [drag, menu]
    }

    /// A tile lifts only when its map can move windows, the panel is
    /// **Ready** with nothing pending, and the tile takes taps: never a
    /// **window unavailable** tile, nor one on a crowded card.
    func canLift(_ tile: LiveMapTileView) -> Bool {
        movesPossible && tile.tapTarget != nil && LiveMapCards.moveTile(tile.tapTarget) != nil && moves.source == nil
    }

    /// A move can be sent right now: the map moves windows, the panel is
    /// **Ready** and nothing is pending. It can stop being true mid-drag.
    private var movesPossible: Bool {
        cards?.movesWindows == true && taps.enabled && taps.pending == nil && !isDimmed
    }

    // MARK: Holding, hovering and dropping

    /// The tile is held: the rest of the map shows where it can land.
    @discardableResult
    func beginMove(from tile: LiveMapTileView) -> Bool {
        guard canLift(tile), let moveTile = LiveMapCards.moveTile(tile.tapTarget), let card = card(holding: tile)?.card else { return false }
        tile.cancelPress()
        let lifted = LiveMapMoveLook.Lifted(cardID: card.id, tileID: tile.tile.id)
        moves.source = .init(tile: moveTile, appName: tile.tile.appName, lifted: lifted)
        setMoveLook(.init(lifted: lifted, over: nil))
        return true
    }

    /// The held tile is at `point`, in the map's own coordinates. Returns
    /// whether letting go there would move it.
    @discardableResult
    func updateMove(at point: CGPoint) -> Bool {
        guard let source = moves.source else { return false }
        // Once the panel stops being Ready, nothing is a place to land.
        let over = movesPossible ? destination(at: convert(point, to: collectionView)) : nil
        setMoveLook(.init(lifted: source.lifted, over: over?.id))
        autoScroll(at: point)
        return over != nil
    }

    /// The held tile left the map: it lands nowhere, but stays held.
    func moveLeftMap() {
        guard let source = moves.source else { return }
        setMoveLook(.init(lifted: source.lifted, over: nil))
        stopScrolling()
    }

    /// Let go. Over a card or an empty-line label it sends the move; anywhere
    /// else the tile goes back.
    func endMove(droppedAt point: CGPoint?) {
        guard let source = moves.source else { return }
        let target = point.flatMap { destination(at: convert($0, to: collectionView)) }
        moves.source = nil
        stopScrolling()
        setMoveLook(.init())
        guard let target else { return }
        // Dropped on a place after the panel stopped being Ready: nothing is
        // sent, and the status says why, as for any press that cannot work.
        guard movesPossible else {
            if taps.pending == nil { onRefusedPress() }
            return
        }
        moves.onMove(source.tile, target.move, source.appName)
    }

    /// Where the held tile would land: another workspace's card, or any
    /// label on an empty line. Its own card shows nothing.
    func destination(at point: CGPoint) -> LiveMapCards.Destination? {
        guard let source = moves.source, let cards else { return nil }
        let destinations = cards.groups.flatMap(\.destinations)
        for cell in collectionView.visibleCells {
            if let card = cell as? WorkspaceCardCell, let model = card.card, cell.frame.contains(point) {
                guard model.id != source.lifted.cardID else { return nil }
                return destinations.first { $0.id == model.id }
            }
            if let line = cell as? EmptyLineCell, cell.frame.contains(point) {
                let local = collectionView.convert(point, to: line.contentView)
                guard let control = line.controls.first(where: { $0.frame.contains(local) }) else { return nil }
                return destinations.first { $0.id == control.emptyLabel.id }
            }
        }
        return nil
    }

    private func setMoveLook(_ look: LiveMapMoveLook) {
        guard look != moves.look else { return }
        moves.look = look
        for cell in collectionView.visibleCells {
            (cell as? WorkspaceCardCell)?.moveLook = look
            (cell as? EmptyLineCell)?.moveLook = look
        }
    }

    private func card(holding tile: LiveMapTileView) -> WorkspaceCardCell? {
        collectionView.visibleCells.lazy.compactMap { $0 as? WorkspaceCardCell }.first { $0.tileViews.contains(tile) }
    }

    // MARK: Scrolling near an edge

    /// Within 60 points of the map's top or bottom edge the map scrolls,
    /// faster the closer the finger is to the edge.
    private func autoScroll(at point: CGPoint) {
        let edge = LiveMapMoveLook.scrollEdge
        let velocity: CGFloat = if point.y < edge {
            -LiveMapMoveLook.scrollSpeed * min(1, (edge - point.y) / edge)
        } else if point.y > bounds.height - edge {
            LiveMapMoveLook.scrollSpeed * min(1, (point.y - (bounds.height - edge)) / edge)
        } else {
            0
        }
        moves.scrollVelocity = velocity
        guard velocity != 0 else {
            stopScrolling()
            return
        }
        guard moves.scrollTask == nil else { return }
        moves.scrollGeneration += 1
        let generation = moves.scrollGeneration
        moves.runningScrollLoops += 1
        moves.scrollTask = Task { [weak self] in
            defer {
                if let self {
                    self.moves.runningScrollLoops -= 1
                    if self.moves.scrollGeneration == generation { self.moves.scrollTask = nil }
                }
            }
            while let self, !Task.isCancelled, self.moves.scrollVelocity != 0 {
                do { try await self.sleepFor(.milliseconds(16)) } catch { return }
                guard !Task.isCancelled, self.scrollStep(seconds: 0.016) else { break }
            }
        }
    }

    /// Scrolls one step at the current velocity. Returns false at the end of the content.
    @discardableResult
    func scrollStep(seconds: CGFloat) -> Bool {
        let maxY = max(0, collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height)
        let minY = -collectionView.adjustedContentInset.top
        let current = collectionView.contentOffset.y
        let next = min(maxY, max(minY, current + moves.scrollVelocity * seconds))
        guard next != current else { return false }
        collectionView.contentOffset.y = next
        return true
    }

    private func stopScrolling() {
        moves.scrollVelocity = 0
        moves.scrollTask?.cancel()
        moves.scrollTask = nil
    }

    // MARK: Move to

    /// “Move to” with every workspace by display, a named one with its name,
    /// the tile's own workspace disabled.
    func moveMenu(for tile: LiveMapCards.Tile, appName: String) -> UIMenu? {
        guard let cards, let moveTile = LiveMapCards.moveTile(tile.target) else { return nil }
        let own = LiveMapCards.cardID(display: moveTile.display, label: moveTile.label)
        return UIMenu(title: LiveMapMoveLook.moveTo, image: UIImage(systemName: "rectangle.portrait.and.arrow.right"), children: cards.groups.map { group in
            UIMenu(title: group.title, options: .displayInline, children: group.destinations.map { destination in
                let action = UIAction(title: destination.title, attributes: destination.id == own ? .disabled : []) { [weak self] _ in
                    self?.chooseMove(moveTile, to: destination, appName: appName)
                }
                action.accessibilityLabel = destination.spoken
                return action
            })
        })
    }

    /// A choice in “Move to”, under the same rules as a drop.
    func chooseMove(_ tile: MoveTile, to destination: LiveMapCards.Destination, appName: String) {
        guard cards?.movesWindows == true, taps.enabled, taps.pending == nil, !isDimmed else {
            if !taps.enabled, taps.pending == nil { onRefusedPress() }
            return
        }
        moves.onMove(tile, destination.move, appName)
    }

    /// A crowded card's window list offers “Move to” for each of its windows.
    func windowListMoves(for card: LiveMapCards.Card) -> UIMenu? {
        guard cards?.movesWindows == true else { return nil }
        let rows = card.windowList.compactMap { tile -> UIMenu? in
            guard let menu = moveMenu(for: tile, appName: tile.appName) else { return nil }
            let image = tile.iconKey.flatMap(icon).map { Self.menuIcon($0) }
            return UIMenu(title: "\(LiveMapMoveLook.moveTo) · \(tile.appName)", subtitle: tile.position, image: image, children: menu.children)
        }
        return rows.isEmpty ? nil : UIMenu(title: LiveMapMoveLook.moveTo, options: .displayInline, children: rows)
    }

    /// VoiceOver's “Move to”: a system action sheet of every other workspace.
    func moveByVoiceOver(_ view: LiveMapTileView) {
        guard canLift(view), let sheet = moveSheet(for: view) else { return }
        moves.presentSheet(sheet)
    }

    func moveSheet(for view: LiveMapTileView) -> UIAlertController? {
        guard let cards, let moveTile = LiveMapCards.moveTile(view.tapTarget) else { return nil }
        let own = LiveMapCards.cardID(display: moveTile.display, label: moveTile.label)
        let sheet = UIAlertController(title: "\(LiveMapMoveLook.moveTo)…", message: view.tile.appName, preferredStyle: .actionSheet)
        for group in cards.groups {
            for destination in group.destinations where destination.id != own {
                let title = cards.groups.count > 1 ? "\(group.title) · \(destination.title)" : destination.title
                sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                    self?.chooseMove(moveTile, to: destination, appName: view.tile.appName)
                })
            }
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = view.bounds
        return sheet
    }

    // MARK: The lifted tile

    /// The tile as it is carried: the pressed tile colour, a 1 point edge of
    /// white at 14%, the same icon and name.
    func liftedPreview(for tile: LiveMapTileView) -> LiveMapTileView {
        let lifted = LiveMapTileView(tile.tile, icon: tile.tile.iconKey.flatMap(icon))
        lifted.bounds = tile.bounds
        lifted.applyLayout(
            frame: CGRect(origin: .zero, size: tile.bounds.size), iconSide: tile.iconFrame.width,
            showsName: tile.showsNameLabel, cornerRadius: tile.layer.cornerRadius
        )
        lifted.backgroundColor = PanelTheme.tilePressed
        lifted.layer.borderWidth = 1
        lifted.layer.borderColor = LiveMapMoveLook.liftedEdge.cgColor
        lifted.layer.shadowColor = UIColor.black.cgColor
        lifted.layer.shadowOpacity = 0.6
        lifted.layer.shadowRadius = 22
        lifted.layer.shadowOffset = CGSize(width: 0, height: 22)
        lifted.layoutIfNeeded()
        return lifted
    }

    /// With Reduce Motion the lifted tile keeps its size.
    var liftedTransform: CGAffineTransform {
        motion.reduceMotion() ? .identity : CGAffineTransform(scaleX: LiveMapMoveLook.liftedScale, y: LiveMapMoveLook.liftedScale)
    }

    fileprivate func targetedLift(for tile: LiveMapTileView) -> UITargetedDragPreview? {
        guard let container = tile.superview else { return nil }
        let parameters = UIDragPreviewParameters()
        let path = UIBezierPath(roundedRect: tile.bounds, cornerRadius: tile.layer.cornerRadius)
        parameters.visiblePath = path
        parameters.shadowPath = path
        let target = UIDragPreviewTarget(container: container, center: tile.center, transform: liftedTransform)
        return UITargetedDragPreview(view: liftedPreview(for: tile), parameters: parameters, target: target)
    }
}

// MARK: - The system drag

/// Marks a drag session as one of this map's tiles.
private final class LiveMapDragContext: NSObject {}

extension LiveMapView: UIDragInteractionDelegate {
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let tile = interaction.view as? LiveMapTileView, canLift(tile), let moveTile = LiveMapCards.moveTile(tile.tapTarget) else { return [] }
        session.localContext = LiveMapDragContext()
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = "\(moveTile.display)\u{1F}\(moveTile.label)\u{1F}\(moveTile.slotID)"
        return [item]
    }

    /// A drag never leaves the app.
    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool {
        true
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession) -> UITargetedDragPreview? {
        (interaction.view as? LiveMapTileView).flatMap(targetedLift(for:))
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
        guard let tile = interaction.view as? LiveMapTileView else { return }
        beginMove(from: tile)
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
        // A drop already sent its move; anything else puts the tile back.
        endMove(droppedAt: nil)
    }
}

extension LiveMapView: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        session.localDragSession?.localContext is LiveMapDragContext
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: updateMove(at: session.location(in: self)) ? .move : .cancel)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        moveLeftMap()
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        endMove(droppedAt: session.location(in: self))
    }

    /// The dropped tile returns to its own place, which keeps the pending
    /// look until the Mac answers: nothing is drawn where it was dropped.
    func dropInteraction(_ interaction: UIDropInteraction, previewForDropping item: UIDragItem, withDefault defaultPreview: UITargetedDragPreview) -> UITargetedDragPreview? {
        guard let pending = LiveMapCards.moveTile(taps.pending),
              let tile = collectionView.visibleCells.lazy.compactMap({ $0 as? WorkspaceCardCell })
                .flatMap(\.tileViews).first(where: { LiveMapCards.moveTile($0.tapTarget) == pending }),
              let container = tile.superview
        else { return nil }
        return defaultPreview.retargetedPreview(with: UIDragPreviewTarget(container: container, center: tile.center))
    }
}

// MARK: - The system menu

extension LiveMapView: UIContextMenuInteractionDelegate {
    /// Holding a tile without dragging shows “Move to”.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let view = interaction.view as? LiveMapTileView, canLift(view) else { return nil }
        let tile = view.tile
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.moveMenu(for: tile, appName: tile.appName)
        }
    }
}
