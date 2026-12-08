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
        let total = arrowSide + 8 + labelWidth
        let x = max(14, (bounds.width - total) / 2)
        arrow.frame = CGRect(x: x, y: (bounds.height - arrowSide) / 2, width: arrowSide, height: arrowSide)
        label.frame = CGRect(x: arrow.frame.maxX + 8, y: 0, width: min(labelWidth, max(0, bounds.width - arrow.frame.maxX - 8 - 10)), height: bounds.height)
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
        // Text that does not fit loses its oldest lines at the top, so the newest stays in view.
        label.frame = CGRect(x: 0, y: min(0, bounds.height - height), width: bounds.width, height: height)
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
        accessibilityElements = [linesView, jump]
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
        linesView.frame = CGRect(x: inset, y: linesTop, width: max(0, bounds.width - 2 * inset), height: max(0, linesBottom - linesTop))
    }

    /// Where the lines end: the bottom padding, or above an ask.
    var linesBottom: CGFloat { bounds.height - 14 }
}

/// A row opened in place in the sheet: its last lines, then “Jump to it”.
final class AgentSheetDetail: UIView {
    let linesView = LastLinesView()
    let jump = AgentJumpControl()

    override init(frame: CGRect) {
        super.init(frame: frame)
        jump.fills = true
        addSubview(linesView)
        addSubview(jump)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ row: AgentConsole.Row?, lines: [String]?) {
        linesView.show(lines: lines, message: row.flatMap(AgentConsole.line(for:)))
        setNeedsLayout()
    }

    var accessibilityParts: [Any] { [linesView, jump] }

    private static let inset: CGFloat = 12

    /// Every line shows: the sheet scrolls rather than cutting any off.
    func height(width: CGFloat) -> CGFloat {
        let text = linesView.textHeight(width: max(0, width - 2 * Self.inset))
        return 8 + text + 12 + 44 + 8
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = Self.inset
        let text = linesView.textHeight(width: max(0, bounds.width - 2 * inset))
        linesView.frame = CGRect(x: inset, y: 8, width: max(0, bounds.width - 2 * inset), height: text)
        jump.place(in: CGRect(x: inset, y: linesView.frame.maxY + 12, width: max(0, bounds.width - 2 * inset), height: 44))
    }
}
