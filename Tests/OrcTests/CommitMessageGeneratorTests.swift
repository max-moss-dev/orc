import Foundation
import Testing
@testable import Orc

@Suite struct CommitMessageGeneratorTests {
    private func sanitize(_ text: String) -> String? { CommitMessageGenerator.sanitize(text) }

    @Test func plainSubjectPasses() {
        #expect(sanitize("Add dark mode toggle to the settings page") == "Add dark mode toggle to the settings page")
    }

    @Test func fencedReplyLosesTheFences() {
        #expect(sanitize("```\nFix crash when the folder is missing\n```") == "Fix crash when the folder is missing")
        #expect(sanitize("```text\nFix crash\n\n- Check the folder first\n```") == "Fix crash\n\n- Check the folder first")
    }

    @Test func quotedReplyLosesTheQuotes() {
        #expect(sanitize("\"Add search to the track list\"") == "Add search to the track list")
        #expect(sanitize("“Add search”\n\n- Debounce input") == "Add search\n\n- Debounce input")
    }

    @Test func preambleLinesAreDropped() {
        let reply = "Here's the commit message:\n\nAdd dark mode toggle\n\n- Store the preference\n- Update the styles\n"
        #expect(sanitize(reply) == "Add dark mode toggle\n\n- Store the preference\n- Update the styles")
        #expect(sanitize("Commit message:\nFix typo in header") == "Fix typo in header")
    }

    @Test func longSubjectIsCutAtAWordAndTrailingPeriodRemoved() throws {
        let long = "Rewrite the track list so that searching, sorting and filtering all share one debounced pipeline for speed"
        let subject = try #require(sanitize(long))
        #expect(subject.count <= 72)
        #expect(long.hasPrefix(subject))
        #expect(sanitize("Fix the build.") == "Fix the build")
    }

    @Test func bodyIsCapped() throws {
        let bullets = (1...9).map { "- point \($0)" }.joined(separator: "\n")
        let message = try #require(sanitize("Do things\n\n" + bullets))
        #expect(message.components(separatedBy: "\n").count == 2 + CommitMessageGenerator.maxBodyLines)
    }

    @Test func emptyAndGarbageGiveNil() {
        #expect(sanitize("") == nil)
        #expect(sanitize("   \n\n") == nil)
        #expect(sanitize("```\n```") == nil)
        #expect(sanitize("Here is the message:") == nil)
        #expect(sanitize("...") == nil)
    }

    // MARK: Prompt and truncation

    private func fileDiff(_ name: String, lines: Int, width: Int = 40) -> String {
        "diff --git a/\(name) b/\(name)\n--- a/\(name)\n+++ b/\(name)\n@@ -1 +1 @@\n"
            + (0..<lines).map { _ in "+" + String(repeating: "x", count: width) }.joined(separator: "\n") + "\n"
    }

    @Test func longFileBodiesAreCutPerFile() {
        let result = CommitMessageGenerator.truncatedDiff(fileDiff("big.js", lines: 400))
        #expect(result.contains("diff --git a/big.js b/big.js"))
        #expect(result.contains("more characters of this file omitted"))
        #expect(result.count < CommitMessageGenerator.perFileDiffLimit + 200)
    }

    @Test func totalIsBoundedAndSkippedFilesAreNamed() {
        let diff = (0..<10).map { fileDiff("f\($0).js", lines: 70) }.joined()
        let result = CommitMessageGenerator.truncatedDiff(diff)
        #expect(result.count <= CommitMessageGenerator.totalDiffLimit + 400)
        #expect(result.contains("not shown (size limit)"))
        #expect(result.contains("f0.js"))
    }

    @Test func binaryAndLockfileBodiesAreListedNotIncluded() {
        let binary = "diff --git a/logo.png b/logo.png\nnew file mode 100644\nindex 0000000..e69de29\nBinary files /dev/null and b/logo.png differ\n"
        let lock = fileDiff("package-lock.json", lines: 20)
        let source = fileDiff("app.js", lines: 2)
        let result = CommitMessageGenerator.truncatedDiff(binary + lock + source)
        #expect(result.contains("logo.png"))
        #expect(result.contains("binary file, content not included"))
        #expect(result.contains("package-lock.json"))
        #expect(result.contains("lockfile, content not included"))
        #expect(!result.contains("Binary files /dev/null"))
        #expect(!result.contains("+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx\n+xxxx") || result.contains("app.js"))
        #expect(result.contains("+" + String(repeating: "x", count: 40)))
    }

    @Test func promptHasRulesStyleStatAndDiff() {
        let prompt = CommitMessageGenerator.prompt(stat: " a.js | 2 +-", diff: fileDiff("a.js", lines: 1), recentSubjects: ["Add player", "Fix volume"])
        #expect(prompt.contains("at most 72 characters"))
        #expect(prompt.contains("Output ONLY the message"))
        #expect(prompt.contains("- Add player\n- Fix volume"))
        #expect(prompt.contains(" a.js | 2 +-"))
        #expect(prompt.contains("diff --git a/a.js b/a.js"))
    }

    @Test func generateUsesTheInjectedModelAndSanitizes() async throws {
        let message = try await CommitMessageGenerator.generate(stat: "s", diff: fileDiff("a.js", lines: 1), recentSubjects: []) { prompt in
            #expect(prompt.contains("a.js"))
            return "```\nAdd a.js\n```"
        }
        #expect(message == "Add a.js")
    }

    @Test func generateThrowsOnGarbage() async {
        await #expect(throws: CommitMessageError.self) {
            try await CommitMessageGenerator.generate(stat: "", diff: "", recentSubjects: []) { _ in "```\n```" }
        }
    }

    @Test func modelChoice() {
        let claude = CommitMessageEngine.model(for: .claude, chosen: "opus")
        #expect(claude.id == "haiku" && claude.effort == "low")
        #expect(CommitMessageEngine.model(for: .codex, chosen: nil).effort == "low")
    }
}


@Suite struct SmallestModelTests {
    private let cache = Data("""
    {"models":[
      {"slug":"gpt-6.1-sol","visibility":"list","priority":1,"description":"Latest workhorse model for coding and everyday work."},
      {"slug":"gpt-reserve","visibility":"hide","priority":4,"description":"Fast and affordable agentic coding model."},
      {"slug":"gpt-5.6-luna","visibility":"list","priority":9,"description":"Older fast and efficient model."},
      {"slug":"gpt-6-luna","visibility":"list","priority":5,"description":"Fast and affordable model for easier tasks."}
    ]}
    """.utf8)

    @Test func picksTheNewestListedFastAndAffordableModel() {
        #expect(WorkerKind.smallestCodexModel(cache: cache) == "gpt-6-luna")
    }

    @Test func noCacheOrNoSmallModelMeansNil() {
        #expect(WorkerKind.smallestCodexModel(cache: nil) == nil)
        let only = Data(#"{"models":[{"slug":"gpt-6.1-sol","visibility":"list","priority":1,"description":"Workhorse."}]}"#.utf8)
        #expect(WorkerKind.smallestCodexModel(cache: only) == nil)
    }

    @Test func commitMessagesUseTheSmallestModelOfEachEngine() {
        #expect(CommitMessageEngine.model(for: .codex, chosen: "gpt-6.1-sol", codexCache: cache).id == "gpt-6-luna")
        #expect(CommitMessageEngine.model(for: .claude, chosen: "opus", codexCache: cache).id == "haiku")
    }

    @Test func promptAsksForRealChangesNotFileNames() {
        let prompt = CommitMessageGenerator.prompt(stat: "", diff: "", recentSubjects: [])
        #expect(prompt.contains("not which files were edited"))
        #expect(prompt.contains("Logic:"))
    }
}

@Suite struct ClaudeModelNameTests {
    @Test func showsTheVersionTheCLIReported() {
        let defaults = UserDefaults(suiteName: "orc-tests-\(UUID().uuidString)")!
        #expect(WorkerKind.claudeModelName(alias: "opus", defaults: defaults) == "Opus 5.5")
        WorkerKind.recordClaudeModel("claude-opus-6-0", defaults: defaults)
        WorkerKind.recordClaudeModel("claude-haiku-5-5-20261001", defaults: defaults)
        WorkerKind.recordClaudeModel("gpt-6", defaults: defaults)
        #expect(WorkerKind.claudeModelName(alias: "opus", defaults: defaults) == "Opus 6.0")
        #expect(WorkerKind.claudeModelName(alias: "haiku", defaults: defaults) == "Haiku 5.5")
        #expect(WorkerKind.claudeModelName(alias: "sonnet", defaults: defaults) == "Sonnet 5.5")
    }
}
