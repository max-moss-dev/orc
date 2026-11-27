import Foundation

enum ChatReplyEvent {
    case started
    case updated(String)
    case completed(String)
    case failed(String)
    /// A step the agent took (reasoning, command, tool call, diagnostics). Upserted by `id`.
    case activity(ChatActivity)
}

struct ChatActivity: Codable, Identifiable, Equatable {
    var id: String
    /// thinking, command, files, tool, search, plan, error or log
    var kind: String
    var title: String
    var detail: String?
    var running: Bool
    var at: Date? = Date()
}

final class ChatReplySession {
    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let inputPipe = Pipe()
    private var visibleOutputBuffer = ""
    private var latestRenderedSnapshot = ""
    // Bytes, not String: a pipe read can end inside a multi-byte character and decoding it would drop the chunk.
    private var stdoutLineBuffer = Data()
    private var stderrLineBuffer = Data()
    private var chatOnly = false
    private var worker = WorkerKind.codex
    private var claudeParser = ClaudeStreamParser()
    private var antigravityParser = AntigravityStreamParser()
    private var claudeAnswer: String?
    private var claudeError: String?
    private var lastStderr = ""
    private let lock = NSLock()
    private let startedAt = Date()
    private var loggedSteps = Set<String>()
    private var resultSeen = false
    private var stdoutClosed = false
    private var stderrClosed = false
    private var exited = false
    private var finished = false
    private let eventHandler: @MainActor (ChatReplyEvent) -> Void

    init(eventHandler: @escaping @MainActor (ChatReplyEvent) -> Void) {
        self.eventHandler = eventHandler
    }

    func start(
        input: String,
        projectPath: String?,
        worker: WorkerKind,
        model: String,
        settings: AppSettings,
        memory: [TaskMemoryEntry],
        chatOnly: Bool = false,
        reasoningEffort: String? = nil,
        sandbox: String? = nil,
        imagePaths: [String] = [],
        plainPrompt: Bool = false,
        webAccess: Bool? = nil
    ) {
        self.chatOnly = chatOnly
        self.worker = worker
        let command = command(
            input: input,
            projectPath: projectPath,
            worker: worker,
            model: model,
            settings: settings,
            memory: memory,
            chatOnly: chatOnly,
            reasoningEffort: reasoningEffort,
            sandbox: sandbox,
            imagePaths: imagePaths,
            plainPrompt: plainPrompt,
            webAccess: webAccess
        )

        var launchExecutable = command.executable
        var launchArguments = command.arguments
        if chatOnly {
            // The CLIs' own sandboxes still let them read the whole disk; confine reads to the working tree, the install and the CLI's own folders.
            guard AppSandbox.isAvailable else {
                Task { @MainActor in
                    self.eventHandler(.failed("Chat replies run inside the macOS sandbox, but /usr/bin/sandbox-exec is missing. The reply was not started."))
                }
                return
            }
            let workingDirectory = command.currentDirectory ?? NSHomeDirectory()
            // Chat attachments hold the images of the conversation, including the ones the CLI generated earlier.
            let imageDirectories = Self.imageDirectories(imagePaths) + [ChatConfiguration.directory.appendingPathComponent("Attachments").path]
            let profile: String
            switch worker {
            case .codex:
                profile = AppSandbox.codexChatProfile(
                    workingDirectory: workingDirectory,
                    executable: command.executable,
                    extraReadable: imageDirectories,
                    workingDirectoryWritable: sandbox == "workspace-write"
                )
            case .claude:
                profile = AppSandbox.claudeChatProfile(workingDirectory: workingDirectory, executable: command.executable, extraReadable: imageDirectories)
            case .antigravity:
                profile = AppSandbox.antigravityChatProfile(workingDirectory: workingDirectory, executable: command.executable, extraReadable: imageDirectories)
            }
            (launchExecutable, launchArguments) = AppSandbox.wrap(executable: command.executable, arguments: command.arguments, profile: profile)
        }
        process.executableURL = URL(fileURLWithPath: launchExecutable)
        process.arguments = launchArguments
        var environment = CLIEnvironment.build(forExecutableAtPath: command.executable)
        if chatOnly, worker == .claude { environment.merge(WorkerKind.claudeChatEnvironment) { _, new in new } }
        process.environment = environment
        if let currentDirectory = command.currentDirectory, !currentDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; self?.streamClosed(isError: false) }
            else { self?.consume(data, isError: false) }
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; self?.streamClosed(isError: true) }
            else { self?.consume(data, isError: true) }
        }

        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.lock.lock(); self.exited = true; self.lock.unlock()
            self.finishIfReady(status: process.terminationStatus, force: false)
            // A grandchild can keep the pipes open after the CLI exits; do not wait for EOF forever.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                self.finishIfReady(status: process.terminationStatus, force: true)
            }
        }

        do {
            try process.run()
            // A prompt bigger than the pipe buffer (64 KB; an app's sources make it hundreds) blocks the write until the CLI
            // has started and read it, which takes seconds: write it off the main thread so the window keeps responding.
            let writer = inputPipe.fileHandleForWriting
            let payload = command.standardInput.map { Data($0.utf8) }
            DispatchQueue.global(qos: .userInitiated).async {
                if let payload { try? writer.write(contentsOf: payload) }
                try? writer.close()
            }
            Task { @MainActor in
                self.eventHandler(.started)
            }
        } catch {
            Task { @MainActor in
                self.eventHandler(.failed("Could not start chat worker: \(error.localizedDescription)"))
            }
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private func command(
        input: String,
        projectPath: String?,
        worker: WorkerKind,
        model: String,
        settings: AppSettings,
        memory: [TaskMemoryEntry],
        chatOnly: Bool = false,
        reasoningEffort: String? = nil,
        sandbox: String? = nil,
        imagePaths: [String] = [],
        plainPrompt: Bool = false,
        webAccess: Bool? = nil
    ) -> (executable: String, arguments: [String], standardInput: String?, currentDirectory: String?) {
        // `plainPrompt` sends the input as is, for one-shot jobs that must not get Orc's chat instructions.
        let prompt = plainPrompt ? input : chatOnly ? """
        \(AgentInstructions.builder(settings: settings, request: input))


        \(input)
        """ : """
        You are Orc, a concise and helpful chat assistant inside a local macOS control plane.

        Answer the user's message directly.
        - Do not output JSON.
        - Do not mention internal routing or manager logic.
        - Keep the answer practical and concise.
        - If the user is really asking Orc to do work in a project, say that Orc can queue a task.

        User message:
        \(input)

        Relevant Orc memory:
        \(Self.memorySummary(for: input, memory: memory))
        """

        let currentDirectory = Self.existingDirectory(projectPath)
            ?? Self.existingDirectory(settings.selectedProjectPath)
            ?? NSHomeDirectory()

        switch worker {
        case .codex:
            return (
                settings.codexPath,
                WorkerKind.codexChatArguments(
                    directory: currentDirectory,
                    sandbox: chatOnly ? (sandbox ?? "read-only") : "workspace-write",
                    model: model,
                    reasoningEffort: reasoningEffort,
                    imagePaths: imagePaths,
                    webAccess: webAccess
                ),
                prompt,
                currentDirectory
            )
        case .claude where chatOnly:
            return (
                settings.claudePath,
                WorkerKind.claudeChatArguments(model: model, effort: reasoningEffort, imageDirectories: Self.imageDirectories(imagePaths), webAccess: webAccess == true),
                WorkerKind.claudeChatPrompt(prompt, imagePaths: imagePaths),
                currentDirectory
            )
        case .antigravity:
            let options = WorkerKind.antigravityModels()
            return (
                settings.antigravityPath ?? WorkerKind.antigravity.chatExecutable ?? "agy",
                WorkerKind.antigravityChatArguments(
                    model: WorkerKind.antigravityModelID(model, effort: reasoningEffort, options: options),
                    imageDirectories: Self.imageDirectories(imagePaths)
                ),
                WorkerKind.antigravityInput(WorkerKind.claudeChatPrompt(prompt, imagePaths: imagePaths)),
                currentDirectory
            )
        case .claude:
            return (
                settings.claudePath,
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
        }
    }

    private static func imageDirectories(_ imagePaths: [String]) -> [String] {
        var seen = Set<String>()
        return imagePaths.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }.filter { seen.insert($0).inserted }
    }

    private func streamClosed(isError: Bool) {
        lock.lock()
        if isError { stderrClosed = true } else { stdoutClosed = true }
        lock.unlock()
        finishIfReady(status: process.isRunning ? nil : process.terminationStatus, force: false)
    }

    private func finishIfReady(status: Int32?, force: Bool) {
        lock.lock()
        // Antigravity can hang while shutting down after it has sent its result; the answer is complete, so it does not wait for the exit.
        guard !finished, exited || (force && resultSeen), let status, force || (stdoutClosed && stderrClosed) else { lock.unlock(); return }
        finished = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
        flushLineBuffers()
        let streamed = visibleOutputBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalOutput = claudeAnswer.flatMap { $0.isEmpty ? nil : $0 } ?? streamed
        let stderrTail = lastStderr
        let reportedError = claudeError
        lock.unlock()
        Task { @MainActor in
            if status == 0 && reportedError == nil {
                self.eventHandler(.completed(finalOutput))
            } else {
                let raw = reportedError ?? (!finalOutput.isEmpty ? finalOutput
                    : (!stderrTail.isEmpty ? stderrTail : "Chat worker exited with status \(status)."))
                self.eventHandler(.failed(self.chatOnly ? self.worker.readableChatError(raw) : raw))
            }
        }
    }

    private func consume(_ data: Data, isError: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if isError {
            stderrLineBuffer.append(data)
            consumeCompleteLines(from: &stderrLineBuffer, isError: true)
        } else {
            stdoutLineBuffer.append(data)
            consumeCompleteLines(from: &stdoutLineBuffer, isError: false)
        }
    }

    private func consumeCompleteLines(from buffer: inout Data, isError: Bool) {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            consumeLine(line, isError: isError)
        }
    }

    private func flushLineBuffers() {
        if !stdoutLineBuffer.isEmpty {
            consumeLine(String(decoding: stdoutLineBuffer, as: UTF8.self), isError: false)
            stdoutLineBuffer = Data()
        }
        if !stderrLineBuffer.isEmpty {
            consumeLine(String(decoding: stderrLineBuffer, as: UTF8.self), isError: true)
            stderrLineBuffer = Data()
        }
    }

    private func consumeLine(_ rawLine: String, isError: Bool) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if worker == .claude, chatOnly, !isError {
            consumeClaude(line)
            return
        }
        if worker == .antigravity, !isError {
            let output = antigravityParser.parse(line)
            // Antigravity can think or explore for minutes without a word; the log shows where the time went.
            for activity in output.activities where (activity.kind != "log" || activity.title == "Turn finished") && loggedSteps.insert("\(activity.id)|\(activity.running)").inserted {
                AppLog.info("Antigravity +\(Int(Date().timeIntervalSince(startedAt)))s \(activity.title)\(activity.running ? "…" : "")\(activity.detail.map { ": " + String($0.prefix(80)) } ?? "")", source: "chat")
            }
            consumeStructured(output)
            return
        }
        if let activity = Self.activity(fromJSONLine: line) {
            emit(.activity(activity))
        }
        if isError && chatOnly {
            AppLog.error("\(worker.chatName) stderr: \(line)")
            lastStderr = line
            emit(.activity(ChatActivity(id: UUID().uuidString, kind: "log", title: "Log", detail: line, running: false)))
            return
        }
        guard let visibleText = Self.visibleText(from: line, isError: isError), !visibleText.isEmpty else {
            return
        }

        appendVisibleOutput(visibleText)
        publishSnapshot(visibleOutputBuffer)
    }

    private func consumeClaude(_ line: String) {
        consumeStructured(claudeParser.parse(line))
    }

    /// One parsed line of a Claude or Antigravity stream: steps, the text so far, the final answer or the failure.
    private func consumeStructured(_ output: ClaudeStreamParser.Output) {
        for activity in output.activities { emit(.activity(activity)) }
        if let partial = output.partialText, !partial.isEmpty {
            // What the model has written so far, shown before the message is complete.
            let base = visibleOutputBuffer
            publishSnapshot(base.isEmpty || base.contains(partial) ? partial : base + "\n" + partial)
        }
        if let text = output.text {
            appendVisibleOutput(text)
            publishSnapshot(visibleOutputBuffer)
        }
        if let answer = output.answer {
            claudeAnswer = answer
            if worker == .antigravity { finishAfterResult() }
        }
        if let error = output.error { claudeError = error }
    }

    /// The result event is the end of the turn. If the CLI has not exited a moment later, stop it and complete the reply.
    private func finishAfterResult() {
        resultSeen = true
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.lock(); let done = self.finished; self.lock.unlock()
            guard !done else { return }
            AppLog.info("Antigravity did not exit after its result; stopping it.", source: "chat")
            self.finishIfReady(status: 0, force: true)
            self.terminate()
            // A hung CLI ignores the polite request.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if self.process.isRunning { kill(self.process.processIdentifier, SIGKILL) }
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

    private func emit(_ event: ChatReplyEvent) {
        Task { @MainActor in self.eventHandler(event) }
    }

    private static func clipped(_ text: String, limit: Int = 4000) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// Codex `--json` item events as a readable step list.
    static func activity(fromJSONLine line: String) -> ChatActivity? {
        guard line.first == "{", let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        if type == "error" || type == "turn.failed" {
            let message = object["message"] as? String ?? (object["error"] as? [String: Any])?["message"] as? String ?? "Unknown error"
            return ChatActivity(id: UUID().uuidString, kind: "error", title: "Error", detail: clipped(message), running: false)
        }
        switch type {
        case "thread.started":
            return ChatActivity(id: "thread", kind: "log", title: "Session started", detail: object["thread_id"] as? String, running: false)
        case "turn.started":
            return ChatActivity(id: UUID().uuidString, kind: "log", title: "Model is working", detail: nil, running: false)
        case "turn.completed":
            let usage = object["usage"] as? [String: Any]
            let detail = usage.map { "input \($0["input_tokens"] as? Int ?? 0), output \($0["output_tokens"] as? Int ?? 0) tokens" }
            return ChatActivity(id: UUID().uuidString, kind: "log", title: "Turn finished", detail: detail, running: false)
        default: break
        }
        guard ["item.started", "item.updated", "item.completed"].contains(type),
              let item = object["item"] as? [String: Any], let itemType = item["type"] as? String else { return nil }
        let id = item["id"] as? String ?? UUID().uuidString
        let running = type != "item.completed"
        switch itemType {
        case "agent_message":
            guard !running else { return nil }
            return ChatActivity(id: id, kind: "message", title: "Agent message", detail: (item["text"] as? String).map { clipped($0, limit: 1500) }, running: false)
        case "reasoning":
            return ChatActivity(id: id, kind: "thinking", title: running ? "Thinking" : "Thought",
                                detail: (item["text"] as? String).map { clipped($0) }, running: running)
        case "command_execution":
            let command = item["command"] as? String ?? ""
            let output = (item["aggregated_output"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let code = item["exit_code"] as? Int
            let title = running ? "Running command" : ((code ?? 0) == 0 ? "Ran command" : "Command failed (exit \(code ?? -1))")
            return ChatActivity(id: id, kind: "command", title: title,
                                detail: clipped(output.isEmpty ? command : command + "\n\n" + output), running: running)
        case "file_change":
            let changes = (item["changes"] as? [[String: Any]] ?? []).map { "\($0["kind"] as? String ?? "change") \($0["path"] as? String ?? "")" }
            return ChatActivity(id: id, kind: "files", title: running ? "Editing files" : "Edited files",
                                detail: changes.joined(separator: "\n"), running: running)
        case "mcp_tool_call":
            let name = [item["server"] as? String, item["tool"] as? String].compactMap { $0 }.joined(separator: ".")
            return ChatActivity(id: id, kind: "tool", title: (running ? "Calling " : "Called ") + (name.isEmpty ? "tool" : name),
                                detail: nil, running: running)
        case "web_search":
            return ChatActivity(id: id, kind: "search", title: running ? "Searching the web" : "Searched the web",
                                detail: item["query"] as? String, running: running)
        case "todo_list":
            let items = (item["items"] as? [[String: Any]] ?? []).map {
                "\($0["completed"] as? Bool == true ? "[x]" : "[ ]") \($0["text"] as? String ?? "")"
            }
            return ChatActivity(id: id, kind: "plan", title: "Plan", detail: items.joined(separator: "\n"), running: running)
        case "error":
            return ChatActivity(id: id, kind: "error", title: "Error", detail: item["message"] as? String, running: false)
        default:
            return nil
        }
    }

    private var lastPublish = Date.distantPast
    private var trailingPublish: DispatchWorkItem?

    /// Streamed text arrives token by token; the screen gets it a few times a second, and always the latest.
    private func publishSnapshot(_ snapshot: String) {
        let trimmed = snapshot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != latestRenderedSnapshot else { return }
        latestRenderedSnapshot = trimmed
        trailingPublish?.cancel()
        let wait = 0.15 - Date().timeIntervalSince(lastPublish)
        let send = { [weak self] in
            guard let self else { return }
            self.lastPublish = Date()
            let latest = self.latestRenderedSnapshot
            Task { @MainActor in self.eventHandler(.updated(latest)) }
        }
        if wait <= 0 { send() } else {
            let work = DispatchWorkItem(block: send)
            trailingPublish = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        }
    }

    private static func visibleText(from line: String, isError: Bool) -> String? {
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

    private static func existingDirectory(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return path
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
}
