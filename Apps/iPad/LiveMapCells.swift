import SpaceTapCore
import UIKit

/// Layout attributes that carry a card's geometry from the layout rule to its cell.
final class LiveMapLayoutAttributes: UICollectionViewLayoutAttributes {
    var card: LiveMapLayout.Card?
    var widthClass: LiveMapLayout.WidthClass = .regular
    var cornerRadius: CGFloat = 16
    var tileCornerRadius: CGFloat = 7
    var aspectRatio: CGFloat = 1.6

    // UIKit copies and compares attributes on the main thread.
    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone) as! LiveMapLayoutAttributes
        copy.card = card
        copy.widthClass = widthClass
        copy.cornerRadius = cornerRadius
        copy.tileCornerRadius = tileCornerRadius
        copy.aspectRatio = aspectRatio
        return copy
    }

    nonisolated override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? LiveMapLayoutAttributes, super.isEqual(other) else { return false }
        return MainActor.assumeIsolated {
            card == other.card && widthClass == other.widthClass && cornerRadius == other.cornerRadius
                && tileCornerRadius == other.tileCornerRadius && aspectRatio == other.aspectRatio
        }
    }
}

/// A display's heading: a small outline in the display's shape, then its name.
final class DisplayHeadingView: UICollectionReusableView {
    let nameLabel = UILabel()
    private let outline = UIView()
    private var aspectRatio: CGFloat = 1.6

    override init(frame: CGRect) {
        super.init(frame: frame)
        nameLabel.textColor = PanelTheme.secondaryText
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.font = PanelTheme.displayNameFont()
        outline.layer.borderWidth = 1.5
        outline.layer.cornerRadius = 3
        outline.layer.borderColor = PanelTheme.glyph.cgColor
        addSubview(outline)
        addSubview(nameLabel)
        isAccessibilityElement = true
        accessibilityTraits = .header
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(title: String, dimmed: Bool) {
        nameLabel.text = title
        accessibilityLabel = title
        accessibilityValue = dimmed ? LiveMapView.outOfDate : nil
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        if let attributes = layoutAttributes as? LiveMapLayoutAttributes { aspectRatio = attributes.aspectRatio }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height: CGFloat = 14
        let width = min(24, max(10, height * aspectRatio))
        let shape = aspectRatio >= 1 ? CGSize(width: width, height: height) : CGSize(width: max(10, 16 * aspectRatio), height: 16)
        outline.frame = CGRect(x: 2, y: (bounds.height - shape.height) / 2, width: shape.width, height: shape.height)
        let x = 2 + 24 + 8 - (24 - shape.width) / 2
        nameLabel.frame = CGRect(x: min(x, outline.frame.maxX + 8), y: 0, width: max(0, bounds.width - x), height: bounds.height)
    }
}

/// A **workspace card**: a header over a diagram of the display, with each
/// tile at its window's real position.
final class WorkspaceCardCell: UICollectionViewCell {
    let headerControl = LiveMapHeadingControl()
    let diagram = UIView()
    /// The crowded card's one target: it opens the card's window list.
    let windowListButton = UIButton(type: .custom)
    private let detailLabel = UILabel()
    private let detailBorder = CAShapeLayer()
    /// Says the detail to VoiceOver when only the dashed outline shows.
    private lazy var detailElement = UIAccessibilityElement(accessibilityContainer: contentView)
    private var tileViewsByID: [String: LiveMapTileView] = [:]
    private(set) var card: LiveMapCards.Card?
    private(set) var cardLayout: LiveMapLayout.Card?
    private var widthClass: LiveMapLayout.WidthClass = .regular
    private var cornerRadius: CGFloat = 16
    private var tileCornerRadius: CGFloat = 7
    private var icon: (String) -> UIImage? = { _ in nil }
    private var taps = TapAvailability()
    private weak var presses: (any LiveMapPressHandling)?
    private var motion: PanelMotion?
    var isDimmed = false { didSet { updateDimmedNote() } }
    var isWaiting = false { didSet { targetControls.forEach { $0.isWaiting = isWaiting } } }
    /// Lifts tiles for a **move**; set by the map.
    weak var mover: (any LiveMapMoving)?
    /// How a held tile shows on this card.
    var moveLook = LiveMapMoveLook() {
        didSet {
            guard moveLook != oldValue else { return }
            updateCardAppearance()
        }
    }
    /// Opens the window list of a crowded card; set by the map.
    var windowListMenu: ((LiveMapCards.Card) -> UIMenu?)?
    /// Holding the header for half a second asks to rename the workspace; set by the map.
    var renameRequested: ((LiveMapCards.Card) -> Void)? {
        didSet { headerControl.onRename = renameRequested }
    }
    private lazy var renameHold: UILongPressGestureRecognizer = {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(headerHeld(_:)))
        hold.minimumPressDuration = 0.5
        hold.delegate = self
        return hold
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous
        contentView.addSubview(diagram)
        contentView.addSubview(headerControl)
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = PanelTheme.markerFont()
        detailLabel.textColor = PanelTheme.tertiaryText
        diagram.addSubview(detailLabel)
        detailBorder.fillColor = nil
        detailBorder.lineWidth = 1.5
        detailBorder.lineDashPattern = [4, 3]
        diagram.layer.addSublayer(detailBorder)
        windowListButton.showsMenuAsPrimaryAction = true
        windowListButton.isHidden = true
        windowListButton.addAction(UIAction { [weak self] _ in self?.windowListTouched() }, for: .touchDown)
        diagram.addSubview(windowListButton)
        // On the card, not the header control, so a view-only header can be named too.
        contentView.addGestureRecognizer(renameHold)
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (cell: WorkspaceCardCell, _) in
            cell.updateCardAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The header, every tile that can take a press, and nothing on a crowded card.
    var targetControls: [LiveMapTargetControl] { [headerControl] + tileViews }
    /// Tiles in reading order.
    var tileViews: [LiveMapTileView] { (card?.tiles ?? []).compactMap { tileViewsByID[$0.id] } }
    var detailText: String? { detailLabel.isHidden ? nil : detailLabel.text }
    /// What VoiceOver says for the diagram of a card without tiles.
    var spokenDetail: String? { card?.tiles.isEmpty == true ? detailLabel.text : nil }
    var isCrowded: Bool { cardLayout?.isCrowded ?? false }
    var showsOnScreenOutline: Bool { card?.isOnScreen == true && contentView.layer.borderColor == PanelTheme.mint.cgColor }
    /// The mint ring and “Move here” of the card a held tile is over.
    var showsLandingRing: Bool { moveLook.over == card?.id && contentView.layer.borderColor == PanelTheme.mint.cgColor }

    func configure(
        _ card: LiveMapCards.Card,
        icon: @escaping (String) -> UIImage?,
        taps: TapAvailability,
        presses: (any LiveMapPressHandling)?,
        motion: PanelMotion
    ) {
        if self.card?.id != card.id {
            tileViewsByID.values.forEach { $0.cancelPress() }
            headerControl.cancelPress()
        }
        self.card = card
        self.icon = icon
        self.taps = taps
        self.presses = presses
        self.motion = motion
        headerControl.motion = motion
        headerControl.setTarget(card.target, taps: taps, presses: presses)
        var kept: [String: LiveMapTileView] = [:]
        for tile in card.tiles {
            let view = tileViewsByID[tile.id] ?? LiveMapTileView(tile, icon: nil)
            if view.superview == nil { diagram.insertSubview(view, belowSubview: windowListButton) }
            view.motion = motion
            view.update(tile, icon: tile.iconKey.flatMap(icon), onScreen: card.isOnScreen)
            mover?.installMoves(on: view)
            kept[tile.id] = view
        }
        for (id, view) in tileViewsByID where kept[id] == nil {
            view.cancelPress()
            view.removeFromSuperview()
        }
        tileViewsByID = kept
        switch card.content {
        case .tiles: detailLabel.text = nil
        case .empty: detailLabel.text = LiveMapCards.empty
        case .tileDetailsUnavailable: detailLabel.text = LiveMapCards.tileDetailsUnavailable
        }
        updateTargets()
        updateCardAppearance()
        updateDimmedNote()
        setNeedsLayout()
    }

    /// Redraws tiles whose icon arrived.
    func refreshIcons() {
        guard let card else { return }
        for tile in card.tiles {
            tileViewsByID[tile.id]?.update(tile, icon: tile.iconKey.flatMap(icon), onScreen: card.isOnScreen)
        }
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        guard let attributes = layoutAttributes as? LiveMapLayoutAttributes else { return }
        let crowdedChanged = attributes.card?.isCrowded != cardLayout?.isCrowded
        cardLayout = attributes.card
        widthClass = attributes.widthClass
        cornerRadius = attributes.cornerRadius
        tileCornerRadius = attributes.tileCornerRadius
        if crowdedChanged { updateTargets() }
        updateCardAppearance()
        setNeedsLayout()
    }

    private func updateTargets() {
        guard let card else { return }
        let crowded = cardLayout?.isCrowded ?? false
        for tile in card.tiles {
            // On a crowded card no tile is a target: the diagram opens the window list.
            guard let view = tileViewsByID[tile.id] else { continue }
            view.setTarget(crowded ? nil : tile.target, taps: taps, presses: presses)
            view.moveAction = mover?.canLift(view) == true ? { [weak self, weak view] in
                guard let view else { return }
                self?.mover?.moveByVoiceOver(view)
            } : nil
        }
        let listed = crowded && !card.windowList.isEmpty && card.acceptsTaps
        let available = listed && taps.enabled && taps.pending == nil
        windowListButton.isHidden = !listed
        // Like every target: refused at once while a tap is pending, and a
        // touch while the status is not Ready only explains why.
        windowListButton.isEnabled = listed && taps.pending == nil
        windowListButton.menu = available ? windowListMenu?(card) : nil
        windowListButton.accessibilityTraits = available ? [.button] : [.button, .notEnabled]
        windowListButton.isAccessibilityElement = listed
        windowListButton.accessibilityLabel = "\(card.title), \(card.windowList.count) \(card.windowList.count == 1 ? "window" : "windows")"
        windowListButton.accessibilityHint = "Opens the list of windows"
        windowListButton.alpha = taps.pending != nil && isWaiting ? PanelTheme.waitingAlpha : 1
        var elements: [Any] = [headerControl]
        if listed { elements.append(windowListButton) } else { elements += tileViews }
        if let text = detailLabel.text {
            detailElement.accessibilityLabel = text
            detailElement.accessibilityTraits = .staticText
            detailElement.accessibilityFrameInContainerSpace = diagram.frame
            elements.append(detailElement)
        }
        contentView.accessibilityElements = elements
    }

    /// Whether the window list opens on a press right now.
    var windowListIsAvailable: Bool { !windowListButton.isHidden && windowListButton.menu != nil }

    private func windowListTouched() {
        guard !windowListIsAvailable else { return }
        presses?.pressRefused()
    }

    private func updateCardAppearance() {
        guard let card else { return }
        // The card a held tile would land on is the one other mint outline.
        let landing = moveLook.over == card.id
        let outlined = card.isOnScreen || landing
        contentView.backgroundColor = landing ? LiveMapMoveLook.landingCard : (card.isOnScreen ? PanelTheme.onScreenCard : PanelTheme.card)
        contentView.layer.cornerRadius = cornerRadius
        contentView.layer.borderWidth = outlined ? PanelTheme.onScreenOutlineWidth(traitCollection) : 1
        contentView.layer.borderColor = (outlined ? PanelTheme.mint : PanelTheme.hairline).resolvedColor(with: traitCollection).cgColor
        headerControl.showsMoveHere = landing
        headerControl.moveDim = moveLook.isHolding && !landing ? LiveMapMoveLook.headerDim : 1
        for view in tileViews {
            let lifted = moveLook.lifted == LiveMapMoveLook.Lifted(cardID: card.id, tileID: view.tile.id)
            view.isLiftedAway = lifted
            view.moveDim = !moveLook.isHolding || lifted ? 1 : (landing ? LiveMapMoveLook.landingTileDim : LiveMapMoveLook.tileDim)
        }
        headerControl.configure(card, slim: cardLayout?.isSlim ?? false, compact: widthClass == .compact)
        detailBorder.strokeColor = PanelTheme.glyph.cgColor
        detailBorder.isHidden = card.content != .tileDetailsUnavailable
        // At compact widths the dashed outline carries the meaning alone; VoiceOver still says it.
        detailLabel.isHidden = card.content == .tileDetailsUnavailable ? widthClass == .compact : card.content != .empty
        detailLabel.isAccessibilityElement = false
        updateTargets()
    }

    private func updateDimmedNote() {
        let note = isDimmed ? LiveMapView.outOfDate : nil
        headerControl.accessibilityValue = note
        tileViewsByID.values.forEach { $0.accessibilityValue = note }
        windowListButton.accessibilityValue = note
        detailElement.accessibilityValue = note
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layout = cardLayout, let card else { return }
        headerControl.place(in: layout.headerFrame)
        headerControl.placeTint(
            in: layout.headerTintFrame.offsetBy(dx: -layout.headerFrame.minX, dy: -layout.headerFrame.minY),
            cornerRadius: layout.headerTintCornerRadius
        )
        diagram.frame = layout.diagramFrame
        windowListButton.frame = diagram.bounds
        for tile in card.tiles {
            guard let frame = layout.tileFrames[tile.id], let view = tileViewsByID[tile.id] else { continue }
            view.applyLayout(
                frame: frame, iconSide: layout.iconSide(for: frame),
                showsName: layout.showsName(on: frame), cornerRadius: tileCornerRadius
            )
        }
        let dashed = diagram.bounds.insetBy(dx: 1.5, dy: 1.5)
        detailBorder.frame = diagram.bounds
        detailBorder.path = UIBezierPath(roundedRect: dashed, cornerRadius: tileCornerRadius).cgPath
        detailLabel.frame = dashed.insetBy(dx: 6, dy: 4)
        detailElement.accessibilityFrameInContainerSpace = diagram.frame
    }

    /// Ends any press on this card without sending.
    func cancelPresses() { targetControls.forEach { $0.cancelPress() } }

    @objc private func headerHeld(_ hold: UILongPressGestureRecognizer) {
        guard hold.state == .began, let card else { return }
        // A hold is not a tap: the header's press ends without sending.
        headerControl.cancelPress()
        renameRequested?(card)
    }
}

extension WorkspaceCardCell: UIGestureRecognizerDelegate {
    /// Only a hold on the header names the workspace.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === renameHold, renameRequested != nil else { return true }
        return headerControl.frame.contains(touch.location(in: contentView))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// A display's **empty line**: the word “Empty”, then its other workspaces'
/// labels, buttons when they take taps.
final class EmptyLineCell: UICollectionViewCell {
    private let word = UILabel()
    private var controlsByID: [String: LiveMapEmptyLabelControl] = [:]
    private(set) var labels: [LiveMapCards.EmptyLabel] = []
    var isDimmed = false { didSet { updateDimmedNote() } }
    var isWaiting = false { didSet { controls.forEach { $0.isWaiting = isWaiting } } }
    /// While a tile is held, every label is a chip a tile can be dropped on.
    var moveLook = LiveMapMoveLook() {
        didSet { if moveLook != oldValue { updateChips() } }
    }

    private func updateChips() {
        for control in controls {
            control.chip = !moveLook.isHolding ? .none : (moveLook.over == control.emptyLabel.id ? .over : .shown)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        word.text = LiveMapCards.empty
        word.textColor = PanelTheme.tertiaryText
        word.adjustsFontForContentSizeCategory = true
        word.font = PanelTheme.emptyWordFont()
        word.isAccessibilityElement = true
        contentView.addSubview(word)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var controls: [LiveMapEmptyLabelControl] { labels.compactMap { controlsByID[$0.id] } }

    func configure(_ labels: [LiveMapCards.EmptyLabel], taps: TapAvailability, presses: (any LiveMapPressHandling)?, motion: PanelMotion) {
        self.labels = labels
        var kept: [String: LiveMapEmptyLabelControl] = [:]
        for label in labels {
            let control = controlsByID[label.id] ?? LiveMapEmptyLabelControl(label)
            if control.superview == nil { contentView.addSubview(control) }
            control.motion = motion
            control.update(label)
            control.setTarget(label.target, taps: taps, presses: presses)
            control.isWaiting = isWaiting
            kept[label.id] = control
        }
        for (id, control) in controlsByID where kept[id] == nil {
            control.cancelPress()
            control.removeFromSuperview()
        }
        controlsByID = kept
        updateChips()
        contentView.accessibilityElements = [word] + controls
        updateDimmedNote()
        setNeedsLayout()
    }

    private func updateDimmedNote() {
        let note = isDimmed ? LiveMapView.outOfDate : nil
        word.accessibilityValue = note
        controlsByID.values.forEach { $0.accessibilityValue = note }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frames = Self.frames(word: LiveMapCards.empty, labels: labels.map(\.label), width: bounds.width, traits: traitCollection).frames
        guard let first = frames.first else { return }
        word.frame = first
        for (label, frame) in zip(labels, frames.dropFirst()) { controlsByID[label.id]?.place(in: frame) }
    }

    /// Lays the word and each label's target out in rows of 44 points,
    /// wrapping at the width. The layout rule asks for this height.
    static func frames(word: String, labels: [String], width: CGFloat, traits: UITraitCollection) -> (frames: [CGRect], height: CGFloat) {
        let rowHeight = LiveMapLayout.minimumTarget
        let wordFont = PanelTheme.emptyWordFont(traits)
        let wordWidth = ceil((word as NSString).size(withAttributes: [.font: wordFont]).width)
        var frames = [CGRect(x: 2, y: 0, width: wordWidth, height: max(rowHeight, ceil(wordFont.lineHeight)))]
        var x = 2 + wordWidth + 6, y: CGFloat = 0, rowMax = frames[0].height
        for label in labels {
            let size = LiveMapEmptyLabelControl.sizes(for: label, traits: traits).target
            if x + size.width > width, x > 0 {
                x = 0
                y += rowMax
                rowMax = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width
            rowMax = max(rowMax, size.height)
        }
        return (frames, y + rowMax)
    }
}
