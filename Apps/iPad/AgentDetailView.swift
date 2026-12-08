import SpaceTapCore
import UIKit

/// What the panel knows of the selected agent's **last lines**. Memory only:
/// the panel forgets them when it leaves the screen.
enum AgentLinesState: Equatable {
    case none
    case lines(agentID: String, [String])

    func lines(for agentID: String?) -> [String]? {
        guard case let .lines(id, lines) = self, id == agentID else { return nil }
        return lines
    }
}

extension PanelTheme {
    /// Last lines: 12 point monospaced, following the owner's text size.
    static func linesFont(_ traits: UITraitCollection? = nil) -> UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular), compatibleWith: traits)
    }

    /// Lines sit 1.55 times their size apart.
    static func linesAttributes(_ font: UIFont, color: UIColor) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        let height = (font.pointSize * 1.55).rounded(.toNearestOrAwayFromZero)
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineBreakMode = .byCharWrapping
        return [.font: font, .foregroundColor: color, .paragraphStyle: style, .baselineOffset: (height - font.lineHeight) / 4]
    }
}

/// “Jump to it” with an arrow: 36 points tall in a 44 point target. A press is a **jump**.
final class AgentJumpControl: LiveMapTargetControl {
    private let face = UIView()
    private let label = UILabel()
    private let arrow = UIImageView(image: UIImage(systemName: "arrow.up.right"))
    /// The sheet's button row fills its share; the card's header sizes to fit.
    var fills = false

    static let title = "Jump to it"

    override init(frame: CGRect) {
        super.init(frame: frame)
        face.layer.cornerRadius = 12
        face.layer.cornerCurve = .continuous
        face.layer.borderWidth = 1
        face.isUserInteractionEnabled = false
        label.text = Self.title
        label.textColor = PanelTheme.text
        label.adjustsFontForContentSizeCategory = true
        arrow.tintColor = PanelTheme.secondaryText
        arrow.contentMode = .scaleAspectFit
        for view in [face, label, arrow] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        accessibilityLabel = Self.title
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (control: AgentJumpControl, _) in
            control.updateFonts()
        }
    }

    private func updateFonts() {
        label.font = PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection)
        arrow.preferredSymbolConfiguration = .init(font: PanelTheme.font(13, .semibold, style: .footnote, traits: traitCollection))
        face.layer.borderColor = PanelTheme.hairline.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    /// The width it wants in the card's header.
    var fittingWidth: CGFloat { 14 + 14 + 8 + ceil(label.intrinsicContentSize.width) + 14 }

    override var restingColor: UIColor? { nil }

    override func updateAppearance() {
        super.updateAppearance()
        backgroundColor = nil
        face.backgroundColor = isPending ? PanelTheme.pendingTile : (isPressed ? PanelTheme.tilePressed : (fills ? PanelTheme.tile : nil))
        alpha = tapTarget == nil ? PanelTheme.disabledButtonAlpha : 1
    }

    override func updateAccessibility() {
        var traits: UIAccessibilityTraits = [.button]
        if !isAvailable { traits.insert(.notEnabled) }
        accessibilityTraits = traits
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let faceHeight = min(bounds.height, max(36, ceil(label.font.lineHeight) + 16))
        face.frame = CGRect(x: 0, y: (bounds.height - faceHeight) / 2, width: bounds.width, height: faceHeight)
        let arrowSide: CGFloat = 14
        let labelWidth = ceil(label.intrinsicContentSize.width)
        // In a narrow row of buttons the words keep their room and the arrow goes.
        arrow.isHidden = arrowSide + 8 + labelWidth + 20 > bounds.width
        let total = arrow.isHidden ? labelWidth : arrowSide + 8 + labelWidth
        let x = max(10, (bounds.width - total) / 2)
        arrow.frame = CGRect(x: x, y: (bounds.height - arrowSide) / 2, width: arrowSide, height: arrowSide)
        let labelX = arrow.isHidden ? x : arrow.frame.maxX + 8
        label.frame = CGRect(x: labelX, y: 0, width: min(labelWidth, max(0, bounds.width - labelX - 6)), height: bounds.height)
    }
}

/// The text of the last lines, newest at the bottom: older lines are cut off at the top.
final class LastLinesView: UIView {
    let label = UILabel()
    private var lines: [String]?
    private var message: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        label.numberOfLines = 0
        addSubview(label)
        isAccessibilityElement = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: LastLinesView, _) in
            view.render()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The lines when there are some; else the agent's message in their place.
    func show(lines: [String]?, message: String?) {
        guard lines != self.lines || message != self.message else { return }
        self.lines = lines
        self.message = message
        render()
    }

    var shownText: String? { label.attributedText?.string }

    private func render() {
        if let lines {
            label.attributedText = NSAttributedString(
                string: lines.joined(separator: "\n"),
                attributes: PanelTheme.linesAttributes(PanelTheme.linesFont(traitCollection), color: PanelTheme.secondaryText)
            )
            accessibilityLabel = "Last lines"
            accessibilityValue = lines.joined(separator: "\n")
        } else {
            label.attributedText = message.map {
                NSAttributedString(string: $0, attributes: [
                    .font: PanelTheme.font(14, .regular, style: .subheadline, traits: traitCollection),
                    .foregroundColor: PanelTheme.secondaryText,
                ])
            }
            accessibilityLabel = message
            accessibilityValue = nil
        }
        setNeedsLayout()
    }

    /// The height the whole text takes at a width.
    func textHeight(width: CGFloat) -> CGFloat {
        ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = textHeight(width: bounds.width)
        // Text that does not fit loses its oldest lines at the top, whole
        // lines at a time, so the newest stays in view and none shows cut in half.
        var y = min(0, bounds.height - height)
        if y < 0, lines != nil {
            let line = (PanelTheme.linesFont(traitCollection).pointSize * 1.55).rounded(.toNearestOrAwayFromZero)
            y = -ceil(-y / line) * line
        }
        label.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
    }
}

/// The selected agent in the wide console's second pane: its name and “Jump
/// to it” in a 44 point header, its last lines below, newest at the bottom.
/// With last lines off, its message sits where they would be.
final class AgentDetailView: UIView {
    let groupLabel = UILabel()
    private let separator = UILabel()
    let nameLabel = UILabel()
    let jump = AgentJumpControl()
    let linesView = LastLinesView()
    let askCard = AgentAskCard(style: .card)
    private(set) var row: AgentConsole.Row?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = PanelTheme.card
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        separator.text = "·"
        groupLabel.textColor = PanelTheme.text
        separator.textColor = PanelTheme.tertiaryText
        nameLabel.textColor = PanelTheme.tertiaryText
        for label in [groupLabel, separator, nameLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
            label.isAccessibilityElement = false
            addSubview(label)
        }
        addSubview(linesView)
        addSubview(jump)
        askCard.isHidden = true
        addSubview(askCard)
        accessibilityContainerType = .semanticGroup
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: AgentDetailView, _) in
            view.updateFonts()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func updateFonts() {
        groupLabel.font = PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection)
        separator.font = PanelTheme.font(14, .medium, style: .subheadline, traits: traitCollection)
        nameLabel.font = PanelTheme.font(14, .medium, style: .subheadline, traits: traitCollection)
        layer.borderColor = PanelTheme.hairline.resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }

    /// Shows one agent: its lines when there are some, else its message.
    func show(_ row: AgentConsole.Row?, lines: [String]?) {
        self.row = row
        groupLabel.text = row?.group
        nameLabel.text = row?.name
        separator.isHidden = row == nil
        linesView.show(lines: lines, message: row.flatMap(AgentConsole.line(for:)))
        accessibilityLabel = row.map { "\($0.group), \($0.name)" }
        showAsk(row?.ask, card: askCard)
        accessibilityElements = askCard.isHidden ? [linesView, jump] : [linesView, askCard, jump]
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 16
        let header = AgentConsoleMetrics.headerHeight
        let jumpWidth = jump.fittingWidth
        jump.place(in: CGRect(x: bounds.width - 10 - jumpWidth, y: 4, width: jumpWidth, height: 44))
        let line = ceil(groupLabel.font.lineHeight)
        let top = (header + 8 - line) / 2
        var x = inset
        let end = jump.frame.minX - 12
        groupLabel.frame = CGRect(x: x, y: top, width: min(ceil(groupLabel.intrinsicContentSize.width), max(0, (end - x) * 0.6)), height: line)
        x = groupLabel.frame.maxX + 5
        separator.frame = CGRect(x: x, y: top, width: ceil(separator.intrinsicContentSize.width), height: line)
        x = separator.frame.maxX + 5
        nameLabel.frame = CGRect(x: x, y: top, width: min(ceil(nameLabel.intrinsicContentSize.width), max(0, end - x)), height: line)
        let linesTop = header + 12
        var linesBottom = bounds.height - 14
        if !askCard.isHidden {
            let width = max(0, bounds.width - 2 * inset)
            // The ask never reaches above the header: what it may take decides whether it offers Allow.
            askCard.maxHeight = max(0, bounds.height - 14 - linesTop)
            let height = min(askCard.height(width: width), askCard.maxHeight)
            askCard.frame = CGRect(x: inset, y: bounds.height - 14 - height, width: width, height: height)
            linesBottom = askCard.frame.minY - 12
        }
        linesView.frame = CGRect(x: inset, y: linesTop, width: max(0, bounds.width - 2 * inset), height: max(0, linesBottom - linesTop))
    }
}

extension UIView {
    /// Shows an ask in its card, or fades the card out in 200 ms when the ask is gone.
    func showAsk(_ ask: AgentAsk?, card: AgentAskCard) {
        if let ask {
            card.layer.removeAllAnimations()
            card.alpha = 1
            card.isHidden = false
            card.show(ask)
            return
        }
        guard card.ask != nil, !card.isHidden else { return }
        let gone = card.ask?.id
        let hide = { [weak self, weak card] in
            guard let card, card.ask?.id == gone else { return }
            card.show(nil)
            card.isHidden = true
            card.alpha = 1
            self?.setNeedsLayout()
            self?.superview?.setNeedsLayout()
        }
        guard window != nil, let motion = card.motion else {
            hide()
            return
        }
        // Answered, or gone: no button takes a press while it fades.
        card.canAnswer = false
        motion.fade(duration: 0.2) { card.alpha = 0 }
        Task { @MainActor [sleepFor = card.sleepFor] in
            try? await sleepFor(.milliseconds(200))
            hide()
        }
    }
}

/// A row opened in place in the sheet: its last lines, then “Jump to it”.
final class AgentSheetDetail: UIView {
    let linesView = LastLinesView()
    let jump = AgentJumpControl()
    let askCard = AgentAskCard(style: .sheet)

    override init(frame: CGRect) {
        super.init(frame: frame)
        jump.fills = true
        addSubview(linesView)
        addSubview(jump)
        askCard.isHidden = true
        addSubview(askCard)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ row: AgentConsole.Row?, lines: [String]?) {
        linesView.show(lines: lines, message: row.flatMap(AgentConsole.line(for:)))
        showAsk(row?.ask, card: askCard)
        setNeedsLayout()
    }

    /// With an ask, Jump to it sits in the ask's row of buttons.
    var accessibilityParts: [Any] { askCard.isHidden ? [linesView, jump] : [linesView, askCard] }

    private static let inset: CGFloat = 12

    /// Every line shows: the sheet scrolls rather than cutting any off.
    func height(width: CGFloat) -> CGFloat {
        let text = linesView.textHeight(width: max(0, width - 2 * Self.inset))
        let foot = askCard.isHidden ? 44 : askCard.height(width: max(0, width - 2 * Self.inset))
        return 8 + text + 12 + foot + 8
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = Self.inset
        let width = max(0, bounds.width - 2 * inset)
        let text = linesView.textHeight(width: width)
        linesView.frame = CGRect(x: inset, y: 8, width: width, height: text)
        jump.isHidden = !askCard.isHidden
        jump.place(in: CGRect(x: inset, y: linesView.frame.maxY + 12, width: width, height: 44))
        if !askCard.isHidden {
            askCard.frame = CGRect(x: inset, y: linesView.frame.maxY + 12, width: width, height: askCard.height(width: width))
        }
    }
}

extension PanelTheme {
    /// An ask's request: 12.5 point monospaced, scaled exactly with the owner's text size.
    static func askTextFont(_ traits: UITraitCollection? = nil) -> UIFont {
        .monospacedSystemFont(ofSize: UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 12.5, compatibleWith: traits), weight: .regular)
    }

    /// The text on Allow's mint.
    static let onMint = UIColor(hex: 0x062019)
}

/// Deny or Allow: 44 points tall, a 14 point radius, 14 point semibold type.
final class AskButton: UIControl {
    let answer: AskAnswer
    private let label = UILabel()
    private var resting: UIColor { answer == .allow ? PanelTheme.mint : PanelTheme.tile }

    init(_ answer: AskAnswer) {
        self.answer = answer
        super.init(frame: .zero)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        label.text = answer == .allow ? "Allow" : "Deny"
        label.textColor = answer == .allow ? PanelTheme.onMint : PanelTheme.text
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        addSubview(label)
        backgroundColor = resting
        isAccessibilityElement = true
        accessibilityLabel = label.text
        accessibilityTraits = .button
        updateFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: AskButton, _) in button.updateFont() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func updateFont() {
        label.font = PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection)
        setNeedsLayout()
    }

    var fittingWidth: CGFloat { max(88, ceil(label.intrinsicContentSize.width) + 44) }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? (answer == .allow ? PanelTheme.mint.withAlphaComponent(0.8) : PanelTheme.tilePressed) : resting }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 0)
    }
}

/// An **ask** at the foot of the detail pane, or under a row opened in the
/// sheet: its label, the whole request, and Deny and Allow. Allow is offered
/// only when the whole request is on screen; the buttons wake 0.6 seconds
/// after the ask appears.
final class AgentAskCard: UIView {
    enum Style { case card, sheet }

    static let tooLong = "Too long to answer here"
    /// The request lines a too-long ask still shows above its words.
    private static let tooLongPreview = 3

    let style: Style
    let titleLabel = UILabel()
    let textLabel = UILabel()
    let tooLongLabel = UILabel()
    let deny = AskButton(.deny)
    let allow = AskButton(.allow)
    let jump = AgentJumpControl()
    /// The request as VoiceOver reads it, before the buttons.
    private lazy var request = UIAccessibilityElement(accessibilityContainer: self)

    private(set) var ask: AgentAsk?
    /// The buttons take presses: 0.6 seconds have passed since the ask appeared.
    private(set) var isAwake = false
    /// The ask's whole request fits without scrolling, so Allow is offered.
    private(set) var offersAllow = false
    /// Presses are refused while another answer waits, or taps cannot work.
    var canAnswer = true
    var onAnswer: (String, AskAnswer) -> Void = { _, _ in }
    var onRefused: () -> Void = {}
    var sleepFor: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    weak var motion: PanelMotion?
    private var wake: Task<Void, Never>?

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        clipsToBounds = true
        backgroundColor = PanelTheme.amber.withAlphaComponent(0.07)
        layer.borderColor = PanelTheme.amber.withAlphaComponent(0.32).cgColor
        titleLabel.textColor = PanelTheme.amber
        textLabel.textColor = PanelTheme.text
        textLabel.numberOfLines = 0
        textLabel.lineBreakMode = .byCharWrapping
        tooLongLabel.text = Self.tooLong
        tooLongLabel.textColor = PanelTheme.secondaryText
        tooLongLabel.numberOfLines = 0
        jump.fills = true
        for label in [titleLabel, textLabel, tooLongLabel] {
            label.isAccessibilityElement = false
            addSubview(label)
        }
        for button in [deny, allow] {
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let button else { return }
                self?.pressed(button.answer)
            }, for: .touchUpInside)
            addSubview(button)
        }
        addSubview(jump)
        request.accessibilityTraits = .staticText
        accessibilityContainerType = .semanticGroup
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (card: AgentAskCard, _) in
            card.updateFonts()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { wake?.cancel() }

    /// The text size the fonts were made for: a card measured before it is
    /// on screen catches up the moment it is laid out or measured.
    private var fontsFor: UIContentSizeCategory?

    private func updateFontsIfNeeded() {
        if fontsFor != traitCollection.preferredContentSizeCategory { updateFonts() }
    }

    private func updateFonts() {
        fontsFor = traitCollection.preferredContentSizeCategory
        titleLabel.font = PanelTheme.font(11, .bold, style: .caption2, traits: traitCollection)
        textLabel.font = PanelTheme.askTextFont(traitCollection)
        tooLongLabel.font = PanelTheme.font(13, .regular, style: .footnote, traits: traitCollection)
        setNeedsLayout()
    }

    /// Shows an ask. A new one starts asleep and wakes 0.6 seconds later.
    func show(_ ask: AgentAsk?) {
        guard ask != self.ask else { return }
        let isNew = ask?.id != self.ask?.id
        self.ask = ask
        // Allow waits for the next layout to measure this request.
        offersAllow = false
        guard let ask else {
            wake?.cancel()
            isAwake = false
            return
        }
        titleLabel.text = ask.label.uppercased()
        titleLabel.attributedText = NSAttributedString(string: ask.label.uppercased(), attributes: [.kern: 0.6])
        textLabel.text = ask.text
        request.accessibilityLabel = ask.spoken
        if isNew { sleep() }
        setNeedsLayout()
    }

    /// Asleep: the buttons at 40%, refusing presses; then they fade to full in 250 ms.
    private func sleep() {
        wake?.cancel()
        isAwake = false
        updateButtons(animated: false)
        let id = ask?.id
        wake = Task { [weak self, sleepFor] in
            do { try await sleepFor(AgentAsk.wake) } catch { return }
            guard let self, !Task.isCancelled, self.ask?.id == id else { return }
            self.isAwake = true
            self.updateButtons(animated: true)
        }
    }

    private func updateButtons(animated: Bool) {
        let alpha: CGFloat = isAwake ? 1 : PanelTheme.disabledButtonAlpha
        let change = { [deny, allow] in
            deny.alpha = alpha
            allow.alpha = alpha
        }
        if animated, window != nil, let motion { motion.fade(duration: 0.25, change) } else { change() }
        for button in [deny, allow] {
            button.accessibilityTraits = isAwake ? .button : [.button, .notEnabled]
        }
    }

    private func pressed(_ answer: AskAnswer) {
        guard let ask, isAwake else { return }
        guard answer == .deny || offersAllow else { return }
        guard canAnswer else {
            onRefused()
            return
        }
        onAnswer(ask.id, answer)
    }

    // MARK: Fitting

    private var maxLines: Int { style == .card ? AgentAsk.cardLines : AgentAsk.sheetLines }
    private static let inset: CGFloat = 14

    /// How many lines the whole request takes at this text width.
    func lineCount(width: CGFloat) -> Int {
        guard let text = ask?.text, width > 0 else { return 0 }
        let font = textLabel.font ?? PanelTheme.askTextFont(traitCollection)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        let height = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: [.font: font, .paragraphStyle: style], context: nil
        ).height
        return max(1, Int((height / font.lineHeight).rounded()))
    }

    /// The width the request wraps at: beside the buttons in the card, the whole width in the sheet.
    func textWidth(cardWidth: CGFloat) -> CGFloat {
        let inner = cardWidth - 2 * Self.inset
        guard style == .card else { return max(0, inner) }
        return max(0, inner - 12 - deny.fittingWidth - 8 - max(allow.fittingWidth, jump.fittingWidth))
    }

    /// The most the card may take and still show whole, without scrolling:
    /// what its pane leaves below the header, or what the sheet shows at once.
    var maxHeight: CGFloat = .greatestFiniteMagnitude {
        didSet { if maxHeight != oldValue { setNeedsLayout() } }
    }

    /// Allow is offered only for a complete request of at most 8 lines (10 in
    /// the sheet) whose whole card fits the space it is given, at the owner's
    /// text size.
    func allowFits(cardWidth: CGFloat) -> Bool {
        updateFontsIfNeeded()
        guard let ask, ask.complete, lineCount(width: textWidth(cardWidth: cardWidth)) <= maxLines else { return false }
        return height(width: cardWidth, fits: true) <= maxHeight
    }

    /// The card's height at a width: the label, the request or its first lines
    /// and the words, and in the sheet a row of buttons.
    func height(width: CGFloat) -> CGFloat {
        height(width: width, fits: allowFits(cardWidth: width))
    }

    private func height(width: CGFloat, fits: Bool) -> CGFloat {
        updateFontsIfNeeded()
        guard ask != nil else { return 0 }
        let textWidth = textWidth(cardWidth: width)
        let font = textLabel.font ?? PanelTheme.askTextFont(traitCollection)
        let lines = fits ? lineCount(width: textWidth) : min(Self.tooLongPreview, lineCount(width: textWidth))
        var height = 12 + ceil(titleLabel.font.lineHeight) + 4 + ceil(CGFloat(lines) * font.lineHeight) + 12
        if !fits { height += ceil(tooLongLabel.font.lineHeight) + 4 }
        if style == .sheet { height += 44 + 12 } else { height = max(height, 44 + 24) }
        return ceil(height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard ask != nil else { return }
        let inset = Self.inset
        let textWidth = textWidth(cardWidth: bounds.width)
        offersAllow = allowFits(cardWidth: bounds.width)
        allow.isHidden = !offersAllow
        jump.isHidden = offersAllow && style == .card
        tooLongLabel.isHidden = offersAllow
        let font = textLabel.font ?? PanelTheme.askTextFont(traitCollection)
        let lines = offersAllow ? lineCount(width: textWidth) : min(Self.tooLongPreview, lineCount(width: textWidth))
        textLabel.numberOfLines = offersAllow ? 0 : Self.tooLongPreview
        titleLabel.frame = CGRect(x: inset, y: 12, width: textWidth, height: ceil(titleLabel.font.lineHeight))
        textLabel.frame = CGRect(x: inset, y: titleLabel.frame.maxY + 4, width: textWidth, height: ceil(CGFloat(lines) * font.lineHeight))
        tooLongLabel.frame = CGRect(x: inset, y: textLabel.frame.maxY + 4, width: textWidth, height: ceil(tooLongLabel.font.lineHeight))
        // Deny, then Allow, or Jump to it when Allow is not offered.
        let second: UIControl = offersAllow ? allow : jump
        if style == .card {
            let secondWidth = offersAllow ? allow.fittingWidth : jump.fittingWidth
            let y = (bounds.height - 44) / 2
            let secondFrame = CGRect(x: bounds.width - inset - secondWidth, y: y, width: secondWidth, height: 44)
            if let jump = second as? AgentJumpControl { jump.place(in: secondFrame) } else { second.frame = secondFrame }
            deny.frame = CGRect(x: secondFrame.minX - 8 - deny.fittingWidth, y: y, width: deny.fittingWidth, height: 44)
        } else {
            // One row of equal buttons: Deny, Jump to it, Allow.
            let buttons: [UIView] = offersAllow ? [deny, jump, allow] : [deny, jump]
            let width = (bounds.width - 2 * inset - CGFloat(buttons.count - 1) * 8) / CGFloat(buttons.count)
            let y = bounds.height - 12 - 44
            for (index, button) in buttons.enumerated() {
                let frame = CGRect(x: inset + CGFloat(index) * (width + 8), y: y, width: width, height: 44)
                if let jump = button as? AgentJumpControl { jump.place(in: frame) } else { button.frame = frame }
            }
        }
        request.accessibilityFrameInContainerSpace = textLabel.frame.union(titleLabel.frame)
        let visible: [Any] = [request] + [deny, allow, jump].filter { !$0.isHidden }
        accessibilityElements = visible
    }

    /// The spoken request, for tests.
    var spokenRequest: String? { request.accessibilityLabel }
}
