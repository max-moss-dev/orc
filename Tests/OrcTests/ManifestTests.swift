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
}

@Suite struct WorkerKindTests {
    @Test func removedGeminiWorkerLoadsAsCodex() throws {
        let decoded = try JSONDecoder().decode([WorkerKind].self, from: Data(#"["gemini","claude","codex"]"#.utf8))
        #expect(decoded == [.codex, .claude, .codex])
    }
}
