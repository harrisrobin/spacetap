import Darwin
import Synchronization
import Foundation

/// Runs one `spaceman` command line and returns what it printed. The count of
/// calls is the count of `spaceman` processes the companion starts.
nonisolated protocol SpacemanCommandRunning: Sendable {
    func run(_ arguments: [String]) throws -> Data
}

extension SpacemanCLI: SpacemanCommandRunning {}

/// Where Spaceman keeps its files, found the way Spaceman finds them, so a
/// companion started with `SPACEMAN_APPLICATION_SUPPORT` (the read-only QA
/// proxy) talks to the same socket its `spaceman` children would.
nonisolated enum SpacemanPaths {
    static func supportFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let folder = environment["SPACEMAN_APPLICATION_SUPPORT"] { return URL(filePath: folder, directoryHint: .isDirectory) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Spaceman", directoryHint: .isDirectory)
    }

    static func controlSocket(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        supportFolder(environment: environment).appending(path: "control.sock")
    }

    static func configFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let file = environment["SPACEMAN_CONFIG"] { return URL(filePath: file) }
        return supportFolder(environment: environment).appending(path: "config.toml")
    }

    /// The installed Spaceman's own state file. The companion has always read
    /// it from the user's folder, whatever its environment says.
    static var installedStateFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Spaceman", directoryHint: .isDirectory)
    }

    static var installedStateFile: URL {
        installedStateFolder.appending(path: "workspace-state.json")
    }
}

/// Asks Spaceman's control socket the two read-only questions the companion
/// needs: `debug` and `status`. One connection per question, at most two at a
/// time across the companion, since Spaceman serves only four clients and the
/// owner's own tools share them. When the socket is missing, refuses, or
/// answers something unreadable, the same question goes to `spaceman ctl`.
nonisolated struct SpacemanControl: Sendable {
    enum Query: String, Sendable {
        case debug, status
    }

    let socket: URL
    let fallback: any SpacemanCommandRunning
    let gate: SpacemanControlGate
    /// How long to wait for an answer. Spaceman's own client waits as long.
    let timeout: Duration

    init(
        socket: URL = SpacemanPaths.controlSocket(),
        fallback: any SpacemanCommandRunning = SpacemanCLI(),
        gate: SpacemanControlGate = .installed,
        timeout: Duration = .seconds(6)
    ) {
        self.socket = socket
        self.fallback = fallback
        self.gate = gate
        self.timeout = timeout
    }

    static let installed = SpacemanControl()

    func query(_ query: Query) async throws -> Data {
        let answer: SpacemanControlAnswer
        do {
            answer = try await gate.withConnection { [socket, timeout] in
                try await SpacemanControlConnection.exchange(line: query.rawValue, at: socket, timeout: timeout)
            }
        } catch SpacemanControlFailure.unusable {
            return try fallback.run(["ctl", query.rawValue])
        }
        switch answer {
        case let .ok(data): return data
        case let .error(message): throw SpacemanCLIError.commandFailed(message)
        }
    }
}

/// What Spaceman answered: `ok` and the text, or `error` and its message.
nonisolated enum SpacemanControlAnswer: Equatable, Sendable {
    case ok(Data)
    case error(String)

    /// Spaceman's framing: `ok` or `error` on the first line, then the text.
    init?(reply: Data) {
        guard let text = String(data: reply, encoding: .utf8) else { return nil }
        if text.hasPrefix("ok\n") {
            self = .ok(Data(text.dropFirst(3).trimmingTrailingWhitespace().utf8))
        } else if text.hasPrefix("error\n") {
            self = .error(String(text.dropFirst(6).trimmingTrailingWhitespace()))
        } else {
            return nil
        }
    }
}

nonisolated enum SpacemanControlFailure: Error, Equatable {
    /// No answer could come from the socket: it is missing, refused the
    /// connection, or answered something that is not Spaceman's framing.
    case unusable
    /// Spaceman took the question and did not answer in time.
    case timedOut
}

/// Lets at most `limit` control connections be open at once; the rest wait their turn.
nonisolated final class SpacemanControlGate: Sendable {
    static let installed = SpacemanControlGate(limit: 2)

    private struct State {
        var open = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let limit: Int
    private let state = Mutex(State())

    init(limit: Int) { self.limit = limit }

    func withConnection<Value: Sendable>(_ work: @Sendable () async throws -> Value) async throws -> Value {
        await acquire()
        defer { release() }
        return try await work()
    }

    private func acquire() async {
        await withCheckedContinuation { continuation in
            let admitted = state.withLock { state in
                guard state.open < limit else {
                    state.waiting.append(continuation)
                    return false
                }
                state.open += 1
                return true
            }
            if admitted { continuation.resume() }
        }
    }

    private func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            // The slot passes straight to the next in line, so `open` stays put.
            guard !state.waiting.isEmpty else {
                state.open -= 1
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}

/// One blocking exchange over a Unix socket, run on its own queue so a slow
/// Spaceman never holds a thread the rest of the companion needs.
nonisolated enum SpacemanControlConnection {
    private static let queue = DispatchQueue(label: "org.spacetap.spaceman-control", attributes: .concurrent)

    static func exchange(line: String, at socket: URL, timeout: Duration) async throws -> SpacemanControlAnswer {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try exchangeBlocking(line: line, at: socket, timeout: timeout) })
            }
        }
    }

    private static func exchangeBlocking(line: String, at socket: URL, timeout: Duration) throws -> SpacemanControlAnswer {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SpacemanControlFailure.unusable }
        defer { close(descriptor) }
        var noSignal: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: Int(timeout.components.seconds), tv_usec: Int32(timeout.components.attoseconds / 1_000_000_000_000))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socket.path(percentEncoded: false).utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.count < capacity else { throw SpacemanControlFailure.unusable }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            bytes.copyBytes(from: path)
            bytes[path.count] = 0
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // Missing, refused or forbidden: Spaceman is not answering here.
        guard connected == 0 else { throw SpacemanControlFailure.unusable }

        let request = Array((line + "\n").utf8)
        var sent = 0
        while sent < request.count {
            let written = request[sent...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            guard written > 0 else { throw SpacemanControlFailure.unusable }
            sent += written
        }
        shutdown(descriptor, SHUT_WR)

        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                reply.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                throw SpacemanControlFailure.timedOut
            } else if errno != EINTR {
                throw SpacemanControlFailure.unusable
            }
        }
        guard let answer = SpacemanControlAnswer(reply: reply) else { throw SpacemanControlFailure.unusable }
        return answer
    }
}

private extension StringProtocol {
    nonisolated func trimmingTrailingWhitespace() -> Substring {
        var text = self[...]
        while let last = text.last, last.isWhitespace { text = text.dropLast() }
        return Substring(text)
    }
}
