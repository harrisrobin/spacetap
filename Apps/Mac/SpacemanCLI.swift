import Foundation

nonisolated struct SpacemanCLI: Sendable {
    func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "spacetap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appending(path: "stdout")
        let errorURL = directory.appending(path: "stderr")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer {
            try? output.close()
            try? errors.close()
        }
        process.executableURL = try executableURL()
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try errors.synchronize()
            let detail = String(decoding: try Data(contentsOf: errorURL), as: UTF8.self)
            throw SpacemanCLIError.commandFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try output.synchronize()
        return try Data(contentsOf: outputURL)
    }

    private func executableURL() throws -> URL {
        let candidates = [
            "/Applications/Spaceman.app/Contents/MacOS/spaceman",
            "/opt/homebrew/bin/spaceman",
            "/usr/local/bin/spaceman",
        ]
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw SpacemanCLIError.spacemanNotInstalled
        }
        return URL(filePath: path)
    }
}

nonisolated enum SpacemanCLIError: LocalizedError {
    case spacemanNotInstalled
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .spacemanNotInstalled:
            "Spaceman is not installed in a supported location."
        case let .commandFailed(message):
            message.isEmpty ? "Spaceman did not return data." : message
        }
    }
}
