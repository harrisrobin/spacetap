import Foundation

public struct RemoteHealthReply: Codable, Equatable, Sendable {
    public enum WorkspaceEvidence: Codable, Equatable, Sendable {
        case checking
        case unavailable
        case observed(remainingMilliseconds: Int64)
    }

    public enum ModeEvidence: Codable, Equatable, Sendable {
        case unknown
        case automatic(remainingMilliseconds: Int64)
        case report(name: String, remainingMilliseconds: Int64)
    }

    public let requestID: UInt64
    public let sessionID: UUID
    public let workspace: WorkspaceEvidence
    public let mode: ModeEvidence
    /// The whole live map, present only when the Mac's current version differs
    /// from the one the request said the iPad holds.
    public let mapUpdate: LiveMapUpdate?

    public init(
        requestID: UInt64,
        sessionID: UUID,
        workspace: WorkspaceEvidence,
        mode: ModeEvidence,
        mapUpdate: LiveMapUpdate? = nil
    ) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.workspace = workspace
        self.mode = mode
        self.mapUpdate = mapUpdate
    }

    public func withoutMapUpdate() -> Self {
        .init(requestID: requestID, sessionID: sessionID, workspace: workspace, mode: mode)
    }
}

/// What the paired iPad panel shows below its status.
public enum LiveMapPresentation: Equatable, Sendable {
    case hidden
    case shown(WorkspaceMap)
}

public struct RemoteHealthState: Sendable {
    private let macName: String
    private var currentSessionID: UUID?
    private var retiredSessionIDs: Set<UUID> = []
    private var latestRequestID: UInt64?
    private var connectionAttemptedAt: Duration?
    private var replyReceivedAt: Duration?
    private var explicitlyDisconnected = false
    private var workspace: TimedWorkspace = .checking
    private var mode: TimedMode = .unknown
    private let linkFreshness: Duration
    public private(set) var heldMap: LiveMapUpdate?

    /// `heldMap` carries the live map across a panel reopen within one launch.
    public init(macName: String, linkFreshness: Duration = .seconds(6), heldMap: LiveMapUpdate? = nil) {
        self.macName = macName
        self.linkFreshness = linkFreshness
        self.heldMap = heldMap
    }

    /// The version to name in the next health request.
    public var heldMapVersion: SnapshotVersion? { heldMap?.version }

    public func map(at now: Duration) -> LiveMapPresentation {
        guard let heldMap else { return .hidden }
        return .shown(heldMap.map)
    }

    public mutating func received(
        _ reply: RemoteHealthReply,
        requestStartedAt: Duration? = nil,
        at now: Duration
    ) {
        if let currentSessionID, currentSessionID != reply.sessionID {
            guard !retiredSessionIDs.contains(reply.sessionID) else { return }
            retiredSessionIDs.insert(currentSessionID)
            self.currentSessionID = reply.sessionID
            latestRequestID = nil
            workspace = .checking
            mode = .unknown
        } else if currentSessionID == nil {
            currentSessionID = reply.sessionID
        }
        guard latestRequestID.map({ reply.requestID > $0 }) ?? true else { return }
        explicitlyDisconnected = false
        if connectionAttemptedAt == nil { connectionAttemptedAt = now }
        latestRequestID = reply.requestID
        replyReceivedAt = now
        let evidenceAnchor = requestStartedAt ?? now
        workspace = switch reply.workspace {
        case .checking: .checking
        case .unavailable: .unavailable
        case let .observed(milliseconds): .observed(expiresAt: evidenceAnchor + .milliseconds(max(0, milliseconds)))
        }
        mode = switch reply.mode {
        case .unknown: .unknown
        case let .automatic(milliseconds): .automatic(expiresAt: evidenceAnchor + .milliseconds(max(0, milliseconds)))
        case let .report(name, milliseconds): .report(name: name, expiresAt: evidenceAnchor + .milliseconds(max(0, milliseconds)))
        }
        if let update = reply.mapUpdate, update.version.sessionID == reply.sessionID {
            heldMap = update
        }
    }

    public mutating func connectionStarted(at now: Duration) {
        explicitlyDisconnected = false
        connectionAttemptedAt = now
    }

    public mutating func connectionFailed() {
        explicitlyDisconnected = true
    }

    public func label(at now: Duration) -> String {
        if explicitlyDisconnected { return "\(macName) · Mac not responding" }
        guard let replyReceivedAt, now < replyReceivedAt + linkFreshness else {
            if latestRequestID == nil, let connectionAttemptedAt, now < connectionAttemptedAt + linkFreshness {
                return "Connecting to \(macName)…"
            }
            return connectionAttemptedAt == nil ? "Connecting to \(macName)…" : "\(macName) · Mac not responding"
        }
        if case let .report(name, expiresAt) = mode, now < expiresAt {
            return "\(macName) · Spaceman \(name)"
        }
        switch workspace {
        case .checking:
            return "\(macName) · Checking Spaceman…"
        case .unavailable:
            return "\(macName) · Workspace state unavailable"
        case let .observed(expiresAt) where now < expiresAt:
            if case let .automatic(modeExpiresAt) = mode, now < modeExpiresAt {
                return "\(macName) · Workspace state current"
            }
            return "\(macName) · Workspace state current · tiling mode unknown"
        case .observed:
            return "\(macName) · Mac connected · workspace state stale"
        }
    }

    public func nextDeadline(after now: Duration) -> Duration? {
        if explicitlyDisconnected { return nil }
        var candidates: [Duration] = []
        if latestRequestID == nil, let connectionAttemptedAt { candidates.append(connectionAttemptedAt + linkFreshness) }
        if let replyReceivedAt { candidates.append(replyReceivedAt + linkFreshness) }
        if case let .observed(expiresAt) = workspace { candidates.append(expiresAt) }
        switch mode {
        case let .automatic(expiresAt): candidates.append(expiresAt)
        case let .report(_, expiresAt): candidates.append(expiresAt)
        case .unknown: break
        }
        return candidates.filter { $0 > now }.min()
    }

    private enum TimedWorkspace: Sendable {
        case checking
        case unavailable
        case observed(expiresAt: Duration)
    }

    private enum TimedMode: Sendable {
        case unknown
        case automatic(expiresAt: Duration)
        case report(name: String, expiresAt: Duration)
    }
}
