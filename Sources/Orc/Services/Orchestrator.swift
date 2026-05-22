import Foundation

struct TaskDraft: Equatable {
    var title: String
    var prompt: String
}

struct OrchestratorDecision: Equatable {
    enum Action: String, Equatable {
        case answer
        case task
        case orcDevelopment
        case nativeMiniApp
        case musicAdd
        case musicPlay
    }

    var action: Action
    var answer: String?
    var draft: TaskDraft?
    var payload: String?

    static func answer(_ text: String) -> OrchestratorDecision {
        OrchestratorDecision(action: .answer, answer: text, draft: nil, payload: nil)
    }

    static func task(_ draft: TaskDraft) -> OrchestratorDecision {
        OrchestratorDecision(action: .task, answer: nil, draft: draft, payload: nil)
    }

    static func action(_ action: Action, payload: String? = nil) -> OrchestratorDecision {
        OrchestratorDecision(action: action, answer: nil, draft: nil, payload: payload)
    }
}

protocol Orchestrator {
    func decide(input: String, settings: AppSettings, memory: [TaskMemoryEntry]) -> OrchestratorDecision
}

struct RulesOrchestrator: Orchestrator {
    func decide(input: String, settings: AppSettings, memory: [TaskMemoryEntry]) -> OrchestratorDecision {
        if let externalDecision = Self.externalDecision(input: input, settings: settings, memory: memory) {
            return externalDecision
        }

        return .task(draftTask(from: input, memory: memory))
    }

    private func draftTask(from input: String, memory: [TaskMemoryEntry]) -> TaskDraft {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "New task"
        let title = Self.title(from: firstLine)
        let memoryContext = Self.memorySummary(for: trimmed, memory: memory)
        let prompt = """
        You are a worker agent managed by Orc, a local PM app.

        Task:
        \(trimmed)

        Relevant Orc memory:
        \(memoryContext)

        Operating rules:
        - Work only inside the selected project folder unless the user explicitly approves more access.
        - Ask a clear question if you are blocked or need a product decision.
        - Report concise progress and a final result summary.
        - Do not claim completion until the requested work is actually handled.
        """

        return TaskDraft(title: title, prompt: prompt)
    }

    static func memorySummary(for input: String, memory: [TaskMemoryEntry]) -> String {
        let tokens = Set(input
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count > 2 }
            .map(String.init))

        let matches = memory
            .filter { entry in
                let haystack = "\(entry.title) \(entry.prompt) \(entry.resultSummary)".lowercased()
                return tokens.contains { haystack.contains($0) }
            }
            .suffix(5)

        guard !matches.isEmpty else {
            return "No directly related previous task results."
        }

        return matches.map { entry in
            "- \(entry.title) [\(entry.status.displayName)]: \(entry.resultSummary.isEmpty ? "No summary yet." : entry.resultSummary)"
        }.joined(separator: "\n")
    }

    private static func externalDecision(input: String, settings: AppSettings, memory: [TaskMemoryEntry]) -> OrchestratorDecision? {
        let worker = settings.orchestratorWorker ?? settings.chatWorker ?? .codex
        let path: String
        switch worker {
        case .codex:
            path = settings.codexPath
        case .claude:
            path = settings.claudePath
        case .gemini:
            path = settings.geminiPath ?? AppSettings.defaultGeminiPath
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return nil
        }

        let model = settings.orchestratorModel ?? AppSettings.defaultChatModel
        let managerPrompt = """
        You are Orc's task manager. Classify the user's message and decide what Orc should do.

        Return only JSON with this shape:
        {
          "action": "answer | task | orcDevelopment | nativeMiniApp | musicAdd | musicPlay",
          "answer": "short chat answer when action is answer, otherwise empty",
          "title": "short task title",
          "prompt": "complete worker prompt when action is task, otherwise empty",
          "payload": "song title or normalized request when useful"
        }

        Actions:
        - answer: quick chat answer, no worker needed.
        - task: normal user work in the selected project.
        - orcDevelopment: user asks to change/fix/update Orc itself.
        - nativeMiniApp: user asks to create/add/build an app or mini app inside Orc. This must become native Swift/SwiftUI work, never a website.
        - musicAdd: user asks to add/download/save a song to Orc Music.
        - musicPlay: user asks Orc to play a song.

        Rules:
        - You are the manager. Do not rely on string parser behavior.
        - If the user asks to create an app/mini app inside Orc, choose nativeMiniApp even if they do not say "Orc".
        - If action is task, create a complete worker prompt.
        - Keep title under 60 characters.
        - Include relevant memory when useful.

        User message:
        \(input)

        Memory:
        \(memorySummary(for: input, memory: memory))
        """

        let command = managerCommand(
            worker: worker,
            path: path,
            model: model,
            prompt: managerPrompt,
            currentDirectory: settings.selectedProjectPath ?? FileManager.default.currentDirectoryPath
        )

        guard let output = runManager(
            path: path,
            arguments: command.arguments,
            standardInput: command.standardInput,
            currentDirectory: command.currentDirectory,
            timeout: 18
        ) else {
            return nil
        }

        let normalizedOutput = normalizeManagerOutput(output)
        return parseManagerDecision(normalizedOutput, fallbackInput: input, memory: memory)
    }

    private static func managerCommand(
        worker: WorkerKind,
        path: String,
        model: String,
        prompt: String,
        currentDirectory: String
    ) -> (arguments: [String], standardInput: String?, currentDirectory: String?) {
        switch worker {
        case .codex:
            return (
                [
                    "exec",
                    "--cd", currentDirectory,
                    "--skip-git-repo-check",
                    "--json",
                    "--sandbox", "workspace-write",
                    "--model", model,
                    "-"
                ],
                prompt,
                currentDirectory
            )
        case .claude:
            return (
                [
                    "--print",
                    "--output-format", "stream-json",
                    "--permission-mode", "default",
                    "--model", model,
                    prompt
                ],
                nil,
                currentDirectory
            )
        case .gemini:
            return (
                ["-m", model, "-p", prompt],
                nil,
                currentDirectory
            )
        }
    }

    private static func runManager(
        path: String,
        arguments: [String],
        standardInput: String?,
        currentDirectory: String?,
        timeout: TimeInterval
    ) -> String? {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let inputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = CLIEnvironment.build(forExecutableAtPath: path)
        if let currentDirectory, !currentDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        do {
            try process.run()
            if let standardInput {
                inputPipe.fileHandleForWriting.write(Data(standardInput.utf8))
            }
            inputPipe.fileHandleForWriting.closeFile()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        if process.isRunning {
            process.terminate()
            return nil
        }

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let combined = output + errorOutput
        guard let text = String(data: combined, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return text
    }

    private static func normalizeManagerOutput(_ output: String) -> String {
        let visible = output
            .components(separatedBy: .newlines)
            .compactMap { visibleManagerText(from: $0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return visible.isEmpty ? output : visible
    }

    private static func visibleManagerText(from rawLine: String) -> String? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }

        if let parsed = visibleTextFromJSONLine(line) {
            return parsed
        }

        if isMachineReadableNoise(line) {
            return nil
        }

        return line
    }

    private static func visibleTextFromJSONLine(_ line: String) -> String? {
        guard line.first == "{", let data = line.data(using: .utf8) else {
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let item = object["item"] as? [String: Any] {
            if item["type"] as? String == "agent_message", let text = item["text"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            if let message = item["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let type = object["type"] as? String {
            switch type {
            case "assistant", "message":
                return stringValue(named: "text", in: object)
                    ?? stringValue(named: "content", in: object)
            case "result":
                return stringValue(named: "result", in: object)
            default:
                return nil
            }
        }

        return nil
    }

    private static func isMachineReadableNoise(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return line.first == "{"
            || line.first == "}"
            || lowercased.contains("\"type\":\"item.")
            || lowercased.contains("\"type\":\"turn.completed\"")
            || lowercased.contains("\"type\":\"web_search\"")
            || lowercased.contains("\"web_search\"")
            || lowercased.contains("\"usage\"")
            || lowercased.contains("\"input_tokens\"")
            || lowercased.contains("codex_mcp::rmcp_client")
            || lowercased.contains("codex_core_plugins::manifest")
    }

    private static func stringValue(named key: String, in object: [String: Any]) -> String? {
        guard let value = object[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseManagerDecision(_ output: String, fallbackInput: String, memory: [TaskMemoryEntry]) -> OrchestratorDecision? {
        guard let json = extractJSONObject(from: output),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let actionValue = ((object["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "task")
        let action = OrchestratorDecision.Action(rawValue: actionValue) ?? .task
        let answer = (object["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let payload = (object["payload"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if action == .answer, !answer.isEmpty {
            return .answer(answer)
        }

        if action != .task {
            return .action(action, payload: payload?.isEmpty == true ? nil : payload)
        }

        let title = ((object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? title(from: fallbackInput)
        let prompt = ((object["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? RulesOrchestrator().draftTask(from: fallbackInput, memory: memory).prompt
        return .task(TaskDraft(title: title, prompt: prompt))
    }

    private static func extractJSONObject(from output: String) -> String? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start <= end else {
            return nil
        }
        return String(output[start...end])
    }

    private static func title(from line: String) -> String {
        let cleaned = line
            .replacingOccurrences(of: #"^(please|pls|can you|could you|make me|create|build)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty {
            return "New task"
        }

        if cleaned.count <= 60 {
            return cleaned
        }

        let end = cleaned.index(cleaned.startIndex, offsetBy: 57)
        return String(cleaned[..<end]) + "..."
    }
}
