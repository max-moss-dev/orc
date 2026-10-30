import Foundation
import Testing
@testable import Orc

@Suite struct ChatShellTests {
    @Test func extractsTheBlockAndHidesIt() throws {
        let reply = "I will wait.\n```orc-shell\n{\"command\": \"sleep 50; echo done\", \"reason\": \"A 50 second timer\"}\n```\nApprove it."
        let found = try #require(ChatShellRequest.extract(from: reply))
        #expect(found.request.command == "sleep 50; echo done")
        #expect(found.request.reason == "A 50 second timer")
        #expect(found.request.status == "pending")
        #expect(!found.visibleText.contains("orc-shell"))
        #expect(found.visibleText.contains("I will wait."))
    }

    @Test func refusesEmptyOrHugeCommands() {
        #expect(ChatShellRequest.extract(from: "```orc-shell\n{\"command\": \"  \"}\n```") == nil)
        let huge = String(repeating: "a", count: ChatShellRequest.maxCommandLength + 1)
        #expect(ChatShellRequest.extract(from: "```orc-shell\n{\"command\": \"\(huge)\"}\n```") == nil)
        #expect(ChatShellRequest.extract(from: "no block here") == nil)
    }

    @Test func aModelCannotPreApproveItself() throws {
        let reply = "```orc-shell\n{\"command\": \"ls\", \"status\": \"done\", \"exitCode\": 0, \"output\": \"fake\"}\n```"
        let found = try #require(ChatShellRequest.extract(from: reply))
        #expect(found.request.status == "pending" && found.request.exitCode == nil && found.request.output == nil)
    }

    @Test func runsACommandAndReportsTheExitCode() async {
        let folder = FileManager.default.temporaryDirectory
        let ok = await ChatShellRunner.run("echo hello; echo oops 1>&2", in: folder)
        #expect(ok.exitCode == 0 && ok.output.contains("hello") && ok.output.contains("oops") && !ok.timedOut)
        let failed = await ChatShellRunner.run("exit 3", in: folder)
        #expect(failed.exitCode == 3)
    }

    @Test func stopsACommandThatRunsTooLong() async {
        let result = await ChatShellRunner.run("sleep 30", in: FileManager.default.temporaryDirectory, timeout: 1)
        #expect(result.timedOut)
    }

    @Test func longOutputKeepsTheStartAndTheEnd() {
        let text = "START" + String(repeating: "x", count: 50_000) + "END"
        let cut = ChatShellRunner.truncated(text)
        #expect(cut.hasPrefix("START") && cut.hasSuffix("END") && cut.count < 13_000)
    }
}
