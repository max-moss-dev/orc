import Foundation

enum WorkerEvent {
    case started(processID: Int32)
    case output(String)
    case question(String)
    case completed(String)
    case failed(String)
}

final class WorkerSession {
    let taskID: UUID
    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let inputPipe = Pipe()
    private var visibleOutputBuffer = ""
    private var stdoutLineBuffer = ""
    private var stderrLineBuffer = ""
    private let eventHandler: @MainActor (WorkerEvent) -> Void

    init(taskID: UUID, eventHandler: @escaping @MainActor (WorkerEvent) -> Void) {
        self.taskID = taskID
        self.eventHandler = eventHandler
    }

    func start(task: PMTask, settings: AppSettings) {
        let command = command(for: task, settings: settings)

        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: task.projectPath, isDirectory: true)
        process.environment = CLIEnvironment.build(forExecutableAtPath: command.executable)
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isError: false)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isError: true)
        }

        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.outputPipe.fileHandleForReading.readabilityHandler = nil
            self.errorPipe.fileHandleForReading.readabilityHandler = nil
            self.flushLineBuffers()
            let finalOutput = self.visibleOutputBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                if process.terminationStatus == 0 {
                    self.eventHandler(.completed(finalOutput))
                } else {
                    let message = finalOutput.isEmpty
                        ? "Worker exited with status \(process.terminationStatus)."
                        : finalOutput
                    self.eventHandler(.failed(message))
                }
            }
        }

        do {
            try process.run()
            // A long prompt fills the pipe and blocks until the CLI reads it: write it off the main thread.
            let writer = inputPipe.fileHandleForWriting
            let payload = command.standardInput.map { Data($0.utf8) }
            DispatchQueue.global(qos: .userInitiated).async {
                if let payload { try? writer.write(contentsOf: payload) }
                try? writer.close()
            }
            Task { @MainActor in
                self.eventHandler(.started(processID: self.process.processIdentifier))
            }
        } catch {
            Task { @MainActor in
                self.eventHandler(.failed("Could not start worker: \(error.localizedDescription)"))
            }
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private func consume(_ data: Data, isError: Bool) {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return
        }

        if isError {
            stderrLineBuffer += text
            consumeCompleteLines(from: &stderrLineBuffer, isError: true)
        } else {
            stdoutLineBuffer += text
            consumeCompleteLines(from: &stdoutLineBuffer, isError: false)
        }
    }

    private func consumeCompleteLines(from buffer: inout String, isError: Bool) {
        while let newlineIndex = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIndex])
            buffer.removeSubrange(...newlineIndex)
            consumeLine(line, isError: isError)
        }
    }

    private func flushLineBuffers() {
        if !stdoutLineBuffer.isEmpty {
            consumeLine(stdoutLineBuffer, isError: false)
            stdoutLineBuffer = ""
        }
        if !stderrLineBuffer.isEmpty {
            consumeLine(stderrLineBuffer, isError: true)
            stderrLineBuffer = ""
        }
    }

    private func consumeLine(_ rawLine: String, isError: Bool) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }

        guard let visibleText = Self.visibleText(from: line, isError: isError), !visibleText.isEmpty else {
            return
        }

        appendVisibleOutput(visibleText)
        Task { @MainActor in
            self.eventHandler(.output(visibleText + "\n"))
            if Self.looksLikeQuestion(visibleText) {
                self.eventHandler(.question(visibleText))
            }
        }
    }

    private func appendVisibleOutput(_ text: String) {
        if visibleOutputBuffer.isEmpty {
            visibleOutputBuffer = text
        } else if !visibleOutputBuffer.contains(text) {
            visibleOutputBuffer += "\n" + text
        }
    }

    private func command(for task: PMTask, settings: AppSettings) -> (executable: String, arguments: [String], standardInput: String?) {
        switch task.worker {
        case .codex:
            let sandboxMode = (settings.codexSandboxMode ?? .workspaceWrite).cliValue
            return (
                settings.codexPath,
                [
                    "exec",
                    "--cd", task.projectPath,
                    "--skip-git-repo-check",
                    "--json",
                    "--sandbox", sandboxMode,
                ] + codexModelArguments(task) + ["-"],
                task.prompt
            )
        case .claude:
            return (
                settings.claudePath,
                [
                    "--print",
                    "--output-format", "stream-json",
                    "--permission-mode", "default",
                    "--add-dir", task.projectPath,
                ] + claudeModelArguments(task) + [task.prompt],
                nil
            )
        case .antigravity:
            return (
                settings.antigravityPath ?? WorkerKind.antigravity.chatExecutable ?? "agy",
                [
                    "-p=",
                    "--input-format", "stream-json",
                    "--output-format", "stream-json",
                    "--mode", "accept-edits",
                    "--add-dir", task.projectPath,
                ] + (task.model.isEmpty ? [] : ["--model", WorkerKind.antigravityModelID(task.model, effort: nil)]),
                WorkerKind.antigravityInput(task.prompt)
            )
        }
    }

    private func codexModelArguments(_ task: PMTask) -> [String] {
        var arguments: [String] = []
        if !task.model.isEmpty {
            arguments += ["--model", task.model]
        }
        let provider = task.provider.lowercased()
        if provider == "ollama" || provider == "lmstudio" || provider == "lm studio" {
            arguments += ["--oss", "--local-provider", provider == "ollama" ? "ollama" : "lmstudio"]
        }
        return arguments
    }

    private func claudeModelArguments(_ task: PMTask) -> [String] {
        task.model.isEmpty ? [] : ["--model", task.model]
    }

    private static func looksLikeQuestion(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return line.contains("?")
            || lowercased.contains("approval")
            || lowercased.contains("permission")
            || lowercased.contains("blocked")
            || lowercased.contains("need clarification")
    }

    private static func visibleText(from line: String, isError: Bool) -> String? {
        if let challengeMessage = browserChallengeMessage(from: line) {
            return challengeMessage
        }

        if let jsonText = visibleTextFromJSONLine(line) {
            return jsonText
        }

        if isMachineReadableNoise(line) {
            return nil
        }

        if isError {
            let lowercased = line.lowercased()
            if lowercased.contains(" warn ")
                || lowercased.contains("warning")
                || lowercased.contains("failed to initialize mcp client during shutdown")
                || lowercased.contains("codex_core_plugins::manifest") {
                return nil
            }
            // Timestamped tracing output (MCP transport errors and the like) is diagnostics, not part of the answer.
            AppLog.error("codex stderr: \(line)")
            if line.range(of: #"^\d{4}-\d{2}-\d{2}T"#, options: .regularExpression) != nil {
                return nil
            }
            return "[stderr] \(line)"
        }

        return line
    }

    private static func browserChallengeMessage(from line: String) -> String? {
        let lowercased = line.lowercased()
        guard lowercased.contains("cf_chl")
            || lowercased.contains("enable javascript and cookies to continue")
            || (lowercased.contains("<html") && lowercased.contains("cloudflare")) else {
            return nil
        }

        return """
        The CLI received a Cloudflare browser challenge instead of model output. Re-authenticate the CLI in a real browser session, then retry this task.
        """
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
        if lowercased.contains("\"type\":\"item.")
            || lowercased.contains("\"type\":\"turn.completed\"")
            || lowercased.contains("\"type\":\"web_search\"")
            || lowercased.contains("\"web_search\"")
            || lowercased.contains("\"usage\"")
            || lowercased.contains("\"input_tokens\"")
            || lowercased.contains("\"reasoning_output_tokens\"")
            || lowercased.contains("codex_mcp::rmcp_client")
            || lowercased.contains("codex_core_plugins::manifest") {
            return true
        }

        if line.first == "{" || line.first == "}" {
            return true
        }

        return false
    }

    private static func stringValue(named key: String, in object: [String: Any]) -> String? {
        guard let value = object[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
