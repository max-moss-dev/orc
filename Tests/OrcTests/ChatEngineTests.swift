import Foundation
import Testing
@testable import Orc

enum ClaudeFixtures {
    // Real output of `claude -p --output-format stream-json --verbose`, with usage and plugin details removed.
    static let readFile = #"""
    {"type":"system","subtype":"init","cwd":"/private/tmp/claude-501/chatcwd","tools":["Glob","Grep","Read"],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"dontAsk","apiKeySource":"none","claude_code_version":"2.1.312"}
    {"type":"assistant","message":{"model":"claude-haiku-5-5","id":"msg_011CgWKdSPHgYYgGgdYHh9gS","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_01VQXmAZsfSTTheatq67GRdP","name":"Read","input":{"file_path":"/private/tmp/claude-501/chatcwd/hello.txt"},"caller":{"type":"direct"}}],"stop_reason":null,"stop_sequence":null},"parent_tool_use_id":null,"wire_tool_inputs":{"toolu_01VQXmAZsfSTTheatq67GRdP":{"file_path":"/private/tmp/claude-501/chatcwd/hello.txt"}}}
    {"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour"}}
    {"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_01VQXmAZsfSTTheatq67GRdP","type":"tool_result","content":"1\tviolet-otter\n2\t"}]},"parent_tool_use_id":null,"tool_use_result":{"type":"text","file":{"filePath":"/private/tmp/claude-501/chatcwd/hello.txt","content":"violet-otter\n","numLines":2,"startLine":1,"totalLines":2}}}
    {"type":"assistant","message":{"model":"claude-haiku-5-5","id":"msg_011CgWKdWvdEF7Eze3vcgqap","type":"message","role":"assistant","content":[{"type":"text","text":"violet-otter"}],"stop_reason":null,"stop_sequence":null},"parent_tool_use_id":null}
    {"stop_reason":"end_turn","terminal_reason":"completed","is_error":false,"num_turns":2,"subtype":"success","api_error_status":null,"result":"violet-otter","type":"result"}
    """#

    // Real output of `claude -p --output-format stream-json --verbose`, with usage and plugin details removed.
    static let notLoggedIn = #"""
    {"type":"system","subtype":"ui_invalidate","event":"ui.render","prompts_screened":true,"uuid":"0fbee8c6-adb1-4b8f-9bbf-f2c303713fa5","session_id":"5efd0f06-3557-4e00-aae9-7ebea2717710"}
    {"type":"system","subtype":"init","cwd":"/private/tmp/claude-501/chatcwd","tools":["Glob","Grep","Read"],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"dontAsk","apiKeySource":"none","claude_code_version":"2.1.312"}
    {"type":"assistant","message":{"id":"3d775c47-6312-4adb-a9b6-0cb783ccca93","model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","stop_sequence":"","type":"message","content":[{"type":"text","text":"Not logged in \u00b7 Please run /login"}]},"parent_tool_use_id":null,"error":"authentication_failed","is_api_error_message":true}
    {"stop_reason":"stop_sequence","terminal_reason":"api_error","is_error":true,"num_turns":1,"subtype":"success","api_error_status":null,"result":"Not logged in \u00b7 Please run /login","type":"result"}
    """#
}

struct ChatEngineCommandTests {
    @Test func codexArgumentsAreUnchanged() {
        let args = WorkerKind.codexChatArguments(directory: "/app", sandbox: "read-only", model: "gpt-6.1-sol", reasoningEffort: "high", imagePaths: ["/a/x.png"])
        #expect(args == ["exec", "--cd", "/app", "--skip-git-repo-check", "--json", "--sandbox", "read-only", "--model", "gpt-6.1-sol",
                         "-c", "model_reasoning_effort=\"high\"", "--image", "/a/x.png", "-"])
    }

    @Test func claudeArgumentsAreReadOnlyAndTakeThePromptFromStdin() {
        let args = WorkerKind.claudeChatArguments(model: "sonnet", effort: "medium", imageDirectories: ["/pics"])
        #expect(args == ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--model", "sonnet", "--effort", "medium",
                         "--tools", "Read,Glob,Grep", "--permission-mode", "dontAsk", "--strict-mcp-config", "--safe-mode",
                         "--no-session-persistence", "--add-dir", "/pics"])
        let joined = args.joined(separator: " ")
        for tool in ["Bash", "Edit", "Write", "WebFetch", "bypassPermissions"] { #expect(!joined.contains(tool)) }
        #expect(args.last == "/pics")
        #expect(!WorkerKind.claudeChatArguments(model: "opus", effort: nil, imageDirectories: []).contains("--effort"))
    }

    @Test func claudePromptListsImagesAndStaysOutOfArguments() {
        let prompt = WorkerKind.claudeChatPrompt("secret question", imagePaths: ["/pics/a.png"])
        #expect(prompt.hasPrefix("secret question"))
        #expect(prompt.contains("- /pics/a.png"))
        #expect(WorkerKind.claudeChatPrompt("hi", imagePaths: []) == "hi")
        #expect(!WorkerKind.claudeChatArguments(model: "sonnet", effort: "low", imageDirectories: []).contains { $0.contains("secret") })
    }
}

struct ChatEngineModelTests {
    @Test func storedModelFromAnotherEngineFallsBackToTheDefault() {
        let claude = WorkerKind.claude.chatModels
        #expect(WorkerKind.resolvedChatModel("gpt-6.1-sol", in: claude, default: WorkerKind.claude.defaultChatModel) == "sonnet")
        #expect(WorkerKind.resolvedChatModel("opus", in: claude, default: "sonnet") == "opus")
        #expect(WorkerKind.resolvedChatModel(nil, in: claude, default: "sonnet") == "sonnet")
        let codex = [ChatModelOption(id: "gpt-6.1-sol", name: "GPT")]
        #expect(WorkerKind.resolvedChatModel("sonnet", in: codex, default: "gpt-6.1-sol") == "gpt-6.1-sol")
    }

    @Test func effortFallsBackToMediumOrTheFirstLevel() {
        #expect(WorkerKind.resolvedChatEffort("high", levels: ["low", "medium", "high"]) == "high")
        #expect(WorkerKind.resolvedChatEffort("xhigh", levels: ["low", "medium", "high"]) == "medium")
        #expect(WorkerKind.resolvedChatEffort(nil, levels: ["minimal", "low"]) == "minimal")
    }

    @Test func claudeOffersStableAliases() {
        #expect(WorkerKind.claude.chatModels.map(\.id) == ["opus", "sonnet", "haiku"])
        #expect(WorkerKind.claude.chatModels.contains { $0.id == WorkerKind.claude.defaultChatModel })
    }

    @Test func codexModelsComeFromTheCacheOrFallBack() {
        let cache = Data(#"{"models":[{"slug":"gpt-a","display_name":"GPT-A-Sol","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"max"}]},{"slug":"hidden","visibility":"hide"},{"slug":"gpt-a","visibility":"list"}]}"#.utf8)
        #expect(WorkerKind.codexModelOptions(cache: cache) == [ChatModelOption(id: "gpt-a", name: "GPT-A Sol", efforts: ["low", "max"])])
        #expect(WorkerKind.codexModelOptions(cache: nil).map(\.id) == [WorkerKind.codex.defaultChatModel])
    }

    @Test func engineFollowsTheChoiceThenWhatIsInstalled() {
        #expect(WorkerKind.chatEngine(chosen: .claude) { _ in false } == .claude)
        #expect(WorkerKind.chatEngine(chosen: nil) { $0 == .claude } == .claude)
        #expect(WorkerKind.chatEngine(chosen: nil) { _ in true } == .codex)
        #expect(WorkerKind.chatEngine(chosen: nil) { _ in false } == .codex)
    }

    @Test func errorsBecomeReadablePerEngine() {
        #expect(WorkerKind.claude.readableChatError("Not logged in · Please run /login") == WorkerKind.claude.loginHint)
        #expect(WorkerKind.codex.readableChatError("401 Unauthorized") == WorkerKind.codex.loginHint)
        #expect(WorkerKind.claude.readableChatError("Claude usage limit reached").contains("usage limit"))
        #expect(WorkerKind.claude.readableChatError("error: unknown option '--safe-mode'").contains("too old"))
        #expect(WorkerKind.claude.readableChatError("something else") == "something else")
        #expect(WorkerKind.claude.loginHint.contains("`claude auth login`"))
        #expect(WorkerKind.codex.installHint.contains("`codex login`"))
    }
}

struct ClaudeStreamParserTests {
    private func parse(_ fixture: String) -> [ClaudeStreamParser.Output] {
        var parser = ClaudeStreamParser()
        return fixture.split(separator: "\n").map { parser.parse(String($0)) }
    }

    @Test func streamedChunksGrowTheThinkingAndTheText() {
        var parser = ClaudeStreamParser()
        _ = parser.parse(#"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1"}}}"#)
        _ = parser.parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}}"#)
        let thought = parser.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Plan the layout"}}}"#)
        #expect(thought.activities.first?.id == "msg_1-0" && thought.activities.first?.kind == "thinking" && thought.activities.first?.running == true)
        _ = parser.parse(#"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text"}}}"#)
        let first = parser.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hello "}}}"#)
        let second = parser.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"world"}}}"#)
        #expect(first.partialText == "Hello " && second.partialText == "Hello world")
        #expect(second.activities.first?.id == "msg_1-1" && second.activities.first?.running == true)
    }

    @Test func toolUseIsOpenedAndClosedByItsResult() {
        let outputs = parse(ClaudeFixtures.readFile)
        let steps = outputs.flatMap(\.activities)
        #expect(steps.first?.title == "Session started")
        let reads = steps.filter { $0.id == "toolu_01VQXmAZsfSTTheatq67GRdP" }
        #expect(reads.count == 2)
        #expect(reads[0].kind == "files" && reads[0].running && reads[0].detail == "/private/tmp/claude-501/chatcwd/hello.txt")
        #expect(!reads[1].running && reads[1].detail?.contains("violet-otter") == true)
    }

    @Test func assistantTextAndTheFinalAnswerAreReported() {
        let outputs = parse(ClaudeFixtures.readFile)
        #expect(outputs.compactMap(\.text) == ["violet-otter"])
        #expect(outputs.compactMap(\.answer) == ["violet-otter"])
        #expect(outputs.compactMap(\.error).isEmpty)
        #expect(outputs.flatMap(\.activities).contains { $0.kind == "message" && $0.detail == "violet-otter" })
    }

    @Test func notLoggedInIsAnErrorAndTheSyntheticMessageIsHidden() {
        let outputs = parse(ClaudeFixtures.notLoggedIn)
        #expect(outputs.compactMap(\.text).isEmpty)
        #expect(outputs.compactMap(\.answer).isEmpty)
        let error = outputs.compactMap(\.error).first
        #expect(error?.contains("Not logged in") == true)
        #expect(WorkerKind.claude.readableChatError(error ?? "") == WorkerKind.claude.loginHint)
        #expect(outputs.flatMap(\.activities).contains { $0.kind == "error" })
    }

    @Test func thinkingAndFailedToolResultsMapToActivities() {
        var parser = ClaudeStreamParser()
        let thinking = parser.parse(#"{"type":"assistant","message":{"id":"m1","model":"claude-sonnet-5-5","content":[{"type":"thinking","thinking":"hmm"},{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}"#)
        #expect(thinking.activities.map(\.kind) == ["thinking", "tool"])
        let failed = parser.parse(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":[{"type":"text","text":"denied"}]}]}}"#)
        #expect(failed.activities.first?.title == "Failed: Calling Bash")
        #expect(failed.activities.first?.running == false)
    }

    @Test func garbageLinesAreIgnored() {
        var parser = ClaudeStreamParser()
        #expect(parser.parse("not json") == ClaudeStreamParser.Output())
        #expect(parser.parse(#"{"type":"rate_limit_event"}"#) == ClaudeStreamParser.Output())
    }
}

struct ClaudeSandboxTests {
    private func run(_ profile: String, _ executable: String, _ arguments: [String], cwd: String) throws -> Int32 {
        let process = Process()
        let wrapped = AppSandbox.wrap(executable: executable, arguments: arguments, profile: profile)
        process.executableURL = URL(fileURLWithPath: wrapped.executable)
        process.arguments = wrapped.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func profileKeepsHomeClosedExceptClaudesOwnFiles() {
        let profile = AppSandbox.claudeChatProfile(home: "/Users/x", workingDirectory: "/Users/x/Apps/a", executable: "/Users/x/.local/bin/claude")
        #expect(profile.contains("(deny file-read* (subpath \"/Users/x\"))"))
        #expect(profile.contains("(allow file-read* (subpath \"/Users/x/Apps/a\"))"))
        #expect(profile.contains("(allow file-write* (subpath \"/Users/x/.claude\"))"))
        #expect(profile.contains("(allow file-write* (prefix \"/Users/x/.claude.json\"))"))
        #expect(profile.contains("(allow file-read* (literal \"/Users/x/Library/Keychains/login.keychain-db\"))"))
        #expect(!profile.contains("(allow file-read* (subpath \"/Users/x/.local\"))"))
        #expect(!profile.contains("(allow file-write* (subpath \"/Users/x/Apps/a\"))"))
    }

    @Test func sandboxLimitsAClaudeReply() throws {
        guard AppSandbox.isAvailable else { return }
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".orc-claude-sandbox-test-\(UUID().uuidString)")
        let app = home.appendingPathComponent("Apps/a"), config = home.appendingPathComponent(".claude"), secrets = home.appendingPathComponent(".ssh")
        for dir in [app, config, secrets] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: home) }
        try "a".write(to: app.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "k".write(to: secrets.appendingPathComponent("id"), atomically: true, encoding: .utf8)
        let profile = AppSandbox.claudeChatProfile(home: home.path, workingDirectory: app.path, executable: "/bin/cat")
        let cwd = app.path
        #expect(try run(profile, "/bin/cat", [app.appendingPathComponent("a.txt").path], cwd: cwd) == 0)
        #expect(try run(profile, "/bin/cat", [secrets.appendingPathComponent("id").path], cwd: cwd) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(app.path)/w.txt'"], cwd: cwd) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(config.path)/w.txt'"], cwd: cwd) == 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(home.path)/.claude.json.tmp.1'"], cwd: cwd) == 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(home.path)/other'"], cwd: cwd) != 0)
    }

    @Test func installedClaudeStillSignsInInsideTheProfile() throws {
        guard AppSandbox.isAvailable, let executable = WorkerKind.claude.chatExecutable else { return }
        let direct = Process()
        direct.executableURL = URL(fileURLWithPath: executable)
        direct.arguments = ["auth", "status"]
        direct.standardOutput = FileHandle.nullDevice
        direct.standardError = FileHandle.nullDevice
        try direct.run()
        direct.waitUntilExit()
        guard direct.terminationStatus == 0 else { return }
        let profile = AppSandbox.claudeChatProfile(workingDirectory: NSTemporaryDirectory(), executable: executable)
        #expect(try run(profile, executable, ["auth", "status"], cwd: NSTemporaryDirectory()) == 0)
    }
}

@Suite struct UsageLimitsTests {
    @Test func readsClaudeWindowsAsPercentages() throws {
        let json = #"{"status":"allowed","unifiedWindows":{"seven_day":{"utilization":0.5,"resetsAt":1793577600},"five_hour":{"utilization":0.42,"resetsAt":1793329800}}}"#
        let info = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let windows = UsageLimits.parseClaude(info)
        #expect(windows.map(\.label) == ["5-hour limit", "Weekly · all models"])
        #expect(windows.map { Int($0.percent.rounded()) } == [42, 50])
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1793329800))
    }

    @Test func readsCodexLimitsAndIgnoresIncompleteOnes() throws {
        let json = #"{"primary":{"used_percent":4.0,"window_minutes":300,"resets_at":1793106874},"secondary":{"used_percent":12,"window_minutes":10080,"resets_at":1793618934},"credits":null}"#
        let limits = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let windows = UsageLimits.parseCodex(limits)
        #expect(windows.map(\.label) == ["5-hour limit", "Weekly limit"])
        #expect(windows.map { Int($0.percent) } == [4, 12])
        #expect(UsageLimits.parseCodex(["primary": ["used_percent": 1]]).isEmpty)
    }
}

@Suite struct ComposerListFormatTests {
    @Test func dashSpaceBecomesABullet() {
        let edit = ComposerListFormat.bulletEdit(in: "-", caret: 1)
        #expect(edit?.replacement == "• ")
        #expect(edit?.range == NSRange(location: 0, length: 1))
        let second = ComposerListFormat.bulletEdit(in: "• one\n*", caret: 7)
        #expect(second?.range == NSRange(location: 6, length: 1))
        #expect(ComposerListFormat.bulletEdit(in: "a -", caret: 3) == nil)
        #expect(ComposerListFormat.bulletEdit(in: "--", caret: 2) == nil)
    }

    @Test func newlineContinuesOrEndsTheList() {
        let continued = ComposerListFormat.newlineEdit(in: "• one", caret: 5)
        #expect(continued?.replacement == "\n• ")
        #expect(continued?.range == NSRange(location: 5, length: 0))
        let ended = ComposerListFormat.newlineEdit(in: "• one\n• ", caret: 8)
        #expect(ended?.replacement == "")
        #expect(ended?.range == NSRange(location: 6, length: 2))
        #expect(ComposerListFormat.newlineEdit(in: "plain", caret: 5) == nil)
    }

    @Test func numberedListContinuesWithTheNextNumber() {
        let continued = ComposerListFormat.newlineEdit(in: "1. one", caret: 6)
        #expect(continued?.replacement == "\n2. ")
        let indented = ComposerListFormat.newlineEdit(in: "x\n  9. nine", caret: 11)
        #expect(indented?.replacement == "\n  10. ")
        let ended = ComposerListFormat.newlineEdit(in: "1. one\n2. ", caret: 10)
        #expect(ended?.replacement == "")
        #expect(ended?.range == NSRange(location: 7, length: 3))
        #expect(ComposerListFormat.newlineEdit(in: "1.5 apples", caret: 10) == nil)
    }
}

@Suite struct AntigravityEngineTests {
    /// Lines from a real `agy -p --output-format stream-json` run that read a file and answered.
    static let readFileRun = [
        #"{"event":"init","conversation_id":"c1","init":{"model":"gemini-3.8-flash-medium","cwd":"/tmp","permission_mode":"request-review"}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":0,"state":"DONE","step_type":"user_input"}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":1,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":6908,"output_tokens":112}}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":2,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/sample.txt"}}}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":2,"state":"DONE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/sample.txt"},"output":"alpha\nbeta"}}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"The second line "}}"#,
        #"{"event":"step_update","step_update":{"conversation_id":"c1","step_index":3,"state":"DONE","step_type":"agent_response","text_delta":"is beta.\n","usage":{"input_tokens":7110,"output_tokens":171}}}"#,
        #"{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"The second line is beta.\n","num_turns":1,"usage":{"input_tokens":14018,"output_tokens":283}}}"#,
    ]

    @Test func streamBecomesStepsTextAndAnswer() {
        var parser = AntigravityStreamParser()
        let outputs = Self.readFileRun.map { parser.parse($0) }
        #expect(outputs[0].activities.first?.detail == "gemini-3.8-flash-medium")
        let read = outputs[4].activities.first
        #expect(read?.title == "Reading file")
        #expect(read?.running == false)
        #expect(read?.detail?.contains("beta") == true)
        #expect(outputs[5].partialText == "The second line")
        #expect(outputs[5].text == nil)
        #expect(outputs[6].text == "The second line is beta.")
        #expect(outputs[7].answer == "The second line is beta.")
        #expect(outputs[7].activities.last?.detail == "input 14018, output 283 tokens, context 7110")
    }

    @Test func failureAndDeniedCommandsAreReported() {
        var parser = AntigravityStreamParser()
        let denied = parser.parse(#"{"event":"result","result":{"status":"SUCCESS","response":"","denied_actions":[{"action":"command","display_name":"RunCommand"}]}}"#)
        #expect(denied.activities.first?.title == "Not allowed in Chat")
        #expect(denied.answer?.contains("RunCommand") == true)
        let failed = parser.parse(#"{"event":"result","result":{"status":"ERROR","response":"","error":"authentication failed or timed out"}}"#)
        #expect(failed.error == "authentication failed or timed out")
        #expect(WorkerKind.antigravity.readableChatError(failed.error ?? "") == WorkerKind.antigravity.loginHint)
        #expect(parser.parse("warning: something") == AntigravityStreamParser.Output())
    }

    @Test func modelListingGroupsEfforts() {
        let listing = "Fetching available models...\ngemini-4-argon-medium\tGemini 4 Argon (Medium)\ngemini-4-argon-high\tGemini 4 Argon (High)\ngemini-4-argon-low\tGemini 4 Argon (Low)\nclaude-opus-5-5-low\tClaude Opus 5.5 (Low)\nsolo-model\tSolo"
        let options = WorkerKind.antigravityModelOptions(listing: listing)
        #expect(options.map(\.id) == ["gemini-4-argon", "claude-opus-5-5", "solo-model"])
        #expect(options[0].name == "Gemini 4 Argon")
        #expect(options[0].efforts == ["low", "medium", "high"])
        #expect(WorkerKind.antigravityModelID("gemini-4-argon", effort: "high", options: options) == "gemini-4-argon-high")
        #expect(WorkerKind.antigravityModelID("gemini-4-argon", effort: "max", options: options) == "gemini-4-argon-medium")
        #expect(WorkerKind.antigravityModelID("solo-model", effort: "low", options: options) == "solo-model")
    }

    @Test func promptGoesThroughStdinAsOneMessage() throws {
        let arguments = WorkerKind.antigravityChatArguments(model: "gemini-3.8-flash-low", imageDirectories: ["/tmp/images"])
        #expect(arguments.first == "-p=")
        #expect(arguments.contains("stream-json"))
        #expect(arguments.suffix(2) == ["--add-dir", "/tmp/images"])
        #expect(arguments.contains(WorkerKind.antigravityChatSettings))
        // Reads are allowed (the sandbox confines them); commands and writes are denied.
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(WorkerKind.antigravityChatSettings.utf8)) as? [String: Any])
        let permissions = try #require(settings["permissions"] as? [String: [String]])
        #expect(permissions["allow"]?.contains("read_file(*)") == true)
        #expect(permissions["deny"]?.contains("command(*)") == true)
        let line = WorkerKind.antigravityInput("Say \"hi\"\nplease")
        #expect(line.hasSuffix("\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["event"] as? String == "user")
        #expect((object["message"] as? [String: Any])?["content"] as? String == "Say \"hi\"\nplease")
    }

    @Test func sandboxOpensOnlyGeminiFolder() {
        let profile = AppSandbox.antigravityChatProfile(home: "/Users/x", workingDirectory: "/Users/x/Apps/a", executable: "/Users/x/.local/bin/agy")
        #expect(profile.contains(#"(allow file-write* (subpath "/Users/x/.gemini"))"#))
        #expect(profile.contains(#"(allow file-read* (literal "/Users/x/.local/bin/agy"))"#))
        #expect(!profile.contains(#"(subpath "/Users/x/.local")"#))
        #expect(!profile.contains(#"(allow file-write* (subpath "/Users/x/Apps/a"))"#))
    }

    @Test func claudeEffortsComeFromItsHelp() {
        let help = "  --effort <level>                      Effort level for the current session\n                                        (low, medium, high, xhigh, max)\n  --environment <id>   Create (cloud)"
        #expect(WorkerKind.claudeEfforts(help: help) == ["low", "medium", "high", "xhigh", "max"])
        #expect(WorkerKind.claudeEfforts(help: "no such flag") == [])
        #expect(WorkerKind.claude.chatModels.allSatisfy { $0.efforts.count >= 5 })
    }

    @Test func contextWindowIsReportedOrLookedUp() {
        var parser = ClaudeStreamParser()
        let result = parser.parse(#"{"type":"result","is_error":false,"result":"ok","usage":{"input_tokens":10,"output_tokens":2},"modelUsage":{"claude-opus-5-5":{"inputTokens":10,"contextWindow":1000000}}}"#)
        #expect(result.activities.last?.detail == "input 10, output 2 tokens, window 1000000")
        let cache = Data(#"{"models":[{"slug":"gpt-6.1-sol","context_window":272000,"effective_context_window_percent":95},{"slug":"big","context_window":500000}]}"#.utf8)
        #expect(WorkerKind.contextWindow(engine: .codex, model: "gpt-6.1-sol", codexCache: cache) == 258_400)
        #expect(WorkerKind.contextWindow(engine: .codex, model: "big", codexCache: cache) == 500_000)
        #expect(WorkerKind.contextWindow(engine: .codex, model: "unknown", codexCache: cache) == 258_000)
        #expect(WorkerKind.contextWindow(engine: .antigravity, model: nil) == 1_000_000)
        let defaults = UserDefaults(suiteName: "orc-test-\(UUID().uuidString)")!
        #expect(WorkerKind.contextWindow(engine: .claude, model: "sonnet", defaults: defaults) == 1_000_000)
        defaults.set(["sonnet": "4.6"], forKey: WorkerKind.claudeVersionsKey)
        #expect(WorkerKind.contextWindow(engine: .claude, model: "sonnet", defaults: defaults) == 200_000)
    }

    @Test func usageTableBecomesLimitWindows() {
        let table = "Gemini Models\tWeekly Limit Remaining\t100%\t2026-11-08T20:02:48Z\nGemini Models\tFive Hour Limit Remaining\t99%\t2026-11-02T01:02:48Z\nClaude and GPT models\tFive Hour Limit Remaining\t98%\t2026-11-02T01:30:52Z\nGemini 4 Argon\tGemini 4 Argon Weekly Limit\t40%\t2026-11-08T20:02:37Z\nnot a row\n"
        let windows = UsageLimits.parseAntigravity(table)
        #expect(windows.map(\.label) == ["Gemini models · Weekly limit", "Gemini models · 5-hour limit", "Claude and GPT models · 5-hour limit", "Gemini 4 Argon · Weekly limit"])
        #expect(windows.map(\.percent) == [0, 1, 2, 60])
        #expect(Set(windows.map(\.label)).count == windows.count)
        #expect(UsageLimits.parseAntigravity("Remaining credits\t0").isEmpty)
    }

    @Test func antigravityPanelShowsOnlyTheModelsLimits() {
        let reset = Date()
        let snapshot = UsageSnapshot(windows: [
            UsageWindow(label: "Gemini models · Weekly limit", percent: 10, resetsAt: reset),
            UsageWindow(label: "Gemini models · 5-hour limit", percent: 20, resetsAt: reset),
            UsageWindow(label: "Claude and GPT models · Weekly limit", percent: 30, resetsAt: reset),
            UsageWindow(label: "Claude and GPT models · 5-hour limit", percent: 40, resetsAt: reset),
            UsageWindow(label: "Gemini 4 Argon · Weekly limit", percent: 50, resetsAt: reset),
        ], updatedAt: reset)
        let flash = UsageLimits.windows(snapshot, for: .antigravity, model: "gemini-3.8-flash")
        #expect(flash.group == "Gemini models")
        #expect(flash.windows.map(\.label) == ["5-hour limit", "Weekly limit"])
        #expect(flash.windows.map(\.percent) == [20, 10])
        let argon = UsageLimits.windows(snapshot, for: .antigravity, model: "gemini-4-argon")
        #expect(argon.windows.map(\.label) == ["5-hour limit", "Weekly · Argon"])
        #expect(argon.windows.map(\.percent) == [20, 50])
        let opus = UsageLimits.windows(snapshot, for: .antigravity, model: "claude-opus-5-5")
        #expect(opus.group == "Claude and GPT models")
        #expect(opus.windows.map(\.percent) == [40, 30])
        #expect(UsageLimits.windows(snapshot, for: .claude, model: "opus").windows.count == 5)
        #expect(UsageLimits.windows(nil, for: .antigravity, model: "x").windows.isEmpty)
    }

    private func line(_ step: String) -> String { #"{"event":"step_update","step_update":{"conversation_id":"c1",\#(step)}}"# }

    @Test func thinkingShowsUntilTheModelAnswers() {
        var parser = AntigravityStreamParser()
        let started = parser.parse(line(#""step_index":0,"state":"DONE","step_type":"user_input""#))
        #expect(started.activities.map(\.title) == ["Thinking"])
        #expect(started.activities.first?.running == true)
        let silent = parser.parse(line(#""step_index":1,"state":"DONE","step_type":"agent_response","usage":{"input_tokens":10,"thinking_tokens":420}"#))
        #expect(silent.activities.isEmpty)
        let answered = parser.parse(line(#""step_index":2,"state":"ACTIVE","step_type":"agent_response","text_delta":"Hi""#))
        #expect(answered.activities.map(\.title) == ["Thought", "Writing"])
        #expect(answered.activities.first?.id == started.activities.first?.id)
        #expect(answered.activities.first?.running == false)
        #expect(answered.activities.first?.detail == "420 thinking tokens")
    }

    @Test func aCutOffReplyAndItsContinuationAreOneAnswer() throws {
        var parser = AntigravityStreamParser()
        _ = parser.parse(line(#""step_index":0,"state":"DONE","step_type":"user_input""#))
        _ = parser.parse(line(#""step_index":1,"state":"ACTIVE","step_type":"agent_response","text_delta":"Plan.\n\n```orc-miniapp\n{\"name\":\"A\",\"html\":\"<p>hel""#))
        _ = parser.parse(line(#""step_index":1,"state":"DONE","step_type":"agent_response","text_delta":""#))
        let notice = parser.parse(#"{"event":"step_update","step_update":{"step_index":2,"step_type":"error_message","text":"Your previous response was cut off because it exceeded the output token limit. Please continue from where you left off, keeping your response shorter"}}"#)
        #expect(notice.activities.first?.title == "Reply was long")
        #expect(notice.activities.first?.kind == "log")
        _ = parser.parse(line(#""step_index":3,"state":"ACTIVE","step_type":"agent_response","text_delta":"lo</p>\"}\n```\nDone.""#))
        let done = parser.parse(line(#""step_index":3,"state":"DONE","step_type":"agent_response","text_delta":"""#))
        #expect(done.partialText == nil || done.text != nil)
        let result = parser.parse(#"{"event":"result","result":{"status":"SUCCESS","response":"lo</p>\"}\n```\nDone.","usage":{"input_tokens":5,"output_tokens":9}}}"#)
        let answer = try #require(result.answer)
        #expect(answer.hasPrefix("Plan."))
        let extracted = try #require(try ChatMiniAppArtifact.extract(from: answer))
        #expect(extracted.artifact.html == "<p>hello</p>")
        #expect(extracted.visibleText.contains("Plan."))
    }

    @Test func aRestartedAppBlockUsesTheWholeOne() throws {
        let reply = "Plan.\n```orc-miniapp\n{\"name\":\"A\",\"html\":\"<p>cut\n\nNext try:\n```orc-miniapp\n{\"name\":\"B\",\"html\":\"<p>whole</p>\"}\n```"
        let extracted = try #require(try ChatMiniAppArtifact.extract(from: reply))
        #expect(extracted.artifact.name == "B")
        #expect(extracted.artifact.html == "<p>whole</p>")
    }
}

