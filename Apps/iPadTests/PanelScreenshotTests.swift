import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

/// Pictures of the panel drawn from fixture maps, to put beside the
/// reference pictures in docs/design. They are written to build/panel-screenshots
/// in the repository, which git ignores; docs/design/built holds the copies
/// the pull request shows.
enum PanelFixture {
    static let session = UUID()

    private static func app(_ name: String) -> WorkspaceMapApp { .init(name: name, iconKey: "fixture-\(name)") }

    private static func tile(_ name: String, _ slot: UInt64, x: Double, y: Double = 0, width: Double, height: Double = 1, focused: Bool = false) -> WorkspaceMapTile {
        .init(slotID: slot, app: app(name), frame: .init(x: x, y: y, width: width, height: height), isFocused: focused)
    }

    private static func empty(_ label: String) -> WorkspaceMapWorkspace {
        .init(label: label, tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false)
    }

    /// The desk in the reference pictures: a landscape and a portrait display
    /// of the same name, five workspaces in use on one and two on the other.
    static func desk(focus: UInt64 = 11) -> WorkspaceMap {
        WorkspaceMap(displays: [
            .init(id: "display-main", name: "Studio Display", size: .init(width: 2560, height: 1410), workspaces: [
                .init(label: "1", tileDetailsAvailable: true, tiles: [
                    tile("Browser", 11, x: 0, width: 0.5, focused: focus == 11),
                    tile("Terminal", 12, x: 0.5, width: 0.5, focused: focus == 12),
                ], isOnScreen: true, isFullscreenLayout: false),
                .init(label: "2", tileDetailsAvailable: true, tiles: [
                    tile("Chat", 21, x: 0, width: 0.5), tile("Terminal", 22, x: 0.5, width: 0.5),
                ], isOnScreen: false, isFullscreenLayout: false),
                empty("3"),
                .init(label: "4", tileDetailsAvailable: true, tiles: [
                    tile("Calendar", 41, x: 0, width: 0.5), tile("Messages", 42, x: 0.5, width: 0.5),
                ], isOnScreen: false, isFullscreenLayout: false),
                .init(label: "5", tileDetailsAvailable: true, tiles: [
                    tile("Terminal", 51, x: 0, width: 0.5),
                    tile("Browser", 52, x: 0.5, width: 0.5, height: 0.5),
                    tile("Safari", 53, x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                ], isOnScreen: false, isFullscreenLayout: false),
                empty("6"), empty("7"), empty("8"), empty("9"),
                .init(label: "10", tileDetailsAvailable: true, tiles: [tile("Notes", 101, x: 0, width: 1)], isOnScreen: false, isFullscreenLayout: false),
            ]),
            .init(id: "display-side", name: "Studio Display", size: .init(width: 1440, height: 2530), workspaces: [
                .init(label: "1", tileDetailsAvailable: true, tiles: [
                    tile("Messages", 111, x: 0, width: 1, height: 0.5),
                    tile("Calendar", 112, x: 0, y: 0.5, width: 1, height: 0.5),
                ], isOnScreen: true, isFullscreenLayout: false),
                .init(label: "2", tileDetailsAvailable: true, tiles: [tile("Chat", 121, x: 0, width: 1)], isOnScreen: false, isFullscreenLayout: false),
            ] + (3...10).map { empty("\($0)") }),
        ])
    }

    /// Synthetic icons: a coloured rounded square with a symbol, so the
    /// pictures need no app's real icon.
    @MainActor
    static func icon(for key: String) -> UIImage? {
        let looks: [String: (UInt32, String)] = [
            "fixture-Browser": (0x3456D8, "globe"),
            "fixture-Terminal": (0x2B2F36, "apple.terminal"),
            "fixture-Chat": (0xF4F4F2, "bubble.left.and.bubble.right"),
            "fixture-Calendar": (0xFFFFFF, "calendar"),
            "fixture-Messages": (0x34C759, "message.fill"),
            "fixture-Safari": (0x1E90FF, "safari"),
            "fixture-Notes": (0xFFD60A, "note.text"),
        ]
        guard let (color, symbol) = looks[key] else { return nil }
        let side: CGFloat = 128
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let background = UIColor(hex: color)
            background.setFill()
            UIBezierPath(roundedRect: CGRect(x: 4, y: 4, width: side - 8, height: side - 8), cornerRadius: 28).fill()
            let light = color == 0xF4F4F2 || color == 0xFFFFFF || color == 0xFFD60A
            let configuration = UIImage.SymbolConfiguration(pointSize: 60, weight: .semibold)
            let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(light ? .black : .white, renderingMode: .alwaysOriginal)
            if let image {
                let size = image.size
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            }
        }
    }
}

@MainActor
struct HostedPanel {
    let window: UIWindow
    let panel: WorkspaceViewController

    init(width: CGFloat, height: CGFloat = 834) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = .dark
        panel = WorkspaceViewController()
        panel.stayAwake = StayAwake { _ in }
        window.rootViewController = panel
        window.isHidden = false
        panel.liveMap.icon = { PanelFixture.icon(for: $0) }
        panel.liveMap.sleepFor = { _ in }
        window.layoutIfNeeded()
    }

    func show(_ status: RemoteStatus, map: LiveMapPresentation, taps: TapAvailability) {
        panel.showStatus(status)
        panel.showMap(map)
        panel.showTaps(taps)
        window.layoutIfNeeded()
    }

    /// Waits for entrances and fades to settle, then draws the window. A
    /// busy simulator can stretch them, so it waits for them to end rather
    /// than for a fixed time.
    func picture(named name: String) async throws -> UIImage {
        func settled(_ view: UIView) -> Bool {
            (view.layer.animationKeys()?.isEmpty ?? true) && view.subviews.allSatisfy(settled)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        try await Task.sleep(for: .milliseconds(500))
        while !settled(window) || panel.liveMap.collectionView.visibleCells.contains(where: { $0.alpha < 1 }) {
            guard ContinuousClock.now < deadline else {
                Issue.record("The panel was still animating when its picture was due")
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "build/panel-screenshots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.pngData()).write(to: folder.appending(path: "\(name).png"))
        return image
    }

    func close() { window.isHidden = true }
}

private let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

@MainActor
@Test("pictures of the two-display desk at 1194, 375 and 320 points", arguments: [1194.0, 375, 320])
func deskPictures(width: Double) async throws {
    let hosted = try HostedPanel(width: width)
    defer { hosted.close() }
    hosted.show(ready, map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    let image = try await hosted.picture(named: "panel-\(Int(width))")
    #expect(image.size == CGSize(width: width, height: 834))
    expectTargetsFit(hosted.panel.liveMap, in: hosted.window)
}

@MainActor
@Test("pictures of a slow tap, Switch failed, Spaceman paused and Mac locked at 375 points")
func statePictures() async throws {
    let slow = try HostedPanel(width: 375)
    defer { slow.close() }
    slow.show(ready, map: .shown(PanelFixture.desk()), taps: .init(enabled: false, pending: .tile(display: "display-main", label: "4", slotID: 42)))
    try await slow.picture(named: "panel-state-slow-tap")

    let failed = try HostedPanel(width: 375)
    defer { failed.close() }
    failed.show(.init(macName: "MacBook", words: "Switch failed", tone: .failure), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    try await failed.picture(named: "panel-state-switch-failed")

    let paused = try HostedPanel(width: 375)
    defer { paused.close() }
    paused.show(.init(macName: "MacBook", words: "Spaceman paused", tone: .attention), map: .shown(PanelFixture.desk()), taps: .init(enabled: false))
    try await paused.picture(named: "panel-state-paused")

    let locked = try HostedPanel(width: 375)
    defer { locked.close() }
    locked.show(.init(macName: "MacBook", words: "Mac locked", tone: .inactive), map: .hidden, taps: .init(enabled: false))
    try await locked.picture(named: "panel-state-locked")
    #expect(!locked.panel.lockedView.isHidden)
    #expect(locked.panel.previousWorkspace.isHidden)
}

/// Draws one card on the panel's background, without a whole panel: a card
/// cell laid out the way the map lays it out at a width.
@MainActor
private func cardPicture(named name: String, width: CGFloat, workspace: String, taps: TapAvailability) async throws -> WorkspaceCardCell {
    let cards = LiveMapCards(map: PanelFixture.desk())
    let layout = LiveMapLayout(width: width, cards: cards)
    let card = try #require(cards.groups[0].cards.first { $0.label == workspace })
    let cardLayout = try #require(layout.cards[card.id])
    let margin = layout.metrics.margin
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    window.frame = CGRect(x: 0, y: 0, width: cardLayout.frame.width + 2 * margin, height: cardLayout.frame.height + 2 * margin)
    window.overrideUserInterfaceStyle = .dark
    window.backgroundColor = PanelTheme.background
    let cell = WorkspaceCardCell(frame: CGRect(origin: CGPoint(x: margin, y: margin), size: cardLayout.frame.size))
    window.addSubview(cell)
    window.isHidden = false
    let attributes = LiveMapLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = cell.frame
    attributes.card = cardLayout
    attributes.widthClass = layout.widthClass
    attributes.cornerRadius = layout.metrics.cornerRadius
    attributes.tileCornerRadius = layout.metrics.tileCornerRadius
    cell.apply(attributes)
    cell.configure(card, icon: { PanelFixture.icon(for: $0) }, taps: taps, presses: nil, motion: PanelMotion())
    window.layoutIfNeeded()
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "build/panel-screenshots")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try #require(image.pngData()).write(to: folder.appending(path: "\(name).png"))
    return cell
}

@MainActor
@Test("a picture of a card whose header's tap is pending, at 1194 points")
func pendingHeaderPicture() async throws {
    let pending = TapAvailability(enabled: false, pending: .workspace(display: "display-main", label: "2"))
    let cell = try await cardPicture(named: "card-pending-header-1194", width: 1194, workspace: "2", taps: pending)
    let header = cell.headerControl
    let layout = try #require(cell.cardLayout)
    let inHeader = layout.headerTintFrame.offsetBy(dx: -layout.headerFrame.minX, dy: -layout.headerFrame.minY)
    // The target keeps its whole frame; only the inset tint shows the colour.
    #expect(header.frame == layout.headerFrame)
    #expect(header.backgroundColor == nil)
    #expect(header.tintFrame == inHeader)
    #expect(header.tintCornerRadius == layout.headerTintCornerRadius)
    #expect(header.tintFill == PanelTheme.pendingHeader)
    // The label sits on the tint's middle, not the header's.
    #expect(abs(header.label.frame.midY - inHeader.midY) < 0.5)

    // Pressed wears the same shape, and nothing at rest.
    let card = try #require(cell.card)
    cell.configure(card, icon: { _ in nil }, taps: .init(enabled: true), presses: nil, motion: PanelMotion())
    #expect(header.tintFill == nil)
    header.sendActions(for: .touchDown)
    #expect(header.isPressed)
    #expect(header.tintFill == PanelTheme.headerPressed)
    #expect(header.tintFrame == inHeader)
    #expect(header.backgroundColor == nil)
    // A cancelled press and a lifted finger both leave nothing behind.
    header.cancelPress()
    #expect(header.tintFill == nil)
    header.sendActions(for: .touchDown)
    #expect(header.tintFill == PanelTheme.headerPressed)
    header.sendActions(for: .touchUpInside)
    #expect(!header.isPressed)
    #expect(header.tintFill == nil)
}

@MainActor
@Test("at an accessibility text size the header's tint keeps its gaps and its label and dot sit on its middle")
func headerTintAtAccessibilitySize() throws {
    let cards = LiveMapCards(map: PanelFixture.desk())
    // In a bare window, so the text size reaches the header; no panel.
    let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    window.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
    window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
    let header = LiveMapHeadingControl()
    window.addSubview(header)
    window.isHidden = false
    window.layoutIfNeeded()
    let height = LiveMapHeadingControl.height(for: header.traitCollection)
    #expect(height > LiveMapLayout.minimumTarget)
    let layout = LiveMapLayout(width: 1194, cards: cards, headerHeight: height, accessibilityText: true)
    // Workspace 1 is on screen: at this size its marker is the dot.
    let card = try #require(cards.groups[0].cards.first { $0.label == "1" })
    let cardLayout = try #require(layout.cards[card.id])
    header.configure(card, slim: cardLayout.isSlim)
    header.place(in: cardLayout.headerFrame)
    let tint = cardLayout.headerTintFrame.offsetBy(dx: -cardLayout.headerFrame.minX, dy: -cardLayout.headerFrame.minY)
    header.placeTint(in: tint, cornerRadius: cardLayout.headerTintCornerRadius)
    header.layoutIfNeeded()
    #expect(header.label.font.pointSize > 22)
    #expect(header.bounds.height == height)
    #expect(header.showsOnScreenDot)
    #expect(abs(header.label.frame.midY - tint.midY) < 0.5)
    #expect(abs(header.dotFrame.midY - tint.midY) < 0.5)
    #expect(header.label.frame.minY >= 0 && header.label.frame.maxY <= header.bounds.height)
}
