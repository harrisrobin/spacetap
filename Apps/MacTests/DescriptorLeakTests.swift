import Darwin
import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// The pipes this process holds open, counted by the kernel. Only pipes are
/// counted: tests running beside this one open sockets and files of their own.
nonisolated func openPipeCount() -> Int {
    let pid = getpid()
    var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 8_192)
    let bytes = descriptors.withUnsafeMutableBytes { buffer in
        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
    }
    return descriptors.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride)
        .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }.count
}

/// A folder with a stub `rex` that prints its arguments and exits at once,
/// and a file that cannot be run.
nonisolated func stubRexFolder() throws -> (folder: URL, rex: URL, notExecutable: URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rex-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let rex = folder.appending(path: "rex")
    try "#!/bin/sh\necho \"$@\"\n".write(to: rex, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rex.path(percentEncoded: false))
    let notExecutable = folder.appending(path: "not-rex")
    try "plain text\n".write(to: notExecutable, atomically: true, encoding: .utf8)
    return (folder, rex, notExecutable)
}

@Test("the Rex command line leaves no pipe open, however many calls run back to back in one task (#87)", .timeLimit(.minutes(1)))
func rexCallsLeaveNoPipeOpen() async throws {
    let stub = try stubRexFolder()
    defer { try? FileManager.default.removeItem(at: stub.folder) }
    let cli = RexCLI(executable: stub.rex)
    let broken = RexCLI(executable: stub.notExecutable)
    func lines() async throws -> [String] {
        var lines: [String] = []
        for try await line in cli.lines(["events", "--all", "--json"]) { lines.append(line) }
        return lines
    }
    // One of each first, so anything Foundation opens once is open before counting.
    _ = try await cli.run(["ls", "--json"])
    _ = try await cli.tail(["capture"], bytes: 8)
    _ = try await lines()
    _ = try? await broken.run(["ls", "--json"])
    let before = openPipeCount()

    // The follower's pattern: one task, call after call, as fast as Rex answers.
    for _ in 0..<150 {
        #expect(try await cli.run(["ls", "--json"]) == Data("--autostart=false --timeout=3s ls --json\n".utf8))
        #expect(try await cli.tail(["capture"], bytes: 8) == Data("capture\n".utf8))
    }
    for _ in 0..<30 {
        #expect(try await lines() == ["--autostart=false events --all --json"])
        await #expect(throws: (any Error).self) { try await broken.run(["ls", "--json"]) }
    }

    // Each leaking call held one pipe open; 360 calls would show hundreds.
    #expect(openPipeCount() - before < 20)
}

@Test("a stream of lines ended early still closes its pipe (#87)", .timeLimit(.minutes(1)))
func endedLinesCloseTheirPipe() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rex-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // Like `rex events`: prints a line, then runs until it is killed.
    let rex = folder.appending(path: "rex")
    try "#!/bin/sh\necho ready\nexec sleep 60\n".write(to: rex, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rex.path(percentEncoded: false))
    let cli = RexCLI(executable: rex)
    func firstLine() async throws -> String? {
        for try await line in cli.lines(["events", "--all", "--json"]) { return line }
        return nil
    }
    _ = try await firstLine()
    // The read end closes on the stream's own queue once `rex` is killed, a
    // moment after the stream ends.
    try await Task.sleep(for: .milliseconds(200))
    let before = openPipeCount()

    for _ in 0..<30 { #expect(try await firstLine() == "ready") }

    var after = openPipeCount()
    let deadline = ContinuousClock.now + .seconds(5)
    while after - before >= 10, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
        after = openPipeCount()
    }
    #expect(after - before < 10)
}

@Test("a missing Spaceman state file is normal, but one that cannot be read is reported (#87)")
func unreadableStateIsReported() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let missing = InstalledSpacemanMapReader.readState(folder.appending(path: "workspace-state.json"))
    #expect(missing.data == nil && !missing.unreadable)

    let file = folder.appending(path: "saved.json")
    try Data("{}".utf8).write(to: file)
    let read = InstalledSpacemanMapReader.readState(file)
    #expect(read.data == Data("{}".utf8) && !read.unreadable)

    // A folder where the file should be fails to read the way a companion
    // out of descriptors does: the file is there, and reading it fails.
    let unreadable = InstalledSpacemanMapReader.readState(folder)
    #expect(unreadable.data == nil && unreadable.unreadable)
}

@MainActor
@Test("the menu says the map is incomplete while the state file cannot be read, and stops once it can (#87)")
func menuSaysTheMapIsIncomplete() async throws {
    let health = SpacemanHealthPresentation(
        source: TestHealthSource(), clock: TestHealthClock(), mapReader: TestMapReader(), session: TestSessionSource()
    )
    var labels: [String] = []
    health.statusDidChange = { [unowned health] _ in labels.append(health.statusLabel) }
    let map = testMap(onScreen: "1")

    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .zero, ticket: health.nextMapReadTicket())
    #expect(health.statusLabel == "Checking Spaceman… · map incomplete")
    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .seconds(1), ticket: health.nextMapReadTicket())
    health.recordMapRead(LiveMapRead(map: map), at: .seconds(2), ticket: health.nextMapReadTicket())
    #expect(health.statusLabel == "Checking Spaceman…")
    #expect(labels == ["Checking Spaceman… · map incomplete", "Checking Spaceman…"])

    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .seconds(3), ticket: health.nextMapReadTicket())
    health.sessionLocked()
    #expect(health.statusLabel == "Checking Spaceman…")
}
