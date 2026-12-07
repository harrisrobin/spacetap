import SpaceTapCore
import UIKit

/// The live map below the panel's status: a group per display, a row per
/// workspace, and a horizontally scrolling strip of tiles in each row.
final class LiveMapView: UIView {
    let collectionView: UICollectionView
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    private var rowsByID: [String: LiveMapRows.Row] = [:]
    private var sectionTitles: [String: String] = [:]
    private(set) var rows: LiveMapRows?
    /// Supplies an app's icon by key once the iPad holds it.
    var icon: (String) -> UIImage? = { _ in nil }
    /// Receives each completed press on an enabled target.
    var onTap: (TapTarget) -> Void = { _ in }
    /// Whether targets take presses, and which one waits for its answer.
    private(set) var taps = TapAvailability()
    /// The target under a finger, until the press ends or a map update cancels it.
    private(set) var pressedTarget: TapTarget?
    /// The tile under the finger as it looked when the press began.
    private var pressedTile: LiveMapRows.Tile?

    /// A dimmed map stays in view for context while its accuracy is in doubt.
    /// VoiceOver hears the same doubt on every row.
    var isDimmed = false {
        didSet {
            guard isDimmed != oldValue else { return }
            collectionView.alpha = isDimmed ? 0.35 : 1
            // Every row, including rows prepared off screen, reads the new state.
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    override init(frame: CGRect) {
        var configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        configuration.headerMode = .supplementary
        collectionView = TargetCollectionView(
            frame: .zero,
            collectionViewLayout: UICollectionViewCompositionalLayout.list(using: configuration)
        )
        super.init(frame: frame)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.allowsSelection = false
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let rowRegistration = UICollectionView.CellRegistration<LiveMapRowCell, String> { [weak self] cell, _, id in
            guard let self, let row = rowsByID[id] else { return }
            cell.configure(row, icon: icon, taps: taps, presses: self)
            cell.isDimmed = isDimmed
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: rowRegistration, for: indexPath, item: id)
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self, let id = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            var content = UIListContentConfiguration.header()
            content.text = sectionTitles[id]
            header.contentConfiguration = content
            header.accessibilityTraits.insert(.header)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Applies new rows. Rows whose content is unchanged are left alone, so
    /// they do not flicker while another row updates.
    func show(_ rows: LiveMapRows?) {
        guard rows != self.rows else { return }
        let previous = rowsByID
        self.rows = rows
        rowsByID = [:]
        sectionTitles = [:]
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        for section in rows?.sections ?? [] {
            sectionTitles[section.id] = section.title
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.rows.map(\.id), toSection: section.id)
            for row in section.rows { rowsByID[row.id] = row }
        }
        let changed = rowsByID.compactMap { id, row in
            previous[id].flatMap { $0 == row ? nil : id }
        }
        // A press survives an update elsewhere, but never lands on a replacement.
        if let pressedTarget, !(rows?.offers(pressedTarget, as: pressedTile) ?? false) {
            cancelPress()
        }
        snapshot.reconfigureItems(changed)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// Enables or disables every target and marks the pending one.
    func showTaps(_ taps: TapAvailability) {
        guard taps != self.taps else { return }
        self.taps = taps
        if !taps.enabled || taps.pending != nil { cancelPress() }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func cancelPress() {
        guard let pressed = pressedTarget else { return }
        pressedTarget = nil
        for case let cell as LiveMapRowCell in collectionView.subviews {
            for control in cell.targetControls where control.tapTarget == pressed && control.isTracking {
                control.cancelTracking(with: nil)
            }
        }
    }

    /// Redraws only the rows with a tile whose icon just arrived.
    func iconsArrived(_ keys: Set<String>) {
        let affected = rowsByID.values.filter { row in row.tiles.contains { $0.iconKey.map(keys.contains) == true } }
        guard !affected.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(affected.map(\.id))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func cell(forRow id: String) -> LiveMapRowCell? {
        dataSource.indexPath(for: id).flatMap { collectionView.cellForItem(at: $0) as? LiveMapRowCell }
    }

    /// The cell of a workspace's row, on a named display or the first that lists it.
    func cell(forWorkspace label: String, onDisplay display: String? = nil) -> LiveMapRowCell? {
        let row = rows?.rows.first { $0.label == label && (display == nil || $0.displayID == display) }
        return row.flatMap { cell(forRow: $0.id) }
    }
}

extension LiveMapView: LiveMapPressHandling {
    func pressBegan(on target: TapTarget) {
        pressedTarget = target
        pressedTile = rows?.rows.lazy.flatMap(\.tiles).first { $0.target == target }
    }

    func pressEnded(on target: TapTarget, inside: Bool) {
        let pressed = pressedTarget
        pressedTarget = nil
        guard inside, pressed == target, taps.enabled, taps.pending == nil else { return }
        onTap(target)
    }
}

/// Scrolls even when a finger lands on a target: a drag cancels the press,
/// as UIKit does for plain views but not, by default, for controls.
final class TargetScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

final class TargetCollectionView: UICollectionView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

@MainActor
protocol LiveMapPressHandling: AnyObject {
    func pressBegan(on target: TapTarget)
    func pressEnded(on target: TapTarget, inside: Bool)
}

extension LiveMapRows {
    /// Whether these rows still offer the target: the same row heading, or a
    /// tile in the same place showing the same app.
    func offers(_ target: TapTarget, as tile: Tile?) -> Bool {
        if case .tile = target {
            guard let tile else { return false }
            return rows.lazy.flatMap(\.tiles).contains { $0.target == target && $0.appName == tile.appName }
        }
        return rows.contains { $0.target == target }
    }
}

/// Something on the map a person can press: a row heading or a tile. It is at
/// least 44 points, highlights while pressed and while its tap is pending.
class LiveMapTargetControl: UIControl {
    private(set) var tapTarget: TapTarget?
    private weak var presses: (any LiveMapPressHandling)?
    var isPending = false { didSet { updateAppearance() } }
    override var isHighlighted: Bool { didSet { updateAppearance() } }
    override var isEnabled: Bool { didSet { updateAppearance() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        addAction(UIAction { [weak self] _ in self?.began() }, for: .touchDown)
        addAction(UIAction { [weak self] _ in self?.ended(inside: true) }, for: .touchUpInside)
        addAction(UIAction { [weak self] _ in self?.ended(inside: false) }, for: [.touchUpOutside, .touchCancel])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setTarget(_ target: TapTarget?, taps: TapAvailability, presses: (any LiveMapPressHandling)?) {
        tapTarget = target
        self.presses = presses
        isPending = target != nil && target == taps.pending
        isEnabled = target != nil && taps.enabled && taps.pending == nil
        updateAccessibility()
    }

    /// VoiceOver activation is one complete press.
    override func accessibilityActivate() -> Bool {
        guard isEnabled, let tapTarget, let presses else { return false }
        presses.pressBegan(on: tapTarget)
        presses.pressEnded(on: tapTarget, inside: true)
        return true
    }

    func updateAccessibility() {}

    var restingBackground: UIColor? { nil }

    func updateAppearance() {
        backgroundColor = isPending || (isHighlighted && isEnabled)
            ? tintColor.withAlphaComponent(0.25)
            : restingBackground
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateAppearance()
    }

    private func began() {
        guard let tapTarget else { return }
        presses?.pressBegan(on: tapTarget)
    }

    private func ended(inside: Bool) {
        guard let tapTarget else { return }
        presses?.pressEnded(on: tapTarget, inside: inside)
    }
}

/// A row's heading: switches to its workspace when pressed.
final class LiveMapHeadingControl: LiveMapTargetControl {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = true
    }

    override func updateAccessibility() {
        accessibilityLabel = label.text
        var traits: UIAccessibilityTraits = [.header]
        if tapTarget != nil { traits.insert(.button) }
        if !isEnabled { traits.insert(.notEnabled) }
        accessibilityTraits = traits
    }

    override var isEnabled: Bool { didSet { updateAccessibility() } }
}

final class LiveMapRowCell: UICollectionViewListCell {
    let headingControl = LiveMapHeadingControl()
    private var heading: UILabel { headingControl.label }
    private let detail = UILabel()
    private let strip = TargetScrollView()
    private let tiles = UIStackView()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.adjustsFontForContentSizeCategory = true
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0

        tiles.axis = .horizontal
        tiles.spacing = 8
        tiles.alignment = .center
        tiles.translatesAutoresizingMaskIntoConstraints = false
        strip.showsHorizontalScrollIndicator = false
        strip.alwaysBounceHorizontal = false
        strip.addSubview(tiles)

        stack.axis = .vertical
        stack.spacing = 8
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(headingControl)
        stack.addArrangedSubview(detail)
        stack.addArrangedSubview(strip)
        contentView.addSubview(stack)

        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: margins.topAnchor),
            stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            tiles.leadingAnchor.constraint(equalTo: strip.contentLayoutGuide.leadingAnchor),
            tiles.trailingAnchor.constraint(equalTo: strip.contentLayoutGuide.trailingAnchor),
            tiles.topAnchor.constraint(equalTo: strip.contentLayoutGuide.topAnchor),
            tiles.bottomAnchor.constraint(equalTo: strip.contentLayoutGuide.bottomAnchor),
            // The strip is as tall as its tiles and scrolls sideways when they
            // outgrow a narrow window.
            strip.frameLayoutGuide.heightAnchor.constraint(equalTo: tiles.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var isDimmed = false {
        didSet {
            let note = isDimmed ? "Out of date" : nil
            headingControl.accessibilityValue = note
            tileViews.forEach { $0.accessibilityValue = note }
        }
    }

    var headingText: String? { heading.text }
    var headingAccessibilityValue: String? { headingControl.accessibilityValue }
    /// The heading and every tile that can take a press.
    var targetControls: [LiveMapTargetControl] { [headingControl] + tileViews }
    var detailText: String? { detail.isHidden ? nil : detail.text }
    /// Whether the tiles are wider than the row and scroll sideways.
    var tilesScroll: Bool { strip.contentSize.width > strip.bounds.width + 0.5 }
    /// The row's sideways strip of tiles.
    var tileStrip: UIScrollView { strip }
    var tileViews: [LiveMapTileView] { tiles.arrangedSubviews.compactMap { $0 as? LiveMapTileView } }

    /// Updates the row in place. Tile views are kept and updated, so a focus
    /// change moves the outline without replacing any tile.
    func configure(
        _ row: LiveMapRows.Row,
        icon: (String) -> UIImage? = { _ in nil },
        taps: TapAvailability = .init(),
        presses: (any LiveMapPressHandling)? = nil
    ) {
        heading.text = row.heading
        headingControl.setTarget(row.target, taps: taps, presses: presses)
        let existing = tileViews
        for (index, tile) in row.tiles.enumerated() {
            let image = tile.iconKey.flatMap(icon)
            let view: LiveMapTileView
            if index < existing.count {
                view = existing[index]
                // A different tile in this place never inherits a press.
                if view.tile.target != tile.target || view.tile.appName != tile.appName, view.isTracking {
                    view.cancelTracking(with: nil)
                }
                view.update(tile, icon: image)
            } else {
                view = LiveMapTileView(tile, icon: image)
                tiles.addArrangedSubview(view)
            }
            view.setTarget(tile.target, taps: taps, presses: presses)
        }
        for extra in existing.dropFirst(row.tiles.count) {
            if extra.isTracking { extra.cancelTracking(with: nil) }
            extra.removeFromSuperview()
        }
        tileViews.forEach { $0.accessibilityValue = isDimmed ? "Out of date" : nil }
        strip.isHidden = row.tiles.isEmpty
        detail.text = row.detail
        detail.isHidden = row.detail == nil
    }
}

final class LiveMapTileView: LiveMapTargetControl {
    private(set) var tile: LiveMapRows.Tile
    private let initial = UILabel()
    private let iconView = UIImageView()
    private let placeholderBorder = CAShapeLayer()
    private var side: NSLayoutConstraint!

    /// Whether the tile shows the app's icon rather than its initial.
    var showsIcon: Bool { !iconView.isHidden && iconView.image != nil }

    init(_ tile: LiveMapRows.Tile, icon: UIImage? = nil) {
        self.tile = tile
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        initial.font = .preferredFont(forTextStyle: .title3)
        initial.adjustsFontForContentSizeCategory = true
        initial.textAlignment = .center
        initial.translatesAutoresizingMaskIntoConstraints = false
        addSubview(initial)
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        placeholderBorder.fillColor = nil
        placeholderBorder.lineWidth = 1.5
        placeholderBorder.lineDashPattern = [4, 3]
        layer.addSublayer(placeholderBorder)

        side = widthAnchor.constraint(equalToConstant: Self.side(for: traitCollection))
        NSLayoutConstraint.activate([
            side,
            heightAnchor.constraint(equalTo: widthAnchor),
            initial.centerXAnchor.constraint(equalTo: centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: trailingAnchor),
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        initial.isUserInteractionEnabled = false
        iconView.isUserInteractionEnabled = false
        isAccessibilityElement = true
        update(tile, icon: icon)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: LiveMapTileView, _) in
            view.side.constant = Self.side(for: view.traitCollection)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LiveMapTileView, _) in
            view.updateColors()
        }
    }

    /// Shows another tile, or the same one with new focus or a new icon, in this view.
    func update(_ tile: LiveMapRows.Tile, icon: UIImage?) {
        self.tile = tile
        initial.text = tile.initial
        let showIcon = tile.initial != nil && icon != nil
        iconView.image = showIcon ? icon : nil
        iconView.isHidden = !showIcon
        initial.isHidden = showIcon
        self.showsIconImage = showIcon
        // A window Spaceman cannot identify keeps its place as a neutral outline.
        placeholderBorder.isHidden = tile.initial != nil
        layer.borderWidth = tile.isFocused ? 3 : 0
        accessibilityLabel = tile.accessibilityLabel
        updateAppearance()
        updateColors()
    }

    private var showsIconImage = false

    override var restingBackground: UIColor? {
        tile.initial != nil && !showsIconImage ? .secondarySystemFill : nil
    }

    override func updateAccessibility() {
        var traits: UIAccessibilityTraits = tapTarget == nil ? [.image] : [.button]
        if tapTarget != nil, !isEnabled { traits.insert(.notEnabled) }
        accessibilityTraits = traits
    }

    override var isEnabled: Bool { didSet { updateAccessibility() } }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholderBorder.frame = bounds
        placeholderBorder.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
            cornerRadius: layer.cornerRadius
        ).cgPath
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }

    private func updateColors() {
        guard placeholderBorder.superlayer != nil else { return }
        placeholderBorder.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection).cgColor
        layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }

    private static func side(for traits: UITraitCollection) -> CGFloat {
        // Never under 44 points, so every tile is a comfortable target.
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 44, compatibleWith: traits)
    }
}
