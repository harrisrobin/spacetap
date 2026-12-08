import Darwin
import Foundation

/// Where the companion listens: a socket in its own support folder that only
/// the same user can open.
public enum CommandSocketPath {
    public static let fileName = "spacetap.sock"
    /// Tests point `spacetap` at a socket in a temporary folder with this.
    public static let environmentKey = "SPACETAP_SOCKET"

    public static func supportFolder(home: URL) -> URL {
        home.appending(path: "Library/Application Support/Space Tap", directoryHint: .isDirectory)
    }

    public static func resolve(environment: [String: String], home: URL) -> String {
        if let path = environment[environmentKey], !path.isEmpty { return path }
        return supportFolder(home: home).appending(path: fileName).path(percentEncoded: false)
    }

    /// A Unix socket path must fit `sockaddr_un`.
    public static func fits(_ path: String) -> Bool {
        path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }

    /// Fills a socket address for `path`, or nil when it does not fit.
    public static func address(_ path: String) -> sockaddr_un? {
        guard fits(path) else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
}

/// `spacetap`'s side of the socket: one connection, one message, and for an
/// ask one line back. Every failure is quiet and quick: with no companion
/// listening the caller learns nothing and loses no time.
public struct CommandSocketClient: Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// Sends one message and closes. False when nothing was listening.
    @discardableResult
    public func send(_ message: CommandMessage) -> Bool {
        guard let socket = connect(), let data = try? CommandCoding.encode(message) else { return false }
        defer { close(socket) }
        return write(data, to: socket)
    }

    /// Sends one ask and waits up to `wait` for the companion's line. Nil when
    /// nothing was listening, the companion closed, or the wait ended.
    public func ask(_ request: AgentAskRequest, wait: Duration = CommandLimits.askWait + .seconds(5)) -> CommandReply? {
        guard let socket = connect(), let data = try? CommandCoding.encode(CommandMessage.ask(request)) else { return nil }
        defer { close(socket) }
        guard write(data, to: socket) else { return nil }
        guard let line = readLine(from: socket, wait: wait) else { return nil }
        return try? CommandCoding.decode(CommandReply.self, from: line)
    }

    private func connect() -> Int32? {
        guard var address = CommandSocketPath.address(path) else { return nil }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        // A companion that quit mid-answer must not kill `spacetap` with SIGPIPE.
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(socket)
            return nil
        }
        return socket
    }

    private func write(_ data: Data, to socket: Int32) -> Bool {
        // A companion that stopped reading must not hold the caller up.
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.send(socket, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    private func readLine(from socket: Int32, wait: Duration) -> Data? {
        let deadline = ContinuousClock.now + wait
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while line.count <= CommandLimits.message {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { return nil }
            var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(clamping: left.components.seconds * 1_000 + left.components.attoseconds / 1_000_000_000_000_000 + 1)
            let ready = poll(&descriptor, 1, milliseconds)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = recv(socket, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            line.append(contentsOf: buffer[0..<count])
            if let newline = line.firstIndex(of: UInt8(ascii: "\n")) { return line[line.startIndex..<newline] }
        }
        return nil
    }
}
