import Darwin
import Foundation
import SpaceTapCommand
import Synchronization

/// One `spacetap` connection. An ask keeps it open for its answer; the
/// answer is written at most once, and closing it tells the waiting
/// `spacetap` to leave the terminal's prompt in charge.
nonisolated final class CommandConnection: Sendable {
    private struct State {
        var socket: Int32
        var closed = false
        var onClose: (@Sendable () -> Void)?
        var watch: DispatchSourceRead?
    }

    private let state: Mutex<State>

    init(socket: Int32) {
        state = Mutex(State(socket: socket))
    }

    /// Writes the reply and closes. Later calls do nothing. The write happens
    /// while the connection is still marked open, under its lock, and only
    /// after that does anything close the descriptor: a hang-up at the same
    /// moment cannot let its number be reused by another `spacetap ask` and
    /// receive this answer.
    func reply(_ reply: CommandReply) {
        let data = try? CommandCoding.encode(reply)
        finish { socket in
            guard let data else { return }
            // Never blocks: one short line into an empty buffer.
            _ = data.withUnsafeBytes { send(socket, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        }
    }

    /// Closes without an answer.
    func close() {
        finish { _ in }
    }

    /// Marks the connection closed, runs `last` on its still-open descriptor
    /// under the lock, then closes it. Only the first call does anything.
    private func finish(_ last: (Int32) -> Void) {
        let ending: (socket: Int32, watch: DispatchSourceRead?)? = state.withLock { state in
            guard !state.closed else { return nil }
            state.closed = true
            state.onClose = nil
            last(state.socket)
            defer { state.watch = nil }
            return (state.socket, state.watch)
        }
        guard let ending else { return }
        if let watch = ending.watch {
            // The watch closes the socket once it is cancelled.
            watch.cancel()
        } else {
            Darwin.close(ending.socket)
        }
    }

    var isClosed: Bool { state.withLock { $0.closed } }

    /// Calls `closed` once if the other end goes away before a reply.
    func watchForHangUp(_ closed: @escaping @Sendable () -> Void) {
        let source: DispatchSourceRead? = state.withLock { state in
            guard !state.closed else { return nil }
            state.onClose = closed
            let source = DispatchSource.makeReadSource(fileDescriptor: state.socket, queue: .global(qos: .utility))
            state.watch = source
            return source
        }
        guard let source else {
            closed()
            return
        }
        let socket = state.withLock { $0.socket }
        source.setEventHandler { [weak self] in
            var byte: UInt8 = 0
            let count = recv(socket, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            guard count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) else {
                if count > 0 { _ = recv(socket, &byte, 1, MSG_DONTWAIT) }
                return
            }
            self?.hungUp()
        }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
    }

    private func hungUp() {
        let closed = state.withLock { state -> (@Sendable () -> Void)? in
            defer { state.onClose = nil }
            return state.onClose
        }
        close()
        closed?()
    }
}

/// The companion's end of `spacetap`: a Unix socket in its support folder.
/// The socket file is the owner's alone, and every connection from another
/// user is refused before a byte is read.
nonisolated final class CommandSocketServer: Sendable {
    typealias Handler = @Sendable (CommandMessage, CommandConnection) -> Void

    let path: String
    private let handler: Handler
    private let listener = Mutex<(socket: Int32, source: DispatchSourceRead?)?>(nil)

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// The installed companion's socket.
    static var installedPath: String {
        CommandSocketPath.resolve(environment: [:], home: FileManager.default.homeDirectoryForCurrentUser)
    }

    enum Failure: Error { case unavailable }

    func start() throws {
        guard listener.withLock({ $0 == nil }) else { return }
        guard var address = CommandSocketPath.address(path) else { throw Failure.unavailable }
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A socket left by an earlier run would refuse the bind.
        unlink(path)
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure.unavailable }
        // Owner only from the first moment the file exists.
        let previous = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(previous)
        guard bound == 0, chmod(path, 0o600) == 0, listen(socket, 16) == 0 else {
            Darwin.close(socket)
            throw Failure.unavailable
        }
        let flags = fcntl(socket, F_GETFL)
        _ = fcntl(socket, F_SETFL, flags | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in self?.acceptWaiting(on: socket) }
        source.setCancelHandler { Darwin.close(socket) }
        listener.withLock { $0 = (socket, source) }
        source.resume()
    }

    func stop() {
        let source = listener.withLock { state -> DispatchSourceRead? in
            defer { state = nil }
            return state?.source
        }
        source?.cancel()
        unlink(path)
    }

    deinit { stop() }

    private func acceptWaiting(on listener: Int32) {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            // On macOS an accepted socket inherits the listener's non-blocking flag.
            let flags = fcntl(connection, F_GETFL)
            _ = fcntl(connection, F_SETFL, flags & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard Self.isSameUser(connection) else {
                Darwin.close(connection)
                continue
            }
            DispatchQueue.global(qos: .utility).async { [handler] in
                guard let message = Self.readMessage(from: connection) else {
                    Darwin.close(connection)
                    return
                }
                handler(message, CommandConnection(socket: connection))
            }
        }
    }

    /// Only the user the companion runs as may talk to it.
    static func isSameUser(_ connection: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(connection, &user, &group) == 0 && user == getuid()
    }

    /// One line, bounded, read within 2 seconds.
    private static func readMessage(from connection: Int32) -> CommandMessage? {
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while line.count <= CommandLimits.message {
            let count = recv(connection, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            line.append(contentsOf: buffer[0..<count])
            if let newline = line.firstIndex(of: UInt8(ascii: "\n")) {
                return try? CommandCoding.decode(CommandMessage.self, from: line[line.startIndex..<newline])
            }
        }
        // A sender that closed after its message without a newline is still heard.
        guard !line.isEmpty, line.count <= CommandLimits.message else { return nil }
        return try? CommandCoding.decode(CommandMessage.self, from: line)
    }
}
