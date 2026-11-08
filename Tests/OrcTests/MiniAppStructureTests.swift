import Foundation
import Testing
@testable import Orc

@Suite struct MiniAppStructureTests {
    @Test func libraryIsInstalledOnlyWhenReferenced() {
        #expect(MiniAppUILibrary.isReferenced(html: "<script src=\"vendor/orc-ui.js\"></script>", files: [:]))
        #expect(MiniAppUILibrary.isReferenced(html: "<html></html>", files: ["js/main.js": "// loads vendor/orc-ui.js"]))
        #expect(!MiniAppUILibrary.isReferenced(html: "<html></html>", files: [:]))
        #expect(MiniAppUILibrary.source.contains("window.OrcUI"))
        #expect(MiniAppUILibrary.source.contains("UI.motion = motion"))
        #expect(MiniAppStyleKit.isReferenced(html: "<link rel=\"stylesheet\" href=\"vendor/orc-kit.css\">", files: [:]))
        #expect(!MiniAppStyleKit.isReferenced(html: "<html></html>", files: [:]))
        #expect(MiniAppStyleKit.source.contains("--spring-bouncy"))
        #expect(DesignGuide.promptSection(enabled: true).contains("vendor/orc-kit.css"))
    }

    @Test func folderTokenChangesOnEditAndDelete() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sub = folder.appendingPathComponent("js", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "a".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "x".write(to: sub.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        let first = AppStore.folderVersionToken(at: folder)
        #expect(first == AppStore.folderVersionToken(at: folder))
        try "xy".write(to: sub.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        let second = AppStore.folderVersionToken(at: folder)
        #expect(first != second)
        try FileManager.default.removeItem(at: sub.appendingPathComponent("a.js"))
        #expect(second != AppStore.folderVersionToken(at: folder))
    }
}

@Suite struct ChatToolCallTests {
    @Test func fileArgumentsBecomeDataURLs() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc tool \(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let args = ChatToolCall.resolveGenerated(#"{"src":"file://generated","keep":"x"}"#, paths: [file.path])
        guard case .success(let inlined) = ChatToolCall.inlineFiles(in: args) else { Issue.record("inline failed"); return }
        #expect(inlined.contains("data:image/png;base64,iVBORw=="))
        #expect(inlined.contains("\"keep\":\"x\""))
        guard case .failure = ChatToolCall.inlineFiles(in: #"{"src":"file:///etc/hosts"}"#) else { Issue.record("read outside the allowed folders"); return }
        #expect((try? ChatToolCall.inlineFiles(in: #"{"a":1}"#).get()) == #"{"a":1}"#)
    }

    private func app(tools: [AppToolSpec]) -> MiniAppDefinition {
        MiniAppDefinition(id: UUID(), kind: "runtimeWeb", name: "Music", details: "", source: .runtimeWeb, icon: "music.note", promptTemplate: "",
                          worker: .claude, model: "", provider: "", projectPath: "", runtimeID: "music",
                          runtimeWebManifest: RuntimeWebAppManifest(id: "music", name: "Music", tools: tools), runtimeFolderPath: nil)
    }

    @Test func extractsAKnownToolWithItsArguments() throws {
        let music = app(tools: [AppToolSpec(name: "addToPlaylist", description: "Add", parameters: nil)])
        let reply = "Adding it.\n```orc-tool\n{\"tool\":\"addToPlaylist\",\"args\":{\"title\":\"Weightless\",\"n\":2}}\n```"
        let found = try #require(ChatToolCall.extract(from: reply, scopedApp: music) { _ in music })
        #expect(found.call.tool == "addToPlaylist")
        #expect(found.call.arguments == "{\"n\":2,\"title\":\"Weightless\"}")
        #expect(found.visibleText == "Adding it.")
    }

    @Test func ignoresAToolTheAppDoesNotOffer() {
        let music = app(tools: [AppToolSpec(name: "play", description: "Play", parameters: nil)])
        #expect(ChatToolCall.extract(from: "```orc-tool\n{\"tool\":\"deleteEverything\"}\n```", scopedApp: music) { _ in music } == nil)
    }

    @Test func instructionsListToolsAndSkills() {
        var music = app(tools: [AppToolSpec(name: "play", description: "Play a track", parameters: "{\"id\": \"track id\"}")])
        music.runtimeWebManifest?.skills = [AppSkillSpec(name: "calm", description: "Calm playlists", instructions: "Prefer ambient.")]
        let text = ChatToolCall.instructions(for: [music], scoped: false)
        #expect(text.contains("tool play: Play a track"))
        #expect(text.contains("Prefer ambient."))
        // An app without tools adds nothing; the built-in logs tool is always offered.
        #expect(ChatToolCall.instructions(for: [app(tools: [])], scoped: false) == ChatToolCall.logsInstructions + ChatToolCall.screenshotInstructions)
    }
}

@Suite struct WebSurfaceTests {
    @Test func onlyBareHostsAreValid() {
        #expect(WebSurfaceService.isValidHost("music.youtube.com"))
        #expect(WebSurfaceService.isValidHost("accounts.google.com"))
        #expect(!WebSurfaceService.isValidHost("https://music.youtube.com"))
        #expect(!WebSurfaceService.isValidHost("music.youtube.com/watch"))
        #expect(!WebSurfaceService.isValidHost("localhost"))
        #expect(!WebSurfaceService.isValidHost("evil.com:8080"))
    }

    @Test func manifestKeepsWebHostsAndPermission() throws {
        let manifest = RuntimeWebAppManifest(id: "m", name: "M", permissions: [.webSurface], webHosts: ["music.youtube.com"])
        let decoded = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: JSONEncoder().encode(manifest))
        #expect(decoded.webHosts == ["music.youtube.com"])
        #expect(decoded.permissions == [.webSurface])
    }
}
