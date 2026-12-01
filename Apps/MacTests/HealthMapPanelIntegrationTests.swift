import AppKit
import Foundation
import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("health failure and recovery preserve the panel's captured map and time")
func healthChangesPreserveRenderedMap() async throws {
    let snapshot = WorkspaceMapSnapshot(
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        displays: [
            .init(name: "Studio", workspaces: [
                .init(
                    label: "1",
                    tileDetailsAvailable: true,
                    tiles: [.init(
                        slotID: 7,
                        windowID: 42,
                        appName: "Notes",
                        bundleIdentifier: "com.apple.Notes",
                        frame: .init(x: 0, y: 0, width: 1, height: 1),
                        isFocused: true
                    )],
                    isOnScreen: true,
                    isFullscreenLayout: false
                ),
            ]),
        ]
    )
    let healthSource = TestHealthSource()
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(source: healthSource, clock: clock)
    let panel = WorkspaceMapWindowController(
        source: SinglePanelSnapshot(snapshot: snapshot),
        health: health,
        session: AvailablePanelSession()
    )
    health.statusDidChange = { [weak panel] in panel?.healthDidChange($0) }

    let refresh = try #require(findButton(titled: "Refresh", in: panel.window?.contentView))
    await waitForPanelRender(panel) { refresh.performClick(nil) }
    let capturedEvidence = try panelEvidence(panel)

    health.surfaceOpened(.workspaceMap)
    await healthSource.waitForWorkspaceProbe(count: 1)
    await clock.waitForTicker()
    await healthSource.succeedWorkspaceProbe()
    await healthSource.replyWithAutomaticMode()
    await waitForHealthStatus("Workspace state current", from: health)
    #expect(try panelEvidence(panel) == capturedEvidence)

    await clock.advance(by: .seconds(6))
    await waitForHealthStatus("Workspace state stale", from: health)
    #expect(try panelEvidence(panel) == capturedEvidence)

    await healthSource.succeedWorkspaceProbe()
    await healthSource.replyWithAutomaticMode()
    await waitForHealthStatus("Workspace state current", from: health)
    #expect(try panelEvidence(panel) == capturedEvidence)
}

@MainActor
private func panelEvidence(_ panel: WorkspaceMapWindowController) throws -> [String] {
    let strings = textFields(in: panel.window?.contentView).map(\.stringValue)
    return try [
        #require(strings.first(where: { $0.hasPrefix("Captured ") })),
        #require(strings.first(where: { $0 == "Studio" })),
        #require(strings.first(where: { $0 == "Workspace 1 · On screen" })),
        #require(strings.first(where: { $0 == "Notes" })),
    ]
}

@MainActor
private func waitForPanelRender(
    _ panel: WorkspaceMapWindowController,
    perform action: () -> Void
) async {
    let gate = PanelRenderGate()
    panel.mapDidRender = { [weak panel] in
        panel?.mapDidRender = nil
        gate.finish(rendered: true)
    }
    action()
    #expect(await gate.value(), "Timed out waiting for the workspace panel to render")
}

@MainActor
private final class PanelRenderGate {
    private var result: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?

    init() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.finish(rendered: false)
        }
    }

    func value() async -> Bool {
        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }

    func finish(rendered: Bool) {
        guard result == nil else { return }
        result = rendered
        continuation?.resume(returning: rendered)
        continuation = nil
    }
}

@MainActor
private func findButton(titled title: String, in view: NSView?) -> NSButton? {
    guard let view else { return nil }
    if let button = view as? NSButton, button.title == title { return button }
    return view.subviews.lazy.compactMap { findButton(titled: title, in: $0) }.first
}

@MainActor
private func textFields(in view: NSView?) -> [NSTextField] {
    guard let view else { return [] }
    return (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields)
}

private struct SinglePanelSnapshot: WorkspaceMapSnapshotSource {
    let snapshot: WorkspaceMapSnapshot
    func capture() async throws -> WorkspaceMapSnapshot { snapshot }
}

private struct AvailablePanelSession: WorkspaceMapSessionSource {
    func isAvailable() async -> Bool { true }
}
