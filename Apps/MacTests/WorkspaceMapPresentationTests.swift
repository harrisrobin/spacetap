import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@Test("empty workspace presentation distinguishes known and unavailable details")
func emptyWorkspacePresentation() {
    let known = WorkspaceMapWorkspace(label: "1", tileDetailsAvailable: true, tiles: [], isOnScreen: false, isFullscreenLayout: false)
    let unavailable = WorkspaceMapWorkspace(label: "2", tileDetailsAvailable: false, tiles: [], isOnScreen: false, isFullscreenLayout: false)

    #expect(WorkspaceMapPresentation.emptyDetail(known) == "No tiled windows")
    #expect(WorkspaceMapPresentation.emptyDetail(unavailable) == "Tile details unavailable")
}

@Test("unavailable presentation offers Retry")
func unavailablePresentation() {
    #expect(WorkspaceMapPresentation.unavailableTitle == "Workspace map unavailable")
    #expect(WorkspaceMapPresentation.retryTitle == "Retry")
}

@Test("failed refresh presentation keeps the original capture timestamp")
func failedRefreshPresentation() {
    let capture = WorkspaceMapSnapshot(capturedAt: Date(timeIntervalSince1970: 1_800_000_000), displays: [])
    let successful = WorkspaceMapPresentation.header(capture, refreshFailed: false)
    let failed = WorkspaceMapPresentation.header(capture, refreshFailed: true)

    #expect(successful.hasPrefix("Captured "))
    #expect(failed == successful.replacing("Captured ", with: "Refresh failed · showing capture from "))
}

@Test("fullscreen presentation keeps every stacked tile inspectable")
func fullscreenPresentation() {
    let notes = WorkspaceMapApp(name: "Notes", bundleIdentifier: nil)
    let first = WorkspaceMapTile(slotID: 11, app: notes, frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false)
    let second = WorkspaceMapTile(slotID: 12, app: notes, frame: .init(x: 0, y: 0, width: 1, height: 1), isFocused: false)
    #expect([first, second].map(WorkspaceMapPresentation.fullscreenTileLabel) == ["Notes · Slot 11", "Notes · Slot 12"])
}

@Test("kernel process start time is available in milliseconds without LaunchServices")
func kernelProcessStartTime() throws {
    let started = try #require(processStartMilliseconds(ProcessInfo.processInfo.processIdentifier))
    let now = UInt64(Date().timeIntervalSince1970 * 1_000)
    try #require(started <= now)
    #expect(now - started < 3_600_000)
}
