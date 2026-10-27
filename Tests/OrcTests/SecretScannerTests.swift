import Foundation
import Testing
@testable import Orc

@Suite struct SecretScannerTests {
    private func kinds(_ text: String) -> [String] { SecretScanner.scan(text: text, file: "a.txt").map(\.kind) }

    @Test func detectsEachKind() {
        #expect(kinds("t = ghp_" + String(repeating: "a1B2", count: 9)) == ["GitHub token"])
        #expect(kinds("github_pat_" + String(repeating: "Ab3", count: 10)) == ["GitHub token"])
        #expect(kinds("id AKIAQWERTYUIOPASDFGH") == ["AWS access key id"])
        #expect(kinds("ASIAQWERTYUIOPASDFGH") == ["AWS access key id"])
        #expect(kinds("-----BEGIN RSA PRIVATE KEY-----") == ["Private key"])
        #expect(kinds("-----BEGIN PRIVATE KEY-----") == ["Private key"])
        #expect(kinds("k=sk-ant-api03-" + String(repeating: "Zq9", count: 10)) == ["Anthropic API key"])
        #expect(kinds("k=sk-" + String(repeating: "Zq9x", count: 10)) == ["OpenAI-style API key"])
        #expect(kinds("xoxb-1234567890-abcdefghij") == ["Slack token"])
        #expect(kinds("AIza" + String(repeating: "Ab3_", count: 8) + "Abc") == ["Google API key"])
        #expect(kinds(#"const apiKey = "Zq9xKd82hsLpWm4rT7vB""#) == ["Hard-coded credential"])
        #expect(kinds(#"password: 'correct-horse-battery'"#) == ["Hard-coded credential"])
    }

    @Test func redactsToFourCharacters() throws {
        let secret = "ghp_" + String(repeating: "a1B2", count: 9)
        let finding = try #require(SecretScanner.scan(text: secret, file: "a.txt").first)
        #expect(finding.redactedSample == "ghp_…")
        let message = SecretScanner.message(for: [finding], action: "commit")
        #expect(!message.contains(secret))
        #expect(message.contains("a.txt:1 GitHub token"))
    }

    @Test func ignoresPlaceholdersAndShortValues() {
        #expect(kinds(#"api_key = "your-api-key-goes-here""#).isEmpty)
        #expect(kinds(#"token: "<paste-your-token-here>""#).isEmpty)
        #expect(kinds(#"secret = "xxxxxxxxxxxxxxxxxxxx""#).isEmpty)
        #expect(kinds(#"password = "example-password-value""#).isEmpty)
        #expect(kinds(#"password = "short""#).isEmpty)
        #expect(kinds("AKIAEXAMPLEEXAMPLE12").isEmpty)
        #expect(kinds("just some ordinary text with sk-short").isEmpty)
    }

    @Test func fileNameRules() {
        for path in [".env", ".env.local", "app/.env.production", "id_rsa", "keys/id_ed25519", "cert.pem", "a/b.p12"] {
            #expect(SecretScanner.fileNameFinding(path) != nil, "\(path)")
        }
        for path in [".env.example", "id_rsa.pub", "environment.js", "readme.md"] {
            #expect(SecretScanner.fileNameFinding(path) == nil, "\(path)")
        }
    }

    @Test func diffScanReportsAddedLinesWithNumbers() {
        let diff = """
        diff --git a/src/a.js b/src/a.js
        index 1..2 100644
        --- a/src/a.js
        +++ b/src/a.js
        @@ -1,2 +10,3 @@
         context
        -old = "AKIAQWERTYUIOPASDFGH"
        +const k = "AKIAQWERTYUIOPASDFGH"
        diff --git a/.env b/.env
        new file mode 100644
        --- /dev/null
        +++ b/.env
        @@ -0,0 +1 @@
        +A=1
        """
        let findings = SecretScanner.scan(diff: diff)
        #expect(findings.map(\.summary) == ["src/a.js:11 AWS access key id", ".env:1 Environment file"])
    }

    // MARK: Real git

    private func makeRepo() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-scan-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try AppVersionControl.git(["init", "-b", "main"], in: folder)
        _ = try AppVersionControl.git(["config", "user.name", "T"], in: folder)
        _ = try AppVersionControl.git(["config", "user.email", "t@example.com"], in: folder)
        try "hello\n".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        _ = try AppVersionControl.git(["add", "-A"], in: folder)
        _ = try AppVersionControl.git(["commit", "-m", "base"], in: folder)
        return folder
    }

    @Test func commitWithTokenIsBlockedAndUnstaged() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let secret = "ghp_" + String(repeating: "a1B2", count: 9)
        try "const t = \"\(secret)\"\n".write(to: folder.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        do {
            try AppVersionControl.commitScanned(in: folder, message: "add")
            Issue.record("commit should have been blocked")
        } catch {
            #expect(error.localizedDescription.contains("app.js:1 GitHub token"))
            #expect(!error.localizedDescription.contains(secret))
        }
        #expect(try AppVersionControl.git(["diff", "--cached", "--name-only"], in: folder).isEmpty)
        #expect(try AppVersionControl.git(["rev-list", "--count", "HEAD"], in: folder) == "1")
    }

    @Test func cleanCommitPasses() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try "body { color: red }\n".write(to: folder.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)
        try AppVersionControl.commitScanned(in: folder, message: "style")
        #expect(try AppVersionControl.git(["rev-list", "--count", "HEAD"], in: folder) == "2")
    }

    @Test func pushIsBlockedWhenHistoryHoldsASecret() throws {
        let folder = try makeRepo()
        let remote = FileManager.default.temporaryDirectory.appendingPathComponent("orc-remote-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: remote) }
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        _ = try AppVersionControl.git(["init", "--bare", "-b", "main"], in: remote)
        _ = try AppVersionControl.git(["remote", "add", "origin", remote.path], in: folder)
        // No upstream yet: a clean tree pushes, then the next unpushed commit is scanned against @{u}.
        try AppVersionControl.pushScanned(in: folder, token: nil)
        try "k = \"AKIAQWERTYUIOPASDFGH\"\n".write(to: folder.appendingPathComponent("c.py"), atomically: true, encoding: .utf8)
        _ = try AppVersionControl.git(["add", "-A"], in: folder)
        _ = try AppVersionControl.git(["commit", "-m", "oops"], in: folder)
        do {
            try AppVersionControl.pushScanned(in: folder, token: nil)
            Issue.record("push should have been blocked")
        } catch {
            #expect(error.localizedDescription.contains("c.py:1 AWS access key id"))
        }
        #expect(try AppVersionControl.git(["rev-list", "--count", "main"], in: remote) == "1")
    }
}

@Suite struct ChatGitTargetTests {
    private func app() -> MiniAppDefinition { MiniAppDefinition(id: UUID(), kind: "chat", name: "A", source: .builtIn) }

    @Test func scopedConversationOnlyRunsOnItsOwnApp() {
        let (own, other) = (app(), app())
        let find: (UUID) -> MiniAppDefinition? = { $0 == other.id ? other : nil }
        #expect(ChatGitCommand.resolveTarget(commandTarget: nil, scopedApp: own, installed: find) == .success(own))
        #expect(ChatGitCommand.resolveTarget(commandTarget: own.id, scopedApp: own, installed: find) == .success(own))
        #expect(ChatGitCommand.resolveTarget(commandTarget: other.id, scopedApp: own, installed: find) == .failure(.otherApp))
    }

    @Test func generalConversationNeedsAnInstalledTarget() {
        let installed = app()
        let find: (UUID) -> MiniAppDefinition? = { $0 == installed.id ? installed : nil }
        #expect(ChatGitCommand.resolveTarget(commandTarget: installed.id, scopedApp: nil, installed: find) == .success(installed))
        #expect(ChatGitCommand.resolveTarget(commandTarget: nil, scopedApp: nil, installed: find) == .failure(.missing))
        #expect(ChatGitCommand.resolveTarget(commandTarget: UUID(), scopedApp: nil, installed: find) == .failure(.unknown))
    }
}
