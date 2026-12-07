import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

private let notesBundle = URL(filePath: "/Applications/Notes.app")
private let secretBundle = URL(filePath: "/Applications/Secret.app")

@MainActor
private func watchedHealth(
    reader: TestMapReader, renderer: TestIconRenderer, session: TestSessionSource = TestSessionSource()
) async -> (SpacemanHealthPresentation, TestHealthClock) {
    let clock = TestHealthClock()
    let health = SpacemanHealthPresentation(
        source: TestHealthSource(), clock: clock, mapReader: reader, session: session, iconRenderer: renderer
    )
    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    // The Mac knows where Secret's icon lives, but Secret is in no tile.
    await reader.finishRead(
        with: testMap(onScreen: "1", apps: ["Notes"]),
        iconSources: ["icon-Notes": notesBundle, "icon-Secret": secretBundle]
    )
    await waitForFinishedMapReads(1, in: health)
    return (health, clock)
}

@MainActor
@Test("the Mac serves an icon only for a key in its current map, at one fixed size", .timeLimit(.minutes(1)))
func iconsOnlyForCurrentMap() async {
    let reader = TestMapReader()
    let renderer = TestIconRenderer()
    let (health, _) = await watchedHealth(reader: reader, renderer: renderer)
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    #expect(await health.appIconRequested(iconKey: "icon-Notes") == Data("icon of Notes.app".utf8))
    #expect(await health.appIconRequested(iconKey: "icon-Secret") == nil)
    #expect(await health.appIconRequested(iconKey: "icon-Unknown") == nil)
    let rendered = await renderer.rendered
    #expect(rendered.map(\.bundle) == [notesBundle])
    #expect(rendered.map(\.pixels) == [AppIconSize.pixels])
}

@MainActor
@Test("a locked Mac serves no icons", .timeLimit(.minutes(1)))
func lockedMacServesNoIcons() async {
    let reader = TestMapReader()
    let session = TestSessionSource()
    let (health, _) = await watchedHealth(reader: reader, renderer: TestIconRenderer(), session: session)
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    await session.setLocked(true)
    #expect(await health.appIconRequested(iconKey: "icon-Notes") == nil)
    await session.setLocked(false)
    // Unlocking alone does not bring back what the Mac knew before the lock.
    #expect(await health.appIconRequested(iconKey: "icon-Notes") == nil)
}

@MainActor
@Test("asking for icons does not keep a watch alive", .timeLimit(.minutes(1)))
func iconRequestsDoNotRenewDemand() async {
    let reader = TestMapReader()
    let (health, clock) = await watchedHealth(reader: reader, renderer: TestIconRenderer())
    defer { health.remoteAccessRevoked(observerID: "ipad") }

    for instant in [Duration.seconds(2), .seconds(4), .milliseconds(5_999)] {
        await clock.advance(to: instant)
        _ = await health.appIconRequested(iconKey: "icon-Notes")
    }
    await clock.advance(to: .seconds(6))
    // Let the demand expiry that fired at six seconds land first.
    try? await Task.sleep(for: .milliseconds(100))
    await clock.advance(to: .seconds(7))
    // The watch ended at six seconds, so the next health request starts a new
    // one with its own immediate read.
    _ = await health.remoteHealthRequested(requestID: 2, observerID: "ipad")
    await reader.waitForRead(count: 2)
    #expect(await reader.sharedLiveStates == [false, false])
}
