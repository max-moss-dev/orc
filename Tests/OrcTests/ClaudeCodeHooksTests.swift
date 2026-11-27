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

    @Test func existingClaudeConnectionGetsMissingContinuationHooks() throws {
        let url = try tempSettings(#"{"hooks":{"PostToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"say done"}]}]}}"#)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try ClaudeCodeHooks.setConnected(true, settingsURL: url, events: [("Stop", false, 10)])
        try ClaudeCodeHooks.installContinuationHooksIfNeeded(settingsURL: url)
        let migrated = try Data(contentsOf: url)
        try ClaudeCodeHooks.installContinuationHooksIfNeeded(settingsURL: url)
        #expect(try Data(contentsOf: url) == migrated)
        let hooks = try #require(try read(url)["hooks"] as? [String: Any])
        let postTool = try #require(hooks["PostToolUse"] as? [[String: Any]])
        #expect(postTool.map { $0["matcher"] as? String } == ["Bash", "*"])
        #expect(hooks["PostToolUseFailure"] != nil)
    }

    @Test @MainActor func claudeRepliesStayQuietAndContinuationClearsOnlyThatSession() async throws {
        let hooks = ClaudeCodeHooks()
        let source = IslandSource(id: UUID(), key: "claude-code", name: "Claude Code", icon: "sparkle", allowed: true)
        let island = IslandService.shared
        defer { island.end(appID: source.id, announceStop: false) }
        func handle(_ event: String, _ session: String, _ fields: [String: Any] = [:]) async {
            var payload = fields
            payload["hook_event_name"] = event
            payload["session_id"] = session
            _ = await hooks.handle(payload, source: source)
        }
        func activity(_ key: String) -> IslandService.Activity? {
            island.activities.first { $0.appID == source.id && $0.key == key }
        }

        await handle("UserPromptSubmit", "local_one")
        #expect(activity("work-local_one")?.announces == false)
        let reply = "The change is ready. Would you like a summary?"
        await handle("Stop", "local_one", ["last_assistant_message": reply])
        let completion = try #require(activity("done-local_one"))
        #expect(completion.content.fullText == reply)
        #expect(completion.content.replyOptions.isEmpty)
        #expect(completion.announces == false)
        #expect(completion.waits == false)
        #expect(island.overviewActivities.contains(completion))
        #expect(island.compactActivity?.id != completion.id)
        await handle("Stop", "local_one", ["last_assistant_message": reply])
        #expect(activity("done-local_one") == completion)
        await handle("Notification", "local_one", ["notification_type": "idle_prompt"])
        #expect(activity("done-local_one") == completion)
        #expect(activity("wait-local_one") == nil)

        await handle("Notification", "local_two", ["notification_type": "permission_prompt"])
        #expect(activity("wait-local_two")?.waits == true)
        await handle("PreToolUse", "local_one", ["tool_name": "Read"])
        #expect(activity("done-local_one") == nil)
        #expect(activity("wait-local_two") != nil)
        await handle("PostToolUseFailure", "local_two", ["tool_name": "Bash"])
        #expect(activity("wait-local_two") == nil)

        await handle("PermissionRequest", "local_two", [
            "tool_name": "AskUserQuestion",
            "tool_input": ["questions": [["question": "Pick the files to update", "multiSelect": true]]],
        ])
        #expect(activity("wait-local_two")?.content.subtitle == "Pick the files to update")
        await handle("UserPromptSubmit", "local_two")
        #expect(activity("wait-local_two") == nil)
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
