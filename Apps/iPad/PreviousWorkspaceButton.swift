import SpaceTapCore
import UIKit

/// The header's **Previous Workspace** button: returns the Mac to the
/// workspace that had focus before, by Spaceman's own history.
final class PreviousWorkspaceButton: UIButton {
    static let title = "Previous Workspace"
    var onPress: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        var configuration = UIButton.Configuration.tinted()
        configuration.title = Self.title
        configuration.image = UIImage(systemName: "arrow.uturn.backward")
        configuration.imagePadding = 6
        configuration.titleLineBreakMode = .byWordWrapping
        self.configuration = configuration
        configurationUpdateHandler = { button in
            guard var configuration = button.configuration else { return }
            let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: button.traitCollection)
            // At accessibility text sizes the title would crowd the map out of
            // a narrow panel: the symbol stays, and holding it shows the title.
            let compact = button.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            configuration.title = compact ? nil : Self.title
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: font)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = font
                return attributes
            }
            // The pending tap stays highlighted until its answer.
            configuration.background.backgroundColor = button.isSelected
                ? button.tintColor.withAlphaComponent(0.35)
                : nil
            button.configuration = configuration
        }
        titleLabel?.numberOfLines = 0
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        // The header keeps to its content, so the map below gets the rest.
        setContentHuggingPriority(.required, for: .vertical)
        accessibilityLabel = Self.title
        showsLargeContentViewer = true
        largeContentTitle = Self.title
        addInteraction(UILargeContentViewerInteraction())
        addAction(UIAction { [weak self] _ in self?.onPress() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: PreviousWorkspaceButton, _) in
            button.setNeedsUpdateConfiguration()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Enabled only at **Ready** with no tap pending.
    func show(_ taps: TapAvailability) {
        isEnabled = taps.enabled && taps.pending == nil
        isSelected = taps.pending == .previousWorkspace
    }
}
