import Darwin
import Foundation
import SpaceTapCore
import Testing
@testable import SpaceTapCompanion

/// A pipe for a `rex` call, with both ends moved to descriptor numbers far
/// above any the process otherwise uses. Descriptors are handed out lowest
/// first, so once these close, no other test can reopen the same numbers
/// before they are checked: an end that is still open was left open. Each
/// test takes its own `band`, so two tests never share a number.
nonisolated struct WatchedOutput {
    let numbers: [Int32]

    /// Fresh handles on the two ends that never close them on their own and
    /// that the test does not keep, so the runner must hold and close them.
    var output: RexOutput {
        RexOutput(
            reading: FileHandle(fileDescriptor: numbers[0], closeOnDealloc: false),
            writing: FileHandle(fileDescriptor: numbers[1], closeOnDealloc: false)
        )
    }

    init(band: Int32) throws {
        let top = min(getdtablesize(), 4_096)
        let lowest = top - 16 * (band + 1)
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw POSIXError(.EMFILE) }
        let moved = ends.map { end in
            let high = fcntl(end, F_DUPFD_CLOEXEC, lowest)
            close(end)
            return high
        }
        guard moved.allSatisfy({ $0 >= lowest }) else {
            moved.forEach { close($0) }
            throw POSIXError(.EMFILE)
        }
        numbers = moved
    }

    /// The ends still open. Each is closed here, so the next check starts clean.
    func stillOpen() -> Int {
        numbers.filter { number in
            guard fcntl(number, F_GETFD) != -1 else { return false }
            close(number)
            return true
        }.count
    }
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

@Test("each Rex call closes its pipe, under an autorelease pool that never drains (#87)", .timeLimit(.minutes(1)))
// Off the main actor, which this target defaults to: the calls block their
// thread, and the main actor serves every other test.
@concurrent
func rexCallsCloseTheirPipe() async throws {
    let stub = try stubRexFolder()
    defer { try? FileManager.default.removeItem(at: stub.folder) }
    let cli = RexCLI(executable: stub.rex)
    let broken = RexCLI(executable: stub.notExecutable)
    var left = 0
    // The follower's pattern: call after call on one thread, and nothing
    // drains the pool around them.
    try autoreleasepool {
        for index in 0..<150 {
            let watched = try WatchedOutput(band: 0)
            if index.isMultiple(of: 2) {
                let data = try cli.collect(["ls", "--json"], through: watched.output) { $0.readDataToEndOfFile() }
                #expect(data == Data("ls --json\n".utf8))
            } else {
                #expect(throws: (any Error).self) {
                    try broken.collect(["ls", "--json"], through: watched.output) { $0.readDataToEndOfFile() }
                }
            }
            left += watched.stillOpen()
        }
    }
    #expect(left == 0)
}

@Test("a stream of lines closes its pipe, whether its output ends or the stream is ended early (#87)", .timeLimit(.minutes(1)))
func linesCloseTheirPipe() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rex-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ending = folder.appending(path: "rex")
    try "#!/bin/sh\necho \"$@\"\n".write(to: ending, atomically: true, encoding: .utf8)
    // Like `rex events`: prints a line, then runs until it is killed.
    let running = folder.appending(path: "rex-events")
    try "#!/bin/sh\necho ready\nexec sleep 60\n".write(to: running, atomically: true, encoding: .utf8)
    for script in [ending, running] {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
    }
    let notExecutable = folder.appending(path: "not-rex")
    try "plain text\n".write(to: notExecutable, atomically: true, encoding: .utf8)

    var left = 0
    for index in 0..<30 {
        let watched = try WatchedOutput(band: 1)
        switch index % 3 {
        case 0:
            var lines: [String] = []
            for try await line in RexCLI(executable: ending).lines(["events"], through: watched.output) { lines.append(line) }
            #expect(lines == ["--autostart=false events"])
        case 1:
            var first: String?
            for try await line in RexCLI(executable: running).lines(["events"], through: watched.output) {
                first = line
                break
            }
            #expect(first == "ready")
        default:
            await #expect(throws: (any Error).self) {
                for try await _ in RexCLI(executable: notExecutable).lines(["events"], through: watched.output) {}
            }
        }
        // An ended stream's pipe closes on the stream's own queue once `rex`
        // is killed, a moment later. Nothing else can take these numbers, so
        // waiting for them is safe.
        let deadline = ContinuousClock.now + .seconds(5)
        while watched.numbers.contains(where: { fcntl($0, F_GETFD) != -1 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        left += watched.stillOpen()
    }
    #expect(left == 0)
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
@Test("the menu says tile details are unavailable while the state file cannot be read, until a read succeeds or the Mac locks (#87)")
func menuSaysTileDetailsAreUnavailable() {
    let health = SpacemanHealthPresentation(
        source: TestHealthSource(), clock: TestHealthClock(), mapReader: TestMapReader(), session: TestSessionSource()
    )
    var labels: [String] = []
    health.statusDidChange = { [unowned health] _ in labels.append(health.statusLabel) }
    let map = testMap(onScreen: "1")

    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .zero, ticket: health.nextMapReadTicket())
    #expect(health.statusLabel == "Checking Spaceman… · tile details unavailable")
    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .seconds(1), ticket: health.nextMapReadTicket())
    health.recordMapRead(LiveMapRead(map: map), at: .seconds(2), ticket: health.nextMapReadTicket())
    #expect(health.statusLabel == "Checking Spaceman…")
    #expect(labels == ["Checking Spaceman… · tile details unavailable", "Checking Spaceman…"])

    health.recordMapRead(LiveMapRead(map: map, incomplete: true), at: .seconds(3), ticket: health.nextMapReadTicket())
    health.sessionLocked()
    #expect(health.statusLabel == "Checking Spaceman…")
}

@MainActor
@Test("the menu stops saying tile details are unavailable once no iPad watches, since no read would clear it (#87)", .timeLimit(.minutes(1)))
func tileDetailsNoteEndsWithTheWatch() async {
    let reader = TestMapReader()
    let health = SpacemanHealthPresentation(
        source: TestHealthSource(), clock: TestHealthClock(), mapReader: reader, session: TestSessionSource()
    )
    _ = await health.remoteHealthRequested(requestID: 1, observerID: "ipad")
    await reader.waitForRead(count: 1)
    await reader.finishRead(with: testMap(onScreen: "1"))
    await waitForFinishedMapReads(1, in: health)

    health.recordMapRead(LiveMapRead(map: testMap(onScreen: "1"), incomplete: true), at: .seconds(1), ticket: health.nextMapReadTicket())
    #expect(health.statusLabel.hasSuffix(" · tile details unavailable"))
    health.remoteAccessRevoked(observerID: "ipad")
    #expect(!health.statusLabel.hasSuffix(" · tile details unavailable"))
}
