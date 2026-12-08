import Foundation
import Testing
@testable import SpaceTapCommand

private let command = "/Users/someone/.local/bin/spacetap"

/// A settings file as an owner might keep it: their own hooks, permissions
/// and odd spacing, none of which an edit may touch.
private let ownersFile = """
{
    "model": "opus",
    "permissions": {"allow": ["Bash(git status)"],   "deny": []},
    "hooks": {
        "PostToolUse": [
            {
                "matcher": "Write",
                "hooks": [ { "type": "command", "command": "prettier --write" } ]
            }
        ]
    },
    "statusLine": { "type": "command", "command": "~/bin/status \\"quoted\\"" }
}

"""

@Suite("Space Tap's hook entries in an agent settings file")
struct AgentHookSettingsTests {
    let hooks = AgentHookSettings(commandPath: command)

    @Test("installing adds the three entries and leaves every other byte as it was")
    func installKeepsTheRest() throws {
        let installed = try hooks.installing(into: ownersFile)
        #expect(try hooks.isInstalled(in: installed))
        // Every byte of the owner's file is still there, in order.
        var remainder = Substring(installed)
        for character in ownersFile {
            guard let index = remainder.firstIndex(of: character) else {
                Issue.record("lost \(character)")
                return
            }
            remainder = remainder[remainder.index(after: index)...]
        }
        // The owner's own hook is untouched, and Space Tap adds nothing after tools.
        let object = try #require(try JSONSerialization.jsonObject(with: Data(installed.utf8)) as? [String: Any])
        let post = try #require((object["hooks"] as? [String: Any])?["PostToolUse"] as? [[String: Any]])
        #expect(post.count == 1)
        #expect(post.first?["matcher"] as? String == "Write")
        #expect(object["model"] as? String == "opus")
    }

    @Test("uninstalling after installing gives back the file byte for byte")
    func uninstallIsTheInverse() throws {
        let installed = try hooks.installing(into: ownersFile)
        #expect(try hooks.removing(from: installed) == ownersFile)
        let fresh = "{\n  \"model\": \"opus\"\n}\n"
        #expect(try hooks.removing(from: try hooks.installing(into: fresh)) == fresh)
    }

    @Test("installing twice changes nothing, and a new path replaces the old entries")
    func installIsIdempotent() throws {
        let once = try hooks.installing(into: ownersFile)
        #expect(try hooks.installing(into: once) == once)
        let moved = AgentHookSettings(commandPath: "/Applications/Space Tap/spacetap")
        let again = try moved.installing(into: once)
        #expect(try moved.isInstalled(in: again))
        #expect(!(try hooks.isInstalled(in: again)))
        #expect(try moved.installed(in: again)["PermissionRequest"] == ["'/Applications/Space Tap/spacetap' ask"])
        #expect(try moved.removing(from: again) == ownersFile)
    }

    @Test("a missing file gets only the hooks; an empty object gets them inside")
    func missingFile() throws {
        let created = try hooks.installing(into: nil)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(created.utf8)) as? [String: Any])
        #expect(Array(object.keys) == ["hooks"])
        #expect(try hooks.isInstalled(in: created))
        #expect(try hooks.removing(from: created) == "{\n}\n")
    }

    @Test("the entries run the command, allow only that request, and wait past the ask")
    func entryShape() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(hooks.preview.utf8)) as? [String: Any])
        let events = try #require(object["hooks"] as? [String: [[String: Any]]])
        // The owner's decision: a permission request and the end of a turn, nothing after each tool.
        #expect(Set(events.keys) == ["PermissionRequest", "Stop"])
        let stop = try #require(events["Stop"]?.first?["hooks"] as? [[String: Any]])
        #expect(stop.first?["command"] as? String == "\(command) signal --hook")
        let ask = try #require(events["PermissionRequest"]?.first?["hooks"] as? [[String: Any]])
        #expect(ask.first?["command"] as? String == "\(command) ask")
        #expect(ask.first?["timeout"] as? Int == 130)
        #expect(events["PermissionRequest"]?.first?["matcher"] == nil)
    }

    @Test("an owner's entry that mixes a Space Tap command with their own is left alone")
    func mixedEntryStays() throws {
        let mixed = """
        {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "spacetap signal --hook"}, {"type": "command", "command": "say done"}]}]}}
        """
        #expect(try hooks.removing(from: mixed) == mixed)
    }

    @Test("a file that is not plain JSON is refused, not guessed at")
    func refusesComments() {
        #expect(throws: AgentHookSettings.Failure.unreadable) { try hooks.installing(into: "{ // mine\n}") }
        #expect(throws: AgentHookSettings.Failure.unreadable) { try hooks.installing(into: "{\"hooks\": [1]}") }
        #expect(throws: AgentHookSettings.Failure.unreadable) { try hooks.installing(into: "[]") }
    }

    @Test("Space Tap's commands are only the exact lines it installs, for their own events")
    func recognisesOurs() {
        #expect(AgentHookSettings.isOurs("/x/spacetap ask", event: "PermissionRequest"))
        #expect(AgentHookSettings.isOurs("'/Applications/Space Tap/spacetap' signal --hook", event: "Stop"))
        #expect(!AgentHookSettings.isOurs("/x/spacetap ask", event: "Stop"))
        #expect(!AgentHookSettings.isOurs("spacetap signal --group web --name checkout --state waiting", event: "Stop"))
        #expect(!AgentHookSettings.isOurs("spacetap hooks status", event: "Stop"))
        #expect(!AgentHookSettings.isOurs("/x/notspacetap ask", event: "PermissionRequest"))
        #expect(!AgentHookSettings.isOurs("echo spacetap ask", event: "PermissionRequest"))
    }

    @Test("an owner's own spacetap signal hooks survive install and uninstall byte for byte")
    func ownersSignalsStay() throws {
        let owners = """
        {
          "hooks": {
            "Notification": [
              { "hooks": [ { "type": "command", "command": "spacetap signal --group web --name checkout --state waiting" } ] }
            ],
            "Stop": [
              { "hooks": [ { "type": "command", "command": "/opt/bin/spacetap signal --state done --group web --name checkout" } ] }
            ]
          }
        }

        """
        let installed = try hooks.installing(into: owners)
        #expect(try hooks.isInstalled(in: installed))
        #expect(installed.contains("spacetap signal --group web --name checkout --state waiting"))
        #expect(installed.contains("/opt/bin/spacetap signal --state done --group web --name checkout"))
        #expect(try hooks.removing(from: installed) == owners)
    }

    @Test("the PostToolUse line an earlier build installed is taken out by uninstall and by the next install")
    func retiredLineCleaned() throws {
        let older = """
        {
          "model": "opus",
          "hooks": {
            "PermissionRequest": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "\(command) ask",
                    "timeout": 130
                  }
                ]
              }
            ],
            "PostToolUse": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "\(command) signal --hook",
                    "timeout": 5
                  }
                ]
              }
            ]
          }
        }

        """
        #expect(try hooks.installed(in: older)["PostToolUse"] == ["\(command) signal --hook"])
        let reinstalled = try hooks.installing(into: older)
        #expect(!reinstalled.contains("PostToolUse"))
        #expect(try hooks.isInstalled(in: reinstalled))
        #expect(try hooks.removing(from: older) == "{\n  \"model\": \"opus\"\n}\n")
    }

    @Test("an empty hooks object or event list the owner already had comes back byte for byte", arguments: [
        "{\"hooks\":{}}",
        "{\n  \"hooks\": { }\n}\n",
        "{\"hooks\":{\"Stop\":[]}}",
        "{\n  \"model\": \"opus\",\n  \"hooks\": {\n    \"PermissionRequest\": [],\n    \"Stop\": [ ]\n  }\n}\n",
        "{}",
    ])
    func ownersEmptyContainers(file: String) throws {
        let installed = try hooks.installing(into: file)
        #expect(try hooks.isInstalled(in: installed))
        #expect(try hooks.removing(from: installed) == file)
    }

    /// After install these lists read exactly as a list install made: only
    /// where they sit says they were the owner's.
    @Test("an empty event list the owner wrote in install's own layout comes back byte for byte", arguments: [
        "{\n  \"hooks\": {\n    \"Stop\": [\n    ]\n  },\n  \"b\": [1, 2]\n}\n",
        "{\n  \"hooks\": {\n    \"Notification\": [\n      { \"hooks\": [] }\n    ],\n    \"Stop\": [\n    ]\n  }\n}\n",
        // Install would have put PermissionRequest after the owner's Stop, never before it.
        "{\n  \"hooks\": {\n    \"PermissionRequest\": [\n    ],\n    \"Stop\": [\n      { \"hooks\": [ { \"type\": \"command\", \"command\": \"say done\" } ] }\n    ]\n  }\n}\n",
    ])
    func ownersEmptyListInInstallsLayout(file: String) throws {
        let installed = try hooks.installing(into: file)
        #expect(try hooks.isInstalled(in: installed))
        #expect(try hooks.removing(from: installed) == file)
    }

    /// PostToolUse is an event an earlier build wrote: the owner's own entry there is still theirs.
    @Test("an event the owner adds after install does not keep install's own lists behind on uninstall", arguments: ["Notification", "PostToolUse"])
    func ownersLaterEventLetsOursGo(event: String) throws {
        let installed = try hooks.installing(into: "{\n  \"a\": 1\n}\n")
        let notification = "\"\(event)\": [\n      { \"hooks\": [ { \"type\": \"command\", \"command\": \"say hi\" } ] }\n    ]"
        // Where an editor puts a new event: after the last one, Space Tap's Stop.
        let stopEnd = try #require(installed.range(of: "\n    ]\n  }\n}\n", options: .backwards))
        let edited = installed.replacingCharacters(in: stopEnd, with: "\n    ],\n    " + notification + "\n  }\n}\n")
        #expect(try hooks.isInstalled(in: edited))
        #expect(try hooks.removing(from: edited) == "{\n  \"a\": 1,\n  \"hooks\": {\n    " + notification + "\n  }\n}\n")
    }

    @Test("a file with hooks given twice is refused: readers take the last, an edit would change the first")
    func duplicateKeys() {
        #expect(throws: AgentHookSettings.Failure.unreadable) {
            try hooks.installing(into: #"{"hooks": {}, "model": "x", "hooks": {"Stop": []}}"#)
        }
        #expect(throws: AgentHookSettings.Failure.unreadable) {
            try hooks.installing(into: #"{"hooks": {"Stop": [], "Stop": []}}"#)
        }
    }
}

@Suite("The agent settings file on disk")
struct AgentSettingsFileTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "spacetap-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test("turning answers on keeps a dated copy and writes through a link")
    func backupAndLink() throws {
        let real = folder.appending(path: "real-settings.json")
        try Data(ownersFile.utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path(percentEncoded: false))
        let link = folder.appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let file = AgentSettingsFile(url: link, commandPath: command)
        let date = Date(timeIntervalSince1970: 1_765_166_400)
        guard case let .written(backup?) = try file.install(now: date) else {
            Issue.record("expected a write with a copy")
            return
        }
        #expect(String(decoding: try Data(contentsOf: backup), as: UTF8.self) == ownersFile)
        #expect(backup.lastPathComponent.hasPrefix("real-settings.json.before-spacetap-"))
        // The link is still a link, and the real file carries the hooks.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false)) == real.path(percentEncoded: false))
        #expect(try file.isInstalled())
        let permissions = try FileManager.default.attributesOfItem(atPath: real.path(percentEncoded: false))[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(try file.install(now: date) == .unchanged)
    }

    @Test("a file that is not valid UTF-8 is refused and left exactly as it was")
    func notUTF8() throws {
        let settings = folder.appending(path: "latin1.json")
        let bytes = Data("{\"name\": \"caf".utf8) + Data([0xE9]) + Data("\"}".utf8)
        try bytes.write(to: settings)
        let file = AgentSettingsFile(url: settings, commandPath: command)
        #expect(throws: AgentHookSettings.Failure.unreadable) { try file.install() }
        #expect(try Data(contentsOf: settings) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["latin1.json"])
    }

    @Test("two edits in the same second each keep their own copy")
    func sameSecondCopies() throws {
        let settings = folder.appending(path: "settings.json")
        try Data(ownersFile.utf8).write(to: settings)
        let file = AgentSettingsFile(url: settings, commandPath: command)
        let date = Date(timeIntervalSince1970: 1_765_166_400)
        guard case let .written(first?) = try file.install(now: date), case let .written(second?) = try file.uninstall(now: date) else {
            Issue.record("expected two writes with copies")
            return
        }
        #expect(first != second)
        #expect(String(decoding: try Data(contentsOf: first), as: UTF8.self) == ownersFile)
        #expect(try Data(contentsOf: settings) == Data(ownersFile.utf8))
    }

    @Test("Claude Code's default settings follow CLAUDE_CONFIG_DIR")
    func defaultPath() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(AgentSettingsFile.defaultURL(environment: [:], home: home).path(percentEncoded: false) == "/Users/someone/.claude/settings.json")
        #expect(AgentSettingsFile.defaultURL(environment: ["CLAUDE_CONFIG_DIR": "/p/x"], home: home).path(percentEncoded: false) == "/p/x/settings.json")
    }
}
