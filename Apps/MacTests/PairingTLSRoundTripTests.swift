import AppKit
import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

@MainActor
@Test("pairing redeems over real pinned TLS and a wrong pin sends no invitation secret")
func pairingTLSRoundTripPinsBeforeSecret() async throws {
    let service = "org.spacetap.tests.identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let requests = PairingRequestCounter()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await requests.record()
        guard case let .redeem(device, secret, recoveryCredential) = request else {
            return .rejected(.invalidRequest)
        }
        do {
            let credential = try await authority.redeem(
                invitationSecret: secret,
                device: device,
                recoveryCredential: recoveryCredential
            )
            return .paired(macID: identity.macID, macName: "Test Mac", credential: credential)
        } catch {
            return .rejected(.invalidRequest)
        }
    }
    let port = try await listener.start()
    defer { listener.cancel() }
    let invitation = await authority.createInvitation(
        host: "127.0.0.1", port: port, fingerprint: identity.fingerprint
    )
    let request = PairingWireRequest.redeem(
        device: .init(id: "ipad-1", name: "Desk iPad"),
        invitationSecret: invitation.secret,
        recoveryCredential: .init(value: "prepared-before-redemption")
    )

    let response = try await PairingTLSClient().request(
        request, host: invitation.host, port: invitation.port, pinnedFingerprint: invitation.fingerprint
    )
    guard case let .paired(_, _, credential) = response else {
        Issue.record("Expected the pairing to succeed")
        return
    }
    #expect(await authority.authenticate(deviceID: "ipad-1", credential: credential))

    await #expect(throws: PairingTransportError.invalidPeerIdentity) {
        try await PairingTLSClient().request(
            request, host: invitation.host, port: invitation.port,
            pinnedFingerprint: "seckey-v1-sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        )
    }
    #expect(await requests.count == 1)
}

private actor PairingRequestCounter {
    private(set) var count = 0
    func record() { count += 1 }
}

@MainActor
@Test("authenticated health crosses pinned TLS on an ephemeral test port")
func healthTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.health-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let sessionID = UUID()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        guard case let .health(deviceID, credential, requestID, _, _, _) = request,
              deviceID == "ipad-1", credential.value == "test-credential" else {
            return .rejected(.credentialRejected)
        }
        return .health(
            macID: identity.macID,
            macName: "Test Mac",
            reply: .init(
                requestID: requestID,
                sessionID: sessionID,
                workspace: .observed(remainingMilliseconds: 2_500),
                mode: .report(name: "paused", remainingMilliseconds: 1_500)
            )
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let response = try await PairingTLSClient().request(
        .health(deviceID: "ipad-1", credential: .init(value: "test-credential"), requestID: 7, heldMap: nil),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .health(macID, macName, reply) = response else {
        Issue.record("Expected an authenticated health reply")
        return
    }
    #expect(macID == identity.macID)
    #expect(macName == "Test Mac")
    #expect(reply.requestID == 7)
    #expect(reply.sessionID == sessionID)
}

@MainActor
@Test("revoking an iPad cuts off an authenticated reply already in flight")
func revocationCancelsInFlightReply() async throws {
    let service = "org.spacetap.tests.revoke-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let gate = BlockingHealthReply()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        guard case .health = request else { return .rejected(.invalidRequest) }
        return await gate.waitForRelease()
    }
    let port = try await listener.start()
    defer { listener.cancel() }
    let request = Task {
        try await PairingTLSClient().request(
            .health(deviceID: "ipad-1", credential: .init(value: "credential"), requestID: 1, heldMap: nil),
            host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
        )
    }
    await gate.waitUntilStarted()

    listener.cancelConnections(for: "ipad-1")
    await gate.release()

    await #expect(throws: PairingTransportError.connectionFailed) { try await request.value }
}

private actor BlockingHealthReply {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<PairingWireResponse, Never>?

    func waitForRelease() async -> PairingWireResponse {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        return await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        releaseContinuation?.resume(returning: .rejected(.credentialRejected))
        releaseContinuation = nil
    }
}

@MainActor
@Test("a whole live map larger than a request crosses pinned TLS in one reply")
func mapSizedReplyRoundTrip() async throws {
    let service = "org.spacetap.tests.map-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let sessionID = UUID()
    let apps = (0..<12).map { "Application with a long name \($0)" }
    let map = WorkspaceMap(displays: (0..<3).map { display in
        .init(name: "Display \(display)", workspaces: (0..<12).map { workspace in
            testMap(onScreen: "1", apps: apps).displays[0].workspaces[0].relabelled("\(display)-\(workspace)")
        })
    })
    let update = LiveMapUpdate(version: .init(sessionID: sessionID, revision: 1), map: map)
    #expect(try JSONEncoder().encode(update).count > PairingWireLimits.request)
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        guard case let .health(_, _, requestID, heldMap, _, _) = request, heldMap == nil else {
            return .rejected(.invalidRequest)
        }
        return .health(macID: identity.macID, macName: "Test Mac", reply: .init(
            requestID: requestID,
            sessionID: sessionID,
            workspace: .observed(remainingMilliseconds: 6_000),
            mode: .automatic(remainingMilliseconds: 6_000),
            mapUpdate: update
        ))
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let response = try await PairingTLSClient().request(
        .health(deviceID: "ipad-1", credential: .init(value: "credential"), requestID: 1, heldMap: nil),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .health(_, _, reply) = response else {
        Issue.record("Expected a health reply")
        return
    }
    #expect(reply.mapUpdate == update)
}

@MainActor
@Test("an iPad request keeps the original size limit")
func oversizedRequestIsRefused() async throws {
    let service = "org.spacetap.tests.request-limit.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let requests = PairingRequestCounter()
    let listener = try PairingTLSListener(identity: identity.identity) { _ in
        await requests.record()
        return .rejected(.invalidRequest)
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let oversized = String(repeating: "x", count: PairingWireLimits.request)
    await #expect(throws: PairingTransportError.messageTooLarge) {
        try await PairingTLSClient().request(
            .health(deviceID: oversized, credential: .init(value: "credential"), requestID: 1, heldMap: nil),
            host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
        )
    }
    #expect(await requests.count == 0)
}

private extension WorkspaceMapWorkspace {
    func relabelled(_ label: String) -> Self {
        .init(label: label, tileDetailsAvailable: tileDetailsAvailable, tiles: tiles,
              isOnScreen: isOnScreen, isFullscreenLayout: isFullscreenLayout)
    }
}

@MainActor
@Test("an app icon crosses pinned TLS in one reply")
func iconSizedReplyRoundTrip() async throws {
    let service = "org.spacetap.tests.icon-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let renderer = WorkspaceAppIconRenderer()
    let png = try #require(await renderer.png(
        forBundleAt: URL(filePath: "/System/Applications/Calculator.app"), pixels: AppIconSize.pixels
    ))
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        guard case let .appIcon(_, _, iconKey) = request, iconKey == "icon-v1-calculator" else {
            return .rejected(.iconUnavailable)
        }
        return .appIcon(macID: identity.macID, iconKey: iconKey, png: png)
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let response = try await PairingTLSClient().request(
        .appIcon(deviceID: "ipad-1", credential: .init(value: "credential"), iconKey: "icon-v1-calculator"),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .appIcon(macID, iconKey, received) = response else {
        Issue.record("Expected an icon reply")
        return
    }
    #expect(macID == identity.macID)
    #expect(iconKey == "icon-v1-calculator")
    #expect(received == png)
    let image = try #require(NSBitmapImageRep(data: received))
    #expect(image.pixelsWide == AppIconSize.pixels)
    #expect(image.pixelsHigh == AppIconSize.pixels)
}

@MainActor
@Test("a tap and its reply cross pinned TLS through the Mac's own request handling")
func tapTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.tap-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let sessionID = UUID()
    let update = LiveMapUpdate(version: .init(sessionID: sessionID, revision: 2), map: testMap(onScreen: "2"))
    let received = TapRecorder()
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, _, _, _, _ in .init(requestID: requestID, sessionID: sessionID, workspace: .checking, mode: .unknown) },
            icon: { _ in nil },
            tap: { tap, deviceID in
                await received.record(tap, deviceID)
                return (.confirmed, .init(
                    requestID: tap.requestID, sessionID: sessionID,
                    workspace: .observed(remainingMilliseconds: 6_000), mode: .automatic(remainingMilliseconds: 6_000),
                    map: .verified(version: update.version, remainingMilliseconds: 6_000), mapUpdate: update
                ))
            }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let tap = TapRequest(
        requestID: 9, heldMap: .init(sessionID: sessionID, revision: 1),
        target: .workspace(display: "Studio", label: "2")
    )
    let response = try await PairingTLSClient().request(
        .tap(deviceID: "ipad-1", credential: credential, tap: tap),
        host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
    )
    guard case let .tap(macID, _, outcome, reply) = response else {
        Issue.record("Expected a tap reply")
        return
    }
    #expect(macID == identity.macID)
    #expect(outcome == .confirmed)
    #expect(reply.requestID == 9)
    #expect(reply.mapUpdate == update)
    #expect(await received.taps.map(\.0) == [tap])
    #expect(await received.taps.map(\.1) == ["ipad-1"])
}

@MainActor
@Test("a held health request crosses pinned TLS and is answered when the map changes", .timeLimit(.minutes(1)))
func heldHealthTLSRoundTrip() async throws {
    let service = "org.spacetap.tests.held-identity.\(UUID().uuidString)"
    defer { try? KeychainDataStore(service: service, useDataProtectionKeychain: false).removeAll() }
    let identity = try MacTLSIdentityStore(service: service, useDataProtectionKeychain: false).loadOrCreate()
    let authority = PairingAuthority()
    let invitation = await authority.createInvitation(host: "127.0.0.1", port: 1, fingerprint: identity.fingerprint)
    let credential = try await authority.redeem(
        invitationSecret: invitation.secret, device: .init(id: "ipad-1", name: "Desk iPad"),
        recoveryCredential: .init(value: "recovery")
    )
    let desk = try await WatchedDesk(observerID: "ipad-1")
    defer { desk.health.remoteAccessRevoked(observerID: "ipad-1") }
    let health = desk.health
    let listener = try PairingTLSListener(identity: identity.identity) { request in
        await MacPairingService.respond(
            to: request, authority: authority, macID: identity.macID, macName: "Test Mac",
            health: { requestID, observerID, heldMap, hold, agents in
                await health.remoteHealthRequested(
                    requestID: requestID, observerID: observerID, heldMap: heldMap, hold: hold, agents: agents
                )
            },
            icon: { _ in nil },
            tap: { _, _ in fatalError("no tap") }
        )
    }
    let port = try await listener.start()
    defer { listener.cancel() }

    let response = Task {
        try await PairingTLSClient().request(
            .health(deviceID: "ipad-1", credential: credential, requestID: 3, heldMap: desk.held, hold: HealthHold(shownReply: 2)),
            host: "127.0.0.1", port: port, pinnedFingerprint: identity.fingerprint
        )
    }
    await desk.clock.waitForSleeper(deadline: .seconds(2))
    await desk.startScheduledCheck()
    await desk.source.completeHealthProbe()
    await desk.reader.waitForRead(count: 3)
    await desk.reader.finishRead(with: testMap(onScreen: "2"))

    guard case let .health(macID, _, reply) = try await response.value else {
        Issue.record("Expected a health reply")
        return
    }
    #expect(macID == identity.macID)
    #expect(reply.requestID == 3)
    #expect(reply.holdsRequests)
    #expect(reply.heldMilliseconds == 1_500)
    #expect(reply.mapUpdate?.map == testMap(onScreen: "2"))
}

private actor TapRecorder {
    private(set) var taps: [(TapRequest, String)] = []
    func record(_ tap: TapRequest, _ deviceID: String) { taps.append((tap, deviceID)) }
}
