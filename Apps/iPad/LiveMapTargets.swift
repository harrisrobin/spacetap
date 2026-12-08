import SpaceTapCore
import UIKit

/// Which map targets the panel may offer, and the one waiting for its answer.
struct TapAvailability: Equatable {
    var enabled = false
    var pending: TapTarget?
}

@MainActor
protocol LiveMapPressHandling: AnyObject {
    func pressBegan(on target: TapTarget, control: LiveMapTargetControl)
    func pressEnded(on target: TapTarget, inside: Bool)
    /// A finger landed on a target while taps cannot work: nothing is sent.
    func pressRefused()
}

/// Something on the map a person can press: a card header, a tile or an
/// empty-line label. It is at least 44 points, answers on touch down, and
/// keeps its pending look until its tap's answer.
class LiveMapTargetControl: UIControl {
    private(set) var tapTarget: TapTarget?
    private weak var presses: (any LiveMapPressHandling)?
    var motion: PanelMotion?
    /// The target takes a tap right now: the status is **Ready** and no tap is pending.
    private(set) var isAvailable = false
    private(set) var isPending = false
    /// A finger is down on this target and it will send a tap if lifted inside.
    private(set) var isPressed = false
    /// Another target's tap is slow to answer: this one fades back.
    var isWaiting = false {
        didSet {
            guard isWaiting != oldValue else { return }
            let alpha = restingAlpha
            if let motion, window != nil {
                motion.fade(duration: PanelTheme.Duration.waitingFade) { self.alpha = alpha }
            } else {
                self.alpha = alpha
            }
        }
    }
    /// While a tile is held, every other target fades back; see `LiveMapMoveLook`.
    var moveDim: CGFloat = 1 {
        didSet { if moveDim != oldValue { alpha = restingAlpha } }
    }
    private var restingAlpha: CGFloat { min(isWaiting && !isPending ? PanelTheme.waitingAlpha : 1, moveDim) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addAction(UIAction { [weak self] _ in self?.touchedDown() }, for: .touchDown)
        addAction(UIAction { [weak self] _ in self?.lifted(inside: true) }, for: .touchUpInside)
        addAction(UIAction { [weak self] _ in self?.lifted(inside: false) }, for: [.touchUpOutside, .touchCancel])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setTarget(_ target: TapTarget?, taps: TapAvailability, presses: (any LiveMapPressHandling)?) {
        if target != tapTarget, isPressed { cancelPress() }
        tapTarget = target
        self.presses = presses
        isPending = target != nil && target == taps.pending
        isAvailable = target != nil && taps.enabled && taps.pending == nil
        // While the status is not Ready a touch still arrives, so the status
        // control can say why nothing happens. While a tap is pending every
        // other target refuses presses at once.
        isEnabled = target != nil && taps.pending == nil
        if !isAvailable, isPressed { cancelPress() }
        if isPending { alpha = 1 }
        updateAppearance()
        updateAccessibility()
    }

    /// Puts the control in a rectangle of its superview. A press scales the
    /// control, and `frame` is undefined under a transform, so this sets the
    /// bounds and centre: a layout pass during a press never resizes it.
    func place(in rect: CGRect) {
        bounds.size = rect.size
        center = CGPoint(x: rect.midX, y: rect.midY)
    }

    /// Ends a press without sending anything.
    func cancelPress() {
        if isTracking { cancelTracking(with: nil) }
        guard isPressed else { return }
        isPressed = false
        animatePress()
    }

    /// VoiceOver activation is one complete press.
    override func accessibilityActivate() -> Bool {
        guard let tapTarget, let presses else { return false }
        guard isAvailable else {
            if isEnabled { presses.pressRefused() }
            return false
        }
        presses.pressBegan(on: tapTarget, control: self)
        presses.pressEnded(on: tapTarget, inside: true)
        return true
    }

    /// The colour at rest; subclasses give theirs.
    var restingColor: UIColor? { nil }
    var pressedColor: UIColor? { PanelTheme.tilePressed }
    var pendingColor: UIColor? { PanelTheme.pendingTile }

    func updateAppearance() {
        backgroundColor = isPending ? pendingColor : (isPressed ? pressedColor : restingColor)
        transform = isPressed && !(motion?.reduceMotion() ?? false)
            ? CGAffineTransform(scaleX: PanelTheme.pressedScale, y: PanelTheme.pressedScale)
            : .identity
    }

    func updateAccessibility() {}

    private func touchedDown() {
        guard let tapTarget else { return }
        guard isAvailable else {
            presses?.pressRefused()
            return
        }
        isPressed = true
        animatePress()
        presses?.pressBegan(on: tapTarget, control: self)
    }

    private func lifted(inside: Bool) {
        guard let tapTarget, isPressed else { return }
        isPressed = false
        animatePress()
        presses?.pressEnded(on: tapTarget, inside: inside)
    }

    private func animatePress() {
        guard let motion, window != nil else {
            updateAppearance()
            return
        }
        let duration = isPressed ? PanelTheme.Duration.pressDown : PanelTheme.Duration.pressUp
        motion.move(duration: duration) { self.updateAppearance() }
    }
}

/// A card's header: the workspace's label and markers. Pressing it switches
/// to the workspace.
final class LiveMapHeadingControl: LiveMapTargetControl {
    let label = UILabel()
    /// The **workspace name** beside the label.
    let nameLabel = UILabel()
    /// The pressed and pending tint: a shape inset inside the header, not
    /// the whole target, so it keeps the card's gaps; see `placeTint`.
    private let tint = UIView()
    private let fullscreen = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
    private let marker = UILabel()
    private let dot = UIView()
    private(set) var card: LiveMapCards.Card?
    private var slim = false
    private var compact = false
    /// A held tile is over this card: “Move here” where “On screen” sits.
    var showsMoveHere = false
    /// Asks the panel to rename this card's workspace; VoiceOver offers it as an action.
    var onRename: ((LiveMapCards.Card) -> Void)? { didSet { updateAccessibility() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        tint.isUserInteractionEnabled = false
        tint.layer.cornerCurve = .continuous
        addSubview(tint)
        nameLabel.textColor = PanelTheme.secondaryText
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isUserInteractionEnabled = false
        addSubview(nameLabel)
        label.textColor = PanelTheme.text
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 1
        fullscreen.tintColor = PanelTheme.secondaryText
        fullscreen.contentMode = .scaleAspectFit
        marker.adjustsFontForContentSizeCategory = true
        dot.backgroundColor = PanelTheme.mint
        dot.layer.cornerRadius = 4
        for view in [label, fullscreen, marker, dot] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: LiveMapHeadingControl, _) in
            control.updateFonts()
        }
    }

    private func updateFonts() {
        label.font = PanelTheme.workspaceLabelFont(traitCollection)
        nameLabel.font = PanelTheme.workspaceNameFont(compact: compact, traitCollection)
        marker.font = PanelTheme.markerFont(traitCollection)
        fullscreen.preferredSymbolConfiguration = .init(font: PanelTheme.markerFont(traitCollection))
        setNeedsLayout()
    }

    func configure(_ card: LiveMapCards.Card, slim: Bool, compact: Bool = false) {
        self.card = card
        self.slim = slim
        if compact != self.compact {
            self.compact = compact
            updateFonts()
        }
        label.text = card.label
        nameLabel.text = card.name
        nameLabel.isHidden = card.name == nil
        fullscreen.isHidden = !card.isFullscreenLayout
        if showsMoveHere {
            marker.text = LiveMapMoveLook.moveHere
            marker.textColor = PanelTheme.mint
            marker.isHidden = slim
            dot.isHidden = !slim
        } else if card.isOnScreen {
            marker.text = LiveMapCards.onScreen
            marker.textColor = PanelTheme.mint
            marker.isHidden = slim
            dot.isHidden = !slim
        } else {
            marker.text = LiveMapCards.viewOnly
            marker.textColor = PanelTheme.tertiaryText
            marker.isHidden = card.acceptsTaps || slim
            dot.isHidden = true
        }
        updateAccessibility()
        setNeedsLayout()
    }

    /// Whether the on-screen marker shows as words or as the dot.
    var showsOnScreenWords: Bool { !marker.isHidden && card?.isOnScreen == true && !showsMoveHere }
    var showsMoveHereWords: Bool { !marker.isHidden && showsMoveHere }
    var showsOnScreenDot: Bool { !dot.isHidden }
    var showsViewOnlyWords: Bool { !marker.isHidden && card?.isOnScreen == false && !showsMoveHere }

    /// Puts the tint in a rectangle of the header's bounds, with its corners.
    /// The header's content centres on it.
    func placeTint(in rect: CGRect, cornerRadius: CGFloat) {
        if tint.frame != rect { setNeedsLayout() }
        tint.frame = rect
        tint.layer.cornerRadius = cornerRadius
    }

    var tintFrame: CGRect { tint.frame }
    var tintCornerRadius: CGFloat { tint.layer.cornerRadius }
    var tintFill: UIColor? { tint.backgroundColor }
    var markerFrame: CGRect { marker.frame }
    var dotFrame: CGRect { dot.frame }

    // The tint carries the colours; the target around it stays clear.
    override var restingColor: UIColor? { nil }
    override var pressedColor: UIColor? { nil }
    override var pendingColor: UIColor? { nil }

    override func updateAppearance() {
        super.updateAppearance()
        tint.backgroundColor = isPending ? PanelTheme.pendingHeader : (isPressed ? PanelTheme.headerPressed : nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 6
        // Everything sits on the tint's middle, at rest too, so the tint
        // frames the label evenly when it shows; the tint sits lower in the
        // header than the header's own middle.
        let midY = tint.bounds.isEmpty ? bounds.midY : tint.frame.midY
        let labelSize = label.sizeThatFits(CGSize(width: bounds.width, height: bounds.height))
        var x = inset
        label.frame = CGRect(x: x, y: midY - labelSize.height / 2, width: min(labelSize.width, bounds.width - 2 * inset), height: labelSize.height)
        x = label.frame.maxX + 6
        if !fullscreen.isHidden {
            let side = marker.font.pointSize + 2
            fullscreen.frame = CGRect(x: x, y: midY - side / 2, width: side, height: side)
            x = fullscreen.frame.maxX + 6
        }
        if !marker.isHidden {
            let size = marker.sizeThatFits(bounds.size)
            let width = min(size.width, max(0, bounds.width - inset + 2 - x))
            marker.frame = CGRect(x: bounds.width - 4 - width, y: midY - size.height / 2, width: width, height: size.height)
        }
        dot.frame = CGRect(x: bounds.width - 8 - 8, y: midY - 4, width: 8, height: 8)
        // The name takes what is left before the marker, cut at the end; the
        // marker keeps its words.
        let end = !marker.isHidden ? marker.frame.minX - 6 : (!dot.isHidden ? dot.frame.minX - 6 : bounds.width - inset)
        let nameHeight = ceil(nameLabel.font.lineHeight)
        let nameX = (fullscreen.isHidden ? label.frame.maxX + 8 : x + 2)
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width), max(0, end - nameX))
        // On the label's baseline, like the reference.
        let baseline = label.frame.minY + label.font.ascender
        nameLabel.frame = CGRect(x: nameX, y: baseline - nameLabel.font.ascender, width: nameWidth, height: nameHeight)
    }

    /// Whether the whole name shows.
    var showsWholeName: Bool {
        nameLabel.isHidden || nameLabel.bounds.width + 0.5 >= ceil(nameLabel.intrinsicContentSize.width)
    }

    /// The header's height for the current text size: at least 44 points.
    static func height(for traits: UITraitCollection) -> CGFloat {
        max(LiveMapLayout.minimumTarget, ceil(PanelTheme.workspaceLabelFont(traits).lineHeight + 16))
    }

    override func updateAccessibility() {
        accessibilityLabel = card?.spokenHeader
        var traits: UIAccessibilityTraits = tapTarget == nil ? [.staticText, .notEnabled] : [.button]
        if tapTarget != nil, !isAvailable { traits.insert(.notEnabled) }
        accessibilityTraits = traits
        accessibilityCustomActions = onRename == nil ? nil : [
            UIAccessibilityCustomAction(name: "Rename") { [weak self] _ in
                guard let self, let card = self.card else { return false }
                self.onRename?(card)
                return true
            },
        ]
    }
}

/// One tile on a card's diagram, at its window's real position. Pressing it
/// selects that window.
final class LiveMapTileView: LiveMapTargetControl {
    private(set) var tile: LiveMapCards.Tile
    private let initial = UILabel()
    private let iconView = UIImageView()
    private let name = UILabel()
    private let placeholderBorder = CAShapeLayer()
    /// Under the name: a 6 point dot and “1 waiting”.
    private let markDot = UIView()
    private let markWords = UILabel()
    /// On a tile too small for a name: an 8 point dot in the top trailing
    /// corner, or for failed a diamond, so its shape says failed too.
    private let cornerDot = UIView()
    private var isOnScreen = false
    private var showsName = false
    private var iconSide: CGFloat = 28
    /// The tile is held: its place keeps only a dashed outline.
    var isLiftedAway = false {
        didSet { if isLiftedAway != oldValue { updateAppearance() } }
    }
    /// Lifts it for a **move**; installed once by its card.
    var moveInteractions: [any UIInteraction] = []
    /// Offers “Move to” to VoiceOver when its card's map can move it.
    var moveAction: (() -> Void)? { didSet { updateAccessibility() } }

    /// Whether the tile shows the app's icon rather than its initial.
    var showsIcon: Bool { !iconView.isHidden && iconView.image != nil }
    var showsNameLabel: Bool { !name.isHidden }
    var nameText: String? { name.isHidden ? nil : name.text }
    var nameLines: Int { name.numberOfLines }
    var nameFont: UIFont { name.font }
    var iconFrame: CGRect { iconView.isHidden ? initial.frame : iconView.frame }
    /// The mark's words under the name, when they show.
    var markText: String? { markWords.isHidden ? nil : markWords.text }
    var showsCornerDot: Bool { !cornerDot.isHidden }
    var cornerDotFrame: CGRect { cornerDot.frame }
    /// The corner mark is failed's diamond rather than a dot.
    var cornerMarkIsDiamond: Bool { cornerDot.transform != .identity }
    var markColor: UIColor? { tile.mark.map { PanelTheme.agentColor($0.state) } }

    init(_ tile: LiveMapCards.Tile, icon: UIImage? = nil) {
        self.tile = tile
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        initial.textAlignment = .center
        initial.adjustsFontForContentSizeCategory = true
        iconView.contentMode = .scaleAspectFit
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingTail
        // Set again on every text-size change, a title's exact size included.
        name.adjustsFontForContentSizeCategory = false
        // Set again on every text-size change; see PanelTheme.exactFont.
        markWords.adjustsFontForContentSizeCategory = false
        markWords.lineBreakMode = .byTruncatingTail
        markDot.layer.cornerRadius = 3
        for view in [initial, iconView, name, markDot, markWords, cornerDot] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        placeholderBorder.fillColor = nil
        placeholderBorder.lineWidth = 1.5
        placeholderBorder.lineDashPattern = [4, 3]
        layer.addSublayer(placeholderBorder)
        updateFonts()
        update(tile, icon: icon, onScreen: false)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: LiveMapTileView, _) in
            view.updateFonts()
            view.updateAppearance()
        }
    }

    private func updateFonts() {
        initial.font = PanelTheme.initialFont(traitCollection)
        name.font = tile.title == nil ? PanelTheme.tileNameFont(traitCollection) : PanelTheme.windowTitleFont(traitCollection)
        markWords.font = PanelTheme.markWordsFont(traitCollection)
        setNeedsLayout()
    }

    /// Shows another tile, or the same one with new focus or a new icon, in this view.
    func update(_ tile: LiveMapCards.Tile, icon: UIImage?, onScreen: Bool) {
        if tile.id != self.tile.id || tile.appName != self.tile.appName { cancelPress() }
        // A state change cross-fades; nothing moves.
        if tile.mark != self.tile.mark, window != nil, let motion { motion.crossFade(self, duration: PanelTheme.Duration.agentState) }
        self.tile = tile
        isOnScreen = onScreen
        initial.text = tile.initial
        let showIcon = tile.initial != nil && icon != nil
        iconView.image = showIcon ? icon : nil
        iconView.isHidden = !showIcon
        initial.isHidden = showIcon || tile.initial == nil
        // A window's title takes the place of its app's name.
        name.font = tile.title == nil ? PanelTheme.tileNameFont(traitCollection) : PanelTheme.windowTitleFont(traitCollection)
        name.text = tile.title ?? tile.appName
        // A window Spaceman cannot identify keeps its place as a dashed outline.
        placeholderBorder.isHidden = !(tile.isWindowUnavailable || isLiftedAway)
        markWords.text = tile.mark?.words
        accessibilityLabel = tile.accessibilityLabel
        updateAppearance()
        setNeedsLayout()
    }

    func applyLayout(frame: CGRect, iconSide: CGFloat, showsName: Bool, cornerRadius: CGFloat) {
        place(in: frame)
        self.iconSide = iconSide
        self.showsName = showsName
        layer.cornerRadius = cornerRadius
        setNeedsLayout()
    }

    override var restingColor: UIColor? {
        if tile.isWindowUnavailable || isLiftedAway { return nil }
        if tile.isFocused { return PanelTheme.focusedTile }
        return isOnScreen ? PanelTheme.onScreenTile : PanelTheme.tile
    }

    override func updateAppearance() {
        super.updateAppearance()
        // A waiting or failed mark rings the tile in its colour, in place of
        // the focus ring; the focused colour and white name still show focus.
        let markRing: UIColor? = switch tile.mark?.state {
        case .waiting?, .failed?: markColor?.withAlphaComponent(0.75)
        default: nil
        }
        let ring: UIColor? = isLiftedAway ? nil : (isPending ? PanelTheme.pendingRing : (markRing ?? (tile.isFocused ? PanelTheme.focusRing : nil)))
        layer.borderWidth = ring == nil ? 0 : 1.5
        layer.borderColor = ring?.resolvedColor(with: traitCollection).cgColor
        let nameColor: UIColor = tile.isFocused ? PanelTheme.text : (isOnScreen || isPending ? PanelTheme.onScreenTileName : PanelTheme.secondaryText)
        name.textColor = nameColor
        initial.textColor = nameColor
        // A held tile leaves a dashed outline of white at 20% and nothing else.
        placeholderBorder.isHidden = !(tile.isWindowUnavailable || isLiftedAway)
        placeholderBorder.strokeColor = (isLiftedAway ? LiveMapMoveLook.liftedPlace : PanelTheme.glyph).resolvedColor(with: traitCollection).cgColor
        for view in [initial, iconView, name, markDot, markWords, cornerDot] as [UIView] { view.alpha = isLiftedAway ? 0 : 1 }
        markDot.backgroundColor = markColor
        cornerDot.backgroundColor = markColor
        markWords.textColor = markColor
    }

    override func updateAccessibility() {
        var traits: UIAccessibilityTraits = tapTarget == nil ? [.image] : [.button]
        if tapTarget != nil, !isAvailable { traits.insert(.notEnabled) }
        accessibilityTraits = traits
        // Every move a drag can make, VoiceOver can make through this.
        accessibilityCustomActions = moveAction.map { action in
            [UIAccessibilityCustomAction(name: LiveMapMoveLook.moveTo) { _ in
                action()
                return true
            }]
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholderBorder.frame = bounds
        placeholderBorder.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: layer.cornerRadius).cgPath
        name.isHidden = !showsName || tile.isWindowUnavailable
        // A title wraps to two lines on a tile at least 96 points tall, with 7 points clear each side.
        let titled = tile.title != nil
        name.numberOfLines = titled && bounds.height >= 96 ? 2 : 1
        let sideInset: CGFloat = titled ? 7 : 5
        let nameWidth = max(0, bounds.width - 2 * sideInset)
        let nameHeight = name.isHidden ? 0 : min(
            ceil(name.sizeThatFits(CGSize(width: nameWidth, height: .greatestFiniteMagnitude)).height),
            ceil(name.font.lineHeight * CGFloat(name.numberOfLines))
        )
        let gap: CGFloat = name.isHidden ? 0 : 5
        // The mark's words sit under the name; a tile with no name gets the corner dot.
        let marked = tile.mark != nil && !tile.isWindowUnavailable
        markWords.isHidden = !marked || name.isHidden
        markDot.isHidden = markWords.isHidden
        cornerDot.isHidden = !marked || !name.isHidden
        let markHeight = markWords.isHidden ? 0 : ceil(markWords.font.lineHeight)
        let markGap: CGFloat = markWords.isHidden ? 0 : 2
        let top = (bounds.height - iconSide - gap - nameHeight - markGap - markHeight) / 2
        let iconRect = CGRect(x: (bounds.width - iconSide) / 2, y: top, width: iconSide, height: iconSide)
        iconView.frame = iconRect
        initial.frame = iconRect
        name.frame = CGRect(x: sideInset, y: iconRect.maxY + gap, width: nameWidth, height: nameHeight)
        if !markWords.isHidden {
            let words = min(ceil(markWords.intrinsicContentSize.width), max(0, bounds.width - 10 - 10))
            let width = 6 + 4 + words
            let x = (bounds.width - width) / 2
            markDot.frame = CGRect(x: x, y: name.frame.maxY + markGap + (markHeight - 6) / 2, width: 6, height: 6)
            markWords.frame = CGRect(x: markDot.frame.maxX + 4, y: name.frame.maxY + markGap, width: words, height: markHeight)
        }
        // Without words, colour alone would tell failed from waiting: both
        // ring the tile. Failed's mark is a 6 point square turned 45 degrees,
        // about 8.5 points across, on the dot's centre.
        let diamond = tile.mark?.state == .failed
        cornerDot.transform = .identity
        cornerDot.bounds = CGRect(x: 0, y: 0, width: diamond ? 6 : 8, height: diamond ? 6 : 8)
        cornerDot.center = CGPoint(x: bounds.width - 7 - 4, y: 7 + 4)
        cornerDot.layer.cornerRadius = diamond ? 1 : 4
        cornerDot.transform = diamond ? CGAffineTransform(rotationAngle: .pi / 4) : .identity
    }
}

/// A label on a display's **empty line**: a capsule button when the
/// workspace takes taps, plain text when it is **view only**.
final class LiveMapEmptyLabelControl: LiveMapTargetControl {
    let label = UILabel()
    private let capsule = UIView()
    private(set) var emptyLabel: LiveMapCards.EmptyLabel
    /// While a tile is held every label is a chip, and the one under the finger is mint.
    var chip: LiveMapMoveLook.Chip = .none {
        didSet {
            guard chip != oldValue else { return }
            update(emptyLabel)
            setNeedsLayout()
        }
    }

    init(_ emptyLabel: LiveMapCards.EmptyLabel) {
        self.emptyLabel = emptyLabel
        super.init(frame: .zero)
        capsule.isUserInteractionEnabled = false
        capsule.layer.cornerCurve = .continuous
        label.isUserInteractionEnabled = false
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        addSubview(capsule)
        addSubview(label)
        update(emptyLabel)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: LiveMapEmptyLabelControl, _) in
            control.label.font = PanelTheme.emptyLabelFont(control.traitCollection)
            control.setNeedsLayout()
        }
    }

    func update(_ emptyLabel: LiveMapCards.EmptyLabel) {
        if emptyLabel.id != self.emptyLabel.id { cancelPress() }
        self.emptyLabel = emptyLabel
        label.font = PanelTheme.emptyLabelFont(traitCollection)
        label.text = emptyLabel.label
        label.textColor = chip == .over ? PanelTheme.mint : (emptyLabel.acceptsTaps || chip == .shown ? PanelTheme.text : PanelTheme.tertiaryText)
        capsule.isHidden = !emptyLabel.acceptsTaps && chip == .none
        updateAppearance()
        updateAccessibility()
    }

    /// The capsule's size for a label, and the target around it.
    static func sizes(for text: String, traits: UITraitCollection) -> (capsule: CGSize, target: CGSize) {
        let font = PanelTheme.emptyLabelFont(traits)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let capsule = CGSize(width: max(32, ceil(textSize.width) + 20), height: max(30, ceil(font.lineHeight) + 12))
        return (capsule, CGSize(width: max(LiveMapLayout.minimumTarget, capsule.width + 6), height: max(LiveMapLayout.minimumTarget, capsule.height + 6)))
    }

    var capsuleFrame: CGRect { capsule.frame }
    /// The ring the chip under a held tile wears.
    var chipRingWidth: CGFloat { capsule.layer.borderWidth }

    // The capsule carries the colours; the target around it stays clear.
    override var restingColor: UIColor? { nil }
    override var pressedColor: UIColor? { nil }
    override var pendingColor: UIColor? { nil }

    override func updateAppearance() {
        super.updateAppearance()
        capsule.backgroundColor = switch chip {
        case .over: LiveMapMoveLook.chipOver
        case .shown: LiveMapMoveLook.chipShown
        case .none: isPending ? PanelTheme.pendingHeader : (isPressed ? PanelTheme.tilePressed : PanelTheme.tile)
        }
        capsule.layer.borderWidth = chip == .over ? LiveMapMoveLook.chipRing : 0
        capsule.layer.borderColor = PanelTheme.mint.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = Self.sizes(for: emptyLabel.label, traits: traitCollection).capsule
        capsule.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        capsule.layer.cornerRadius = chip == .none ? size.height / 2 : LiveMapMoveLook.chipRadius
        label.frame = capsule.frame
    }

    override func updateAccessibility() {
        accessibilityLabel = emptyLabel.acceptsTaps ? emptyLabel.title : "\(emptyLabel.title), \(LiveMapCards.viewOnly)"
        var traits: UIAccessibilityTraits = emptyLabel.acceptsTaps ? [.button] : [.staticText, .notEnabled]
        if tapTarget != nil, !isAvailable { traits.insert(.notEnabled) }
        accessibilityTraits = traits
    }
}
