import Foundation
import Testing
@testable import Orc

struct ClaudeCodeHooksTests {
    private func tempSettings(_ json: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("settings.json")
        if let json { try json.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    private func read(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
    }

    @Test func connectKeepsOtherSettingsAndHooksAndNeverDoubles() throws {
        let url = try tempSettings(#"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#)
        try ClaudeCodeHooks.setConnected(true, settingsURL: url)
        try ClaudeCodeHooks.setConnected(true, settingsURL: url)
        let root = try read(url)
        #expect(root["model"] as? String == "opus")
        let hooks = try #require(root["hooks"] as? [String: Any])
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        let commands = stop.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        #expect(commands.contains("say done"))
        #expect(commands.filter { $0.contains("orc-island") }.count == 1)
        #expect(stop.allSatisfy { $0["matcher"] == nil })
        let pre = try #require(hooks["PreToolUse"] as? [[String: Any]])
        #expect(pre.first?["matcher"] as? String == "*")
        #expect(ClaudeCodeHooks.isConnected(settingsURL: url))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("orc-backup").path))
    }

    @Test func disconnectRemovesOnlyOrcHooks() throws {
        let url = try tempSettings(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#)
        try ClaudeCodeHooks.setConnected(true, settingsURL: url)
        try ClaudeCodeHooks.setConnected(false, settingsURL: url)
        let hooks = try #require(try read(url)["hooks"] as? [String: Any])
        #expect(hooks.keys.sorted() == ["Stop"])
        #expect(!ClaudeCodeHooks.isConnected(settingsURL: url))
    }

    @Test func completionLinksAndCommandsTargetTheSameSession() {
        let codex = AgentSessionDestination(source: "codex", session: "01234567-89AB-CDEF-0123-456789ABCDEF", directory: "/tmp/work")
        #expect(codex.desktopURL?.absoluteString == "codex://threads/01234567-89ab-cdef-0123-456789abcdef")
        #expect(codex.projectURL?.path == "/tmp/work")
        #expect(codex.resumeCommand?.arguments == ["resume", "01234567-89ab-cdef-0123-456789abcdef"])
        let cli = AgentSessionDestination(source: "claude-code", session: codex.session, directory: "/tmp/work")
        #expect(cli.resumeCommand?.arguments == ["--resume", "01234567-89ab-cdef-0123-456789abcdef"])

        let claude = AgentSessionDestination(source: "claude-code", session: "local_abc123", directory: nil)
        #expect(claude.desktopURL?.absoluteString == "claude://code/continue?session=local_abc123")
        let malformed = AgentSessionDestination(source: "codex", session: "../new", directory: "relative")
        #expect(malformed.desktopURL == nil)
        #expect(malformed.projectURL == nil)
        #expect(!malformed.mayOpenSession)
    }

    @Test func codexHooksPreserveExistingLifecycleCommands() throws {
        let url = try tempSettings(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#)
        let command = ClaudeCodeHooks.codexCommand
        let events = ClaudeCodeHooks.codexEvents
        try ClaudeCodeHooks.setConnected(true, settingsURL: url, command: command, events: events)
        #expect(ClaudeCodeHooks.isConnected(settingsURL: url, command: command))
        let hooks = try #require(try read(url)["hooks"] as? [String: Any])
        #expect(hooks["Interrupt"] != nil)
        try ClaudeCodeHooks.setConnected(false, settingsURL: url, command: command, events: events)
        let remaining = try #require(try read(url)["hooks"] as? [String: Any])
        #expect(remaining.keys.sorted() == ["Stop"])
        #expect(!ClaudeCodeHooks.isConnected(settingsURL: url, command: command))
    }

    @Test func brokenSettingsAreLeftAlone() throws {
        let url = try tempSettings("{ not json")
        #expect(throws: (any Error).self) { try ClaudeCodeHooks.setConnected(true, settingsURL: url) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not json")
    }

    @Test @MainActor func describesToolsAndDecisions() throws {
        #expect(ClaudeCodeHooks.describe(tool: "Bash", input: ["command": "npm test\nmore"]) == "Bash: npm test")
        #expect(ClaudeCodeHooks.describe(tool: "Edit", input: ["file_path": "/a/b/AppStore.swift"]) == "Edit: AppStore.swift")
        #expect(ClaudeCodeHooks.describe(tool: "Task", input: nil) == "Task")
        let data = Data(ClaudeCodeHooks.decision(["behavior": "allow"]).utf8)
        let output = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let specific = try #require(output["hookSpecificOutput"] as? [String: Any])
        #expect(specific["hookEventName"] as? String == "PermissionRequest")
        #expect((specific["decision"] as? [String: Any])?["behavior"] as? String == "allow")
    }
}
