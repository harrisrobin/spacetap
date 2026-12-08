import SpaceTapCore
import UIKit

/// One **agent**'s row: its dot, “group · name”, its message and its age.
/// A row whose agent can be reached is a target like a tile, and a press on it is a **jump**.
final class AgentRowControl: LiveMapTargetControl {
    private(set) var row: AgentConsole.Row
    private let dot = UIView()
    private let halo = UIView()
    private let groupLabel = UILabel()
    private let separator = UILabel()
    private let nameLabel = UILabel()
    private let messageLabel = UILabel()
    private let ageLabel = UILabel()
    /// In the sheet at accessibility text sizes the message takes a line of its own.
    var twoLines = false { didSet { if twoLines != oldValue { setNeedsLayout() } } }
    /// With a detail pane, or in the sheet with one, a tap selects the row rather than jumping.
    var onSelect: (() -> Void)? {
        didSet { updateAccessibility() }
    }
    /// The row the detail shows sits on the tile colour.
    var isSelectedRow = false {
        didSet {
            guard isSelectedRow != oldValue else { return }
            updateAppearance()
            updateAccessibility()
        }
    }

    init(_ row: AgentConsole.Row) {
        self.row = row
        super.init(frame: .zero)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        halo.layer.cornerRadius = 8
        dot.layer.cornerRadius = 4
        separator.text = "·"
        for label in [groupLabel, separator, nameLabel, messageLabel, ageLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
        }
        // The message's half-point size is set again on every text-size change.
        messageLabel.adjustsFontForContentSizeCategory = false
        groupLabel.textColor = PanelTheme.text
        separator.textColor = PanelTheme.tertiaryText
        nameLabel.textColor = PanelTheme.tertiaryText
        ageLabel.textColor = PanelTheme.tertiaryText
        ageLabel.textAlignment = .right
        for view in [halo, dot, groupLabel, separator, nameLabel, messageLabel, ageLabel] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        updateFonts()
        update(row)
        addAction(UIAction { [weak self] _ in self?.onSelect?() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: AgentRowControl, _) in
            control.updateFonts()
        }
    }

    /// Makes the row select instead of jump: it takes touches whatever the status.
    func setSelecting(_ select: (() -> Void)?) {
        onSelect = select
        if select != nil { isEnabled = true }
    }

    override func accessibilityActivate() -> Bool {
        if let onSelect {
            onSelect()
            return true
        }
        return super.accessibilityActivate()
    }

    private func updateFonts() {
        groupLabel.font = Self.groupFont(traitCollection)
        separator.font = Self.nameFont(traitCollection)
        nameLabel.font = Self.nameFont(traitCollection)
        messageLabel.font = Self.messageFont(traitCollection)
        ageLabel.font = Self.ageFont(traitCollection)
        setNeedsLayout()
    }

    static func groupFont(_ traits: UITraitCollection) -> UIFont { PanelTheme.font(14, .semibold, style: .subheadline, traits: traits) }
    static func nameFont(_ traits: UITraitCollection) -> UIFont { PanelTheme.font(14, .medium, style: .subheadline, traits: traits) }
    static func messageFont(_ traits: UITraitCollection) -> UIFont { PanelTheme.exactFont(12.5, .regular, style: .footnote, traits: traits) }
    static func ageFont(_ traits: UITraitCollection) -> UIFont {
        let font = PanelTheme.font(12, .regular, style: .caption1, traits: traits)
        let tabular = font.fontDescriptor.addingAttributes([.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]])
        return UIFont(descriptor: tabular, size: font.pointSize)
    }

    /// A row's height: 46 points, or taller when its text grows.
    static func height(for traits: UITraitCollection, twoLines: Bool) -> CGFloat {
        let first = ceil(groupFont(traits).lineHeight)
        guard twoLines else { return max(AgentConsoleMetrics.rowHeight, first + 20) }
        return max(AgentConsoleMetrics.rowHeight, 10 + first + 4 + ceil(messageFont(traits).lineHeight) + 10)
    }

    /// Shows the row's current content. A change of state cross-fades.
    func update(_ row: AgentConsole.Row) {
        if row.state != self.row.state, window != nil, let motion { motion.crossFade(self, duration: PanelTheme.Duration.agentState) }
        self.row = row
        groupLabel.text = row.group
        nameLabel.text = row.name
        // The state in words as well as colour.
        messageLabel.text = AgentConsole.line(for: row)
        ageLabel.text = row.age
        let color = PanelTheme.agentColor(row.state)
        dot.backgroundColor = color
        let urgent = row.state == .waiting || row.state == .failed
        halo.backgroundColor = urgent ? color.withAlphaComponent(0.16) : .clear
        messageLabel.textColor = urgent ? color : PanelTheme.secondaryText
        accessibilityLabel = row.spoken
        setNeedsLayout()
    }

    var messageText: String? { messageLabel.text }
    var messageColor: UIColor? { messageLabel.textColor }
    var dotColor: UIColor? { dot.backgroundColor }
    var ageText: String? { ageLabel.text }

    override var restingColor: UIColor? { isSelectedRow ? PanelTheme.tile : nil }
    override var pressedColor: UIColor? { PanelTheme.tilePressed }
    override var pendingColor: UIColor? { PanelTheme.pendingTile }

    override func updateAccessibility() {
        if onSelect != nil {
            accessibilityTraits = isSelectedRow ? [.button, .selected] : [.button]
            return
        }
        var traits: UIAccessibilityTraits = tapTarget == nil ? [.staticText] : [.button]
        if tapTarget != nil, !isAvailable { traits.insert(.notEnabled) }
        accessibilityTraits = traits
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 10
        let firstLine = ceil(groupLabel.font.lineHeight)
        let top = twoLines ? inset : (bounds.height - firstLine) / 2
        let mid = top + firstLine / 2
        dot.frame = CGRect(x: inset, y: mid - 4, width: 8, height: 8)
        halo.frame = dot.frame.insetBy(dx: -4, dy: -4)
        let ageWidth = ceil(ageLabel.intrinsicContentSize.width)
        ageLabel.frame = CGRect(x: bounds.width - inset - ageWidth, y: top, width: ageWidth, height: firstLine)
        var x = dot.frame.maxX + 10
        let end = ageLabel.frame.minX - 12
        // Group and name keep their words first; the message gets what is left.
        let groupWidth = min(ceil(groupLabel.intrinsicContentSize.width), max(0, (end - x) * 0.45))
        groupLabel.frame = CGRect(x: x, y: top, width: groupWidth, height: firstLine)
        x = groupLabel.frame.maxX + 5
        let separatorWidth = ceil(separator.intrinsicContentSize.width)
        separator.frame = CGRect(x: x, y: top, width: separatorWidth, height: firstLine)
        x = separator.frame.maxX + 5
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width), max(0, (end - x) * (twoLines ? 1 : 0.5)))
        nameLabel.frame = CGRect(x: x, y: top, width: nameWidth, height: firstLine)
        if twoLines {
            let messageX = dot.frame.maxX + 10
            messageLabel.frame = CGRect(
                x: messageX, y: groupLabel.frame.maxY + 4,
                width: max(0, bounds.width - inset - messageX), height: ceil(messageLabel.font.lineHeight)
            )
        } else {
            x = nameLabel.frame.maxX + 10
            let messageHeight = ceil(messageLabel.font.lineHeight)
            messageLabel.frame = CGRect(x: x, y: mid - messageHeight / 2, width: max(0, end - x), height: messageHeight)
        }
    }
}

/// The console folded into one bar: the most urgent state's count, the
/// number of agents and a chevron. It opens a sheet with every row.
final class AgentBarControl: UIControl {
    private let dot = UIView()
    private let halo = UIView()
    private let leadLabel = UILabel()
    private let totalLabel = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.up"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = PanelTheme.card
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        halo.layer.cornerRadius = 9
        dot.layer.cornerRadius = 5
        chevron.tintColor = PanelTheme.secondaryText
        chevron.contentMode = .scaleAspectFit
        for label in [leadLabel, totalLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
        }
        totalLabel.textColor = PanelTheme.secondaryText
        for view in [halo, dot, leadLabel, totalLabel, chevron] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = AgentConsole.title
        accessibilityHint = "Shows every agent"
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (bar: AgentBarControl, _) in
            bar.updateFonts()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func updateFonts() {
        leadLabel.font = PanelTheme.font(16, .semibold, style: .callout, traits: traitCollection)
        totalLabel.font = PanelTheme.font(16, .regular, style: .callout, traits: traitCollection)
        chevron.preferredSymbolConfiguration = .init(font: PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection))
        layer.borderColor = PanelTheme.hairline.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    var leadText: String? { leadLabel.isHidden ? nil : leadLabel.text }
    var leadColor: UIColor? { leadLabel.textColor }
    var totalText: String? { totalLabel.text }

    /// The bar's height: 52 points, or taller when its text grows.
    static func height(for traits: UITraitCollection) -> CGFloat {
        max(AgentConsoleMetrics.barHeight, ceil(PanelTheme.font(16, .semibold, style: .callout, traits: traits).lineHeight) + 24)
    }

    func show(_ console: AgentConsole) {
        let lead = console.barLead
        leadLabel.text = lead?.text
        leadLabel.isHidden = lead == nil
        dot.isHidden = lead == nil
        halo.isHidden = lead == nil
        let color = PanelTheme.agentColor(lead?.state)
        leadLabel.textColor = color
        dot.backgroundColor = color
        halo.backgroundColor = color.withAlphaComponent(0.16)
        totalLabel.text = console.agentCount
        accessibilityValue = ([lead?.text, console.agentCount].compactMap { $0 }).joined(separator: ", ")
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? PanelTheme.tilePressed : PanelTheme.card }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 16
        let chevronSide: CGFloat = 20
        chevron.frame = CGRect(x: bounds.width - inset - chevronSide, y: (bounds.height - chevronSide) / 2, width: chevronSide, height: chevronSide)
        var x = inset
        if !dot.isHidden {
            dot.frame = CGRect(x: x, y: (bounds.height - 10) / 2, width: 10, height: 10)
            halo.frame = dot.frame.insetBy(dx: -4, dy: -4)
            x = dot.frame.maxX + 10
        }
        let end = chevron.frame.minX - 12
        let height = ceil(leadLabel.font.lineHeight)
        if !leadLabel.isHidden {
            let width = min(ceil(leadLabel.intrinsicContentSize.width), max(0, end - x))
            leadLabel.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
            x = leadLabel.frame.maxX + 10
        }
        totalLabel.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: max(0, end - x), height: height)
    }
}

/// The agent console under the map. At 900 points and wider a card with two
/// columns of rows; narrower, and at accessibility text sizes, one bar that
/// opens a system sheet. Absent with no agents.
final class AgentConsoleView: UIView {
    /// Receives a completed press on a row whose agent can be reached.
    var onTap: (TapTarget) -> Void = { _ in }
    var onRefusedPress: () -> Void = {}
    /// Presents the sheet; set by the panel.
    var presentSheet: (UIViewController) -> Void = { _ in }
    /// Asks the panel to lay the console out again: its height changed.
    var heightDidChange: () -> Void = {}
    /// The panel's clock, for the rows' ages.
    var now: () -> Duration = { .zero }
    /// Waits while a leaving row fades out. Tests control the clock.
    var sleepFor: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    weak var motion: PanelMotion?
    /// Asks for one agent's last lines, or for none.
    var followLines: (String?) -> Void = { _ in }
    /// Receives the owner's answer to an ask.
    var onAnswer: (String, AskAnswer) -> Void = { _, _ in }
    /// The ask whose answer is on its way to the Mac.
    private(set) var answering: String?

    /// What the owner turned on in the Mac companion.
    private(set) var features: ConsoleFeatures = .off
    private(set) var linesState: AgentLinesState = .none
    /// The row the owner picked; until then the selection follows the most urgent agent.
    private(set) var pickedID: String?
    /// The row opened in place in the sheet.
    private(set) var openedInSheet: String?
    private var followed: String?
    let detail = AgentDetailView()

    private(set) var state: AgentConsoleState = .absent
    private(set) var console: AgentConsole?
    private(set) var isCard = true
    private(set) var taps = TapAvailability()
    private(set) var pressedTarget: TapTarget?

    let card = UIView()
    let titleLabel = UILabel()
    let summaryLabel = UILabel()
    let scrollView = UIScrollView()
    let bar = AgentBarControl()
    private var rowsByID: [String: AgentRowControl] = [:]
    private(set) weak var sheet: AgentSheetViewController?
    private var ageTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = PanelTheme.card
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        titleLabel.text = AgentConsole.title
        titleLabel.textColor = PanelTheme.secondaryText
        titleLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textAlignment = .right
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        scrollView.delaysContentTouches = false
        for view in [titleLabel, summaryLabel] as [UIView] { view.isAccessibilityElement = false }
        card.addSubview(titleLabel)
        card.addSubview(summaryLabel)
        card.addSubview(scrollView)
        addSubview(card)
        addSubview(detail)
        addSubview(bar)
        bar.addAction(UIAction { [weak self] _ in self?.openSheet() }, for: .touchUpInside)
        card.isAccessibilityElement = false
        card.accessibilityContainerType = .semanticGroup
        isHidden = true
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: AgentConsoleView, _) in
            view.updateFonts()
            view.heightDidChange()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func updateFonts() {
        titleLabel.font = PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection)
        card.layer.borderColor = PanelTheme.hairline.resolvedColor(with: traitCollection).cgColor
        renderSummary()
        setNeedsLayout()
    }

    // MARK: State

    /// Shows the console's state. Rows keep the Mac's order; a new row fades in.
    func show(_ state: AgentConsoleState) {
        guard state != self.state else { return }
        let wasStale = console?.isStale ?? false
        self.state = state
        render()
        let stale = console?.isStale ?? false
        if stale != wasStale {
            let alpha: CGFloat = stale ? PanelTheme.waitingAlpha : 1
            if window != nil, let motion { motion.fade(duration: PanelTheme.Duration.dim) { self.alpha = alpha } } else { self.alpha = alpha }
        }
        heightDidChange()
    }

    /// Whether rows take presses, and which one waits for its answer.
    func showTaps(_ taps: TapAvailability) {
        guard taps != self.taps else { return }
        self.taps = taps
        if !taps.enabled || taps.pending != nil, pressedTarget != nil, pressedTarget != taps.pending { pressedTarget = nil }
        updateTargets()
        sheet?.updateTargets()
    }

    /// The card or the bar, for the panel's width and text size.
    func setCard(_ card: Bool) {
        guard card != isCard else { return }
        isCard = card
        // A sheet belongs to the bar; widening the panel closes it.
        if card { sheet?.dismiss(animated: false) }
        setNeedsLayout()
    }

    /// The height the console takes at the bottom of the panel, zero when absent.
    var preferredHeight: CGFloat {
        guard let console else { return 0 }
        if isTwoPane { return AgentConsoleMetrics.detailHeight }
        return isCard
            ? AgentConsoleMetrics.cardHeight(rows: console.visibleRowsPerColumn)
            : AgentBarControl.height(for: traitCollection)
    }

    /// The wide console with either setting on: the list and the selected agent's detail.
    var isTwoPane: Bool { isCard && features.showsDetail && console != nil }

    /// Rows select rather than jump: in two panes, and in a sheet with a detail to open.
    var rowsSelect: Bool { features.showsDetail && (isTwoPane || sheet != nil) }

    /// The agent the detail pane shows.
    var selectedID: String? {
        guard let console else { return nil }
        if let pickedID, console.rows.contains(where: { $0.id == pickedID }) { return pickedID }
        return console.mostUrgentRowID
    }

    // MARK: Last lines and selection

    /// The owner turned last lines or answers on or off in the Mac companion.
    func showFeatures(_ features: ConsoleFeatures) {
        guard features != self.features else { return }
        self.features = features
        if !features.lastLines { linesState = .none }
        updateTargets()
        sheet?.updateTargets()
        updateSelection()
        heightDidChange()
        setNeedsLayout()
    }

    /// The selected agent's lines, as the Mac last sent them.
    func showLines(_ state: AgentLinesState) {
        guard state != linesState else { return }
        linesState = features.lastLines ? state : .none
        updateSelection()
    }

    /// The owner picks a row: from now on the detail shows it.
    func select(_ id: String) {
        pickedID = id
        if sheet != nil { openedInSheet = openedInSheet == id ? nil : id }
        updateSelection()
        sheet?.view.setNeedsLayout()
    }

    /// The row the detail shows, the row it marks, and whose lines are asked for.
    func updateSelection() {
        let selected = selectedID
        for row in rows { row.isSelectedRow = isTwoPane && row.row.id == selected }
        let row = console?.rows.first { $0.id == selected }
        configureAsk(detail.askCard, for: row)
        detail.show(row, lines: features.lastLines ? linesState.lines(for: selected) : nil)
        setJumpTarget(detail.jump, for: row)
        sheet?.updateDetail()
        let wanted: String? = if !features.lastLines || window == nil {
            nil
        } else if isTwoPane {
            selected
        } else if sheet != nil {
            openedInSheet
        } else {
            nil
        }
        if wanted != followed {
            followed = wanted
            followLines(wanted)
        }
    }

    /// An answer is on its way, or has ended: the ask's buttons follow.
    func showAnswering(_ id: String?) {
        guard id != answering else { return }
        answering = id
        updateTargets()
        sheet?.updateTargets()
    }

    /// Wires an ask's card to the panel: its answers, its refusals, its Jump to it,
    /// and whether a press can be answered now. An answer needs **Ready**, one at a time.
    func configureAsk(_ card: AgentAskCard, for row: AgentConsole.Row?) {
        card.motion = motion
        card.sleepFor = sleepFor
        card.onAnswer = { [weak self] id, answer in self?.onAnswer(id, answer) }
        card.onRefused = { [weak self] in
            guard self?.answering == nil else { return }
            self?.onRefusedPress()
        }
        card.canAnswer = taps.enabled && taps.pending == nil && answering == nil && !(console?.isStale ?? true)
        setJumpTarget(card.jump, for: row)
    }

    /// “Jump to it” is a jump to the agent when its window takes taps and the list is current.
    func setJumpTarget(_ jump: AgentJumpControl, for row: AgentConsole.Row?) {
        let current = console.map { !$0.isStale } ?? false
        let target: TapTarget? = if let row, current, row.jumps { .agent(id: row.id) } else { nil }
        jump.setTarget(target, taps: taps, presses: self)
    }

    private func render() {
        let previous = Set(rowsByID.keys)
        guard case let .listed(agents, measuredAt, stale) = state else {
            console = nil
            isHidden = true
            sheet?.dismiss(animated: false)
            rowsByID.values.forEach { $0.removeFromSuperview() }
            rowsByID = [:]
            stopAges()
            pickedID = nil
            linesState = .none
            updateSelection()
            return
        }
        let elapsed = Int64(max(0, (now() - measuredAt).components.seconds))
        let console = AgentConsole(agents: agents, elapsedSeconds: elapsed, isStale: stale)
        self.console = console
        isHidden = false
        var kept: [String: AgentRowControl] = [:]
        for row in console.rows {
            let control = rowsByID[row.id] ?? AgentRowControl(row)
            control.motion = motion
            control.update(row)
            if control.superview == nil {
                scrollView.addSubview(control)
                // A new row fades in; on the console's first showing everything simply appears.
                if !previous.isEmpty, window != nil, let motion {
                    control.alpha = 0
                    motion.fade(duration: PanelTheme.Duration.agentState) { control.alpha = 1 }
                }
            }
            kept[row.id] = control
        }
        for (id, control) in rowsByID where kept[id] == nil {
            control.cancelPress()
            if window != nil, let motion {
                motion.fade(duration: PanelTheme.Duration.agentState) { control.alpha = 0 }
                Task { @MainActor [weak control, sleepFor] in
                    try? await sleepFor(.milliseconds(Int(PanelTheme.Duration.agentState * 1_000)))
                    if control?.alpha == 0 { control?.removeFromSuperview() }
                }
            } else {
                control.removeFromSuperview()
            }
        }
        rowsByID = kept
        bar.show(console)
        renderSummary()
        updateTargets()
        sheet?.show(console)
        startAges()
        updateSelection()
        setNeedsLayout()
    }

    private func renderSummary() {
        guard let console else { return }
        let font = PanelTheme.font(12, .semibold, style: .caption1, traits: traitCollection)
        let text = NSMutableAttributedString()
        for (index, part) in console.summary.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: PanelTheme.glyph])) }
            let color = part.state.map(PanelTheme.agentColor) ?? PanelTheme.tertiaryText
            text.append(NSAttributedString(string: part.text, attributes: [.font: font, .foregroundColor: color]))
        }
        summaryLabel.attributedText = text
        card.accessibilityLabel = "\(AgentConsole.title), \(console.spokenSummary)"
    }

    /// The rows as the card lays them out, in the Mac's order.
    var rows: [AgentRowControl] { (console?.rows ?? []).compactMap { rowsByID[$0.id] } }

    func row(forAgent id: String) -> AgentRowControl? { rowsByID[id] }

    private func updateTargets() {
        for row in rows { setTarget(of: row) }
        card.accessibilityElements = rows
        let selected = console?.rows.first { $0.id == selectedID }
        setJumpTarget(detail.jump, for: selected)
        configureAsk(detail.askCard, for: selected)
    }

    /// A row is a button only when its agent has a tile that takes taps and
    /// the list is current. With a detail to show, every row selects instead.
    func setTarget(of control: AgentRowControl) {
        if rowsSelect {
            control.setTarget(nil, taps: taps, presses: self)
            let id = control.row.id
            control.setSelecting { [weak self] in self?.select(id) }
            return
        }
        control.onSelect = nil
        let current = console.map { !$0.isStale } ?? false
        let target: TapTarget? = current && control.row.jumps ? .agent(id: control.row.id) : nil
        control.setTarget(target, taps: taps, presses: self)
    }

    // MARK: Ages

    /// Ages move on while the console shows: “now” becomes “1m”.
    private func startAges() {
        guard ageTimer == nil, window != nil else { return }
        ageTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAges() }
        }
    }

    private func stopAges() {
        ageTimer?.invalidate()
        ageTimer = nil
    }

    /// Recomputes every row's age from the panel's clock.
    func refreshAges() {
        guard case .listed = state else { return }
        render()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopAges() } else if console != nil { startAges() }
        updateSelection()
    }

    // MARK: Sheet

    private func openSheet() {
        guard let console, sheet == nil else { return }
        let sheet = AgentSheetViewController(console: self)
        self.sheet = sheet
        openedInSheet = nil
        updateTargets()
        sheet.show(console)
        presentSheet(sheet)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        card.isHidden = !isCard
        bar.isHidden = isCard
        detail.isHidden = !isTwoPane
        bar.frame = bounds
        if isTwoPane {
            let listWidth = min(AgentConsoleMetrics.listPaneWidth, bounds.width / 2)
            card.frame = CGRect(x: 0, y: 0, width: listWidth, height: bounds.height)
            let detailX = listWidth + AgentConsoleMetrics.paneGap
            detail.frame = CGRect(x: detailX, y: 0, width: max(0, bounds.width - detailX), height: bounds.height)
        } else {
            card.frame = bounds
        }
        let width = card.bounds.width
        let padding = AgentConsoleMetrics.cardPadding
        let header = AgentConsoleMetrics.headerHeight
        let titleWidth = ceil(titleLabel.intrinsicContentSize.width)
        titleLabel.frame = CGRect(x: padding + 10, y: 0, width: titleWidth, height: header)
        let summaryX = titleLabel.frame.maxX + 12
        summaryLabel.frame = CGRect(x: summaryX, y: 0, width: max(0, width - padding - 10 - summaryX), height: header)
        scrollView.frame = CGRect(x: padding, y: header, width: max(0, width - 2 * padding), height: max(0, bounds.height - header - padding))
        guard isCard, let console else { return }
        let step = AgentConsoleMetrics.rowHeight + AgentConsoleMetrics.rowGap
        if isTwoPane {
            // One column in the list pane.
            for (index, row) in rows.enumerated() where row.superview === scrollView {
                row.twoLines = false
                row.place(in: CGRect(x: 0, y: CGFloat(index) * step, width: scrollView.bounds.width, height: AgentConsoleMetrics.rowHeight))
            }
            scrollView.contentSize = CGSize(width: scrollView.bounds.width, height: CGFloat(rows.count) * step - AgentConsoleMetrics.rowGap)
            return
        }
        let columnWidth = (scrollView.bounds.width - AgentConsoleMetrics.columnGap) / 2
        for (index, row) in rows.enumerated() {
            let column = index < console.firstColumnCount ? 0 : 1
            let line = column == 0 ? index : index - console.firstColumnCount
            row.twoLines = false
            row.place(in: CGRect(
                x: CGFloat(column) * (columnWidth + AgentConsoleMetrics.columnGap), y: CGFloat(line) * step,
                width: columnWidth, height: AgentConsoleMetrics.rowHeight
            ))
        }
        scrollView.contentSize = CGSize(
            width: scrollView.bounds.width,
            height: CGFloat(console.firstColumnCount) * step - AgentConsoleMetrics.rowGap
        )
    }

    /// Takes a row back from the sheet when the sheet closes.
    func sheetClosed() {
        for row in rows where row.superview !== scrollView { scrollView.addSubview(row) }
        sheet = nil
        openedInSheet = nil
        updateTargets()
        updateSelection()
        setNeedsLayout()
    }
}

extension AgentConsoleView: LiveMapPressHandling {
    func pressBegan(on target: TapTarget, control: LiveMapTargetControl) {
        pressedTarget = target
    }

    func pressEnded(on target: TapTarget, inside: Bool) {
        let pressed = pressedTarget
        pressedTarget = nil
        guard inside, pressed == target, taps.enabled, taps.pending == nil else { return }
        onTap(target)
    }

    func pressRefused() {
        guard taps.pending == nil else { return }
        onRefusedPress()
    }
}

/// The system sheet the bar opens: the same rows in one column.
final class AgentSheetViewController: UIViewController {
    private weak var console: AgentConsoleView?
    let scrollView = UIScrollView()
    /// The opened row's lines and buttons, under the row.
    let detail = AgentSheetDetail()

    init(console: AgentConsoleView) {
        self.console = console
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = PanelTheme.card
        view.accessibilityContainerType = .semanticGroup
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        detail.isHidden = true
        scrollView.addSubview(detail)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: AgentSheetViewController, _) in
            controller.view.setNeedsLayout()
        }
        if let console = console?.console { show(console) }
    }

    /// The sheet's rows are the console's own row controls, moved here while it is open.
    var rows: [AgentRowControl] { console?.rows ?? [] }

    func show(_ console: AgentConsole) {
        guard isViewLoaded else { return }
        for row in rows where row.superview !== scrollView { scrollView.addSubview(row) }
        view.accessibilityLabel = "\(AgentConsole.title), \(console.spokenSummary)"
        updateTargets()
        view.setNeedsLayout()
    }

    func updateTargets() {
        guard isViewLoaded else { return }
        updateDetail()
    }

    /// The row opened in place, if any: its lines, then its buttons.
    var openedRow: AgentConsole.Row? {
        guard let console, let id = console.openedInSheet else { return nil }
        return console.console?.rows.first { $0.id == id }
    }

    func updateDetail() {
        guard isViewLoaded, let console else { return }
        let row = openedRow
        detail.isHidden = row == nil
        console.configureAsk(detail.askCard, for: row)
        detail.show(row, lines: console.features.lastLines ? console.linesState.lines(for: row?.id) : nil)
        console.setJumpTarget(detail.jump, for: row)
        var elements: [Any] = []
        for control in rows {
            elements.append(control)
            control.isSelectedRow = control.row.id == row?.id
            if control.row.id == row?.id { elements.append(contentsOf: detail.accessibilityParts) }
        }
        scrollView.accessibilityElements = elements
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let twoLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let height = AgentRowControl.height(for: traitCollection, twoLines: twoLines)
        let opened = openedRow?.id
        var y: CGFloat = 0
        for row in rows {
            row.twoLines = twoLines
            row.place(in: CGRect(x: 0, y: y, width: scrollView.bounds.width, height: height))
            y += height + AgentConsoleMetrics.rowGap
            if row.row.id == opened {
                // An ask in the sheet offers Allow only if the sheet shows all of it at once.
                detail.askCard.maxHeight = scrollView.bounds.height
                let detailHeight = detail.height(width: scrollView.bounds.width)
                detail.frame = CGRect(x: 0, y: y, width: scrollView.bounds.width, height: detailHeight)
                y += detailHeight + AgentConsoleMetrics.rowGap
            }
        }
        scrollView.contentSize = CGSize(width: scrollView.bounds.width, height: y + 12)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        console?.sheetClosed()
    }
}
