import Foundation
import Testing
@testable import Orc

@Suite struct ChatMemoryTests {
    private func temporaryMemory() -> ChatMemory {
        ChatMemory(directory: FileManager.default.temporaryDirectory.appendingPathComponent("orc-memory-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func extractsBlocksAndHidesThem() {
        let reply = """
        Sure, I will keep replies short.
        ```orc-memory
        - Prefers short replies
        * Writes in British English
        forget: Prefers long replies
        ```
        Anything else?
        ```orc-memory local
        - The app uses the warm palette
        ```
        """
        let found = ChatMemory.extract(reply)
        #expect(found.updates.count == 2)
        #expect(found.updates[0] == ChatMemory.Update(local: false, add: ["Prefers short replies", "Writes in British English"], forget: ["Prefers long replies"]))
        #expect(found.updates[1].local)
        #expect(found.updates[1].add == ["The app uses the warm palette"])
        #expect(found.visible == "Sure, I will keep replies short.\nAnything else?")
    }

    @Test func ignoresBlocksInsideOtherFencesAndUnknownOptions() {
        let example = "Example:\n````markdown\n```orc-memory\n- not a real note\n```\n````\n```orc-memory project\n- odd\n```"
        let found = ChatMemory.extract(example)
        #expect(found.updates.isEmpty)
        #expect(found.visible == example)
        let plain = "No memory here.\n\n\n```swift\nlet x = 1\n```"
        #expect(ChatMemory.extract(plain).visible == plain)
    }

    @Test func dropsAnUnclosedBlockWhileStreaming() {
        #expect(ChatMemory.streamingText("Done.\n```orc-memory\n- half a no") == "Done.")
        #expect(ChatMemory.extract("Done.\n```orc-memory\n- half").updates.isEmpty)
    }

    @Test func parsesAndRendersNotes() {
        let text = "# About me\n\n- One\n* Two\n\nThree\n-  \n"
        #expect(ChatMemory.notes(in: text) == ["One", "Two", "Three"])
        #expect(ChatMemory.render(["One", "Four"], keeping: text) == "# About me\n\n- One\n- Four")
        #expect(ChatMemory.render([]) == "")
    }

    @Test func applyAddsForgetsSkipsDuplicatesAndSecrets() throws {
        let memory = temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory.directory) }
        var changes = try memory.apply(.init(add: ["Likes calm colours", "likes calm colours", "Token " + "ghp" + "_abcdefghijklmnopqrstuvwxyz0123456789"]), to: .global)
        #expect(changes.map(\.text) == ["Likes calm colours"])
        #expect(changes.first?.scope == "global")
        #expect(try memory.read(.global) == "- Likes calm colours\n")

        changes = try memory.apply(.init(add: ["Likes bold colours"], forget: ["calm colours"]), to: .global)
        #expect(changes.map(\.action) == ["forget", "add"])
        #expect(ChatMemory.notes(in: try memory.read(.global)) == ["Likes bold colours"])

        try memory.undo(changes[1], in: .global)
        try memory.undo(changes[0], in: .global)
        #expect(ChatMemory.notes(in: try memory.read(.global)) == ["Likes calm colours"])
    }

    @Test func shortForgetTextOnlyMatchesWholeNotes() throws {
        let memory = temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory.directory) }
        try memory.apply(.init(add: ["Red", "Reds are warm"]), to: .global)
        let changes = try memory.apply(.init(forget: ["red"]), to: .global)
        #expect(changes.map(\.text) == ["Red"])
    }

    @Test func respectsTheSizeLimit() throws {
        let memory = temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory.directory) }
        let long = String(repeating: "a", count: ChatMemory.noteLimit + 1)
        #expect(try memory.apply(.init(add: [long]), to: .global).isEmpty)
        let notes = (0..<40).map { "Note \($0) " + String(repeating: "x", count: 250) }
        let added = try memory.apply(.init(add: notes), to: .global)
        #expect(added.count < notes.count)
        #expect(try memory.read(.global).utf8.count <= ChatMemory.byteLimit + 1)
        #expect(throws: ChatMemory.Failure.full) {
            try memory.save(String(repeating: "b", count: ChatMemory.byteLimit + 1), for: .global, replacing: try memory.read(.global))
        }
    }

    @Test func userSaveRefusesSecretsAndStaleEdits() throws {
        let memory = temporaryMemory()
        defer { try? FileManager.default.removeItem(at: memory.directory) }
        let scope = ChatMemoryScope.app(UUID())
        try memory.save("- First", for: scope, replacing: "")
        #expect(throws: ChatMemory.Failure.changed) { try memory.save("- Second", for: scope, replacing: "") }
        #expect(throws: ChatMemory.Failure.secret) {
            try memory.save("- key " + "AK" + "IAABCDEFGHIJKLMNOP", for: scope, replacing: try memory.read(scope))
        }
        try memory.save("", for: scope, replacing: try memory.read(scope))
        #expect(!FileManager.default.fileExists(atPath: memory.directory.appendingPathComponent(scope.fileName).path))
    }

    @Test func scopesMapToSeparateFiles() {
        let id = UUID()
        #expect(ChatMemoryScope.local(appID: id, projectPath: "/x") == .app(id))
        #expect(ChatMemoryScope.local(appID: nil, projectPath: nil) == nil)
        #expect(ChatMemoryScope.local(appID: nil, projectPath: "relative") == nil)
        #expect(ChatMemoryScope.global.fileName == "global.md")
        #expect(ChatMemoryScope.app(id).fileName == "app-\(id.uuidString).md")
        let project = ChatMemoryScope.project("/Users/me/work")
        #expect(project.fileName.hasPrefix("project-") && project.fileName.hasSuffix(".md") && !project.fileName.contains("/"))
        #expect(ChatMemory.defaultDirectory.path.hasSuffix("OrcPM/Memory"))
        #expect(!ChatMemory.defaultDirectory.path.contains("/Apps/"))
    }

    @Test func promptCarriesNotesAsDataAndExplainsTheBlock() {
        let prompt = ChatMemory.prompt(global: "- Likes \"quotes\"", local: "- Uses dark mode", localName: "the app Reels")
        #expect(prompt.contains(#""- Likes \"quotes\"""#))
        #expect(prompt.contains("Notes for the app Reels"))
        #expect(prompt.contains("```orc-memory local"))
        #expect(!ChatMemory.prompt(global: "", local: nil, localName: nil).contains("orc-memory local"))
    }
}

@Suite struct ChatToolAccessTests {
    @Test func claudeWebAccessAddsWebAndMCPButNeverShellOrWrites() {
        let args = WorkerKind.claudeChatArguments(model: "sonnet", effort: nil, imageDirectories: [], webAccess: true)
        let tools = args[args.firstIndex(of: "--tools")! + 1]
        #expect(tools == "Read,Glob,Grep,WebSearch,WebFetch,ToolSearch")
        #expect(args[args.firstIndex(of: "--allowedTools")! + 1] == "WebSearch,WebFetch,ToolSearch")
        #expect(args[args.firstIndex(of: "--permission-mode")! + 1] == "auto")
        #expect(args[args.firstIndex(of: "--permission-prompts")! + 1] == "none")
        #expect(args[args.firstIndex(of: "--setting-sources")! + 1] == "user")
        #expect(args.contains(#"{"disableAllHooks":true}"#))
        for banned in ["Bash", "Edit", "Write", "bypassPermissions", "--dangerously-skip-permissions"] {
            #expect(!args.joined(separator: " ").contains(banned))
        }
        #expect(!args.contains("--safe-mode"))
    }

    @Test func codexWebAccessTurnsLiveSearchOnOrOff() {
        let on = WorkerKind.codexChatArguments(directory: "/a", sandbox: "read-only", model: "m", reasoningEffort: nil, imagePaths: [], webAccess: true)
        #expect(on.contains("web_search=\"live\""))
        #expect(on[on.firstIndex(of: "--sandbox")! + 1] == "read-only")
        let off = WorkerKind.codexChatArguments(directory: "/a", sandbox: "read-only", model: "m", reasoningEffort: nil, imagePaths: [], webAccess: false)
        #expect(off.contains("web_search=\"disabled\""))
    }

    @Test func toolsPromptMatchesTheSwitch() {
        let on = WorkerKind.chatToolsPrompt(engine: .claude, webAccess: true, shellProposals: false)
        #expect(on.contains("WebFetch") && on.contains("ToolSearch") && on.contains("Never send"))
        let off = WorkerKind.chatToolsPrompt(engine: .claude, webAccess: false, shellProposals: true)
        #expect(off.contains("turned off") && off.contains("orc-shell"))
        #expect(WorkerKind.claudeChatEnvironment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
    }
}
