import Foundation
import Testing
@testable import Orc

@Suite struct ManifestTests {
    private func decode(_ json: String) throws -> RuntimeWebAppManifest {
        try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(json.utf8))
    }

    @Test func versionOneManifestLoadsWithoutNewFields() throws {
        let manifest = try decode(#"{"schemaVersion":1,"id":"a","name":"A"}"#)
        #expect(manifest.version == nil)
        #expect(manifest.repo == nil)
        #expect(manifest.targets == [.mac])
    }

    @Test func distributionFieldsRoundTrip() throws {
        let manifest = try decode(#"{"id":"a","name":"A","version":"1.2.0","repo":"https://github.com/x/y","minOrcVersion":"0.3","install":["npm","ci"],"feedback":"https://github.com/x/y/issues"}"#)
        #expect(manifest.version == "1.2.0")
        #expect(manifest.install == ["npm", "ci"])
        let again = try decode(String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self))
        #expect(again == manifest)
    }

    @Test func unknownTargetsAreDropped() throws {
        let manifest = try decode(#"{"id":"a","name":"A","targets":["web","hologram"]}"#)
        #expect(manifest.targets == [.mac, .web])
    }

    @Test func semanticVersionOrdering() throws {
        #expect(try #require(SemanticVersion("1.2.9")) < #require(SemanticVersion("1.10.0")))
        #expect(SemanticVersion("v2.0") == SemanticVersion("2.0.0"))
        #expect(SemanticVersion("1.x") == nil)
        #expect(SemanticVersion("") == nil)
    }

    @Test func safeRelativePaths() {
        #expect(ChatMiniAppArtifact.isSafeRelativePath("lib/server.js"))
        #expect(!ChatMiniAppArtifact.isSafeRelativePath("../etc/passwd"))
        #expect(!ChatMiniAppArtifact.isSafeRelativePath("/abs"))
        #expect(!ChatMiniAppArtifact.isSafeRelativePath(".git/config"))
        #expect(!ChatMiniAppArtifact.isSafeRelativePath(""))
    }

    @Test func artifactWithFenceInsideCodeIsRead() throws {
        let html = #"<script>const fence = \"```\"; if (line.startsWith('```')) code()</script>"#
        let reply = "Added code blocks.\n\n```orc-miniapp\n{\"name\":\"Notes\",\"html\":\"\(html)\",\"details\":\"{ not a brace }\"}\n```\n\nDone."
        let result = try #require(try ChatMiniAppArtifact.extract(from: reply))
        #expect(result.artifact.name == "Notes")
        #expect(result.artifact.html.contains("startsWith('```')"))
        #expect(result.visibleText.hasPrefix("Added code blocks."))
        #expect(result.visibleText.hasSuffix("Done."))
        #expect(!result.visibleText.contains("```"))
    }

    @Test func anUpdateMayLeaveTheNameOut() throws {
        let id = UUID().uuidString
        let update = try #require(try ChatMiniAppArtifact.extract(from: "```orc-miniapp\n{\"operation\":\"update\",\"targetAppID\":\"\(id)\",\"html\":\"<p>x</p>\"}\n```"))
        #expect(update.artifact.name == nil)
        #expect(throws: ChatMiniAppArtifact.ArtifactError.self) {
            try ChatMiniAppArtifact.extract(from: "```orc-miniapp\n{\"operation\":\"create\",\"html\":\"<p>x</p>\"}\n```")
        }
    }

    @Test func incompleteArtifactIsReported() {
        #expect(throws: ChatMiniAppArtifact.ArtifactError.self) {
            try ChatMiniAppArtifact.extract(from: "```orc-miniapp\n{\"name\":\"A\",\"html\":\"<p>")
        }
    }

    @Test func strayBackslashInCodeIsDropped() throws {
        let reply = #"```orc-miniapp"# + "\n" + #"{"name":"Notes","html":"<script>function mark() {\ before = 1; } const q = \"a\\b\";\n</script>"}"# + "\n```"
        let result = try #require(try ChatMiniAppArtifact.extract(from: reply))
        #expect(result.artifact.html == "<script>function mark() { before = 1; } const q = \"a\\b\";\n</script>")
    }

    @Test func missingLastBraceBeforeFenceIsClosed() throws {
        let reply = "Blue accent.\n\n```orc-miniapp\n{\"name\":\"Notes\",\"html\":\"<p>}</p>\",\"files\":{\"css/a.css\":\".a{color:blue}\"}\n```\n\nDone."
        let result = try #require(try ChatMiniAppArtifact.extract(from: reply))
        #expect(result.artifact.files?["css/a.css"] == ".a{color:blue}")
        #expect(result.visibleText.hasPrefix("Blue accent."))
        #expect(result.visibleText.hasSuffix("Done."))
        #expect(!result.visibleText.contains("```"))
    }

    @Test func replyCutInsideAStringStaysIncomplete() {
        #expect(throws: ChatMiniAppArtifact.ArtifactError.self) {
            try ChatMiniAppArtifact.extract(from: "```orc-miniapp\n{\"name\":\"A\",\"html\":\"<p>```")
        }
    }

    @Test func badArtifactSaysWhatIsWrong() {
        do {
            _ = try ChatMiniAppArtifact.extract(from: "```orc-miniapp\n{\"html\":\"<p>hi</p>\"}\n```")
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("needs a name"))
        }
    }
}

@Suite struct WorkerKindTests {
    @Test func removedGeminiWorkerLoadsAsCodex() throws {
        let decoded = try JSONDecoder().decode([WorkerKind].self, from: Data(#"["gemini","claude","codex"]"#.utf8))
        #expect(decoded == [.codex, .claude, .codex])
    }
}
