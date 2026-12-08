import Darwin
import Foundation
import Synchronization
@testable import SpaceTapCompanion

/// Stands in for the `spaceman` command line and counts every process the
/// companion would have started.
nonisolated final class CountingCommandRunner: SpacemanCommandRunning {
    private let outputs: Mutex<[String: Data]>
    private let calls = Mutex<[[String]]>([])

    init(outputs: [String: String] = [:]) {
        self.outputs = Mutex(outputs.mapValues { Data($0.utf8) })
    }

    var commands: [[String]] { calls.withLock { $0 } }

    func run(_ arguments: [String]) throws -> Data {
        calls.withLock { $0.append(arguments) }
        guard let output = outputs.withLock({ $0[arguments.joined(separator: " ")] }) else {
            throw SpacemanCLIError.commandFailed("no output for \(arguments)")
        }
        return output
    }
}

/// A control socket in a temporary folder that answers like Spaceman's: one
/// line in, `ok` or `error` and the text out. Nothing reaches the real one.
nonisolated final class FakeSpacemanSocket: @unchecked Sendable {
    let folder: URL
    var socket: URL { folder.appending(path: "control.sock") }

    private let condition = NSCondition()
    private var replies: [String: String]
    private var receivedLines: [String] = []
    private var openConnections = 0
    private var mostOpenConnections = 0
    private var holding = false
    private var listener: Int32 = -1

    /// `replies` maps a request line to the whole raw reply.
    init(replies: [String: String], listening: Bool = true) throws {
        self.replies = replies
        // Short, so the socket's path fits a Unix socket address.
        folder = FileManager.default.temporaryDirectory
            .appending(path: "st-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socket.path(percentEncoded: false).utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            bytes.copyBytes(from: path)
            bytes[path.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw SpacemanControlFailure.unusable }
        // A bound socket nobody listens on refuses every connection.
        guard listening else { return }
        listen(listener, 16)
        let descriptor = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { return }
                Thread.detachNewThread { self?.serve(connection) }
            }
        }
    }

    deinit { stop() }

    var received: [String] { condition.withLock { receivedLines } }
    var mostOpen: Int { condition.withLock { mostOpenConnections } }

    func setReply(_ reply: String, for line: String) {
        condition.withLock { replies[line] = reply }
    }

    /// Connections wait, unanswered, until `release`.
    func hold() { condition.withLock { holding = true } }

    func release() {
        condition.withLock {
            holding = false
            condition.broadcast()
        }
    }

    /// Waits up to five seconds for this many connections to be open at once.
    func waitForOpenConnections(_ count: Int) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while condition.withLock({ openConnections }) < count {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func stop() {
        if listener >= 0 {
            Darwin.shutdown(listener, SHUT_RDWR)
            close(listener)
            listener = -1
        }
        release()
        try? FileManager.default.removeItem(at: folder)
    }

    private func serve(_ connection: Int32) {
        defer { close(connection) }
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while read(connection, &byte, 1) == 1 {
            bytes.append(byte)
            if byte == UInt8(ascii: "\n") { break }
        }
        let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let reply: String = condition.withLock {
            receivedLines.append(line)
            openConnections += 1
            mostOpenConnections = max(mostOpenConnections, openConnections)
            condition.broadcast()
            while holding { condition.wait() }
            openConnections -= 1
            return replies[line] ?? "error\nunknown command\n"
        }
        let data = Array(reply.utf8)
        _ = data.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
    }
}
