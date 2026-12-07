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
        collectionView = UICollectionView(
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
            cell.configure(row, icon: icon)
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
        snapshot.reconfigureItems(changed)
        dataSource.apply(snapshot, animatingDifferences: false)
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

final class LiveMapRowCell: UICollectionViewListCell {
    private let heading = UILabel()
    private let detail = UILabel()
    private let strip = UIScrollView()
    private let tiles = UIStackView()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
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
        stack.addArrangedSubview(heading)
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
            heading.accessibilityValue = note
            tileViews.forEach { $0.accessibilityValue = note }
        }
    }

    var headingText: String? { heading.text }
    var headingAccessibilityValue: String? { heading.accessibilityValue }
    var detailText: String? { detail.isHidden ? nil : detail.text }
    /// Whether the tiles are wider than the row and scroll sideways.
    var tilesScroll: Bool { strip.contentSize.width > strip.bounds.width + 0.5 }
    var tileViews: [LiveMapTileView] { tiles.arrangedSubviews.compactMap { $0 as? LiveMapTileView } }

    /// Updates the row in place. Tile views are kept and updated, so a focus
    /// change moves the outline without replacing any tile.
    func configure(_ row: LiveMapRows.Row, icon: (String) -> UIImage? = { _ in nil }) {
        heading.text = row.heading
        let existing = tileViews
        for (index, tile) in row.tiles.enumerated() {
            let image = tile.iconKey.flatMap(icon)
            if index < existing.count {
                existing[index].update(tile, icon: image)
            } else {
                tiles.addArrangedSubview(LiveMapTileView(tile, icon: image))
            }
        }
        for extra in existing.dropFirst(row.tiles.count) { extra.removeFromSuperview() }
        tileViews.forEach { $0.accessibilityValue = isDimmed ? "Out of date" : nil }
        strip.isHidden = row.tiles.isEmpty
        detail.text = row.detail
        detail.isHidden = row.detail == nil
    }
}

final class LiveMapTileView: UIView {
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
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous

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

        isAccessibilityElement = true
        accessibilityTraits = .image
        update(tile, icon: icon)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: LiveMapTileView, _) in
            view.side.constant = Self.side(for: view.traitCollection)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: LiveMapTileView, _) in
            view.updateColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows another tile, or the same one with new focus or a new icon, in this view.
    func update(_ tile: LiveMapRows.Tile, icon: UIImage?) {
        self.tile = tile
        initial.text = tile.initial
        let showIcon = tile.initial != nil && icon != nil
        iconView.image = showIcon ? icon : nil
        iconView.isHidden = !showIcon
        initial.isHidden = showIcon
        // A window Spaceman cannot identify keeps its place as a neutral outline.
        placeholderBorder.isHidden = tile.initial != nil
        backgroundColor = tile.initial != nil && !showIcon ? .secondarySystemFill : nil
        layer.borderWidth = tile.isFocused ? 3 : 0
        accessibilityLabel = tile.accessibilityLabel
        updateColors()
    }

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
        placeholderBorder.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection).cgColor
        layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }

    private static func side(for traits: UITraitCollection) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 40, compatibleWith: traits)
    }
}
