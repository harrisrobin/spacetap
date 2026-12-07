import Foundation
import SpaceTapCore
import Testing
import UIKit
@testable import SpaceTap

private let session = UUID()

private func iconMap() -> LiveMapUpdate {
    let notes = WorkspaceMapApp(name: "Notes", iconKey: "icon-notes")
    let mail = WorkspaceMapApp(name: "Mail", iconKey: "icon-mail")
    let map = WorkspaceMap(displays: [.init(name: "Studio", workspaces: [
        .init(label: "1", tileDetailsAvailable: true, tiles: [
            .init(slotID: 1, app: notes, frame: .init(x: 0, y: 0, width: 1.0 / 3.0, height: 1), isFocused: false),
            .init(slotID: 2, app: notes, frame: .init(x: 1.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1), isFocused: false),
            .init(slotID: 3, app: mail, frame: .init(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1), isFocused: false),
            .init(slotID: 4, app: nil, frame: .init(x: 0, y: 0.5, width: 1, height: 0.5), isFocused: false),
        ], isOnScreen: true, isFullscreenLayout: false),
    ])])
    return LiveMapUpdate(version: .init(sessionID: session, revision: 1), map: map)
}

@MainActor
private func makeIconPNG() -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
        UIColor.systemOrange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    }
}

@MainActor
private func temporaryIconCache() -> (AppIconCache, URL) {
    let directory = FileManager.default.temporaryDirectory.appending(path: "icons-\(UUID().uuidString)")
    return (AppIconCache(directory: directory), directory)
}

@MainActor
private final class ArrivalRecorder {
    private(set) var keys: Set<String> = []
    private var waiters: [(String, CheckedContinuation<Void, Never>)] = []

    func record(_ arrived: Set<String>) {
        keys.formUnion(arrived)
        let ready = waiters.filter { keys.contains($0.0) }
        waiters.removeAll { keys.contains($0.0) }
        ready.forEach { $0.1.resume() }
    }

    func waitFor(_ key: String) async {
        if keys.contains(key) { return }
        await withCheckedContinuation { waiters.append((key, $0)) }
    }
}

@MainActor
@Test("tiles show the app's initial until its icon arrives, and a failed fetch keeps the initial until the next activation", .timeLimit(.minutes(1)))
func iconsReplaceInitials() async throws {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let (icons, directory) = temporaryIconCache()
    defer { try? FileManager.default.removeItem(at: directory) }
    let arrivals = ArrivalRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: StatusRecorder(), icons: icons, attemptTimeout: .seconds(600))
    controller.iconsDidArrive = { arrivals.record($0) }
    let png = makeIconPNG()
    await sender.answerIcons { key in
        key == "icon-notes"
            ? .appIcon(macID: "mac-1", iconKey: key, png: png)
            : .rejected(.iconUnavailable)
    }
    let (window, view) = try hostedMapView(width: 600)
    defer { window.isHidden = true }
    view.icon = { icons.image(for: $0) }
    let cards = LiveMapCards(map: iconMap().map)

    view.show(cards)
    view.layoutIfNeeded()
    #expect(try #require(view.card(forWorkspace: "1")).tileViews.map(\.showsIcon) == [false, false, false, false])

    controller.start()
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, iconMap()))
    await arrivals.waitFor("icon-notes")
    await sender.waitForIconRequests(2)
    view.iconsArrived(arrivals.keys)
    view.layoutIfNeeded()
    // Both Notes windows show its icon; Mail keeps its initial; the unavailable
    // window keeps its neutral placeholder.
    let card = try #require(view.card(forWorkspace: "1"))
    #expect(card.tileViews.map(\.showsIcon) == [true, true, false, false])
    #expect(card.tileViews.map(\.tile.initial) == ["N", "N", "M", nil])

    // Further heartbeats in the same activation ask for nothing again.
    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: verifiedResponse(requestID: 2, iconMap(), sending: false))
    await clock.advance(to: .seconds(6))
    await sender.waitForRequests(3)
    #expect(await sender.iconRequests.sorted() == ["icon-mail", "icon-notes"])

    // The next activation retries only the icon still missing.
    controller.stop()
    controller.start()
    await sender.waitForRequests(4)
    await sender.succeedRequest(4, response: verifiedResponse(requestID: 4, iconMap(), sending: false))
    await sender.waitForIconRequests(3)
    #expect(await sender.iconRequests.sorted() == ["icon-mail", "icon-mail", "icon-notes"])
    controller.stop()
}

@MainActor
@Test("icons stay cached across launches and revoked access clears them", .timeLimit(.minutes(1)))
func iconCacheLifetime() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let (icons, directory) = temporaryIconCache()
    defer { try? FileManager.default.removeItem(at: directory) }
    let arrivals = ArrivalRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: StatusRecorder(), icons: icons, attemptTimeout: .seconds(600))
    controller.iconsDidArrive = { arrivals.record($0) }
    let png = makeIconPNG()
    await sender.answerIcons { key in .appIcon(macID: "mac-1", iconKey: key, png: png) }

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, iconMap()))
    await arrivals.waitFor("icon-mail")
    await arrivals.waitFor("icon-notes")

    // A later launch reads the same cache from disk.
    #expect(AppIconCache(directory: directory).image(for: "icon-notes") != nil)

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: .rejected(.credentialRejected))
    let maps = MapRecorder()
    controller.mapDidChange = { maps.record($0) }
    await waitUntil { icons.image(for: "icon-notes") == nil }
    #expect(AppIconCache(directory: directory).image(for: "icon-notes") == nil)
}

@MainActor
@Test("a stalled icon request never holds up the health poll", .timeLimit(.minutes(1)))
func stalledIconDoesNotDelayHealth() async {
    let clock = TestRemoteHealthClock()
    let sender = ControlledHealthSender()
    let (icons, directory) = temporaryIconCache()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = StatusRecorder()
    let controller = makeController(clock: clock, sender: sender, recorder: recorder, icons: icons, attemptTimeout: .seconds(600))
    await sender.answerIcons { _ in
        try await Task.sleep(for: .seconds(3_600))
        throw CancellationError()
    }

    controller.start()
    defer { controller.stop() }
    await sender.waitForRequests(1)
    await clock.waitForSleep(at: .seconds(3))
    await sender.succeedRequest(1, response: verifiedResponse(requestID: 1, iconMap()))
    await sender.waitForIconRequests(1)

    await clock.advance(to: .seconds(3))
    await sender.waitForRequests(2)
    await sender.succeedRequest(2, response: verifiedResponse(requestID: 2, iconMap(), sending: false))
    await recorder.waitFor("MacBook · Ready", count: 2)
    #expect(await sender.iconRequests.count == 1)
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for condition")
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Test("an icon key that is not a plain token is never written to disk")
func unsafeIconKeysAreRefused() throws {
    let (icons, directory) = temporaryIconCache()
    defer { try? FileManager.default.removeItem(at: directory) }
    let escaped = directory.deletingLastPathComponent().appending(path: "x.png")
    defer { try? FileManager.default.removeItem(at: escaped) }
    let png = makeIconPNG()

    #expect(!icons.store(png, for: "../x"))
    #expect(!icons.store(png, for: "a/b"))
    #expect(!icons.store(png, for: ""))
    #expect(!FileManager.default.fileExists(atPath: escaped.path))
    #expect(icons.store(png, for: "icon-v1-ok_key"))
}
