import SpaceTapCore
import UIKit

/// The panel's colours, type, radii and timing, from docs/panel-design.md.
/// The panel is always dark; colours that change with Increase Contrast
/// resolve from the trait collection.
enum PanelTheme {
    static let background = UIColor(hex: 0x0A0F10)
    static let card = UIColor(hex: 0x131A1C)
    static let hairline = UIColor { $0.accessibilityContrast == .high ? .white.withAlphaComponent(0.22) : .white.withAlphaComponent(0.07) }
    static let tile = UIColor(hex: 0x20292C)
    static let tilePressed = UIColor(hex: 0x2A363A)
    static let onScreenCard = UIColor(hex: 0x101D1A)
    static let onScreenTile = UIColor(hex: 0x243C36)
    static let focusedTile = UIColor(hex: 0x31554A)
    static let focusRing = mint.withAlphaComponent(0.55)
    static let pendingTile = UIColor(hex: 0x2D5248)
    static let pendingRing = mint.withAlphaComponent(0.35)
    static let pendingHeader = mint.withAlphaComponent(0.16)
    static let headerPressed = UIColor.white.withAlphaComponent(0.07)
    static let mint = UIColor(hex: 0x8EE4C3)
    static let amber = UIColor(hex: 0xF3C26B)
    static let red = UIColor(hex: 0xFF8177)
    static let text = UIColor(hex: 0xF1F5F4)
    private static let ink = UIColor(hex: 0xECF5F3)
    static let secondaryText = UIColor { ink.withAlphaComponent($0.accessibilityContrast == .high ? 0.80 : 0.62) }
    static let onScreenTileName = UIColor { ink.withAlphaComponent($0.accessibilityContrast == .high ? 0.86 : 0.80) }
    static let tertiaryText = UIColor { ink.withAlphaComponent($0.accessibilityContrast == .high ? 0.66 : 0.50) }
    static let glyph = ink.withAlphaComponent(0.34)
    static let statusSurface = UIColor.white.withAlphaComponent(0.045)
    static let statusSurfacePulsed = UIColor.white.withAlphaComponent(0.10)

    static func onScreenOutlineWidth(_ traits: UITraitCollection) -> CGFloat {
        traits.accessibilityContrast == .high ? 3 : 2
    }

    // Opacity
    static let waitingAlpha: CGFloat = 0.45
    static let dimmedMapAlpha: CGFloat = 0.35
    static let disabledButtonAlpha: CGFloat = 0.4

    // Type, sized through text styles so it follows the owner's text size.
    static func workspaceLabelFont(_ traits: UITraitCollection? = nil) -> UIFont {
        let base = UIFont.systemFont(ofSize: 22, weight: .bold)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let tabular = rounded.addingAttributes([.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]])
        return UIFontMetrics(forTextStyle: .title2).scaledFont(for: UIFont(descriptor: tabular, size: 22), compatibleWith: traits)
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, style: UIFont.TextStyle, rounded: Bool = false, traits: UITraitCollection? = nil) -> UIFont {
        var font = UIFont.systemFont(ofSize: size, weight: weight)
        if rounded, let descriptor = font.fontDescriptor.withDesign(.rounded) { font = UIFont(descriptor: descriptor, size: size) }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: traits)
    }

    /// A half-point size the design asks for, scaled with the owner's text
    /// size. A scaled font would round it to a whole point, so the size is
    /// scaled first; its labels set it again when the text size changes.
    static func exactFont(_ size: CGFloat, _ weight: UIFont.Weight, style: UIFont.TextStyle, traits: UITraitCollection? = nil) -> UIFont {
        UIFont.systemFont(ofSize: UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: traits), weight: weight)
    }

    static func markerFont(_ traits: UITraitCollection? = nil) -> UIFont { font(12, .semibold, style: .caption1, traits: traits) }
    static func tileNameFont(_ traits: UITraitCollection? = nil) -> UIFont { font(11, .medium, style: .caption2, traits: traits) }
    static func displayNameFont(_ traits: UITraitCollection? = nil) -> UIFont { font(14, .semibold, style: .subheadline, traits: traits) }
    static func statusFont(_ traits: UITraitCollection? = nil) -> UIFont { font(15, .medium, style: .subheadline, traits: traits) }
    static func buttonFont(_ traits: UITraitCollection? = nil) -> UIFont { font(15, .semibold, style: .subheadline, traits: traits) }
    static func emptyWordFont(_ traits: UITraitCollection? = nil) -> UIFont { font(13, .regular, style: .footnote, traits: traits) }
    static func emptyLabelFont(_ traits: UITraitCollection? = nil) -> UIFont { font(13, .semibold, style: .footnote, rounded: true, traits: traits) }
    static func initialFont(_ traits: UITraitCollection? = nil) -> UIFont { font(17, .semibold, style: .headline, traits: traits) }
    /// A workspace name beside its label: 13 point semibold, 12 at compact widths.
    static func workspaceNameFont(compact: Bool, _ traits: UITraitCollection? = nil) -> UIFont {
        font(compact ? 12 : 13, .semibold, style: .footnote, traits: traits)
    }
    /// A window title in place of the app's name: 11.5 point semibold.
    static func windowTitleFont(_ traits: UITraitCollection? = nil) -> UIFont { exactFont(11.5, .semibold, style: .caption2, traits: traits) }
    static func markWordsFont(_ traits: UITraitCollection? = nil) -> UIFont { exactFont(10.5, .semibold, style: .caption2, traits: traits) }

    /// An agent state's colour: amber for waiting, red for failed, the text
    /// colour for done, and the text colour at 20% for working or none.
    static func agentColor(_ state: Agent.State?) -> UIColor {
        switch state {
        case .waiting: amber
        case .failed: red
        case .done: text
        case .working, nil: text.withAlphaComponent(0.2)
        }
    }

    static func agentColor(_ state: AgentMark.State) -> UIColor {
        switch state {
        case .waiting: amber
        case .failed: red
        case .done: text
        }
    }

    // Motion. Provisional until the owner's desk check.
    enum Duration {
        static let pressDown: TimeInterval = 0.12
        static let pressUp: TimeInterval = 0.16
        static let slowAnswer: Swift.Duration = .milliseconds(400)
        static let waitingFade: TimeInterval = 0.2
        static let mapChange: TimeInterval = 0.18
        static let statusChange: TimeInterval = 0.2
        static let pulse: TimeInterval = 0.22
        static let dim: TimeInterval = 0.3
        static let spring: TimeInterval = 0.3
        static let entrance: TimeInterval = 0.3
        static let entranceStagger: TimeInterval = 0.035
        static let entranceTotal: TimeInterval = 0.45
        /// An agent's state change: its dot, message and mark cross-fade.
        static let agentState: TimeInterval = 0.2
    }

    static let pressedScale: CGFloat = 0.97
    static let appearingScale: CGFloat = 0.96
    static let pulseScale: CGFloat = 1.05
    static let entranceRise: CGFloat = 8
    /// The strong ease-out, cubic Bézier (0.23, 1, 0.32, 1), for movement.
    static var easeOut: UICubicTimingParameters {
        UICubicTimingParameters(controlPoint1: CGPoint(x: 0.23, y: 1), controlPoint2: CGPoint(x: 0.32, y: 1))
    }
}

/// Whether movement plays or turns into fades. Owned by the panel so tests
/// can turn Reduce Motion on for one panel.
@MainActor
final class PanelMotion {
    var reduceMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }

    /// Moves with the strong ease-out, interruptible and never blocking touches.
    func move(duration: TimeInterval, _ changes: @escaping () -> Void) {
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: PanelTheme.easeOut)
        animator.isUserInteractionEnabled = true
        animator.isInterruptible = true
        animator.addAnimations(changes)
        animator.startAnimation()
    }

    /// Colour and opacity changes with the standard ease.
    func fade(duration: TimeInterval, _ changes: @escaping () -> Void) {
        UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut], animations: changes)
    }

    /// A cross-fade of everything a view draws, so nothing travels.
    func crossFade(_ view: UIView, duration: TimeInterval) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer.add(transition, forKey: kCATransition)
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
