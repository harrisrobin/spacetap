import Foundation
import SpaceTapCore
import UIKit

@MainActor
final class RemoteHealthController {
    private let pairing: SavedPairing
    private var state: RemoteHealthState
    private var pollingTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    /// The request 100 ms after a reply from a Mac that holds requests.
    private var followUpTask: Task<Void, Never>?
    /// The last health reply said the Mac holds requests. Until one does, and
    /// after any request that got no reply, the iPad polls every 3 seconds.
    private var macHolds = false
    private var nextRequestID: UInt64 = 1
    private var generation = 0
    private let recovery: PairingConnectionFlow
    /// Taps go straight to one endpoint through this, never through the
    /// recovery flow, which may try more than one.
    private let sender: any PairingRequestSending
    private let fallback: PairingConnectionEndpoint
    private var resolvedEndpoint: PairingConnectionEndpoint
    private let nowProvider: @Sendable () -> Duration
    private let sleepUntil: @Sendable (Duration) async throws -> Void
    private var explicitStatus: RemoteStatus?
    private var publishedMap: LiveMapPresentation = .hidden
    private var publishedAgents: AgentConsoleState = .absent
    private let icons: AppIconCache?
    private var iconsAskedThisActivation: Set<String> = []
    private var iconQueue: [String] = []
    private var iconTask: Task<Void, Never>?
    private var tapTask: Task<Void, Never>?
    private var nameTask: Task<Void, Never>?
    private var nameTimeoutTask: Task<Void, Never>?
    /// The newest naming request: only its answer is taken in.
    private var latestNameRequest: UInt64?
    private var tapTimeoutTask: Task<Void, Never>?
    private var moveTask: Task<Void, Never>?
    private var moveTimeoutTask: Task<Void, Never>?
    private var publishedMoved: MovedNotice?
    private var publishedTaps = TapAvailability()
    /// How long the iPad waits for a tap's answer before calling it unconfirmed.
    private let tapWait: Duration
    /// The status to show; its label is what VoiceOver reads.
    var statusDidChange: (RemoteStatus) -> Void
    var tapsDidChange: (TapAvailability) -> Void = { _ in }
    /// “Moved Safari to 4” with Undo, or nil when it goes.
    var movedDidChange: (MovedNotice?) -> Void = { _ in }
    /// Speaks an outcome label to VoiceOver when it appears.
    var announce: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    var mapDidChange: (LiveMapPresentation) -> Void = { _ in }
    /// The agent console: absent, or the list and whether it is stale.
    var agentsDidChange: (AgentConsoleState) -> Void = { _ in }
    /// What the owner turned on in the Mac companion for the console.
    var consoleDidChange: (ConsoleFeatures) -> Void = { _ in }
    /// The followed agent's last lines. Memory only.
    var linesDidChange: (AgentLinesState) -> Void = { _ in }
    private var publishedConsole: ConsoleFeatures = .off
    /// The agent whose lines the console asks for.
    private var linesAgent: String?
    private var linesTask: Task<Void, Never>?
    private var shownLines: AgentLinesState = .none
    /// The ask whose answer is out, with its exchange and its deadline.
    var answerDidChange: (String?) -> Void = { _ in }
    private var answering: String?
    private var answerTask: Task<Void, Never>?
    private var answerTimeoutTask: Task<Void, Never>?
    var iconsDidArrive: (Set<String>) -> Void = { _ in }
    var credentialWasRejected: () -> Void
    var identityChanged: () -> Void

    convenience init(
        pairing: SavedPairing,
        icons: AppIconCache?,
        statusDidChange: @escaping (RemoteStatus) -> Void,
        credentialWasRejected: @escaping () -> Void,
        identityChanged: @escaping () -> Void
    ) {
        let origin = ContinuousClock.now
        self.init(
            pairing: pairing,
            sender: PairingTLSClient(),
            discovery: BonjourPairingDiscovery(),
            now: { origin.duration(to: .now) },
            sleepUntil: { try await ContinuousClock().sleep(until: origin.advanced(by: $0)) },
            icons: icons,
            statusDidChange: statusDidChange,
            credentialWasRejected: credentialWasRejected,
            identityChanged: identityChanged
        )
    }

    init(
        pairing: SavedPairing,
        sender: any PairingRequestSending,
        discovery: any PairingPeerDiscovering,
        now: @escaping @Sendable () -> Duration,
        sleepUntil: @escaping @Sendable (Duration) async throws -> Void,
        icons: AppIconCache? = nil,
        attemptTimeout: Duration = .seconds(2),
        attemptsOnClock: Bool = false,
        tapWait: Duration = .seconds(4),
        statusDidChange: @escaping (RemoteStatus) -> Void,
        credentialWasRejected: @escaping () -> Void,
        identityChanged: @escaping () -> Void
    ) {
        self.pairing = pairing
        self.icons = icons
        self.tapWait = tapWait
        let fallback = PairingConnectionEndpoint.hostPort(host: pairing.host, port: pairing.port)
        self.fallback = fallback
        resolvedEndpoint = fallback
        // Attempt timeouts run on the continuous clock unless a test asks for
        // them on its own clock.
        let attemptSleep: (@Sendable (Duration) async throws -> Void)? = attemptsOnClock ? sleepUntil : nil
        recovery = PairingConnectionFlow(
            discovery: discovery, sender: sender, attemptTimeout: attemptTimeout, sleepUntil: attemptSleep
        )
        self.sender = sender
        nowProvider = now
        self.sleepUntil = sleepUntil
        state = RemoteHealthState(macName: pairing.macName)
        self.statusDidChange = statusDidChange
        self.credentialWasRejected = credentialWasRejected
        self.identityChanged = identityChanged
    }

    func start() {
        stop()
        generation += 1
        let currentGeneration = generation
        // The live map survives backgrounding within a launch; the link and
        // evidence start over and must be verified by a fresh reply.
        state = RemoteHealthState(macName: pairing.macName, heldMap: state.heldMap)
        // Each activation starts on the poll until a reply says the Mac holds.
        macHolds = false
        explicitStatus = nil
        // Each activation asks once more for icons that are still missing.
        iconsAskedThisActivation = []
        state.connectionStarted(at: now)
        publishAndScheduleDeadline(generation: currentGeneration)
        pollingTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.generation == currentGeneration {
                self.requestHealth(generation: currentGeneration, fromPoll: true)
                do { try await self.sleepUntil(self.now + .seconds(3)) }
                catch { return }
            }
        }
    }

    func stop() {
        generation += 1
        // A tap pending when the panel leaves the foreground ends without a label.
        if state.pendingTap != nil { state.tapDropped() }
        if state.pendingMove != nil { state.moveDropped() }
        moveTask?.cancel()
        moveTimeoutTask?.cancel()
        moveTask = nil
        moveTimeoutTask = nil
        tapTask?.cancel()
        tapTimeoutTask?.cancel()
        nameTask?.cancel()
        nameTask = nil
        nameTimeoutTask?.cancel()
        nameTimeoutTask = nil
        tapTask = nil
        tapTimeoutTask = nil
        answerTask?.cancel()
        answerTimeoutTask?.cancel()
        finishAnswer()
        publishTaps()
        pollingTask?.cancel()
        deadlineTask?.cancel()
        requestTask?.cancel()
        followUpTask?.cancel()
        iconTask?.cancel()
        // The panel left the screen: it forgets every line it was shown.
        linesTask?.cancel()
        linesTask = nil
        publishLines(.none)
        pollingTask = nil
        deadlineTask = nil
        requestTask = nil
        followUpTask = nil
        iconTask = nil
        iconQueue = []
    }

    /// Asks for health unless a request is already out: there is never more
    /// than one. The 3-second poll keeps calling this while a Mac holds
    /// requests too, so a broken chain of follow-ups cannot stop the link.
    /// `atOnce` leaves the hold off, for a question that needs its answer now.
    private func requestHealth(generation: Int, atOnce: Bool = false, fromPoll: Bool = false) {
        // The poll keeps going while a tap waits: a slow tap must never let
        // the link's 6-second deadline pass.
        guard requestTask == nil else { return }
        // A follow-up already due keeps the 100 ms after a reply.
        if fromPoll, followUpTask != nil { return }
        followUpTask?.cancel()
        followUpTask = nil
        let requestID = nextRequestID
        nextRequestID += 1
        let hold = macHolds && !atOnce ? HealthHold(shownReply: state.shownReplyID) : nil
        requestTask = Task { [weak self, pairing] in
            defer { self?.requestFinished(generation: generation) }
            guard let self, self.generation == generation else { return }
            let request = PairingWireRequest.health(
                deviceID: pairing.deviceID,
                credential: pairing.credential,
                requestID: requestID,
                heldMap: self.state.heldMapVersion,
                hold: hold,
                agents: self.state.agentAsk
            )
            do {
                let result = try await self.recovery.requestResolved(
                    request,
                    preferred: self.resolvedEndpoint,
                    fallback: self.fallback,
                    pinnedFingerprint: pairing.fingerprint,
                    now: self.nowProvider
                )
                guard self.generation == generation else { return }
                self.resolvedEndpoint = result.endpoint
                self.receive(result.response, evidenceAnchor: result.sentAt, generation: generation)
            } catch PairingTransportError.localNetworkDenied {
                guard self.generation == generation else { return }
                self.macHolds = false
                let status = RemoteStatus(macName: nil, words: "Local Network access denied · Enable Space Tap in Settings", tone: .attention)
                self.explicitStatus = status
                self.statusDidChange(status)
            } catch PairingTransportError.invalidPeerIdentity {
                guard self.generation == generation else { return }
                self.stop()
                self.forgetMap()
                self.identityChanged()
            } catch PairingTransportError.connectionFailed {
                guard self.generation == generation else { return }
                self.macHolds = false
                self.state.connectionFailed()
                self.publishAndScheduleDeadline(generation: generation)
            } catch {
                // Silence ages the last authenticated reply; the next scheduled
                // request retries, without a hold, as before held requests.
                guard self.generation == generation else { return }
                self.macHolds = false
            }
        }
    }

    /// Sends one tap, once, to the endpoint the health poll last reached. It is
    /// never sent again: an answer that does not arrive in time is unconfirmed.
    func tap(_ target: TapTarget) {
        guard tapTask == nil, state.tapsEnabled(at: now) else { return }
        let currentGeneration = generation
        let request = TapRequest(requestID: nextRequestID, heldMap: state.heldMapVersion, target: target, agents: state.agentAsk)
        nextRequestID += 1
        state.tapBegan(target)
        publishAndScheduleDeadline(generation: currentGeneration)
        let endpoint = resolvedEndpoint
        tapTask = Task { [weak self, pairing, sender] in
            do {
                let exchange = try await sender.exchange(
                    .tap(deviceID: pairing.deviceID, credential: pairing.credential, tap: request),
                    endpoint: endpoint,
                    pinnedFingerprint: pairing.fingerprint,
                    now: { .zero }
                )
                self?.tapAnswered(exchange.response, generation: currentGeneration)
            } catch {
                guard !Task.isCancelled else { return }
                self?.tapUnanswered(generation: currentGeneration)
            }
        }
        let deadline = now + tapWait
        tapTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) }
            catch { return }
            self.tapUnanswered(generation: currentGeneration)
        }
    }

    /// Names a workspace, or takes its name away. It is no tap: it works
    /// whenever the panel shows a map, and its reply carries the new map.
    func nameWorkspace(display: String, label: String, name: String?) {
        guard state.heldMap != nil else { return }
        let currentGeneration = generation
        let request = WorkspaceNameRequest(
            requestID: nextRequestID, heldMap: state.heldMapVersion, display: display, label: label,
            name: name.flatMap(WorkspaceName.clean), agents: state.agentAsk
        )
        nextRequestID += 1
        latestNameRequest = request.requestID
        let endpoint = resolvedEndpoint
        // A newer name replaces an older one still out: cancelling reaches its exchange.
        nameTask?.cancel()
        nameTimeoutTask?.cancel()
        nameTask = Task { [weak self, pairing, sender] in
            let response = try? await sender.exchange(
                .nameWorkspace(deviceID: pairing.deviceID, credential: pairing.credential, request: request),
                endpoint: endpoint, pinnedFingerprint: pairing.fingerprint, now: { .zero }
            ).response
            guard !Task.isCancelled else { return }
            self?.nameAnswered(response, requestID: request.requestID, generation: currentGeneration)
        }
        // An answer that takes longer than a tap's is given up on; health shows what happened.
        let deadline = now + tapWait
        nameTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) } catch { return }
            guard self.latestNameRequest == request.requestID, self.nameTask != nil else { return }
            self.nameTask?.cancel()
            self.nameAnswered(nil, requestID: request.requestID, generation: currentGeneration)
        }
    }

    private func nameAnswered(_ response: PairingWireResponse?, requestID: UInt64, generation: Int) {
        // Only the newest naming request's answer is taken in; an older one
        // arriving late would show a name the owner has since replaced.
        guard self.generation == generation, requestID == latestNameRequest else { return }
        nameTask = nil
        nameTimeoutTask?.cancel()
        nameTimeoutTask = nil
        switch response {
        case let .workspaceNamed(macID, _, _, reply)? where macID == pairing.macID:
            explicitStatus = nil
            // Built after the name was kept, so no older than a health reply in flight.
            state.received(reply, requestStartedAt: nil, isTapReply: true, at: now)
            publishAndScheduleDeadline(generation: generation)
        case .rejected(.credentialRejected)?:
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            requestHealth(generation: generation, atOnce: true)
        }
    }

    private func tapAnswered(_ response: PairingWireResponse, generation: Int) {
        guard self.generation == generation, tapTask != nil else { return }
        finishTap()
        switch response {
        case let .tap(macID, _, outcome, reply) where macID == pairing.macID:
            explicitStatus = nil
            // The reply was built after the Mac watched for the result, so its
            // evidence is anchored when it arrives, not when the tap was sent.
            state.received(reply, requestStartedAt: nil, isTapReply: true, at: now)
            state.tapEnded(outcome, at: now)
            publishAndScheduleDeadline(generation: generation)
            announceOutcome()
        case .rejected(.credentialRejected):
            state.tapEnded(.switchFailed, at: now)
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            state.tapEnded(.switchUnconfirmed, at: now)
            publishAndScheduleDeadline(generation: generation)
            announceOutcome()
            requestHealth(generation: generation, atOnce: true)
        }
    }

    private func announceOutcome() {
        if let label = state.outcomeLabel(at: now) { announce(label) }
    }

    /// No answer within the wait, or the exchange failed: nothing is sent
    /// again, and the iPad asks for health at once to see what happened.
    private func tapUnanswered(generation: Int) {
        guard self.generation == generation, tapTask != nil else { return }
        tapTask?.cancel()
        finishTap()
        state.tapEnded(.switchUnconfirmed, at: now)
        publishAndScheduleDeadline(generation: generation)
        announceOutcome()
        requestHealth(generation: generation, atOnce: true)
    }

    private func finishTap() {
        tapTask = nil
        tapTimeoutTask?.cancel()
        tapTimeoutTask = nil
    }

    private func publishTaps() {
        // A pending move keeps its tile's pending look, like a tap.
        let pending = state.pendingTap ?? state.pendingMove?.tile.map { TapTarget.tile(display: $0.display, label: $0.label, slotID: $0.slotID) }
        let taps = TapAvailability(enabled: state.tapsEnabled(at: now), pending: pending)
        guard taps != publishedTaps else { return }
        publishedTaps = taps
        tapsDidChange(taps)
    }

    /// A health request is out. Tests wait on it; the panel never shows it.
    var isAskingForHealth: Bool { requestTask != nil }

    private func requestFinished(generation: Int) {
        guard self.generation == generation else { return }
        requestTask = nil
    }

    private func receive(_ response: PairingWireResponse, evidenceAnchor: Duration, generation: Int) {
        guard self.generation == generation else { return }
        switch response {
        case let .health(macID, _, reply) where macID == pairing.macID:
            explicitStatus = nil
            state.received(reply, requestStartedAt: evidenceAnchor, at: now)
            publishAndScheduleDeadline(generation: generation)
            macHolds = reply.holdsRequests
            if macHolds { askAgainSoon(generation: generation) }
        case .rejected(.credentialRejected):
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            macHolds = false
        }
    }

    /// A Mac that holds requests is asked again 100 ms after each reply.
    private func askAgainSoon(generation: Int) {
        followUpTask?.cancel()
        let deadline = now + HealthHold.followUp
        followUpTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) }
            catch { return }
            guard self.generation == generation else { return }
            self.followUpTask = nil
            // The request this follows has finished by now: its reply is in.
            self.requestHealth(generation: generation)
        }
    }

    private func publishAndScheduleDeadline(generation: Int) {
        let instant = now
        statusDidChange(explicitStatus ?? state.status(at: instant))
        let map = state.map(at: instant)
        if map != publishedMap {
            publishedMap = map
            mapDidChange(map)
        }
        let agents = state.agents(at: instant)
        if agents != publishedAgents {
            publishedAgents = agents
            agentsDidChange(agents)
        }
        let console = state.consoleFeatures(at: instant)
        if console != publishedConsole {
            publishedConsole = console
            consoleDidChange(console)
        }
        publishTaps()
        let moved = state.movedNotice(at: instant)
        if moved != publishedMoved {
            publishedMoved = moved
            movedDidChange(moved)
        }
        updateLinesFollow(generation: generation)
        requestMissingIcons(generation: generation)
        deadlineTask?.cancel()
        guard let deadline = state.nextDeadline(after: instant) else { return }
        deadlineTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) }
            catch { return }
            guard self.generation == generation else { return }
            self.publishAndScheduleDeadline(generation: generation)
        }
    }

    /// Nothing of the Mac's layout outlives revoked access or a changed identity.
    private func forgetMap() {
        state = RemoteHealthState(macName: pairing.macName)
        publishTaps()
        publishedMap = .hidden
        icons?.removeAll()
        mapDidChange(.hidden)
        publishedAgents = .absent
        agentsDidChange(.absent)
        publishedConsole = .off
        consoleDidChange(.off)
        publishLines(.none)
    }

    // MARK: Answers

    /// Sends the owner's answer to one ask, once, to the endpoint the health
    /// poll last reached. It needs **Ready** and goes one at a time. An ask
    /// that is gone by then says “Already answered”.
    func answer(_ askID: String, _ answer: AskAnswer) {
        guard answering == nil, state.tapsEnabled(at: now) else { return }
        let currentGeneration = generation
        let request = AskAnswerRequest(
            requestID: nextRequestID, askID: askID, answer: answer, heldMap: state.heldMapVersion, agents: state.agentAsk
        )
        nextRequestID += 1
        answering = askID
        answerDidChange(askID)
        let endpoint = resolvedEndpoint
        answerTask = Task { [weak self, pairing, sender] in
            let response = try? await sender.exchange(
                .answerAsk(deviceID: pairing.deviceID, credential: pairing.credential, request: request),
                endpoint: endpoint, pinnedFingerprint: pairing.fingerprint, now: { .zero }
            ).response
            guard !Task.isCancelled else { return }
            self?.answerArrived(response, askID: askID, generation: currentGeneration)
        }
        let deadline = now + tapWait
        answerTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) } catch { return }
            guard self.answering == askID else { return }
            self.answerTask?.cancel()
            self.answerArrived(nil, askID: askID, generation: currentGeneration)
        }
    }

    private func answerArrived(_ response: PairingWireResponse?, askID: String, generation: Int) {
        guard self.generation == generation, answering == askID else { return }
        finishAnswer()
        switch response {
        case let .askAnswered(macID, _, outcome, reply)? where macID == pairing.macID:
            explicitStatus = nil
            // Built after the answer was passed on, so no older than a health reply in flight.
            state.received(reply, requestStartedAt: nil, isTapReply: true, at: now)
            state.answerEnded(outcome, at: now)
            publishAndScheduleDeadline(generation: generation)
            announceOutcome()
        case .rejected(.credentialRejected)?:
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            // Nothing is sent again: the next health reply shows whether the ask is still there.
            requestHealth(generation: generation, atOnce: true)
        }
    }

    private func finishAnswer() {
        answerTask = nil
        answerTimeoutTask?.cancel()
        answerTimeoutTask = nil
        guard answering != nil else { return }
        answering = nil
        answerDidChange(nil)
    }

    // MARK: Last lines

    /// The console asks for this agent's lines, or for none.
    func followLines(of agentID: String?) {
        guard agentID != linesAgent else { return }
        linesAgent = agentID
        linesTask?.cancel()
        linesTask = nil
        if shownLines.lines(for: agentID) == nil { publishLines(.none) }
        updateLinesFollow(generation: generation)
    }

    private func publishLines(_ lines: AgentLinesState) {
        guard lines != shownLines else { return }
        shownLines = lines
        linesDidChange(lines)
    }

    /// Lines are asked for only while the panel is on screen, the owner has
    /// them on, an agent is followed and the status is **Ready**. Without
    /// the setting, or with the console gone, the panel forgets them.
    private func updateLinesFollow(generation: Int) {
        guard self.generation == generation else { return }
        let instant = now
        guard publishedConsole.lastLines, let agentID = linesAgent else {
            linesTask?.cancel()
            linesTask = nil
            publishLines(.none)
            return
        }
        guard pollingTask != nil, state.isReady(at: instant) else {
            linesTask?.cancel()
            linesTask = nil
            return
        }
        guard linesTask == nil else { return }
        linesTask = Task { [weak self] in
            await self?.followLines(agentID, generation: generation)
        }
    }

    /// One held request after another, each answered when the lines change
    /// or the wait ends, on its own connection beside the health exchange.
    private func followLines(_ agentID: String, generation: Int) async {
        defer { if self.generation == generation, linesAgent == agentID, !Task.isCancelled { linesTask = nil } }
        while !Task.isCancelled, self.generation == generation, linesAgent == agentID {
            let held = shownLines.lines(for: agentID).map(LastLines.digest)
            let request = PairingWireRequest.lastLines(
                deviceID: pairing.deviceID, credential: pairing.credential,
                request: LastLinesRequest(agentID: agentID, held: held)
            )
            let response = try? await sender.exchange(
                request, endpoint: resolvedEndpoint, pinnedFingerprint: pairing.fingerprint, now: { .zero }
            ).response
            guard !Task.isCancelled, self.generation == generation, linesAgent == agentID else { return }
            var pause = HealthHold.followUp
            switch response {
            case let .lastLines(macID, reply)? where macID == pairing.macID && reply.agentID == agentID:
                switch reply.state {
                case .lines:
                    publishLines(.lines(agentID: agentID, reply.lines))
                case .off:
                    // The Mac's next health reply says so too and ends this.
                    publishLines(.none)
                    pause = .seconds(1)
                case .unavailable:
                    pause = .seconds(1)
                }
            case .rejected(.credentialRejected)?:
                return
            default:
                pause = .seconds(1)
            }
            do { try await sleepUntil(now + pause) } catch { return }
            // Only while Ready: otherwise the next health reply starts it again.
            guard state.isReady(at: now), publishedConsole.lastLines else { return }
        }
    }

    /// Icons travel on their own requests, one at a time, beside the health
    /// poll: they never take its place, delay it or count as watching.
    private func requestMissingIcons(generation: Int) {
        guard let icons, let map = state.heldMap?.map else { return }
        let keys = map.displays.flatMap(\.workspaces).flatMap(\.tiles).compactMap { $0.app?.iconKey }
        for key in keys where !iconsAskedThisActivation.contains(key) && !icons.contains(key) {
            iconsAskedThisActivation.insert(key)
            iconQueue.append(key)
        }
        guard iconTask == nil, !iconQueue.isEmpty else { return }
        iconTask = Task { [weak self, pairing] in
            while let self, self.generation == generation, !self.iconQueue.isEmpty {
                let key = self.iconQueue.removeFirst()
                let response = try? await self.recovery.requestResolved(
                    .appIcon(deviceID: pairing.deviceID, credential: pairing.credential, iconKey: key),
                    preferred: self.resolvedEndpoint,
                    fallback: self.fallback,
                    pinnedFingerprint: pairing.fingerprint,
                    now: self.nowProvider
                ).response
                guard self.generation == generation else { return }
                // A failed fetch keeps the initial until the next activation asks again.
                if case let .appIcon(macID, iconKey, png) = response,
                   macID == pairing.macID, iconKey == key, icons.store(png, for: key) {
                    self.iconsDidArrive([key])
                }
            }
            if let self, self.generation == generation { self.iconTask = nil }
        }
    }

    private var now: Duration { nowProvider() }

    /// The clock the panel's evidence runs on, for the agents' ages.
    var clockNow: Duration { nowProvider() }
}

// MARK: Moves

extension RemoteHealthController {
    /// Whether a tile can lift right now.
    var movesEnabled: Bool { state.movesEnabled(at: clockNow) }

    /// Sends one **move**, once, to the endpoint the health poll last reached,
    /// exactly as a tap is sent: never again, and unconfirmed when no answer
    /// arrives in time.
    func move(_ tile: MoveTile, to destination: MoveDestination, appName: String) {
        guard state.movesEnabled(at: clockNow) else { return }
        send(.tile(tile, to: destination), appName: appName)
    }

    /// Sends the Undo of the move the notice shows; the notice goes at once.
    /// False when it cannot go now: the panel is not **Ready**, or a tap or move is pending.
    @discardableResult
    func undoMove() -> Bool {
        guard let notice = state.movedNotice(at: clockNow), state.tapsEnabled(at: clockNow), moveTask == nil else { return false }
        send(.undo(token: notice.undo), appName: notice.appName)
        return true
    }

    private func send(_ subject: MoveSubject, appName: String) {
        guard moveTask == nil else { return }
        let generation = self.generation
        let request = MoveRequest(requestID: nextRequestID, heldMap: state.heldMapVersion, subject: subject, agents: state.agentAsk)
        nextRequestID += 1
        state.moveBegan(subject, appName: appName)
        publishAndScheduleDeadline(generation: generation)
        let endpoint = resolvedEndpoint
        moveTask = Task { [weak self, pairing, sender] in
            do {
                let exchange = try await sender.exchange(
                    .move(deviceID: pairing.deviceID, credential: pairing.credential, move: request),
                    endpoint: endpoint,
                    pinnedFingerprint: pairing.fingerprint,
                    now: { .zero }
                )
                self?.moveAnswered(exchange.response, generation: generation)
            } catch {
                guard !Task.isCancelled else { return }
                self?.moveUnanswered(generation: generation)
            }
        }
        let deadline = clockNow + tapWait
        moveTimeoutTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleepUntil(deadline) }
            catch { return }
            self.moveUnanswered(generation: generation)
        }
    }

    private func moveAnswered(_ response: PairingWireResponse, generation: Int) {
        guard self.generation == generation, moveTask != nil else { return }
        finishMove()
        switch response {
        case let .moved(macID, _, outcome, undo, reply) where macID == pairing.macID:
            explicitStatus = nil
            // Built after the Mac watched for the window, like a tap's reply.
            state.received(reply, requestStartedAt: nil, isTapReply: true, at: clockNow)
            state.moveEnded(outcome, undo: undo, at: clockNow)
            publishAndScheduleDeadline(generation: generation)
            announceMove()
        case .rejected(.credentialRejected):
            state.moveEnded(.moveFailed, undo: nil, at: clockNow)
            stop()
            forgetMap()
            credentialWasRejected()
        default:
            state.moveEnded(.moveUnconfirmed, undo: nil, at: clockNow)
            publishAndScheduleDeadline(generation: generation)
            announceMove()
            requestHealth(generation: generation, atOnce: true)
        }
    }

    /// No answer within the wait, or the exchange failed: nothing is sent
    /// again, and the iPad asks for health at once to see what happened.
    private func moveUnanswered(generation: Int) {
        guard self.generation == generation, moveTask != nil else { return }
        moveTask?.cancel()
        finishMove()
        state.moveEnded(.moveUnconfirmed, undo: nil, at: clockNow)
        publishAndScheduleDeadline(generation: generation)
        announceMove()
        requestHealth(generation: generation, atOnce: true)
    }

    private func finishMove() {
        moveTask = nil
        moveTimeoutTask?.cancel()
        moveTimeoutTask = nil
    }

    private func announceMove() {
        if let notice = state.movedNotice(at: clockNow) { announce(notice.spoken) }
        else if let label = state.outcomeLabel(at: clockNow) { announce(label) }
    }
}
