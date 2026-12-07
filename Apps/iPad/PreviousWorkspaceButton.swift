import SpaceTapCore
import UIKit

/// The top bar's **Previous Workspace** button: returns the Mac to the
/// workspace that had focus before, by Spaceman's own history. A capsule
/// with a return arrow and “Previous”; the arrow alone in a 44 point circle
/// at compact widths and accessibility text sizes.
final class PreviousWorkspaceButton: UIButton {
    static let title = "Previous Workspace"
    static let shortTitle = "Previous"
    var onPress: () -> Void = {}
    var motion: PanelMotion?
    /// Compact widths show the arrow alone.
    var isCompact = false {
        didSet { if isCompact != oldValue { setNeedsUpdateConfiguration() } }
    }
    /// Another tap is slow to answer: the button fades back with the map.
    var isWaiting = false {
        didSet { if isWaiting != oldValue { updateAlpha(animated: true) } }
    }

    private var tapPending = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        var configuration = UIButton.Configuration.filled()
        configuration.image = UIImage(systemName: "arrow.uturn.backward")
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = PanelTheme.text
        configuration.titleLineBreakMode = .byTruncatingTail
        self.configuration = configuration
        configurationUpdateHandler = { button in
            guard let button = button as? PreviousWorkspaceButton, var configuration = button.configuration else { return }
            let font = PanelTheme.buttonFont(button.traitCollection)
            // At compact widths and accessibility text sizes the title would
            // crowd the map out: the arrow stays, and holding it shows the title.
            let iconOnly = button.showsArrowOnly
            configuration.title = iconOnly ? nil : Self.shortTitle
            configuration.contentInsets = iconOnly
                ? NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
                : NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 18)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: font)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = font
                return attributes
            }
            // The pending tap keeps its colour until its answer.
            configuration.background.backgroundColor = button.isSelected
                ? PanelTheme.pendingTile
                : (button.isHighlighted ? PanelTheme.tilePressed : PanelTheme.tile)
            configuration.baseForegroundColor = PanelTheme.text
            button.configuration = configuration
            button.updateAlpha(animated: false)
        }
        accessibilityLabel = Self.title
        showsLargeContentViewer = true
        largeContentTitle = Self.title
        largeContentImage = UIImage(systemName: "arrow.uturn.backward")
        addInteraction(UILargeContentViewerInteraction())
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        addAction(UIAction { [weak self] _ in self?.onPress() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: PreviousWorkspaceButton, _) in
            button.setNeedsUpdateConfiguration()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var showsArrowOnly: Bool {
        isCompact || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let pressed = isHighlighted && isEnabled
            let transform = pressed && !(motion?.reduceMotion() ?? false)
                ? CGAffineTransform(scaleX: PanelTheme.pressedScale, y: PanelTheme.pressedScale)
                : .identity
            if let motion, window != nil {
                motion.move(duration: pressed ? PanelTheme.Duration.pressDown : PanelTheme.Duration.pressUp) { self.transform = transform }
            } else {
                self.transform = transform
            }
        }
    }

    /// Enabled only at **Ready** with no tap pending.
    func show(_ taps: TapAvailability) {
        isEnabled = taps.enabled && taps.pending == nil
        isSelected = taps.pending == .previousWorkspace
        tapPending = taps.pending != nil
        updateAlpha(animated: true)
    }

    private func updateAlpha(animated: Bool) {
        let alpha: CGFloat = if isSelected {
            1
        } else if isWaiting {
            PanelTheme.waitingAlpha
        } else if tapPending {
            // Another tap is pending: refused at once, and unchanged until it is slow.
            1
        } else {
            isEnabled ? 1 : PanelTheme.disabledButtonAlpha
        }
        guard alpha != self.alpha else { return }
        if animated, let motion, window != nil {
            motion.fade(duration: PanelTheme.Duration.waitingFade) { self.alpha = alpha }
        } else {
            self.alpha = alpha
        }
    }
}
