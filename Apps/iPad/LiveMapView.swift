import SpaceTapCore
import UIKit

/// The live map below the panel's top bar: a group per display, its
/// **workspace cards** with tiles at their real positions, and its **empty
/// line**, laid out by `LiveMapLayout` from the panel's own width.
final class LiveMapView: UIView {
    static let outOfDate = "Out of date"

    let collectionView: UICollectionView
    let motion = PanelMotion()
    private let layout = LiveMapCollectionLayout()
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    private var cardsByID: [String: LiveMapCards.Card] = [:]
    private var emptyLinesByID: [String: [LiveMapCards.EmptyLabel]] = [:]
    private var groupTitles: [String: String] = [:]
    private(set) var cards: LiveMapCards?
    /// Supplies an app's icon by key once the iPad holds it.
    var icon: (String) -> UIImage? = { _ in nil }
    /// Receives each completed press on an available target.
    var onTap: (TapTarget) -> Void = { _ in }
    /// A finger landed on a target while taps cannot work.
    var onRefusedPress: () -> Void = {}
    /// A card's header was held: the owner wants to name its workspace.
    var onRename: ((LiveMapCards.Card) -> Void)?
    /// The rest of the panel should fade back too: a tap is slow to answer.
    var waitingDidChange: (Bool) -> Void = { _ in }
    /// Waits before the rest dims for a slow answer. Tests control the clock.
    var sleepFor: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Whether targets take presses, and which one waits for its answer.
    private(set) var taps = TapAvailability()
    /// The target under a finger, until the press ends or a map update cancels it.
    private(set) var pressedTarget: TapTarget?
    private var pressedApp: String?
    private weak var pressedControl: LiveMapTargetControl?
    private var pressedFrame: CGRect?
    private(set) var isWaitingForAnswer = false
    private var waitTask: Task<Void, Never>?
    /// A tile held for a **move**, where it would land, and what a drop sends.
    let moves = LiveMapMoveState()

    /// A dimmed map stays in view for context while its accuracy is in doubt.
    /// VoiceOver hears the same doubt on every element.
    var isDimmed = false {
        didSet {
            guard isDimmed != oldValue else { return }
            let alpha = isDimmed ? PanelTheme.dimmedMapAlpha : 1
            if window != nil {
                motion.fade(duration: PanelTheme.Duration.dim) { self.collectionView.alpha = alpha }
            } else {
                collectionView.alpha = alpha
            }
            reconfigureEverything()
        }
    }

    override init(frame: CGRect) {
        collectionView = TargetCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        layout.motion = motion
        layout.cards = { [weak self] in self?.cards }
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.allowsSelection = false
        collectionView.alwaysBounceHorizontal = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.delaysContentTouches = false
        // One drop target for the whole map: it finds the card or label under the finger.
        collectionView.addInteraction(UIDropInteraction(delegate: self))
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let cardRegistration = UICollectionView.CellRegistration<WorkspaceCardCell, String> { [weak self] cell, _, id in
            guard let self, let card = cardsByID[id] else { return }
            cell.windowListMenu = { [weak self] card in self?.windowList(for: card) }
            cell.mover = self
            cell.moveLook = moves.look
            cell.renameRequested = self.onRename == nil ? nil : { [weak self] card in self?.onRename?(card) }
            cell.configure(card, icon: icon, taps: taps, presses: self, motion: motion)
            cell.isDimmed = isDimmed
            cell.isWaiting = isWaitingForAnswer
        }
        let emptyRegistration = UICollectionView.CellRegistration<EmptyLineCell, String> { [weak self] cell, _, id in
            guard let self, let labels = emptyLinesByID[id] else { return }
            cell.configure(labels, taps: taps, presses: self, motion: motion)
            cell.moveLook = moves.look
            cell.isDimmed = isDimmed
            cell.isWaiting = isWaitingForAnswer
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            if id.hasPrefix(Self.emptyLinePrefix) {
                collectionView.dequeueConfiguredReusableCell(using: emptyRegistration, for: indexPath, item: id)
            } else {
                collectionView.dequeueConfiguredReusableCell(using: cardRegistration, for: indexPath, item: id)
            }
        }
        let headingRegistration = UICollectionView.SupplementaryRegistration<DisplayHeadingView>(
            elementKind: LiveMapCollectionLayout.headingKind
        ) { [weak self] heading, _, indexPath in
            guard let self, let id = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            heading.configure(title: groupTitles[id] ?? "", dimmed: isDimmed)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headingRegistration, for: indexPath)
        }
        layout.emptyLineHeight = { [weak self] group, width in
            EmptyLineCell.frames(
                word: LiveMapCards.empty, labels: group.emptyLine.map(\.label),
                width: width, traits: self?.traitCollection ?? .current
            ).height
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: LiveMapView, _) in
            view.layout.invalidateLayout()
            view.reconfigureEverything()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    static let emptyLinePrefix = "empty\u{1F}"

    /// Applies new cards. Items whose content is unchanged are left alone, so
    /// they never flicker; changed ones cross-fade in place, and a card that
    /// appears or goes glides with a spring.
    func show(_ cards: LiveMapCards?) {
        guard cards != self.cards else { return }
        // A layout already pending (the console reshaping the map, say) runs
        // now, from the cards on screen. Inside the update below it would
        // spring the map's bounds along with the cards, and UIKit can trip
        // over bounds that animate during an update (#83).
        layoutIfNeeded()
        let appearing = self.cards == nil && cards != nil
        let previousCards = cardsByID
        let previousEmpties = emptyLinesByID
        self.cards = cards
        cardsByID = [:]
        emptyLinesByID = [:]
        groupTitles = [:]
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        for group in cards?.groups ?? [] {
            groupTitles[group.id] = group.title
            snapshot.appendSections([group.id])
            snapshot.appendItems(group.cards.map(\.id), toSection: group.id)
            for card in group.cards { cardsByID[card.id] = card }
            if !group.emptyLine.isEmpty {
                let id = Self.emptyLinePrefix + group.id
                emptyLinesByID[id] = group.emptyLine
                snapshot.appendItems([id], toSection: group.id)
            }
        }
        let changedCards = cardsByID.compactMap { id, card in previousCards[id].flatMap { $0 == card ? nil : id } }
        let changedEmpties = emptyLinesByID.compactMap { id, labels in previousEmpties[id].flatMap { $0 == labels ? nil : id } }
        // A press survives an update elsewhere, but never lands on a replacement.
        if let pressedTarget, !(cards?.offers(pressedTarget, asApp: pressedApp) ?? false) {
            cancelPress()
        }
        snapshot.reconfigureItems(changedCards + changedEmpties)
        let structural = dataSource.snapshot().itemIdentifiers != snapshot.itemIdentifiers
            || dataSource.snapshot().sectionIdentifiers != snapshot.sectionIdentifiers
        // Tile frames and crowding follow the new cards even when no item
        // moves. A structural update lays the map out again itself, once the
        // collection view holds the new items. Invalidating first would make
        // UIKit lay the old items out from the new cards at the start of the
        // update, leaving visible cells without attributes, which it treats
        // as fatal (#83).
        if !structural { layout.invalidateLayout() }
        if structural, window != nil, !appearing {
            UIView.animate(springDuration: PanelTheme.Duration.spring, bounce: 0, options: [.allowUserInteraction]) {
                self.dataSource.apply(snapshot, animatingDifferences: true)
            }
        } else {
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        // What changed in place cross-fades; nothing travels.
        for id in changedCards + changedEmpties {
            guard let indexPath = dataSource.indexPath(for: id), let cell = collectionView.cellForItem(at: indexPath) else { continue }
            motion.crossFade(cell.contentView, duration: PanelTheme.Duration.mapChange)
        }
        refreshHeadings()
        // A press never lands on something that moved.
        if let pressedControl, let pressedFrame {
            collectionView.layoutIfNeeded()
            if pressedControl.window == nil || placement(of: pressedControl) != pressedFrame {
                cancelPress()
            }
        }
        if appearing, window != nil { playEntrance() }
    }

    /// Enables or disables every target and marks the pending one.
    func showTaps(_ taps: TapAvailability) {
        guard taps != self.taps else { return }
        let previousPending = self.taps.pending
        self.taps = taps
        if !taps.enabled || taps.pending != nil, let pressedTarget, pressedTarget != taps.pending { cancelPress() }
        if taps.pending != previousPending { waitForAnswer(taps.pending) }
        reconfigureEverything()
    }

    /// Only a slow answer dims the rest: after 400 ms without one, every
    /// other target fades back until it arrives.
    private func waitForAnswer(_ pending: TapTarget?) {
        waitTask?.cancel()
        waitTask = nil
        guard pending != nil else {
            setWaiting(false)
            return
        }
        waitTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepFor(PanelTheme.Duration.slowAnswer) } catch { return }
            guard !Task.isCancelled, self.taps.pending == pending else { return }
            self.setWaiting(true)
        }
    }

    private func setWaiting(_ waiting: Bool) {
        guard waiting != isWaitingForAnswer else { return }
        isWaitingForAnswer = waiting
        for cell in collectionView.visibleCells {
            (cell as? WorkspaceCardCell)?.isWaiting = waiting
            (cell as? EmptyLineCell)?.isWaiting = waiting
        }
        reconfigureEverything()
        waitingDidChange(waiting)
    }

    private func reconfigureEverything() {
        guard let dataSource else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        refreshHeadings()
    }

    private func refreshHeadings() {
        for id in dataSource.snapshot().sectionIdentifiers {
            heading(forDisplay: id)?.configure(title: groupTitles[id] ?? "", dimmed: isDimmed)
        }
    }

    /// Where a control sits in the map, whatever its press transform: its
    /// centre in the collection view and its untransformed size.
    private func placement(of control: UIView) -> CGRect {
        let centre = control.superview?.convert(control.center, to: collectionView) ?? control.center
        return CGRect(x: centre.x - control.bounds.width / 2, y: centre.y - control.bounds.height / 2,
                      width: control.bounds.width, height: control.bounds.height)
    }

    private func cancelPress() {
        let control = pressedControl
        pressedTarget = nil
        pressedApp = nil
        pressedControl = nil
        pressedFrame = nil
        control?.cancelPress()
    }

    /// Redraws only the cards with a tile whose icon just arrived.
    func iconsArrived(_ keys: Set<String>) {
        let affected = cardsByID.values.filter { card in card.tiles.contains { $0.iconKey.map(keys.contains) == true } }
        guard !affected.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(affected.map(\.id))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// When the map appears after being hidden, cards fade in and rise 8
    /// points, 35 ms apart, done within 450 ms. Taps work throughout.
    private func playEntrance() {
        collectionView.layoutIfNeeded()
        let cells = collectionView.visibleCells.sorted {
            ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
        }
        let reduce = motion.reduceMotion()
        let maxDelay = PanelTheme.Duration.entranceTotal - PanelTheme.Duration.entrance
        for (index, cell) in cells.enumerated() {
            cell.alpha = 0
            if !reduce { cell.transform = CGAffineTransform(translationX: 0, y: PanelTheme.entranceRise) }
            let delay = min(maxDelay, Double(index) * PanelTheme.Duration.entranceStagger)
            let animator = UIViewPropertyAnimator(duration: PanelTheme.Duration.entrance, timingParameters: PanelTheme.easeOut)
            animator.isUserInteractionEnabled = true
            animator.addAnimations {
                cell.alpha = 1
                cell.transform = .identity
            }
            animator.startAnimation(afterDelay: delay)
        }
    }

    /// A crowded card's window list: every identified window in reading
    /// order with its icon, app name and position. Choosing one is the same
    /// tap as its tile.
    func windowList(for card: LiveMapCards.Card) -> UIMenu {
        UIMenu(title: card.title, children: card.windowList.map { tile in
            let image = tile.iconKey.flatMap(icon).map { Self.menuIcon($0) }
            return UIAction(title: tile.appName, subtitle: tile.position, image: image) { [weak self] _ in
                guard let self, let target = tile.target else { return }
                self.chooseFromWindowList(target, app: tile.appName)
            }
        } + [windowListMoves(for: card)].compactMap { $0 })
    }

    /// The tap a window list entry sends, under the same rules as its tile.
    func chooseFromWindowList(_ target: TapTarget, app: String) {
        guard taps.enabled, taps.pending == nil, cards?.offers(target, asApp: app) == true else {
            if !taps.enabled, taps.pending == nil { onRefusedPress() }
            return
        }
        onTap(target)
    }

    static func menuIcon(_ image: UIImage) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28)).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: 28, height: 28))
        }
    }

    // MARK: Looking things up, for the panel and its tests

    func card(forID id: String) -> WorkspaceCardCell? {
        dataSource.indexPath(for: id).flatMap { collectionView.cellForItem(at: $0) as? WorkspaceCardCell }
    }

    /// The card of a workspace, on a named display or the first that shows it.
    func card(forWorkspace label: String, onDisplay display: String? = nil) -> WorkspaceCardCell? {
        let card = cards?.cards.first { $0.label == label && (display == nil || $0.displayID == display) }
        return card.flatMap { self.card(forID: $0.id) }
    }

    func emptyLine(onDisplay display: String) -> EmptyLineCell? {
        dataSource.indexPath(for: Self.emptyLinePrefix + display).flatMap { collectionView.cellForItem(at: $0) as? EmptyLineCell }
    }

    /// A workspace's label on its display's empty line.
    func emptyLabel(forWorkspace label: String, onDisplay display: String? = nil) -> LiveMapEmptyLabelControl? {
        guard let item = cards?.emptyLabels.first(where: { $0.label == label && (display == nil || $0.displayID == display) }) else { return nil }
        return emptyLine(onDisplay: item.displayID)?.controls.first { $0.emptyLabel.id == item.id }
    }

    /// The control that selects a workspace: its card's header, or its label on the empty line.
    func workspaceTarget(_ label: String, onDisplay display: String? = nil) -> LiveMapTargetControl? {
        card(forWorkspace: label, onDisplay: display)?.headerControl ?? emptyLabel(forWorkspace: label, onDisplay: display)
    }

    func heading(forDisplay id: String) -> DisplayHeadingView? {
        guard let section = dataSource.snapshot().indexOfSection(id) else { return nil }
        return collectionView.supplementaryView(
            forElementKind: LiveMapCollectionLayout.headingKind, at: IndexPath(item: 0, section: section)
        ) as? DisplayHeadingView
    }

    /// The layout the map is drawn with right now.
    var currentLayout: LiveMapLayout? { layout.current }
}

extension LiveMapView: LiveMapPressHandling {
    func pressBegan(on target: TapTarget, control: LiveMapTargetControl) {
        pressedTarget = target
        pressedControl = control
        pressedApp = (control as? LiveMapTileView)?.tile.appName
        pressedFrame = placement(of: control)
    }

    func pressEnded(on target: TapTarget, inside: Bool) {
        let pressed = pressedTarget
        pressedTarget = nil
        pressedControl = nil
        pressedFrame = nil
        pressedApp = nil
        guard inside, pressed == target, taps.enabled, taps.pending == nil else { return }
        onTap(target)
    }

    func pressRefused() {
        // While a tap is pending every other target refuses at once and says nothing.
        guard taps.pending == nil else { return }
        onRefusedPress()
    }
}

/// Scrolls even when a finger lands on a target: a drag cancels the press,
/// as UIKit does for plain views but not, by default, for controls.
final class TargetCollectionView: UICollectionView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// Places groups, cards and empty lines where `LiveMapLayout` says. Card
/// sizes depend only on the width, so cards never move on their own.
final class LiveMapCollectionLayout: UICollectionViewLayout {
    static let headingKind = "display-heading"
    var cards: () -> LiveMapCards? = { nil }
    var emptyLineHeight: (LiveMapCards.Group, CGFloat) -> CGFloat = { _, _ in LiveMapLayout.minimumTarget }
    weak var motion: PanelMotion?
    private(set) var current: LiveMapLayout?
    private var items: [IndexPath: LiveMapLayoutAttributes] = [:]
    private var headings: [IndexPath: LiveMapLayoutAttributes] = [:]
    private var inserted: Set<IndexPath> = []

    override class var layoutAttributesClass: AnyClass { LiveMapLayoutAttributes.self }

    override func prepare() {
        super.prepare()
        items = [:]
        headings = [:]
        guard let collectionView, let model = cards() else {
            current = nil
            return
        }
        let traits = collectionView.traitCollection
        let layout = LiveMapLayout(
            width: collectionView.bounds.width,
            cards: model,
            headerHeight: LiveMapHeadingControl.height(for: traits),
            accessibilityText: traits.preferredContentSizeCategory.isAccessibilityCategory,
            emptyLineHeight: emptyLineHeight
        )
        current = layout
        // Sections and items follow the model, as the data source does.
        for (section, group) in model.groups.enumerated() where section < collectionView.numberOfSections {
            guard let groupLayout = layout.groups.first(where: { $0.id == group.id }) else { continue }
            let heading = LiveMapLayoutAttributes(forSupplementaryViewOfKind: Self.headingKind, with: IndexPath(item: 0, section: section))
            heading.frame = groupLayout.headingFrame
            heading.aspectRatio = groupLayout.aspectRatio
            headings[heading.indexPath] = heading
            let count = collectionView.numberOfItems(inSection: section)
            for (index, card) in group.cards.enumerated() where index < count {
                guard let cardLayout = layout.cards[card.id] else { continue }
                let attributes = LiveMapLayoutAttributes(forCellWith: IndexPath(item: index, section: section))
                attributes.frame = cardLayout.frame
                attributes.card = cardLayout
                attributes.widthClass = layout.widthClass
                attributes.cornerRadius = layout.metrics.cornerRadius
                attributes.tileCornerRadius = layout.metrics.tileCornerRadius
                items[attributes.indexPath] = attributes
            }
            if let line = groupLayout.emptyLineFrame, group.cards.count < count {
                let attributes = LiveMapLayoutAttributes(forCellWith: IndexPath(item: group.cards.count, section: section))
                attributes.frame = line
                attributes.widthClass = layout.widthClass
                items[attributes.indexPath] = attributes
            }
        }
    }

    override var collectionViewContentSize: CGSize { current?.contentSize ?? .zero }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        (Array(items.values) + Array(headings.values)).filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        items[indexPath]
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        headings[indexPath]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        inserted = Set(updateItems.compactMap { $0.updateAction == .insert ? $0.indexPathAfterUpdate : nil })
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        inserted = []
    }

    /// A new card fades in from 96%; with Reduce Motion it only fades.
    override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let attributes = items[itemIndexPath]?.copy() as? LiveMapLayoutAttributes else { return nil }
        if inserted.contains(itemIndexPath) {
            attributes.alpha = 0
            if !(motion?.reduceMotion() ?? false) {
                attributes.transform = CGAffineTransform(scaleX: PanelTheme.appearingScale, y: PanelTheme.appearingScale)
            }
        }
        return attributes
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)?.copy() as? UICollectionViewLayoutAttributes
        attributes?.alpha = 0
        return attributes
    }
}
