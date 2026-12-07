import SpaceTapCore
import UIKit

/// The top bar's status: a capsule with a dot in the status's tone, the
/// Mac's name and the status words. VoiceOver reads the same joined label the
/// panel always showed.
final class StatusControl: UIView {
    private let surface = UIView()
    private let dot = UIView()
    private let halo = UIView()
    private let macLabel = UILabel()
    private let separator = UILabel()
    private let wordsLabel = UILabel()
    var motion: PanelMotion?
    private(set) var status = RemoteStatus(macName: nil, words: "No Mac connected", tone: .inactive)
    /// Compact widths drop the Mac's name.
    var isCompact = false {
        didSet { if isCompact != oldValue { updateContent() } }
    }
    /// How many times the control has pulsed to say why a press did nothing.
    private(set) var pulseCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        surface.backgroundColor = PanelTheme.statusSurface
        surface.layer.cornerRadius = 22
        surface.layer.cornerCurve = .continuous
        surface.isUserInteractionEnabled = false
        addSubview(surface)
        halo.layer.cornerRadius = 8
        dot.layer.cornerRadius = 4
        for label in [macLabel, separator] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
        }
        // Long statuses wrap rather than lose words at narrow widths.
        wordsLabel.adjustsFontForContentSizeCategory = true
        wordsLabel.numberOfLines = 0
        wordsLabel.lineBreakMode = .byWordWrapping
        macLabel.textColor = PanelTheme.secondaryText
        separator.textColor = PanelTheme.glyph
        separator.text = "·"
        wordsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [halo, dot, macLabel, separator, wordsLabel] as [UIView] { surface.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]
        updateFonts()
        updateContent()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: StatusControl, _) in
            control.updateFonts()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var macText: String? { macLabel.isHidden ? nil : macLabel.text }
    var wordsText: String? { wordsLabel.text }
    var tone: RemoteStatus.Tone { status.tone }

    /// Shows a status. A change cross-fades.
    func show(_ status: RemoteStatus) {
        guard status != self.status else { return }
        self.status = status
        if window != nil, let motion { motion.crossFade(surface, duration: PanelTheme.Duration.statusChange) }
        updateContent()
    }

    /// Up to 105% and brighter, and back, once. With Reduce Motion it only brightens.
    func pulse() {
        pulseCount += 1
        guard window != nil, let motion else { return }
        let half = PanelTheme.Duration.pulse / 2
        let grow = !motion.reduceMotion()
        UIView.animate(withDuration: half, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
            self.surface.backgroundColor = PanelTheme.statusSurfacePulsed
            if grow { self.surface.transform = CGAffineTransform(scaleX: PanelTheme.pulseScale, y: PanelTheme.pulseScale) }
        } completion: { _ in
            UIView.animate(withDuration: half, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseIn]) {
                self.surface.backgroundColor = PanelTheme.statusSurface
                self.surface.transform = .identity
            }
        }
    }

    private func updateFonts() {
        let font = PanelTheme.statusFont(traitCollection)
        [macLabel, separator, wordsLabel].forEach { $0.font = font }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private func updateContent() {
        macLabel.text = status.macName
        macLabel.isHidden = isCompact || status.macName == nil
        separator.isHidden = macLabel.isHidden
        wordsLabel.text = status.words
        let color: UIColor = switch status.tone {
        case .ready: PanelTheme.mint
        case .attention: PanelTheme.amber
        case .failure: PanelTheme.red
        case .inactive: PanelTheme.glyph
        }
        dot.backgroundColor = color
        halo.backgroundColor = status.tone == .inactive ? .clear : color.withAlphaComponent(0.15)
        wordsLabel.textColor = switch status.tone {
        case .ready: PanelTheme.text
        case .attention: PanelTheme.amber
        case .failure: PanelTheme.red
        case .inactive: PanelTheme.secondaryText
        }
        accessibilityLabel = status.label
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// The width the bar gave the control last, so its height fits the words wrapped to it.
    private var laidOutWidth: CGFloat?

    override var intrinsicContentSize: CGSize {
        let width = min(contentWidth, laidOutWidth ?? contentWidth)
        return CGSize(width: contentWidth, height: height(atWidth: width))
    }

    /// The width on one line: dot, Mac's name, separator and words.
    private var contentWidth: CGFloat {
        wordsX + ceil(wordsLabel.intrinsicContentSize.width) + 16
    }

    private var wordsX: CGFloat {
        var x: CGFloat = 14 + 8 + 8
        if !macLabel.isHidden {
            x += ceil(macLabel.intrinsicContentSize.width) + 6 + ceil(separator.intrinsicContentSize.width) + 6
        }
        return x
    }

    private func wordsHeight(atWidth width: CGFloat) -> CGFloat {
        let available = max(1, width - wordsX - 16)
        return ceil(wordsLabel.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude)).height)
    }

    private func height(atWidth width: CGFloat) -> CGFloat {
        max(44, wordsHeight(atWidth: width) + 16)
    }

    /// Every status word shows: none is cut off at this width. Measured from
    /// the text itself, whatever the label's line limit.
    var showsAllWords: Bool {
        guard let text = wordsLabel.text, let font = wordsLabel.font else { return true }
        let needed = (text as NSString).boundingRect(
            with: CGSize(width: wordsLabel.bounds.width, height: .greatestFiniteMagnitude),
            options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
        ).height
        let lines = wordsLabel.numberOfLines == 0 ? Int.max : wordsLabel.numberOfLines
        let shownLines = needed / font.lineHeight
        return Double(lines) >= shownLines.rounded(.up)
            && wordsLabel.bounds.height + 0.5 >= ceil(needed)
            && wordsLabel.frame.maxY <= bounds.height + 0.5
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if laidOutWidth != bounds.width {
            laidOutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        let width = min(bounds.width, contentWidth)
        surface.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        surface.center = CGPoint(x: width / 2, y: bounds.height / 2)
        surface.layer.cornerRadius = min(22, bounds.height / 2)
        // A wrapped status keeps the dot and the Mac's name on its first line.
        let textHeight = wordsHeight(atWidth: width)
        let lineHeight = ceil(wordsLabel.font.lineHeight)
        let top = max(0, (bounds.height - textHeight) / 2)
        let firstLineMid = top + lineHeight / 2
        dot.frame = CGRect(x: 14, y: firstLineMid - 4, width: 8, height: 8)
        halo.frame = dot.frame.insetBy(dx: -4, dy: -4)
        var x = dot.frame.maxX + 8
        if !macLabel.isHidden {
            let mac = ceil(macLabel.intrinsicContentSize.width)
            macLabel.frame = CGRect(x: x, y: top, width: min(mac, width - x - 16), height: lineHeight)
            x = macLabel.frame.maxX + 6
            let sep = ceil(separator.intrinsicContentSize.width)
            separator.frame = CGRect(x: x, y: top, width: sep, height: lineHeight)
            x = separator.frame.maxX + 6
        }
        wordsLabel.frame = CGRect(x: x, y: top, width: max(0, width - x - 16), height: textHeight)
    }
}
