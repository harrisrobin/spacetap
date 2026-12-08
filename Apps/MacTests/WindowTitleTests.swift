import Foundation
import SpaceTapCore
import Synchronization
import Testing
@testable import SpaceTapCompanion

/// Window titles the test chooses. Records which windows were asked about and
/// can hold an answer back, as a busy app would.
nonisolated final class FakeTitleReader: WindowTitleReading {
    private struct State {
        var titles: [UInt32: String] = [:]
        var asked: [Set<PhysicalWindowIdentity>] = []
        var holding = false
        var held: [CheckedContinuation<Void, Never>] = []
        var on = true
    }

    private let state = Mutex(State())
    var availability: WindowTitleAvailability { state.withLock { $0.on } ? .on : .off }

    /// Turns titles on or off, as the owner's setting does.
    func setOn(_ on: Bool) { state.withLock { $0.on = on } }

    var asked: [Set<PhysicalWindowIdentity>] { state.withLock { $0.asked } }

    func setTitles(_ titles: [UInt32: String]) { state.withLock { $0.titles = titles } }

    func hold() { state.withLock { $0.holding = true } }

    func release() {
        let held = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.holding = false
            defer { state.held = [] }
            return state.held
        }
        held.forEach { $0.resume() }
    }

    func titles(of windows: Set<PhysicalWindowIdentity>) async -> [PhysicalWindowIdentity: String] {
        // Like the real reader, a read checks the setting as it starts.
        let (on, holding) = state.withLock { state -> (Bool, Bool) in
            state.asked.append(windows)
            return (state.on, state.holding)
        }
        guard on else { return [:] }
        if holding {
            await withCheckedContinuation { continuation in state.withLock { $0.held.append(continuation) } }
        }
        let titles = state.withLock { $0.titles }
        return Dictionary(uniqueKeysWithValues: windows.compactMap { window in titles[window.windowID].map { (window, $0) } })
    }
}

/// Whether the reader made any Accessibility call, by the seams it calls.
nonisolated final class AccessibilityCalls: Sendable {
    let trustChecks = Atomic(0)
    let reads = Atomic(0)
}

@Test("titles off, or without the permission, make no Accessibility call; on and granted, each app is read once")
func accessibilityCallsOnlyWhenOnAndGranted() async {
    let calls = AccessibilityCalls()
    var reader = AccessibilityWindowTitles(
        isOn: { false },
        isTrusted: { calls.trustChecks.add(1, ordering: .relaxed); return true },
        hasWindowNumber: { true },
        read: { _, _ in calls.reads.add(1, ordering: .relaxed); return [:] }
    )
    let windows: Set<PhysicalWindowIdentity> = [
        .init(app: .init(pid: 7, launchedAt: 1), windowID: 1), .init(app: .init(pid: 7, launchedAt: 1), windowID: 3),
        .init(app: .init(pid: 9, launchedAt: 1), windowID: 5),
    ]
    #expect(reader.availability == .off)
    #expect(await reader.titles(of: windows).isEmpty)
    #expect(calls.trustChecks.load(ordering: .relaxed) == 0 && calls.reads.load(ordering: .relaxed) == 0)

    reader.isOn = { true }
    reader.isTrusted = { calls.trustChecks.add(1, ordering: .relaxed); return false }
    #expect(reader.availability == .needsPermission)
    #expect(await reader.titles(of: windows).isEmpty)
    #expect(calls.reads.load(ordering: .relaxed) == 0)

    reader.hasWindowNumber = { false }
    #expect(reader.availability == .unavailable)

    reader.hasWindowNumber = { true }
    reader.isTrusted = { true }
    reader.read = { pid, numbers in
        calls.reads.add(1, ordering: .relaxed)
        return pid == 7 ? Dictionary(uniqueKeysWithValues: numbers.map { ($0, "Window \($0)") }) : [:]
    }
    let titles = await reader.titles(of: windows)
    #expect(calls.reads.load(ordering: .relaxed) == 2)
    #expect(titles[.init(app: .init(pid: 7, launchedAt: 1), windowID: 3)] == "Window 3")
    #expect(titles.count == 2)
}

@Test("a title is trimmed, loses a trailing “ - App name”, and is cut to 80 characters")
func titlesAreCleaned() {
    #expect(WindowTitle.clean("  Trip to Lisbon - Browser ", appName: "Browser") == "Trip to Lisbon")
    #expect(WindowTitle.clean("Browser", appName: "Browser") == "Browser")
    #expect(WindowTitle.clean("design · Acme — Chat", appName: "Chat") == "design · Acme")
    #expect(WindowTitle.clean("   ", appName: "Chat") == nil)
    let long = WindowTitle.clean(String(repeating: "a", count: 100), appName: nil)
    #expect(long?.count == 80 && long?.hasSuffix("…") == true)
}

@MainActor
private func titledDesk(_ reader: FakeTitleReader) async -> AgentDesk {
    var desk = await AgentDesk(titleReader: reader)
    _ = await desk.ask()
    return desk
}

/// The terminal's two windows (1 and 3) as the map shows them.
private func titles(_ map: WorkspaceMap?) -> [String] {
    (map?.displays ?? []).flatMap(\.workspaces).flatMap { workspace in
        workspace.tiles.map { "\(workspace.label) \($0.appName): \($0.title ?? "–")" }
    }
}

@MainActor
@Test("titles go only to windows of an app with two or more windows on the map, and ride the map", .timeLimit(.minutes(1)))
func titlesRideTheMap() async throws {
    let reader = FakeTitleReader()
    reader.setTitles([1: "auth - api - Terminal", 2: "Trip to Lisbon - Browser", 3: "checkout - web"])
    let desk = await titledDesk(reader)
    defer { desk.finish() }
    await desk.waitForAgents { titles($0.currentMap?.map).contains("1 Terminal: auth - api") }
    // The browser has one window on the map: it is not asked about.
    #expect(reader.asked.last == [
        PhysicalWindowIdentity(app: AgentDeskFixture.terminal, windowID: 1), PhysicalWindowIdentity(app: AgentDeskFixture.terminal, windowID: 3),
    ])
    #expect(titles(desk.health.currentMap?.map) == ["1 Terminal: auth - api", "1 Browser: –", "2 Terminal: checkout - web"])
}

@MainActor
@Test("a title read never delays a map reply: a late title arrives with the next map", .timeLimit(.minutes(1)))
func lateTitlesFollow() async throws {
    let reader = FakeTitleReader()
    reader.hold()
    reader.setTitles([1: "auth - api", 3: "checkout - web"])
    var desk = await AgentDesk(titleReader: reader)
    defer { desk.finish() }
    let first = await desk.ask()
    #expect(first.mapUpdate != nil)
    #expect(titles(first.mapUpdate?.map).allSatisfy { $0.hasSuffix("–") })
    let version = desk.health.currentMap?.version
    reader.release()
    await desk.waitForAgents { $0.currentMap?.version != version }
    let next = await desk.ask()
    #expect(titles(next.mapUpdate?.map).first == "1 Terminal: auth - api")
}

@MainActor
@Test("a title that changes reaches the map at the next map read, which the 3-second check starts", .timeLimit(.minutes(1)))
func changedTitleFollowsTheCheck() async throws {
    let reader = FakeTitleReader()
    reader.setTitles([1: "auth - api", 3: "checkout - web"])
    let desk = await titledDesk(reader)
    defer { desk.finish() }
    await desk.waitForAgents { titles($0.currentMap?.map).first == "1 Terminal: auth - api" }
    reader.setTitles([1: "migrate - api", 3: "checkout - web"])
    await desk.clock.advance(to: .seconds(3))
    await desk.reader.waitForRead(count: 2)
    await desk.reader.finishRead(with: AgentDeskFixture.map(), evidence: AgentDeskFixture.evidence())
    await desk.waitForAgents { titles($0.currentMap?.map).first == "1 Terminal: migrate - api" }
}

@MainActor
@Test("with titles, each terminal window's mark covers only the agents of the session its title names", .timeLimit(.minutes(1)))
func marksFollowTitles() async throws {
    let reader = FakeTitleReader()
    reader.setTitles([1: "auth - api", 3: "Somewhere else"])
    let desk = await titledDesk(reader)
    defer { desk.finish() }
    await desk.waitForAgents { titles($0.currentMap?.map).first == "1 Terminal: auth - api" }
    await desk.send(AgentDeskFixture.report(
        [sourceAgent("a", .waiting), sourceAgent("w", .failed)],
        windowTitles: ["auth - api": ["a"], "checkout - web": ["w"]]
    ))
    // Window 1 shows api's session; window 3's title places nothing, so it carries nothing.
    #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: 1 waiting", "1 Browser: –", "2 Terminal: –"])

    reader.setTitles([1: "auth - api", 3: "checkout - web"])
    desk.health.windowTitleSettingChanged()
    await desk.waitForAgents { marks($0.currentMap?.map).last == "2 Terminal: 1 failed" }
    #expect(marks(desk.health.currentMap?.map).first == "1 Terminal: 1 waiting")

    // A jump to the web agent goes to the window that shows it.
    #expect(desk.health.jumpTarget(forAgentKey: "w")?.window.windowID == 3)
    #expect(desk.health.jumpTarget(forAgentKey: "a")?.window.windowID == 1)
}

@MainActor
@Test("when no window's title names a session, every window of the terminal carries the mark", .timeLimit(.minutes(1)))
func unplacedTitlesMarkEveryWindow() async throws {
    let reader = FakeTitleReader()
    reader.setTitles([1: "Somewhere", 3: "Elsewhere"])
    let desk = await titledDesk(reader)
    defer { desk.finish() }
    await desk.waitForAgents { titles($0.currentMap?.map).first == "1 Terminal: Somewhere" }
    await desk.send(AgentDeskFixture.report([sourceAgent("a", .waiting)], windowTitles: ["auth - api": ["a"]]))
    #expect(marks(desk.health.currentMap?.map) == ["1 Terminal: 1 waiting", "1 Browser: –", "2 Terminal: 1 waiting"])
}

@MainActor
@Test("titles turned off while a read is in flight never reach the map", .timeLimit(.minutes(1)))
func titlesOffDropsAReadInFlight() async throws {
    let reader = FakeTitleReader()
    reader.setTitles([1: "auth - api", 3: "checkout - web"])
    reader.hold()
    let desk = await titledDesk(reader)
    defer { desk.finish() }
    await desk.waitForAgents { _ in reader.asked.count == 1 }
    // The owner turns titles off while the first read still waits on an app.
    reader.setOn(false)
    desk.health.windowTitleSettingChanged()
    await desk.health.titleSettingPublish?.value
    let version = desk.health.currentMap?.version
    // The read that was in flight comes back with titles; it must be dropped.
    // The queued read starts only once that result has been handled, so
    // when it has finished, the dropped one has had every chance to land.
    reader.release()
    await desk.waitForAgents { _ in reader.asked.count == 2 }
    await desk.waitForAgents { $0.titleReadTask == nil && !$0.titleReadQueued }
    #expect(titles(desk.health.currentMap?.map).allSatisfy { $0.hasSuffix("–") })
    #expect(desk.health.currentMap?.version == version)
}
