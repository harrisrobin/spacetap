import SpaceTapCore
import UIKit

/// “Moved Safari to 4” with Undo, after the Mac saw a **move** land: at
/// least 44 points tall and taller at large text sizes, on the tile colour,
/// in the middle of the top bar, or just below it under 500 points. It
/// leaves after 8 seconds or when Undo is pressed.
final class MovedCapsule: UIView {
    let message = UILabel()
    let undoButton = UIButton(type: .system)
    private(set) var notice: MovedNotice?
    var onUndo: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = PanelTheme.tile
        layer.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        message.adjustsFontForContentSizeCategory = true
        message.lineBreakMode = .byTruncatingMiddle
        message.translatesAutoresizingMaskIntoConstraints = false
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var undo = UIButton.Configuration.plain()
        undo.title = "Undo"
        undo.baseForegroundColor = PanelTheme.mint
        undo.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 20)
        undoButton.configuration = undo
        undoButton.configurationUpdateHandler = { button in
            guard var configuration = button.configuration else { return }
            let font = PanelTheme.font(14, .semibold, style: .subheadline, traits: button.traitCollection)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = font
                return attributes
            }
            button.configuration = configuration
        }
        undoButton.translatesAutoresizingMaskIntoConstraints = false
        undoButton.setContentHuggingPriority(.required, for: .horizontal)
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        undoButton.addAction(UIAction { [weak self] _ in self?.onUndo() }, for: .touchUpInside)
        addSubview(message)
        addSubview(undoButton)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            // The largest text sizes make the line taller than 44 points: the capsule grows with it.
            message.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            undoButton.leadingAnchor.constraint(equalTo: message.trailingAnchor),
            undoButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            // Undo's target is the capsule's full height and at least 44 points wide.
            undoButton.topAnchor.constraint(equalTo: topAnchor),
            undoButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            undoButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isHidden = true
        accessibilityElements = [message, undoButton]
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (capsule: MovedCapsule, _) in
            capsule.updateText()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    /// Shows a notice, or hides the capsule for nil.
    func show(_ notice: MovedNotice?) {
        self.notice = notice
        isHidden = notice == nil
        updateText()
    }

    /// The words as they read: “Moved Safari to 4”.
    var text: String? { notice?.spoken }

    private func updateText() {
        guard let notice else {
            message.attributedText = nil
            return
        }
        // 14 point medium, with the app and the workspace semibold.
        let regular = PanelTheme.font(14, .medium, style: .subheadline, traits: traitCollection)
        let strong = PanelTheme.font(14, .semibold, style: .subheadline, traits: traitCollection)
        let text = NSMutableAttributedString()
        for (part, font) in [("Moved ", regular), (notice.appName, strong), (" to ", regular), (notice.label, strong)] {
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: PanelTheme.text]))
        }
        message.attributedText = text
        message.accessibilityLabel = notice.spoken
        undoButton.accessibilityLabel = "Undo move"
    }
}
