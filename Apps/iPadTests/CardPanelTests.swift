import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

@MainActor
@Test("at 1194, 375 and 320 points every tile sits at its frame on its card, within a point", arguments: [1194.0, 375, 320])
func tilesSitAtTheirFrames(width: Double) throws {
    let hosted = try HostedPanel(width: width)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    let map = hosted.panel.liveMap
    let layout = try #require(map.currentLayout)
    #expect(layout.widthClass == (width >= 900 ? .wide : .compact))
    var checked = 0
    for card in map.cards?.cards ?? [] {
        // Scroll the card into view so its cell exists.
        let cardLayout = try #require(layout.cards[card.id])
        map.collectionView.scrollRectToVisible(cardLayout.frame, animated: false)
        map.collectionView.layoutIfNeeded()
        let cell = try #require(map.card(forID: card.id))
        let diagram = cell.diagram.frame
        #expect(abs(diagram.width - cardLayout.diagramFrame.width) < 1 && abs(diagram.height - cardLayout.diagramFrame.height) < 1)
        for view in cell.tileViews {
            let expected = CGRect(
                x: view.tile.frame.x * diagram.width, y: view.tile.frame.y * diagram.height,
                width: view.tile.frame.width * diagram.width, height: view.tile.frame.height * diagram.height
            ).insetBy(dx: 1.5, dy: 1.5)
            let actual = view.frame
            #expect(abs(actual.minX - expected.minX) < 1 && abs(actual.minY - expected.minY) < 1, "\(view.tile.accessibilityLabel)")
            #expect(abs(actual.width - expected.width) < 1 && abs(actual.height - expected.height) < 1, "\(view.tile.accessibilityLabel)")
            // The icon sits in the middle of its tile.
            if !view.showsNameLabel {
                #expect(abs(view.iconFrame.midX - view.bounds.midX) < 1 && abs(view.iconFrame.midY - view.bounds.midY) < 1)
            }
            #expect(view.showsIcon)
            #expect(view.showsNameLabel == (width >= 500 && view.bounds.width >= 66 && view.bounds.height >= 74))
            checked += 1
        }
    }
    #expect(checked == 13)
}

@MainActor
@Test("the on-screen card and the focused tile are marked, and the empty line lists the right labels")
func markersAndEmptyLine() throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk(focus: 12)), taps: .init(enabled: true))
    let map = hosted.panel.liveMap
    let one = try #require(map.card(forWorkspace: "1", onDisplay: "display-main"))
    #expect(one.showsOnScreenOutline)
    #expect(one.headerControl.showsOnScreenWords)
    #expect(one.tileViews.map(\.tile.isFocused) == [false, true])
    #expect(one.tileViews[1].accessibilityLabel == "Workspace 1, Terminal, 2 of 2, right, focused")
    let two = try #require(map.card(forWorkspace: "2", onDisplay: "display-main"))
    #expect(!two.showsOnScreenOutline)
    #expect(!two.headerControl.showsOnScreenWords && !two.headerControl.showsOnScreenDot)
    // One outline per display.
    let outlined = map.collectionView.visibleCells.compactMap { $0 as? WorkspaceCardCell }.filter(\.showsOnScreenOutline)
    #expect(Set(outlined.compactMap(\.card?.displayID)) == ["display-main", "display-side"])
    #expect(outlined.count == 2)

    let main = try #require(map.emptyLine(onDisplay: "display-main"))
    #expect(main.controls.map(\.label.text) == ["3", "6", "7", "8", "9"])
    #expect(main.controls.allSatisfy { $0.accessibilityTraits.contains(.button) && $0.bounds.width >= 44 && $0.bounds.height >= 44 })
    #expect(main.controls.first?.accessibilityLabel == "Workspace 3")
    let side = try #require(map.emptyLine(onDisplay: "display-side"))
    #expect(side.controls.map(\.label.text) == (3...10).map(String.init))
    expectTargetsFit(map, in: hosted.window)
}

@MainActor
@Test("view-only labels on the empty line are plain text, and view-only cards say so on a wide enough card")
func viewOnlyEmptyLine() throws {
    let (window, view) = try hostedMapView(width: 834)
    defer { window.isHidden = true }
    let map = WorkspaceMap(displays: [.init(id: "display-side", name: "Side", size: .init(width: 1920, height: 1080), workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [], isOnScreen: true, isFullscreenLayout: false, acceptsTaps: false),
        .init(label: "2", tileDetailsAvailable: false, tiles: [], isOnScreen: false, isFullscreenLayout: false, acceptsTaps: false),
        .init(label: "3", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false, acceptsTaps: false),
        .init(label: "D", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: true),
    ])])
    view.show(LiveMapCards(map: map))
    view.showTaps(.init(enabled: true))
    view.layoutIfNeeded()
    let line = try #require(view.emptyLine(onDisplay: "display-side"))
    let three = try #require(line.controls.first)
    #expect(three.tapTarget == nil)
    #expect(three.accessibilityLabel == "Workspace 3, View only")
    #expect(three.accessibilityTraits.contains(.notEnabled))
    #expect(!three.accessibilityTraits.contains(.button))
    #expect(line.controls.last?.tapTarget == .workspace(display: "display-side", label: "D"))
    let two = try #require(view.card(forWorkspace: "2"))
    #expect(two.headerControl.showsViewOnlyWords)
    #expect(two.headerControl.accessibilityLabel == "Workspace 2, View only")
    #expect(two.headerControl.accessibilityTraits.contains(.notEnabled))
    // An on-screen view-only card shows On screen, which says more.
    #expect(view.card(forWorkspace: "1")?.headerControl.showsOnScreenWords == true)
}

@MainActor
@Test("VoiceOver reads display names as headings, card headers as buttons with their markers, then tiles and the empty line")
func voiceOverStructure() throws {
    let hosted = try HostedPanel(width: 1194)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    let map = hosted.panel.liveMap
    let heading = try #require(map.heading(forDisplay: "display-main"))
    #expect(heading.accessibilityLabel == "Studio Display")
    #expect(heading.accessibilityTraits.contains(.header))
    let one = try #require(map.card(forWorkspace: "1", onDisplay: "display-main"))
    #expect(one.headerControl.accessibilityLabel == "Workspace 1, On screen")
    #expect(one.headerControl.accessibilityTraits.contains(.button))
    let elements = try #require(one.contentView.accessibilityElements as? [NSObject])
    #expect(elements.first === one.headerControl)
    #expect(Array(elements.dropFirst()) == one.tileViews)
    let line = try #require(map.emptyLine(onDisplay: "display-main"))
    let lineElements = try #require(line.contentView.accessibilityElements as? [NSObject])
    #expect((lineElements.first as? UILabel)?.text == "Empty")
    #expect(Array(lineElements.dropFirst()) == line.controls)
}

@MainActor
@Test("the status control shows the dot, the Mac's name and the words in their tone; compact widths drop the name; VoiceOver reads the joined label")
func statusControlShowsTone() throws {
    let wide = try HostedPanel(width: 834)
    defer { wide.close() }
    let paused = RemoteStatus(macName: "MacBook", words: "Spaceman paused", tone: .attention)
    wide.show(paused, map: .shown(PanelFixture.desk()), taps: .init(enabled: false))
    let control = wide.panel.statusControl
    #expect(control.macText == "MacBook")
    #expect(control.wordsText == "Spaceman paused")
    #expect(control.tone == .attention)
    #expect(control.accessibilityLabel == "MacBook · Spaceman paused")
    #expect(control.bounds.height >= 44)

    let narrow = try HostedPanel(width: 375)
    defer { narrow.close() }
    narrow.show(.init(macName: "MacBook", words: "Switch failed", tone: .failure), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    #expect(narrow.panel.statusControl.macText == nil)
    #expect(narrow.panel.statusControl.wordsText == "Switch failed")
    #expect(narrow.panel.statusControl.accessibilityLabel == "MacBook · Switch failed")
}

@MainActor
@Test("the top bar stays in place while the map scrolls, and the panel has no navigation title")
func topBarStaysPut() throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    let panel = hosted.panel
    #expect(panel.navigationController == nil)
    #expect(hosted.window.rootViewController === panel)
    let before = panel.statusControl.convert(panel.statusControl.bounds, to: hosted.window)
    let previous = panel.previousWorkspace.convert(panel.previousWorkspace.bounds, to: hosted.window)
    let collection = panel.liveMap.collectionView
    #expect(collection.contentSize.height > collection.bounds.height)
    collection.contentOffset.y = 300
    hosted.window.layoutIfNeeded()
    #expect(panel.statusControl.convert(panel.statusControl.bounds, to: hosted.window) == before)
    #expect(panel.previousWorkspace.convert(panel.previousWorkspace.bounds, to: hosted.window) == previous)
    #expect(before.maxY <= panel.liveMap.convert(panel.liveMap.bounds, to: hosted.window).minY)
}

@MainActor
@Test("Mac locked shows the lock and its words, with no map and no Previous Workspace")
func macLockedScreen() throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    hosted.show(.init(macName: "MacBook", words: "Mac locked", tone: .inactive), map: .hidden, taps: .init(enabled: false))
    let panel = hosted.panel
    #expect(!panel.lockedView.isHidden)
    #expect(panel.lockedView.accessibilityLabel == "Mac locked. The map comes back when you unlock.")
    #expect(panel.liveMap.isHidden)
    #expect(panel.previousWorkspace.isHidden)
    #expect(panel.statusControl.wordsText == "Mac locked")

    hosted.show(.init(macName: "MacBook", words: "Ready", tone: .ready), map: .shown(PanelFixture.desk()), taps: .init(enabled: true))
    #expect(panel.lockedView.isHidden)
    #expect(!panel.liveMap.isHidden)
    #expect(!panel.previousWorkspace.isHidden)
}

@MainActor
@Test("the longest statuses wrap rather than lose words at 320 and 375 points, and at the largest text", arguments: [320.0, 375])
func longStatusesWrap(width: Double) throws {
    for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
        let hosted = try HostedPanel(width: width)
        defer { hosted.close() }
        hosted.window.traitOverrides.preferredContentSizeCategory = size
        for words in [
            "Mac connected · workspace state stale",
            "Workspace state current · tiling mode unknown",
            "Local Network access denied · Enable Space Tap in Settings",
        ] {
            hosted.show(.init(macName: "MacBook", words: words, tone: .attention), map: .shown(PanelFixture.desk()), taps: .init())
            hosted.window.layoutIfNeeded()
            hosted.window.layoutIfNeeded()
            let control = hosted.panel.statusControl
            #expect(control.wordsText == words)
            #expect(control.showsAllWords, "\(words) at \(width) points, \(size.rawValue)")
            let frame = control.convert(control.bounds, to: hosted.window)
            let previous = hosted.panel.previousWorkspace.convert(hosted.panel.previousWorkspace.bounds, to: hosted.window)
            let map = hosted.panel.liveMap.convert(hosted.panel.liveMap.bounds, to: hosted.window)
            #expect(frame.maxX <= previous.minX)
            #expect(frame.maxY <= map.minY)
        }
    }
}
