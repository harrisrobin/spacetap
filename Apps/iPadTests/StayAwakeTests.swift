import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

@MainActor
@Test("the iPad stays awake only while the panel is the active scene with an undimmed map; anything else restores auto-lock at once")
func idleTimerFollowsTheMap() throws {
    let hosted = try HostedPanel(width: 375)
    defer { hosted.close() }
    let panel = hosted.panel
    var calls: [Bool] = []
    panel.setIdleTimerDisabled = { calls.append($0) }
    let map = PanelFixture.desk()
    let ready = RemoteStatus(macName: "MacBook", words: "Ready", tone: .ready)

    // Shown, but the scene is not yet active.
    hosted.show(ready, map: .shown(map), taps: .init(enabled: true))
    #expect(!panel.idleTimerDisabled)

    panel.panelBecameActive()
    #expect(panel.idleTimerDisabled)
    #expect(calls == [true])

    // Dimmed: auto-lock works again.
    hosted.show(.init(macName: "MacBook", words: "Mac not responding", tone: .attention), map: .dimmed(map), taps: .init())
    #expect(!panel.idleTimerDisabled)
    hosted.show(ready, map: .shown(map), taps: .init(enabled: true))
    #expect(panel.idleTimerDisabled)

    // Hidden: Mac locked.
    hosted.show(.init(macName: "MacBook", words: "Mac locked", tone: .inactive), map: .hidden, taps: .init())
    #expect(!panel.idleTimerDisabled)
    hosted.show(ready, map: .shown(map), taps: .init(enabled: true))
    #expect(panel.idleTimerDisabled)

    // No longer foreground-active, then in the background.
    panel.panelWillResignActive()
    #expect(!panel.idleTimerDisabled)
    panel.panelBecameActive()
    #expect(panel.idleTimerDisabled)
    panel.panelEnteredBackground()
    #expect(!panel.idleTimerDisabled)
    #expect(calls == [true, false, true, false, true, false, true, false])
}
